import Foundation
import PlutoCore

/// One language server or tool: what it is for, how to run it, and where Pluto gets it.
struct ServerKind {
    let id: String
    /// Pluto's language → the name the protocol uses for it.
    var languages: [String: String] = [:]
    /// Ways to start it when it is on PATH.
    var commands: [[String]] = []
    /// The oldest major version on PATH that will do.
    var minimumVersion: Int?
    /// Nil when it comes with a toolchain that Pluto does not install.
    var source: [String: Any]?
    /// Its command inside Pluto's own copy. "bun" stands for Pluto's JavaScript runtime.
    var own: [String] = []
    /// Programs it does more with, and looks for on PATH.
    var helpers: [ServerKind] = []
    /// A program this needs, and what to tell the user when it is missing.
    var needs: (program: String, advice: String)?
    /// Languages this formats, even where another server could.
    var formats: Set<String> = []
    var settings: [String: Any] = [:], options: [String: Any] = [:]
    /// Where in its settings the user's options go. Without one they go at the top.
    var section: String?
    /// With the user's options on top.
    var used: ServerKind {
        let mine = Settings.server(id).values
        if mine.isEmpty { return self }
        var k = self
        k.settings = settings.merged(with: section.map { [$0: mine] } ?? mine)
        k.options = options.merged(with: mine)
        return k
    }

    private static func github(_ repo: String, _ asset: String, _ program: String) -> [String: Any] {
        [
            "kind": "release", "url": "https://api.github.com/repos/\(repo)/releases/latest", "asset": asset,
            "program": program,
        ]
    }
    static let bun = ServerKind(
        id: "bun", source: github("oven-sh/bun", "bun-darwin-aarch64.zip", "bun"), own: ["bun"])
    /// Not a server, but installed the same way: it exports Typst documents.
    static let typst = ServerKind(
        id: "typst", commands: [["typst"]],
        source: github("typst/typst", "typst-aarch64-apple-darwin.tar.xz", "typst"), own: ["typst"])
    /// Generates the parser of the few grammars that come without one.
    static let treeSitter = ServerKind(
        id: "tree-sitter", commands: [["tree-sitter"]],
        source: github("tree-sitter/tree-sitter", "tree-sitter-macos-arm64.gz", "tree-sitter"), own: ["tree-sitter"])
    static let extras = [bun, typst, treeSitter]

    /// Every server in `languages.json`. One that several languages list is the same one.
    static let all: [ServerKind] = {
        var out: [ServerKind] = []
        for l in Language.all {
            for s in l.servers {
                let i = out.firstIndex { $0.id == s.name } ?? out.count
                if i == out.count { out.append(.init(s)) }
                out[i].languages[l.id] = s.languageId
                if s.formats { out[i].formats.insert(l.id) }
            }
        }
        return out
    }()
    private init(_ s: LanguageServer) {
        id = s.name
        commands = s.commands
        minimumVersion = s.minimumVersion
        needs = s.needs
        helpers = s.helpers.compactMap {
            guard case .github(let repository, let file, let program) = $0 else { return nil }
            return ServerKind(
                id: program, commands: [[program]], source: Self.github(repository, file, program), own: [program])
        }
        settings = s.settings
        options = s.options
        section = s.section
        let arguments = commands[0].dropFirst()
        switch s.install {
        case .github(let repository, let file, let program)?:
            source = Self.github(repository, file, program)
            own = [program] + arguments
        case .npm(let package, let program)?:
            source = ["kind": "npm", "registry": "https://registry.npmjs.org", "package": package]
            own = ["bun", "node_modules/\(package)/\(program)"] + arguments
        case .go(let package, let program)?:
            source = ["kind": "go", "proxy": "https://proxy.golang.org", "package": package, "program": program]
            own = [program] + arguments
        case nil: break
        }
    }
    init(id: String, commands: [[String]] = [], source: [String: Any]? = nil, own: [String] = []) {
        self.id = id
        self.commands = commands
        self.source = source
        self.own = own
    }
    /// Everything Pluto can install, each once.
    static let installable: [ServerKind] = (extras + all + all.flatMap(\.helpers)).reduce(into: []) { out, k in
        if !out.contains(where: { $0.id == k.id }) { out.append(k) }
    }
    static func named(_ id: String) -> ServerKind? { installable.first { $0.id == id } }
    /// In the order the language lists them, since the first one that can do something is asked.
    static func all(for language: String) -> [ServerKind] {
        (Language.all.first { $0.id == language }?.servers ?? []).compactMap { named($0.name) }.filter {
            Settings.server($0.id).enabled
        }
    }
}

/// Finds, installs and updates language servers. Used from the main thread.
final class Toolbox {
    enum Availability: Equatable {
        case command([String])
        case missing
        /// Its version is being asked for.
        case checking
        case needs(String)
    }
    static let shared = Toolbox(), changed = Notification.Name("PlutoServersChanged")
    static let folder = State.folder.appending(path: "servers")
    /// The user's PATH as their shell sets it up, since apps start with almost none. Nil until known.
    private(set) var path: String?
    /// Between 0 and 1.
    private(set) var installing: [String: Double] = [:], failures: [String: String] = [:]
    private var known: [String: Availability] = [:]

    func usePath(_ p: String) {
        path = p
        known = [:]
        announce()
        let w = waiting
        waiting = []
        w.forEach { $0(p) }
    }
    private var waiting: [(String) -> Void] = []
    func whenReady(_ f: @escaping (String) -> Void) {
        if let path {
            f(path)
        } else {
            waiting.append(f)
            prepare()
        }
    }
    func announce() { NotificationCenter.default.post(name: Self.changed, object: nil) }
    func settingsChanged() {
        known = [:]
        announce()
    }
    private var asked = false
    func prepare() {
        guard !asked else { return }
        asked = true
        clean()
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Self.shellPath() ?? ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
            DispatchQueue.main.async { [self] in
                if path == nil { usePath(p) }
                update()
                Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in self?.update() }
            }
        }
    }
    private static func shellPath() -> String? {
        let p = Process()
        let out = Pipe()
        let mark = "__pluto__"
        p.executableURL = URL(filePath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        p.arguments = ["-l", "-i", "-c", "printf '\(mark)%s\(mark)' \"$PATH\""]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // A shell set-up that waits for something must not hold everything up.
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if p.isRunning { p.terminate() } }
        let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).components(
            separatedBy: mark)
        return s.count >= 3 && !s[1].isEmpty ? s[1] : nil
    }
    func find(_ program: String) -> String? {
        guard let path else { return nil }
        return path.split(separator: ":").map { "\($0)/\(program)" }.first {
            var d: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &d) && !d.boolValue
                && FileManager.default.isExecutableFile(atPath: $0)
        }
    }
    func installed(_ k: ServerKind) -> URL? {
        let f = Self.folder.appending(path: k.id)
        let i = (try? Data(contentsOf: f.appending(path: "installed.json"))).map(JSON.init(data:))
        guard let v = i?.folder.string, FileManager.default.fileExists(atPath: f.appending(path: v).path) else {
            return nil
        }
        return f.appending(path: v)
    }
    /// How to start a server: the user's own copy first, then Pluto's.
    func availability(_ k: ServerKind) -> Availability {
        guard path != nil else { return .missing }
        if let a = known[k.id] { return a }
        let a = look(k)
        known[k.id] = a
        return a
    }
    private var versions: [String: Int] = [:], asking: Set<String> = []
    /// The major version a program says it has, or 0 when it says none. Nil until it answered. Asked again when the program changes.
    private func version(_ program: String) -> Int? {
        let real = URL(filePath: program).resolvingSymlinksInPath()
        let date = (try? FileManager.default.attributesOfItem(atPath: real.path))?[.modificationDate] as? Date
        let key = "\(real.path) \(date?.timeIntervalSince1970 ?? 0)"
        if let v = versions[key] { return v }
        guard asking.insert(key).inserted, let path else { return nil }
        DispatchQueue.global(qos: .userInitiated).async {
            let v = Self.askVersion(program, path)
            DispatchQueue.main.async { [self] in
                versions[key] = v
                asking.remove(key)
                known = [:]
                announce()
            }
        }
        return nil
    }
    private static func askVersion(_ program: String, _ path: String) -> Int {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(filePath: program)
        p.arguments = ["--version"]
        p.environment = ProcessInfo.processInfo.environment.merging(["PATH": path]) { $1 }
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return 0 }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if p.isRunning { p.terminate() } }
        let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return s.firstMatch(of: #/(\d+)\.\d/#).flatMap { Int($0.1) } ?? 0
    }
    private func look(_ k: ServerKind) -> Availability {
        if let p = Settings.server(k.id).path {
            let full = (p as NSString).expandingTildeInPath
            let name = (full as NSString).lastPathComponent
            guard FileManager.default.isExecutableFile(atPath: full) else {
                return .needs("There is no program at \(p). Pluto’s settings name it for \(k.id).")
            }
            return .command([full] + (k.commands.first { $0[0] == name } ?? k.commands[0]).dropFirst())
        }
        for c in k.commands {
            guard let p = find(c[0]) else { continue }
            if let least = k.minimumVersion {
                guard let v = version(p) else { return .checking }
                if v < least { continue }
            }
            return .command([p] + c.dropFirst())
        }
        if let n = k.needs, find(n.program) == nil { return .needs(n.advice) }
        guard let f = installed(k), !k.own.isEmpty else { return .missing }
        if k.own[0] == "bun" {
            guard k.id != "bun", let b = installed(.bun) else {
                return k.id == "bun" ? .command([f.appending(path: "bun").path]) : .missing
            }
            return .command([b.appending(path: "bun").path, f.appending(path: k.own[1]).path] + k.own.dropFirst(2))
        }
        return .command([f.appending(path: k.own[0]).path] + k.own.dropFirst())
    }

    /// The user's PATH, and after it the helpers of this server that Pluto installed.
    func path(for k: ServerKind) -> String {
        let own = k.helpers.compactMap { h -> String? in
            guard case .command(let c) = availability(h), c[0].hasPrefix(Self.folder.path) else { return nil }
            return (c[0] as NSString).deletingLastPathComponent
        }
        return ([path ?? ""] + own).joined(separator: ":")
    }
    /// Which helpers are there. Nil while one is being installed.
    func helpers(of k: ServerKind) -> Set<String>? {
        if k.helpers.contains(where: { installing[$0.id] != nil }) { return nil }
        return Set(k.helpers.filter { if case .command = availability($0) { true } else { false } }.map(\.id))
    }

    /// Installs servers one after another, with whatever they need to run. `kinds` were agreed to by the user.
    func install(_ kinds: [ServerKind]) {
        var list = kinds.filter { $0.source != nil && installing[$0.id] == nil }
        guard !list.isEmpty else { return }
        // Helpers first, so that their server finds them when it starts.
        let helpers = Set(ServerKind.all.flatMap(\.helpers).map(\.id))
        list = list.filter { helpers.contains($0.id) } + list.filter { !helpers.contains($0.id) }
        if list.contains(where: { $0.own.first == "bun" }), installed(.bun) == nil, installing["bun"] == nil {
            list.insert(.bun, at: 0)
        }
        for k in list {
            installing[k.id] = 0
            failures[k.id] = nil
        }
        announce()
        run(list, updating: false)
    }
    private let queue = DispatchQueue(label: "installing", qos: .utility)
    private func run(_ list: [ServerKind], updating: Bool) {
        let path = path ?? ""
        for k in list {
            queue.async { [self] in
                var source = k.source!
                let what = source["kind"] as? String
                if what == "npm" {
                    source["runtime"] =
                        DispatchQueue.main.sync { self.installed(.bun)?.appending(path: "bun").path } ?? "/nonexistent"
                }
                if what == "grammars" {
                    source["generator"] = DispatchQueue.main.sync {
                        if case .command(let c) = self.availability(.treeSitter) { c[0] } else { "" }
                    }
                }
                let box = Box { p in
                    DispatchQueue.main.async {
                        if !updating, let old = self.installing[k.id], p - old > 0.01 {
                            self.installing[k.id] = p
                            self.announce()
                        }
                    }
                }
                let error = withExtendedLifetime(box) {
                    Core.take(
                        pluto_install(
                            JSON.text(source), Self.folder.appending(path: k.id).path, path,
                            { Unmanaged<Box>.fromOpaque($0!).takeUnretainedValue().call($1) },
                            Unmanaged.passUnretained(box).toOpaque()))
                }
                DispatchQueue.main.async { [self] in
                    installing[k.id] = nil
                    known = [:]
                    if !updating, let error, !Grammars.asksForGenerator(k.id, error) { failures[k.id] = error }
                    if error == nil {
                        Grammars.updated(k.id)
                        UserDefaults.standard.set(Date(), forKey: "checked." + k.id)
                    }
                    announce()
                }
            }
        }
    }
    private final class Box {
        let call: (Double) -> Void
        init(_ c: @escaping (Double) -> Void) { call = c }
    }
    func forget(failure ids: [String]) {
        ids.forEach { failures[$0] = nil }
        announce()
    }
    /// Keeps Pluto's own copies current, once a day. New versions are used from the next start of that server.
    private func update() {
        let due = ServerKind.installable.filter { k in
            installed(k) != nil && installing[k.id] == nil
                && Date().timeIntervalSince(
                    UserDefaults.standard.object(forKey: "checked." + k.id) as? Date ?? .distantPast) > 86400
        }
        if !due.isEmpty { run(due, updating: true) }
    }
    /// Removes versions that an update replaced, before anything can be running from them.
    private func clean() {
        let fm = FileManager.default
        for k in ServerKind.installable + Grammars.languages.map(Grammars.kind) {
            let f = Self.folder.appending(path: k.id)
            guard let now = installed(k) else { continue }
            for v in (try? fm.contentsOfDirectory(at: f, includingPropertiesForKeys: nil)) ?? []
            where (v.lastPathComponent.hasPrefix("v-") || v.lastPathComponent.hasPrefix("new-"))
                && v.lastPathComponent != now.lastPathComponent
            { try? fm.removeItem(at: v) }
        }
    }
}
