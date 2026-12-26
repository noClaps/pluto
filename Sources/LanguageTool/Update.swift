import CryptoKit
import Foundation
import LanguageList

/// Looks for newer commits of everything `languages.json` names, and keeps the ones that work.
///
/// A language changes as a whole: its grammars, queries and icon. An update that does not compile, does not fit its
/// queries, or finds mistakes in the example is left out. Then all tests run. If they fail, each language is tried
/// alone.
/// Pluto has to be built, and so do its tests.
struct Update {
    /// One entry of the file, such as `languages` and `rust`.
    private struct Key: Hashable { let group: String, name: String }
    private typealias Changes = [Key: [String: Any]]
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private let file: URL, before: String, old: [String: [String: [String: Any]]]

    init(_ path: String) throws {
        file = URL(filePath: path)
        before = try String(contentsOf: file, encoding: .utf8)
        old = try Self.entries(before)
    }
    private static func entries(_ text: String) throws -> [String: [String: [String: Any]]] {
        // This finds every mistake, so the rest can rely on how it is built.
        _ = try LanguageFile(Data(text.utf8))
        return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: [String: [String: Any]]] ?? [:]
    }

    func run(tests: Bool) throws {
        // Also when it is stopped, the file has to work.
        signal(SIGINT) { _ in }
        let stopped = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        stopped.setEventHandler { [file, before] in
            try? before.write(to: file, atomically: true, encoding: .utf8)
            exit(130)
        }
        stopped.resume()
        do {
            let names = try update(tests: tests)
            print(names.isEmpty ? "Everything is current." : "Updated \(names.sorted().joined(separator: ", ")).")
        } catch {
            try before.write(to: file, atomically: true, encoding: .utf8)
            throw error
        }
    }
    private func update(tests: Bool) throws -> [String] {
        var changes = look()
        guard !changes.isEmpty else { return [] }
        var failed = try failures(changes)
        // A newer grammar can be ahead of its queries. Those may still be newer than the ones in use.
        for k in failed where changes[k] != nil { changes[k] = Self.withGrammars(of: entry(k), changes[k]!) }
        changes = changes.filter { !Self.same($1, entry($0)) }
        if changes.keys.contains(where: failed.contains) {
            failed = try failures(changes)
            changes = changes.filter { !failed.contains($0.key) }
        }
        try write(changes)
        if tests, !changes.isEmpty, try !test() {
            print("Together they fail, so each is tried alone.")
            var good: Changes = [:]
            for (k, e) in changes.sorted(by: { $0.key.name < $1.key.name }) {
                try write(good.merging([k: e]) { $1 })
                if try test() {
                    good[k] = e
                } else {
                    print("\(k.name): left as it is, because the tests fail with it.")
                }
            }
            changes = good
            try write(changes)
        }
        return changes.keys.map(\.name)
    }
    private func entry(_ k: Key) -> [String: Any] { old[k.group]![k.name]! }
    private static func same(_ a: Any, _ b: Any) -> Bool { (a as! NSObject).isEqual(b) }

    // MARK: Looking
    /// The entries that something newer was found for. What cannot be read, such as a file that moved, stays as it is.
    private func look() -> Changes {
        var changes: Changes = [:]
        let lock = NSLock()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 8
        for (group, entries) in old {
            for (name, entry) in entries {
                queue.addOperation {
                    do {
                        let new = try Self.newer(entry) as! [String: Any]
                        if !Self.same(new, entry) { lock.withLock { changes[Key(group: group, name: name)] = new } }
                    } catch {
                        lock.withLock { print("\(name): left as it is, because \(error.localizedDescription)") }
                    }
                }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return changes
    }
    /// The same value with every address at its newest commit, where something is different there.
    private static func newer(_ value: Any) throws -> Any {
        if let list = value as? [Any] { return try list.map(newer) }
        if var entry = value as? [String: Any] {
            entry = try entry.mapValues(newer)
            if let url = entry["url"] as? String, let revision = entry["revision"] as? String {
                let now = try newest(url, entry["branch"] as? String)
                if now != revision, try contents(url, now) != contents(url, revision) { entry["revision"] = now }
            }
            return entry
        }
        if let s = value as? String,
            let m = s.wholeMatch(of: #/https://raw\.githubusercontent\.com/([^/]+/[^/]+)/([0-9a-f]{40})/(.+)/#)
        {
            let now = try "https://raw.githubusercontent.com/\(m.1)/\(newest("https://github.com/\(m.1)"))/\(m.3)"
            if now != s, try fetch(now) != fetch(s) { return now }
        }
        return value
    }

    private static let commits = Once<String>(), files = Once<Data>(), grammars = Once<[String: SHA256Digest]>()
    private static func newest(_ url: String, _ branch: String? = nil) throws -> String {
        let ref = branch.map { "refs/heads/\($0)" } ?? "HEAD"
        return try commits.get("\(url) \(ref)") {
            let out = try output("/usr/bin/git", ["ls-remote", url, ref])
            guard let commit = String(decoding: out, as: UTF8.self).split(separator: "\t").first else {
                throw Failure("\(url) has no \(ref)")
            }
            return String(commit)
        }
    }
    private static func fetch(_ url: String) throws -> Data { try files.get(url) { try download(url) } }
    private static func download(_ url: String, _ more: [String] = []) throws -> Data {
        try output(
            "/usr/bin/curl",
            ["-fsSL", "--proto", "=https", "-A", "Pluto", "--connect-timeout", "20", "--speed-time", "60"] + more
                + [url])
    }
    /// The files of a grammar, apart from its tests, bindings and documentation.
    private static func contents(_ url: String, _ revision: String) throws -> [String: SHA256Digest] {
        try grammars.get("\(url) \(revision)") {
            try inTemporaryFolder { folder in
                let archive = folder.appending(path: "archive"), into = folder.appending(path: "files")
                _ = try download("\(url)/archive/\(revision).tar.gz", ["-o", archive.path])
                try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
                _ = try output("/usr/bin/tar", ["-xzf", archive.path, "-C", into.path, "--strip-components", "1"])
                var all: [String: SHA256Digest] = [:]
                for case let f as String in FileManager.default.enumerator(atPath: into.path) ?? .init()
                where f.contains(#/(^|\/)(grammar\.js$|(src|common)\/)/#) {
                    let u = into.appending(path: f)
                    guard try u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                    all[f] = SHA256.hash(data: try Data(contentsOf: u))
                }
                return all
            }
        }
    }

    // MARK: Changing the file
    /// Replaces only the texts that changed, so that the rest of the file stays the way it is laid out.
    private func write(_ changes: Changes) throws {
        var text = before
        for (k, e) in changes {
            guard let start = text.range(of: "\n    \"\(k.name)\": {\n"),
                let end = text.range(of: "\n    }", range: start.upperBound..<text.endIndex)
            else { throw Failure("\(k.name) could not be found in languages.json.") }
            var block = String(text[start.lowerBound..<end.upperBound])
            for (a, b) in Self.texts(entry(k), e) { block = block.replacing("\"\(a)\"", with: "\"\(b)\"") }
            text.replaceSubrange(start.lowerBound..<end.upperBound, with: block)
        }
        let new = try Self.entries(text)
        guard changes.allSatisfy({ k, e in new[k.group]?[k.name].map { Self.same($0, e) } ?? false }) else {
            throw Failure("languages.json could not be changed.")
        }
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
    /// Each text that changed, with what it became.
    private static func texts(_ old: Any, _ new: Any) -> [String: String] {
        if let a = old as? [String: Any], let b = new as? [String: Any] {
            return a.reduce(into: [:]) { all, x in all.merge(texts(x.value, b[x.key]!)) { $1 } }
        }
        if let a = old as? [Any], let b = new as? [Any] {
            return zip(a, b).reduce(into: [:]) { all, x in all.merge(texts(x.0, x.1)) { $1 } }
        }
        if let a = old as? String, let b = new as? String, a != b { return [a: b] }
        return [:]
    }
    /// The entry with the grammars it had.
    private static func withGrammars(of old: [String: Any], _ new: [String: Any]) -> [String: Any] {
        var new = new
        new["grammar"] = old["grammar"]
        if let parts = new["parts"] as? [String: [String: Any]], let before = old["parts"] as? [String: [String: Any]] {
            new["parts"] = Dictionary(
                uniqueKeysWithValues: parts.map { ($0, withGrammars(of: before[$0] ?? [:], $1)) })
        }
        return new
    }

    // MARK: Trying it
    /// The languages that cannot be used with these changes.
    private func failures(_ changes: Changes) throws -> Set<Key> {
        try write(changes)
        // Pluto is built into the same folder as this.
        let pluto = URL(filePath: CommandLine.arguments[0]).deletingLastPathComponent().appending(path: "Pluto").path
        let (status, out) = try Self.inTemporaryFolder {
            try Self.run(pluto, ["--install-grammars", file.path, $0.path], reads: true)
        }
        let said = String(decoding: out, as: UTF8.self)
        print(said, terminator: "")
        let failed = Set(
            said.split(separator: "\n").map {
                Key(group: "languages", name: String($0.prefix { $0 != ":" }))
            })
        if status != 0, !changes.keys.contains(where: failed.contains) {
            throw Failure("The new list could not be tried.")
        }
        return failed
    }
    private func test() throws -> Bool {
        let script = file.deletingLastPathComponent().appending(path: "scripts/test.sh")
        return try Self.run(script.path, []).status == 0
    }

    private static func inTemporaryFolder<T>(_ f: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pluto-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try f(folder)
    }
    /// What a program prints. It must not fail, or take longer than ten minutes.
    private static func output(_ program: String, _ arguments: [String]) throws -> Data {
        let errors = Pipe()
        let (status, out) = try run(program, arguments, reads: true, errors: errors, limit: 600)
        guard status == 0 else {
            let why = try errors.fileHandleForReading.readToEnd().map { String(decoding: $0, as: UTF8.self) } ?? ""
            let what = arguments.first { $0.hasPrefix("https://") } ?? arguments.last ?? ""
            throw Failure("\(what) failed: \(why.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return out
    }
    private static func run(
        _ program: String, _ arguments: [String], reads: Bool = false, errors: Pipe? = nil, limit: Double? = nil
    ) throws -> (status: Int32, output: Data) {
        let p = Process()
        p.executableURL = URL(filePath: program)
        p.arguments = arguments
        // A repository that is gone looks like one that needs a password.
        p.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { $1 }
        let pipe = Pipe()
        if reads { p.standardOutput = pipe }
        if let errors { p.standardError = errors }
        try p.run()
        if let limit {
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { if p.isRunning { p.terminate() } }
        }
        let out = reads ? try pipe.fileHandleForReading.readToEnd() ?? Data() : Data()
        p.waitUntilExit()
        return (p.terminationStatus, out)
    }
}

/// Finds out each thing once, also when several threads ask for it at the same time.
private final class Once<Value>: @unchecked Sendable {
    private final class Place {
        let lock = NSLock()
        var value: Result<Value, Error>?
    }
    private let lock = NSLock()
    private var all: [String: Place] = [:]

    func get(_ key: String, _ find: () throws -> Value) throws -> Value {
        let place = lock.withLock {
            let p = all[key] ?? Place()
            all[key] = p
            return p
        }
        return try place.lock.withLock {
            let r = place.value ?? Result(catching: find)
            place.value = r
            return try r.get()
        }
    }
}
