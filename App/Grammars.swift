import AppKit
import CryptoKit
import PlutoCore
import TreeSitter

/// Grammars newer than the ones Pluto was built with. Pluto looks for them once a day and asks about each language when one of its
/// files is open. The core downloads and compiles them, and they are used from the next start.
enum Grammars {
    /// What one language needs. Markdown has a second grammar for the text inside paragraphs, which only works with its own version.
    static func parts(_ id: String) -> [String] { id == "markdown" ? ["markdown", "markdown_inline"] : [id] }
    static let languages = Language.all.filter { !$0.name.isEmpty }.map(\.id), prefix = "grammar-"
    static func kind(_ id: String) -> ServerKind {
        .init(id: prefix + id, languages: [:], commands: [], source: nil, own: ["queries"])
    }
    static func installed(_ id: String) -> URL? { Toolbox.shared.installed(kind(id)) }
    /// How the status bar calls it.
    static func name(_ kind: String) -> String? {
        kind.hasPrefix(prefix)
            ? Language.all.first { $0.id == kind.dropFirst(prefix.count) }.map { "the \($0.name) grammar" } : nil
    }
    private static let trying = Toolbox.folder.appending(path: "trying-grammars.json"),
        kinds = ["highlights", "injections", "folds", "locals"]

    // MARK: Using
    /// The folders in use, by grammar.
    private(set) static var used: [String: URL] = [:]
    /// Whether Pluto quit unexpectedly with the newest ones, so that none is used.
    private(set) static var setAside = false
    /// Every newer grammar. Chosen once, because open files hold on to their grammar.
    static let loaded: [String: OpaquePointer] = {
        let found = languages.compactMap { id in installed(id).map { (id, $0) } }
        guard !found.isEmpty else { return [:] }
        guard !countsStarts || mayUse(found.map { "\($0.0) \($0.1.lastPathComponent)" }.joined(separator: ", ")) else {
            setAside = true
            return [:]
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { settled() }
        var out: [String: OpaquePointer] = [:]
        for (id, f) in found {
            let g = parts(id).map { ($0, load(f, $0)) }
            if g.allSatisfy({ $0.1 != nil }) {
                for (p, g) in g {
                    out[p] = g
                    used[p] = f
                }
            }
        }
        return out
    }()
    static func load(_ f: URL, _ id: String) -> OpaquePointer? {
        guard let h = dlopen(f.appending(path: "\(id)/parser.dylib").path, RTLD_NOW | RTLD_LOCAL),
            let s = dlsym(h, "tree_sitter_" + id)
        else { return nil }
        guard let g = unsafeBitCast(s, to: (@convention(c) () -> OpaquePointer?).self)(),
            Int(TREE_SITTER_MIN_COMPATIBLE_LANGUAGE_VERSION)...Int(TREE_SITTER_LANGUAGE_VERSION)
                ~= Int(ts_language_abi_version(g))
        else { return nil }
        return g
    }
    /// Where the queries are that belong to a newer grammar. Nil when the ones that came with Pluto apply.
    static func queries(_ id: String, _ kind: String) -> URL? {
        loaded[id] != nil && kinds.contains(kind) ? used[id]?.appending(path: "queries") : nil
    }

    /// Tests turn this off, since they never quit the way the app does.
    static var countsStarts = true
    /// Counts starts that did not end well. After two in a row the newer grammars are set aside until one of them changes, so that a
    /// bad one cannot keep Pluto from opening.
    static func mayUse(_ versions: String) -> Bool {
        let j = (try? Data(contentsOf: trying)).map(JSON.init(data:))
        let n = j?.versions.string == versions ? j?.starts.int ?? 0 : 0
        guard n < 2 else { return false }
        try? Data(JSON.text(["versions": versions, "starts": n + 1]).utf8).write(to: trying)
        return true
    }
    /// Pluto quit normally or ran for a minute.
    static func settled() { if !used.isEmpty { try? FileManager.default.removeItem(at: trying) } }

    // MARK: Looking for newer ones
    struct Source { var latest, list, tree, archive: String }
    static var source = Source(
        latest: "https://api.github.com/repos/nvim-treesitter/nvim-treesitter/commits/main",
        list: "https://raw.githubusercontent.com/nvim-treesitter/nvim-treesitter/*/lua/nvim-treesitter/parsers.lua",
        tree: "https://api.github.com/repos/nvim-treesitter/nvim-treesitter/git/trees/*:runtime/queries?recursive=1",
        archive: "https://github.com/nvim-treesitter/nvim-treesitter/archive/*.tar.gz")
    /// A newer grammar or newer queries. `id` stands for what is in them, and `version` is where the list had them.
    struct Update: Codable, Equatable { let id: String, version: String, generate: Bool }
    private static let file = Toolbox.folder.appending(path: "grammar-updates.json")
    static var updates: [String: Update] =
        (try? JSONDecoder().decode([String: Update].self, from: Data(contentsOf: file))) ?? [:]
    {
        didSet {
            try? FileManager.default.createDirectory(at: Toolbox.folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(updates).write(to: file)
        }
    }
    static func start() {
        checkDaily()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in checkDaily() }
    }
    private static func checkDaily() {
        guard Settings.updateGrammars,
            Date().timeIntervalSince(UserDefaults.standard.object(forKey: "checked.grammars") as? Date ?? .distantPast)
                > 86400
        else { return }
        check { if $0 == nil { UserDefaults.standard.set(Date(), forKey: "checked.grammars") } }
    }
    /// Only reads Neovim's list of versions. Nothing is downloaded from it before the user agrees.
    static func check(_ done: @escaping (String?) -> Void = { _ in }) {
        let now = languages.map { ($0, installed($0)) }
        let s = source
        DispatchQueue.global(qos: .utility).async {
            let j = JSON(
                data: Data(
                    (Core.take(
                        pluto_grammar_versions(s.latest, s.list, s.tree, Language.all.map(\.id).joined(separator: ",")))
                        ?? "{}").utf8))
            let pins = j.pins.object
            let files = j.files.object
            var found: [String: Update] = [:]
            guard let version = j.version.string else {
                DispatchQueue.main.async { done(j.error.string ?? "GitHub gave no answer.") }
                return
            }
            for (id, folder) in now {
                let all = parts(id)
                let theirs = all.compactMap { pins[$0]?.source.string }
                guard theirs.count == all.count else { continue }
                let mine = current(id, folder)
                let have = mine.files.keys.sorted().map { files[$0]?.string ?? "" }
                if theirs != mine.sources || mine.files.keys.sorted().map({ mine.files[$0]! }) != have {
                    found[id] = .init(
                        id: String(hash((theirs + have).joined(separator: "\n")).prefix(12)), version: version,
                        generate: all.contains { pins[$0]?.generate.raw as? Bool == true })
                }
            }
            DispatchQueue.main.async {
                updates = found
                Toolbox.shared.announce()
                done(nil)
            }
        }
    }
    /// Where a language's grammars came from, and Git's names for the contents of its queries.
    static func current(_ id: String, _ folder: URL?) -> (sources: [String], files: [String: String]) {
        let root = folder?.appending(path: "queries") ?? Resources.root.appending(path: "queries")
        var files: [String: String] = [:]
        func add(_ l: String) {
            guard files[l + "/highlights.scm"] == nil else { return }
            for k in kinds {
                let d = try? Data(contentsOf: root.appending(path: "\(l)/\(k).scm"))
                files["\(l)/\(k).scm"] = d.map { hash("blob \($0.count)\0", $0) } ?? ""
            }
            for k in kinds { Query.parents(root, l, k).forEach(add) }
        }
        parts(id).forEach(add)
        return (
            parts(id).map { p in
                folder.map { (try? String(contentsOf: $0.appending(path: "\(p)/source"), encoding: .utf8)) ?? "" }
                    ?? pins[p] ?? ""
            }, files
        )
    }
    private static func hash(_ s: String, _ d: Data = .init()) -> String {
        Insecure.SHA1.hash(data: Data(s.utf8) + d).map { String(format: "%02x", $0) }.joined()
    }
    /// The versions Pluto was built with.
    private static let pins: [String: String] = {
        let u =
            Resources.url("grammar-pins.txt")
            ?? Resources.root.deletingLastPathComponent().appending(path: "Grammars/pins.txt")
        return .init(
            uniqueKeysWithValues: ((try? String(contentsOf: u, encoding: .utf8)) ?? "").split(separator: "\n").map {
                $0.split(separator: " ").map(String.init)
            }.filter { $0.count == 5 }.map { ($0[0], $0[1...3].joined(separator: " ")) })
    }()

    // MARK: Asking
    static func offer(_ d: Document?) -> Intelligence.Offer? {
        guard let id = d?.language?.id, Settings.updateGrammars, let u = updates[id],
            !State.shared.declined("\(prefix)\(id)@\(u.id)")
        else { return nil }
        if let f = Toolbox.shared.failures[prefix + id] { return .failed([prefix + id], f) }
        return Toolbox.shared.installing[prefix + id] == nil ? .install([prefix + id]) : nil
    }
    static func question(_ kind: String) -> String {
        let id = String(kind.dropFirst(prefix.count))
        let also = updates[id]?.generate == true && Toolbox.shared.availability(.treeSitter) == .missing
        return
            "Update highlighting for \(Language.all.first { $0.id == id }?.name ?? id)? Pluto downloads the source from GitHub and compiles it on this Mac."
            + (also ? " This also installs tree-sitter." : "")
    }
    /// The user agreed to this one.
    static func update(_ id: String) {
        guard let u = updates[id] else { return }
        State.shared.accept("\(prefix)\(id)@\(u.id)")
        Toolbox.shared.forget(failure: [prefix + id])
        var k = kind(id)
        k.source = [
            "kind": "grammars", "version": u.version, "archive": source.archive,
            "languages": parts(id).joined(separator: ","), "checker": checker?.path ?? "/nonexistent",
        ]
        Toolbox.shared.whenReady { _ in
            Toolbox.shared.install(
                (u.generate && Toolbox.shared.availability(.treeSitter) == .missing ? [.treeSitter] : []) + [k])
        }
    }
    /// Not this version. Pluto asks again when there is another one.
    static func decline(_ id: String) {
        if let u = updates[id] { State.shared.decline(["\(prefix)\(id)@\(u.id)"]) }
        Toolbox.shared.forget(failure: [prefix + id])
    }
    static func updated(_ kind: String) {
        if kind.hasPrefix(prefix) { updates[String(kind.dropFirst(prefix.count))] = nil }
    }
    /// What the settings say about a language.
    static func state(_ id: String) -> (text: String, update: Bool) {
        let box = Toolbox.shared
        if let p = box.installing[prefix + id] { return ("Updating… \(Int(p * 100))%", false) }
        if let f = box.failures[prefix + id] { return ("Updating failed: \(f)", true) }
        _ = loaded
        let now = installed(id)
        if updates[id] != nil { return ("Update available", true) }
        if setAside, now != nil { return ("Pluto quit unexpectedly after the last update, so it uses its own.", false) }
        return (
            now == nil ? "Came with Pluto" : used[id] == now ? "Updated" : "Updated. Used from Pluto’s next start.",
            false
        )
    }

    // MARK: Checking
    /// The program that tries a new grammar out, so that a bad one can only crash that.
    static let checker: URL? = [
        Bundle.main.executableURL, Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "Pluto"),
        Bundle(for: Toolbox.self).bundleURL.deletingLastPathComponent().appending(path: "Pluto"),
    ]
    .compactMap { $0 }.first {
        $0.lastPathComponent == "Pluto" && FileManager.default.isExecutableFile(atPath: $0.path)
    }
    /// What is wrong with a new grammar, if anything.
    static func problem(_ f: URL, _ id: String) -> String? {
        guard let l = Language.all.first(where: { $0.id == id }) else { return "Pluto does not know this language." }
        guard let new = load(f, id), let parser = ts_parser_new() else { return "The grammar could not be loaded." }
        defer { ts_parser_delete(parser) }
        var queries: [String: Query] = [:]
        for k in kinds + ["symbols"] {
            let text = Query.read(
                kinds.contains(k) ? f.appending(path: "queries") : Resources.root.appending(path: "queries"), id, k)
            if text.isEmpty { continue }
            guard let q = Query(id, k, text, new) else { return "Its \(k) query does not fit the grammar." }
            if let u = q.unknown.sorted().first { return "Its \(k) query uses #\(u), which Pluto does not know." }
            queries[k] = q
        }
        guard let colours = queries["highlights"] else { return "It has no highlights query." }
        func tree(_ g: OpaquePointer, _ s: String) -> OpaquePointer? {
            ts_parser_set_language(parser, g)
                ? ts_parser_parse_string_encoding(
                    parser, nil, Array(s.utf16).withUnsafeBytes { Array($0.bindMemory(to: CChar.self)) },
                    UInt32(s.utf16.count * 2), TSInputEncodingUTF16LE) : nil
        }
        func names(_ n: TSNode) -> Set<String> { n.namedChildren.reduce([n.type]) { $0.union(names($1)) } }
        let text = samples[id] ?? ""
        guard let a = tree(l.builtIn, text), let b = tree(new, text) else { return "It does not parse." }
        defer {
            ts_tree_delete(a)
            ts_tree_delete(b)
        }
        let root = ts_tree_root_node(b)
        if ts_node_has_error(root) { return "It finds mistakes where there are none." }
        // Pluto looks for some parts of a file by name.
        if let gone = names(ts_tree_root_node(a)).subtracting(names(root)).sorted().first {
            return "It no longer has \(gone)."
        }
        if colours.matches(root, in: .init(location: 0, length: text.utf16.count), of: text as NSString).isEmpty {
            return "It gives no colours."
        }
        // Files are often half typed, which must not crash or hang either.
        for n in stride(from: 0, to: text.count, by: max(1, text.count / 200)) {
            if let t = tree(new, String(text.prefix(n))) { ts_tree_delete(t) }
        }
        return nil
    }
    static let samples: [String: String] = [
        "rust":
            "use std::fmt;\n/// Doc\nstruct A<'a> { b: &'a str }\nenum E { X, Y(i32) }\ntrait T { fn f(&self); }\nimpl T for A<'_> { fn f(&self) { let x = 1; println!(\"{}\", x); match x { 1 => {}, _ => return } } }\nmod m {}\nconst C: i32 = 2;\n",
        "go":
            "package main\n\nimport \"fmt\"\n\ntype A struct { b int }\ntype I interface { F() }\n\nfunc (a A) F() { x := 1; fmt.Println(x) }\nfunc main() { var y = 2; for i := range y { _ = i } }\n",
        "typescript":
            "import { a } from \"b\";\ninterface I { x: number }\ntype T = string | null;\nenum E { A }\nexport class C implements I { x = 1; f(): void { const y = `a${this.x}`; } }\nfunction g(a: number) { return a; }\nconst h = () => 1;\n",
        "tsx":
            "import { a } from \"b\";\ninterface I { x: number }\nexport function G(p: I) { return <div className=\"x\">{p.x}<A /></div>; }\nconst h = () => 1;\nclass C { f() {} }\n",
        "javascript":
            "import { a } from \"b\";\nclass C { f() { const y = `a${1}`; } }\nfunction g(a) { return <p id=\"x\">{a}</p>; }\nconst h = () => /x/g;\n",
        "c":
            "#include <stdio.h>\n#define A 1\nstruct S { int a; };\nenum E { X };\ntypedef struct S T;\n/* c */\nint main(void) { int x = 1; if (x) { printf(\"%d\", x); } return 0; }\n",
        "html":
            "<!DOCTYPE html>\n<!-- c -->\n<html><head><title>a</title><style>a { b: c }</style><script>let a = 1</script></head><body class=\"x\"><br/><p>b &amp; c</p></body></html>\n",
        "css":
            "@media (min-width: 1px) { a.b#c > d:hover { color: #fff; width: calc(1px + 2em); } }\n/* c */\n:root { --x: 1; }\n",
        "markdown":
            "---\na: b\n---\n\n# One\n\nTwo\n===\n\nText *a* **b**.\n\n- one\n- [ ] two\n\n1. x\n\n> quote\n\n```rust\nfn a() {}\n```\n\n    code\n\n| a | b |\n|---|--:|\n| 1 | 2 |\n\n---\n\n<div>\nx\n</div>\n\n## Three\n\nEnd.\n",
        "markdown_inline": "Text *a* **b** ~~c~~ `d` \\* [e](f \"g\") ![h](i) <https://j.k> $l$ [m][n] <b>o</b>\n",
        "json": "{ \"a\": [1, true, null, \"b\\n\"] }\n",
        "toml": "# c\na = 1\n[b]\nc = \"d\"\ne = [1.5, true]\n[[f]]\ng.h = 2024-01-01\n",
        "yaml": "# c\na: 1\nb:\n  - \"c\"\n  - d: true\ne: |\n  text\nf: &x {g: h}\n",
        "latex":
            "\\documentclass{article}\n% c\n\\begin{document}\n\\section{A}\nText $x^2$ \\textbf{b} \\[ y \\] \\label{l}\n\\begin{equation}\nz\n\\end{equation}\n\\end{document}\n",
        "typst": "= A\n\n#let x = 1\n#set text(size: 12pt)\nText *b* _c_ $x^2$ @l // c\n- one\n\n== B\n#f(x)[d]\n",
        "swift":
            "import Foundation\n/// Doc\nstruct A: B { let b = 1; var c: Int { 2 }; func f(_ x: Int) -> String { \"a\\(x)\" } }\nenum E { case x }\nprotocol P {}\nclass C { init() {} }\nextension A { }\nlet h = [1, 2].map { $0 + 1 }\n",
        "python":
            "import a\n# c\nclass C(B):\n    x: int = 1\n    @d\n    def f(self, y=2):\n        \"\"\"Doc\"\"\"\n        return f\"{y}\" if y else None\n\nfor i in range(3):\n    print(i)\n",
    ]
}
/// What the program does when Pluto asks it to try out a new grammar.
public func checkGrammar(_ folder: String, _ id: String) -> Never {
    if let p = Grammars.problem(URL(filePath: folder), id) {
        FileHandle.standardError.write(Data((p + "\n").utf8))
        exit(1)
    }
    exit(0)
}
