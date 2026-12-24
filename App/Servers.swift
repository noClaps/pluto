import Foundation
import PlutoCore

/// One language server: what it is for, how to run it, and where Pluto gets it.
struct ServerKind {
    let id: String
    /// Pluto's language → the name the protocol uses for it.
    let languages: [String: String]
    /// Ways to start it when it is on PATH.
    var commands: [[String]]
    /// Nil when it comes with a toolchain that Pluto does not install.
    var source: [String: String]?
    /// Its command inside Pluto's own copy. "bun" stands for Pluto's JavaScript runtime.
    var own: [String] = []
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

    private static func github(_ repo: String, _ asset: String, _ program: String) -> [String: String] {
        [
            "kind": "release", "url": "https://api.github.com/repos/\(repo)/releases/latest", "asset": asset,
            "program": program,
        ]
    }
    private static func npm(_ package: String) -> [String: String] {
        ["kind": "npm", "registry": "https://registry.npmjs.org", "package": package]
    }
    static let bun = ServerKind(
        id: "bun", languages: [:], commands: [], source: github("oven-sh/bun", "bun-darwin-aarch64.zip", "bun"),
        own: ["bun"])
    /// Not a server, but installed the same way: it exports Typst documents.
    static let typst = ServerKind(
        id: "typst", languages: [:], commands: [["typst"]],
        source: github("typst/typst", "typst-aarch64-apple-darwin.tar.xz", "typst"), own: ["typst"])
    /// Generates the parser of the few grammars that come without one.
    static let treeSitter = ServerKind(
        id: "tree-sitter", languages: [:], commands: [["tree-sitter"]],
        source: github("tree-sitter/tree-sitter", "tree-sitter-macos-arm64.gz", "tree-sitter"), own: ["tree-sitter"])
    static let extras = [bun, typst, treeSitter]
    private static let web = ["typescript": "typescript", "tsx": "typescriptreact", "javascript": "javascript"]
    private static let hints: [String: Any] = [
        "parameterNames": ["enabled": "literals"], "parameterTypes": ["enabled": true],
        "variableTypes": ["enabled": true], "propertyDeclarationTypes": ["enabled": true],
        "functionLikeReturnTypes": ["enabled": true], "enumMemberValues": ["enabled": true],
    ]

    static let all: [ServerKind] = [
        .init(
            id: "rust-analyzer", languages: ["rust": "rust"], commands: [["rust-analyzer"]],
            source: github("rust-lang/rust-analyzer", "rust-analyzer-aarch64-apple-darwin.gz", "rust-analyzer"),
            own: ["rust-analyzer"], needs: ("cargo", "Install Rust from rustup.rs to get completion and errors here."),
            section: "rust-analyzer"),
        .init(
            id: "gopls", languages: ["go": "go"], commands: [["gopls"]],
            source: [
                "kind": "go", "proxy": "https://proxy.golang.org", "package": "golang.org/x/tools/gopls",
                "program": "gopls",
            ], own: ["gopls"], needs: ("go", "Install Go from go.dev to get completion and errors here."),
            settings: [
                "gopls": [
                    "semanticTokens": true,
                    "hints": [
                        "assignVariableTypes": true, "compositeLiteralFields": true, "constantValues": true,
                        "functionTypeParameters": true, "parameterNames": true, "rangeVariableTypes": true,
                    ],
                ]
            ], section: "gopls"),
        .init(
            id: "typescript", languages: web,
            commands: [
                ["tsgo", "--lsp", "--stdio"], ["vtsls", "--stdio"], ["typescript-language-server", "--stdio"],
            ], source: npm("typescript"), own: ["bun", "node_modules/typescript/bin/tsc", "--lsp", "--stdio"],
            settings: ["typescript": ["inlayHints": hints], "javascript": ["inlayHints": hints]]),
        .init(
            id: "oxlint", languages: web, commands: [["oxlint", "--lsp"]], source: npm("oxlint"),
            own: ["bun", "node_modules/oxlint/bin/oxlint", "--lsp"]),
        .init(
            id: "oxfmt",
            languages: web.merging([
                "json": "json", "css": "css", "toml": "toml", "yaml": "yaml", "markdown": "markdown",
            ]) { a, _ in a }, commands: [["oxfmt", "--lsp"]], source: npm("oxfmt"),
            own: ["bun", "node_modules/oxfmt/bin/oxfmt", "--lsp"],
            formats: ["typescript", "tsx", "javascript", "json", "css", "toml", "yaml", "markdown"]),
        .init(
            id: "ty", languages: ["python": "python"], commands: [["ty", "server"]],
            source: github("astral-sh/ty", "ty-aarch64-apple-darwin.tar.gz", "ty"), own: ["ty", "server"], section: "ty"
        ),
        .init(
            id: "ruff", languages: ["python": "python"], commands: [["ruff", "server"]],
            source: github("astral-sh/ruff", "ruff-aarch64-apple-darwin.tar.gz", "ruff"), own: ["ruff", "server"],
            formats: ["python"]),
        .init(
            id: "clangd", languages: ["c": "c"], commands: [["clangd"]],
            needs: ("clangd", "Install Xcode’s command line tools to get completion and errors here.")),
        .init(
            id: "sourcekit-lsp", languages: ["swift": "swift"], commands: [["sourcekit-lsp"]],
            needs: ("sourcekit-lsp", "Install Xcode to get completion and errors here.")),
        .init(
            id: "superhtml", languages: ["html": "html"], commands: [["superhtml", "lsp"]],
            source: github("kristoff-it/superhtml", "aarch64-macos.zip", "superhtml"), own: ["superhtml", "lsp"],
            formats: ["html"]),
        .init(
            id: "css-language-server", languages: ["css": "css"],
            commands: [["vscode-css-language-server", "--stdio"]], source: npm("vscode-langservers-extracted"),
            own: ["bun", "node_modules/vscode-langservers-extracted/bin/vscode-css-language-server", "--stdio"],
            settings: ["css": ["validate": true]]),
        .init(
            id: "json-language-server", languages: ["json": "json"],
            commands: [["vscode-json-language-server", "--stdio"]], source: npm("vscode-langservers-extracted"),
            own: ["bun", "node_modules/vscode-langservers-extracted/bin/vscode-json-language-server", "--stdio"],
            settings: [
                "json": [
                    "validate": ["enable": true],
                    "schemas": [
                        ["fileMatch": ["package.json"], "url": "https://json.schemastore.org/package.json"],
                        [
                            "fileMatch": ["tsconfig.json", "tsconfig.*.json"],
                            "url": "https://json.schemastore.org/tsconfig.json",
                        ],
                    ],
                ]
            ]),
        .init(
            id: "yaml-language-server", languages: ["yaml": "yaml"], commands: [["yaml-language-server", "--stdio"]],
            source: npm("yaml-language-server"),
            own: ["bun", "node_modules/yaml-language-server/bin/yaml-language-server", "--stdio"],
            settings: [
                "yaml": [
                    "validate": true, "hover": true, "completion": true,
                    "schemaStore": ["enable": true, "url": "https://www.schemastore.org/api/json/catalog.json"],
                ], "redhat": ["telemetry": ["enabled": false]],
            ]),
        .init(
            id: "tombi", languages: ["toml": "toml"], commands: [["tombi", "lsp"]],
            source: github("tombi-toml/tombi", "tombi-cli-*-aarch64-apple-darwin.tar.gz", "tombi"),
            own: ["tombi", "lsp"]),
        .init(
            id: "marksman", languages: ["markdown": "markdown"], commands: [["marksman", "server"]],
            source: github("artempyanykh/marksman", "marksman-macos", "marksman"), own: ["marksman", "server"]),
        .init(
            id: "texlab", languages: ["latex": "latex"], commands: [["texlab"]],
            source: github("latex-lsp/texlab", "texlab-aarch64-macos.tar.gz", "texlab"), own: ["texlab"],
            section: "texlab"),
        .init(
            id: "tinymist", languages: ["typst": "typst"], commands: [["tinymist", "lsp"]],
            source: github("Myriad-Dreamin/tinymist", "tinymist-aarch64-apple-darwin.tar.gz", "tinymist"),
            own: ["tinymist", "lsp"], settings: ["formatterMode": "typstyle"], options: ["formatterMode": "typstyle"]),
    ]
    static func named(_ id: String) -> ServerKind? { (extras + all).first { $0.id == id } }
    static func all(for language: String) -> [ServerKind] {
        all.filter { $0.languages[language] != nil && Settings.server($0.id).enabled }
    }
}

/// Finds, installs and updates language servers. Used from the main thread.
final class Toolbox {
    enum Availability: Equatable {
        case command([String])
        case missing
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
    private func look(_ k: ServerKind) -> Availability {
        if let p = Settings.server(k.id).path {
            let full = (p as NSString).expandingTildeInPath
            let name = (full as NSString).lastPathComponent
            guard FileManager.default.isExecutableFile(atPath: full) else {
                return .needs("There is no program at \(p). Pluto’s settings name it for \(k.id).")
            }
            return .command([full] + (k.commands.first { $0[0] == name } ?? k.commands[0]).dropFirst())
        }
        for c in k.commands { if let p = find(c[0]) { return .command([p] + c.dropFirst()) } }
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

    /// Installs servers one after another, with whatever they need to run. `kinds` were agreed to by the user.
    func install(_ kinds: [ServerKind]) {
        var list = kinds.filter { $0.source != nil && installing[$0.id] == nil }
        guard !list.isEmpty else { return }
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
                if source["kind"] == "npm" {
                    source["runtime"] =
                        DispatchQueue.main.sync { self.installed(.bun)?.appending(path: "bun").path } ?? "/nonexistent"
                }
                if source["kind"] == "grammars" {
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
                    if !updating, let error { failures[k.id] = error }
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
        let due = (ServerKind.extras + ServerKind.all).filter { k in
            installed(k) != nil && installing[k.id] == nil
                && Date().timeIntervalSince(
                    UserDefaults.standard.object(forKey: "checked." + k.id) as? Date ?? .distantPast) > 86400
        }
        if !due.isEmpty { run(due, updating: true) }
    }
    /// Removes versions that an update replaced, before anything can be running from them.
    private func clean() {
        let fm = FileManager.default
        for k in ServerKind.extras + ServerKind.all + Grammars.languages.map(Grammars.kind) {
            let f = Self.folder.appending(path: k.id)
            guard let now = installed(k) else { continue }
            for v in (try? fm.contentsOfDirectory(at: f, includingPropertiesForKeys: nil)) ?? []
            where (v.lastPathComponent.hasPrefix("v-") || v.lastPathComponent.hasPrefix("new-"))
                && v.lastPathComponent != now.lastPathComponent
            { try? fm.removeItem(at: v) }
        }
    }
}
