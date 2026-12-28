import CryptoKit
import Foundation

/// Where something that Pluto installs comes from.
enum InstallSource: Equatable {
    /// A project's latest release. `asset` names the file, with `*` for the version.
    case release(url: String, asset: String, program: String)
    /// Packages from the npm registry, installed with Pluto's own JavaScript runtime.
    case npm(registry: String, package: String)
    /// Built with the user's own Go.
    case go(proxy: String, package: String, program: String)
    /// A language's grammars, compiled on this Mac. `compare` is whether they have to know the same names as the ones in use, and
    /// `checker` the program that tries them out.
    case grammars(version: String, parts: [Part], compare: Bool, checker: String)
}

/// Why something could not be installed, as the user gets to read it.
struct InstallFailure: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// Runs the tools that every Mac has. Waits for them, so never on the main thread.
struct Tool {
    var program: String, arguments: [String] = []
    /// Nil keeps Pluto's own.
    var path: String?, folder: URL?, environment: [String: String] = [:]

    /// Gives back what it wrote.
    @discardableResult func run() throws -> Data {
        let out = Pipe()
        let (ok, said) = try start(out) { ended, _ in
            let d = out.fileHandleForReading.readDataToEndOfFile()
            ended.wait()
            return d
        }
        guard let ok else {
            throw InstallFailure(Self.lines(said).last ?? "It failed without saying why.")
        }
        return ok
    }
    /// Stops what takes too long, and prefers a line that names an error.
    func run(limit seconds: Double) throws {
        var late = false
        let (ok, said): (Void?, String) = try start(FileHandle.nullDevice) { ended, p in
            if ended.wait(timeout: .now() + seconds) == .timedOut {
                late = true
                kill(p.processIdentifier, SIGKILL)
                ended.wait()
            }
        }
        if late { throw InstallFailure("It took too long.") }
        guard ok == nil else { return }
        let all = Self.lines(said)
        throw InstallFailure(all.first { $0.contains("error:") } ?? all.last ?? "It stopped without saying why.")
    }
    /// Calls `each` about ten times a second until it is done, and says whether it worked.
    func run(each: () -> Void) throws -> Bool {
        let (ok, _): (Void?, String) = try start(FileHandle.nullDevice) { ended, _ in
            while ended.wait(timeout: .now() + 0.1) == .timedOut { each() }
        }
        return ok != nil
    }

    private static func lines(_ s: String) -> [String] {
        s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    /// What `wait` gave if the program succeeded, and what it said about its mistakes.
    private func start<T>(_ out: Any, _ wait: (DispatchSemaphore, Process) -> T) throws -> (T?, String) {
        // A file and not a pipe, which would fill up while nobody reads it.
        let log = FileManager.default.temporaryDirectory.appending(path: "pluto-tool-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: log.path, contents: nil) else {
            throw InstallFailure("There is no room for temporary files.")
        }
        defer { try? FileManager.default.removeItem(at: log) }
        let writing = try FileHandle(forWritingTo: log)
        defer { try? writing.close() }
        let p = Process()
        let ended = DispatchSemaphore(value: 0)
        p.executableURL = URL(filePath: program)
        p.arguments = arguments
        p.currentDirectoryURL = folder
        p.environment = ProcessInfo.processInfo.environment.merging(path.map { ["PATH": $0] } ?? [:]) { $1 }.merging(
            environment) { $1 }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = writing
        p.terminationHandler = { _ in ended.signal() }
        try p.run()
        let result = wait(ended, p)
        let worked = p.terminationReason == .exit && p.terminationStatus == 0
        return (worked ? result : nil, worked ? "" : String(decoding: (try? Data(contentsOf: log)) ?? .init(), as: UTF8.self))
    }

    static func curl(_ more: [String]) -> Tool {
        .init(
            program: "/usr/bin/curl",
            arguments: [
                "-fsSL", "--proto", "=https,file", "--proto-redir", "=https", "--connect-timeout", "20", "--speed-limit",
                "500", "--speed-time", "30", "-A", "Pluto",
            ] + more)
    }
}

extension URL {
    /// The same for every way to write it, with links followed.
    var real: URL { standardizedFileURL.resolvingSymlinksInPath() }
    var modified: Date? { (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date }
    /// Follows links.
    var isFile: Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && !d.boolValue
    }
    /// Whether this is a file with an end. Reading a pipe or a device could wait forever.
    var isPlain: Bool {
        var s = stat()
        return stat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFREG
    }
    var isFolder: Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }
}

/// Installs and updates one thing in a folder of its own.
struct Installer {
    let source: InstallSource, folder: URL
    /// The user's PATH.
    let path: String
    /// Pluto's JavaScript runtime, for npm.
    var runtime = ""
    /// The tree-sitter program, or nothing if there is none.
    var generator = ""
    /// Between 0 and 1.
    var progress: (Double) -> Void = { _ in }

    /// Pluto knows this answer, and asks whether to install the program.
    static let needsGenerator = "The tree-sitter program is missing."
    /// What the folder's `installed.json` says is in use.
    private struct Installed: Codable { let version: String, folder: String }
    private struct Release: Decodable {
        let tag_name: String, assets: [Asset]
        struct Asset: Decodable { let name: String, size: Int, digest: String?, browser_download_url: String }
    }

    /// Gets the newest version unless it is there already. The old one stays until Pluto next starts, since it may be running. Gives
    /// back what went wrong, if anything.
    func run() -> String? {
        do {
            try install()
            return nil
        } catch { return error.localizedDescription }
    }
    private func install() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = folder.appending(path: "installed.json")
        let old = (try? JSONDecoder().decode(Installed.self, from: Data(contentsOf: record))).flatMap {
            folder.appending(path: $0.folder).isFolder ? $0 : nil
        }
        let new = folder.appending(path: "new-\(ProcessInfo.processInfo.processIdentifier)")
        if fm.fileExists(atPath: new.path) { try fm.removeItem(at: new) }
        defer { try? fm.removeItem(at: new) }
        /// False if this version is there already.
        func begin(_ version: String) throws -> Bool {
            if old?.version == version { return false }
            try fm.createDirectory(at: new, withIntermediateDirectories: true)
            return true
        }
        let version: String
        switch source {
        case .release(let url, let asset, let program):
            let r = try Self.fetch(Release.self, url)
            version = r.tag_name
            guard try begin(version) else { return }
            guard let a = r.assets.first(where: { Self.matches(asset, $0.name) }) else {
                throw InstallFailure("The latest release has nothing for this Mac.")
            }
            try unpack(a, program, new)
        case .npm(let registry, let package):
            struct Latest: Decodable { let version: String }
            version = try Self.fetch(Latest.self, "\(registry)/\(package)/latest").version
            guard try begin(version) else { return }
            try JSON.data(["private": true, "dependencies": [package: version]] as [String: Any]).write(
                to: new.appending(path: "package.json"))
            // No install scripts: packages only get to run as the server itself.
            let cache = folder.appending(path: "cache")
            try Tool(
                program: runtime, arguments: ["install", "--production", "--ignore-scripts", "--registry", registry],
                path: path, folder: new, environment: ["BUN_INSTALL_CACHE_DIR": cache.path]
            ).run()
            try? fm.removeItem(at: cache)
        case .go(let proxy, let package, let program):
            struct Latest: Decodable { let Version: String }
            version = try Self.fetch(Latest.self, "\(proxy)/\(package)/@latest").Version
            guard try begin(version) else { return }
            try Tool(
                program: "/usr/bin/env", arguments: ["go", "install", "\(package)@\(version)"], path: path, folder: new,
                environment: ["GOBIN": new.path, "GOFLAGS": ""]
            ).run()
            guard new.appending(path: program).isFile else { throw InstallFailure("Go built nothing.") }
        case .grammars(let wanted, let parts, let compare, let checker):
            version = wanted
            if old?.version == version { return }
            guard !version.isEmpty, version.utf8.allSatisfy(\.isLetterOrDigit) else {
                throw InstallFailure("The list of languages gave an unexpected version.")
            }
            guard try begin(version) else { return }
            try GrammarBuilder(
                parts: parts, old: old.map { folder.appending(path: $0.folder) }, new: new, compare: compare,
                checker: checker, generator: generator, path: path, progress: progress
            ).build()
        }
        let name = "v-" + String(version.map { $0.utf8.allSatisfy { $0.isLetterOrDigit || ".-_".utf8.contains($0) } ? $0 : "-" })
        let to = folder.appending(path: name)
        if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
        try fm.moveItem(at: new, to: to)
        // Swapped in as a whole, so that there is always a version in use.
        try JSONEncoder().encode(Installed(version: version, folder: name)).write(to: record, options: .atomic)
    }

    // MARK: Releases
    private static func fetch<T: Decodable>(_ type: T.Type, _ url: String) throws -> T {
        let d = try Tool.curl([url]).run()
        do { return try JSONDecoder().decode(type, from: d) } catch {
            throw InstallFailure("\(url) gave an unexpected answer: \(error.localizedDescription)")
        }
    }
    static func matches(_ pattern: String, _ name: String) -> Bool {
        guard let star = pattern.firstIndex(of: "*") else { return pattern == name }
        let (a, b) = (pattern[..<star], pattern[pattern.index(after: star)...])
        return name.count >= a.count + b.count && name.hasPrefix(a) && name.hasSuffix(b)
    }
    private func download(_ a: Release.Asset, to: URL) throws {
        guard let d = a.digest, d.hasPrefix("sha256:") else {
            throw InstallFailure("Its download has no checksum to verify it with.")
        }
        let worked = try Tool.curl(["-o", to.path, a.browser_download_url]).run {
            let n = (try? FileManager.default.attributesOfItem(atPath: to.path))?[.size] as? Int ?? 0
            progress(min(1, Double(n) / Double(max(1, a.size))))
        }
        guard worked else { throw InstallFailure("The download failed. Check your connection.") }
        let sum = SHA256.hash(data: try Data(contentsOf: to, options: .mappedIfSafe)).map { String(format: "%02x", $0) }
        guard sum.joined() == d.dropFirst("sha256:".count) else {
            throw InstallFailure("The download did not match its published checksum, so it was not used.")
        }
    }
    /// Leaves the program at its place in `new`.
    private func unpack(_ a: Release.Asset, _ program: String, _ new: URL) throws {
        let fm = FileManager.default
        let file = new.appending(path: "download")
        let target = new.appending(path: program)
        try download(a, to: file)
        if a.name.hasSuffix(".tar.gz") || a.name.hasSuffix(".tar.xz") {
            try Tool(program: "/usr/bin/tar", arguments: ["-xf", file.path, "-C", new.path]).run()
        } else if a.name.hasSuffix(".zip") {
            try Tool(program: "/usr/bin/ditto", arguments: ["-x", "-k", file.path, new.path]).run()
        } else if a.name.hasSuffix(".gz") {
            // From its contents, since gunzip wants a file name that ends in .gz.
            let packed = new.appending(path: "download.gz")
            try fm.moveItem(at: file, to: packed)
            let d: Data
            do { d = try Tool(program: "/usr/bin/gunzip", arguments: ["-c", packed.path]).run() } catch {
                throw InstallFailure("The download could not be unpacked.")
            }
            try d.write(to: target)
            try fm.removeItem(at: packed)
        } else {
            try fm.moveItem(at: file, to: target)
        }
        // A path leaves the program where it is, for one that needs the files around it.
        if !target.isFile {
            guard let found = Self.find(program, in: new) else {
                throw InstallFailure("The download does not contain the program.")
            }
            try fm.moveItem(at: found, to: target)
        }
        if file != target, file.isFile { try fm.removeItem(at: file) }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
    }
    private static func find(_ name: String, in folder: URL) -> URL? {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
        return all.first { $0.lastPathComponent == name && $0.isFile }
            ?? all.lazy.filter {
                $0.isFolder && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
            }.compactMap { find(name, in: $0) }.first
    }
}

extension UInt8 {
    var isLetterOrDigit: Bool { (48...57).contains(self) || (65...90).contains(self) || (97...122).contains(self) }
}
