import AppKit
import PlutoCore
import Testing

@testable import PlutoApp

extension AppTests {
    private static let list = repo.appending(path: "languages.json")
    /// The list with something changed, read the way the build reads it.
    private func mistakes(_ change: (inout [String: Any]) -> Void) throws -> [String] {
        var j = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.list)) as! [String: Any]
        change(&j)
        do {
            _ = try LanguageFile(JSONSerialization.data(withJSONObject: j))
            return []
        } catch let m as LanguageFile.Mistakes { return m.all }
    }
    @Test func testMistakesInLanguages() throws {
        func toml(_ change: @escaping (inout [String: Any]) -> Void) throws -> [String] {
            try mistakes { j in
                var all = j["languages"] as! [String: Any]
                var l = all["toml"] as! [String: Any]
                change(&l)
                all["toml"] = l
                j["languages"] = all
            }
        }
        func inside(_ l: inout [String: Any], _ k: String, _ f: (inout [String: Any]) -> Void) {
            var o = l[k] as! [String: Any]
            f(&o)
            l[k] = o
        }
        #expect(try toml { _ in } == [])
        for k in ["name", "extensions", "pairs", "icon", "grammar", "queries", "example"] {
            #expect(try toml { $0[k] = nil } == ["languages.toml.\(k) is missing"])
        }
        for k in ["url", "revision"] {
            #expect(
                try toml { inside(&$0, "grammar") { $0[k] = nil } }.first == "languages.toml.grammar.\(k) is missing")
        }
        #expect(try toml { $0["extention"] = 1 } == ["languages.toml.extention is not a field Pluto knows"])
        #expect(try toml { $0["prose"] = 1 } == ["languages.toml.prose must be true or false"])
        #expect(
            try toml { $0["extensions"] = ["toml", "rs"] } == [
                "languages.toml: the extension “rs” is already used by languages.rust"
            ])
        let svg = "https://a.b/c.svg"
        for icon in [svg, ["url": svg], ["url": svg, "dark": "text"], ["symbol": "doc"]] as [Any] {
            #expect(try toml { $0["icon"] = icon } == [])
        }
        #expect(
            try toml { $0["icon"] = "http://a.b/c.svg" } == ["languages.toml.icon must be the https address of an SVG"])
        #expect(try toml { $0["icon"] = 1 }.first == "languages.toml.icon must be an object")
        for (k, bad) in [
            ("url", "https://example.com/a/b"), ("revision", "main"), ("folder", "../a"), ("branch", "../a"),
        ] {
            let m = try toml { inside(&$0, "grammar") { $0[k] = bad } }
            #expect(m.count == 1)
            #expect(m[0].hasPrefix("languages.toml.grammar.\(k) must be"), "\(m[0])")
        }
        #expect(try toml { inside(&$0, "queries") { $0["folds"] = ["(a) @fold"] } } == [])
        #expect(try toml { inside(&$0, "queries") { $0["folds"] = "(a) @fold" } } == [])
        #expect(
            try toml { inside(&$0, "queries") { $0["folds"] = 1 } } == [
                "languages.toml.queries.folds must be a text or a list of texts"
            ])
        #expect(Language.named("toml")!.servers.map(\.languageId) == ["toml", "toml"])
        #expect(Set(Language.named("tsx")!.servers.map(\.languageId)) == ["typescriptreact"])
        #expect(
            try toml { inside(&$0, "queries") { $0["folds"] = ["http://a.b/c.scm"] } } == [
                "languages.toml.queries.folds has an address that is not https: http://a.b/c.scm"
            ])
        #expect(
            try toml { l in
                var s = l["servers"] as! [[String: Any]]
                s[0]["command"] = ["other"]
                l["servers"] = s
            } == [
                "languages.toml.servers: oxfmt is described differently in languages.css, but one copy of it serves both"
            ])
        #expect(
            try toml { $0["servers"] = [["name": "x", "command": [String]()] as [String: Any]] } == [
                "languages.toml.servers[0].command must start with a program"
            ])
        for (from, fits) in [
            ("github:a/b/c-*.zip", true), ("npm:@a/b", true), ("npm:b", true), ("go:a.b/c/d", true), ("brew:a", false),
            ("github:a/b", false), ("npm:", false), ("npm:a/b", false), ("go:-x", false),
        ] {
            let m = try toml { l in
                l["servers"] = [
                    [
                        "name": "x", "command": ["x"],
                        "install": ["from": from, "program": "x"],
                    ] as [String: Any]
                ]
            }
            #expect(m.isEmpty == fits, "\(from): \(m)")
        }
        for (helper, mistake) in [
            (["from": "github:a/b/c", "program": "x"], nil), (["from": "npm:a", "program": "x"], "from must be on GitHub"),
            (["from": "github:a/b/c", "program": "x/y"], "program must be a name without a folder"),
            (["from": "github:a/b/c"], "program is missing"),
        ] as [([String: String], String?)] {
            let m = try toml { l in
                l["servers"] = [
                    ["name": "x", "command": ["x"], "helpers": [helper]] as [String: Any]
                ]
            }
            #expect(m == mistake.map { ["languages.toml.servers[0].helpers[0].\($0)"] } ?? [])
        }
        // The sources reach the installer whole.
        #expect(
            ServerKind.named("tombi")!.source
                == .release(
                url: "https://api.github.com/repos/tombi-toml/tombi/releases/latest",
                asset: "tombi-cli-*-aarch64-apple-darwin.tar.gz", program: "tombi"))
        #expect(
            ServerKind.named("gopls")!.source
                == .go(proxy: "https://proxy.golang.org", package: "golang.org/x/tools/gopls", program: "gopls"))
        #expect(ServerKind.named("oxfmt")!.source == .npm(registry: "https://registry.npmjs.org", package: "oxfmt"))
        #expect(ServerKind.named("tombi")!.own == ["tombi", "lsp"])
        #expect(ServerKind.named("typescript")!.own == ["bun", "node_modules/typescript/bin/tsc", "--lsp", "--stdio"])
        #expect(throws: (any Error).self) { try LanguageFile(Data("{".utf8)) }
        // A list for a newer Pluto can have more in it.
        let more = Data(#"{"languages": {}, "new": 1}"#.utf8)
        #expect(throws: (any Error).self) { try LanguageFile(more) }
        #expect(throws: Never.self) { try LanguageFile(more, lenient: true) }
    }

    /// Stands in for GitHub: grammars made from the ones that were downloaded for the tests, served from disk.
    private func publish(_ ids: [String], query: String = "", breaks: Bool = false, parser: Bool = true) throws {
        let fm = FileManager.default
        let base = dir.appending(path: "github")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        var j = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.list)) as! [String: Any]
        var all = j["languages"] as! [String: Any]
        for id in ids {
            var l = all[id] as! [String: Any]
            func local(_ p: String, _ part: inout [String: Any]) throws {
                let real = try #require(Grammars.folder(p)).resolvingSymlinksInPath()
                let repo = base.appending(path: "g-\(p)")
                var g = part["grammar"] as! [String: Any]
                let name = "tree_sitter_\(p)"
                try fm.createDirectory(at: repo.appending(path: "src"), withIntermediateDirectories: true)
                try """
                #include <dlfcn.h>
                typedef void TSLanguage;
                const TSLanguage *\(name)(void) {
                  void *h = dlopen("\(real.path)/parser.dylib", RTLD_NOW);
                  return ((void *(*)(void))dlsym(h, "\(name)"))();
                }
                """.write(to: repo.appending(path: parser ? "src/parser.c" : "src/other.c"), atomically: true, encoding: .utf8)
                let archive = base.appending(path: "g-\(p)/archive/\(g["revision"]!).tar.gz")
                try fm.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
                let t = try Process.run(
                    URL(filePath: "/usr/bin/tar"),
                    arguments: ["-czf", archive.path, "-C", base.path, "g-\(p)/src"])
                t.waitUntilExit()
                g["url"] = "file://\(repo.path)"
                g["folder"] = nil
                part["grammar"] = g
                var q: [String: [String]] = [:]
                for k in LanguageFile.queryKinds {
                    let f = real.appending(path: "\(k).scm")
                    if fm.fileExists(atPath: f.path) { q[k] = ["file://\(f.path)"] }
                }
                q["highlights"]!.append(breaks ? "((string) @string (#new-rule? @string))" : "; \(query)")
                part["queries"] = q
            }
            try local(id, &l)
            if var parts = l["parts"] as? [String: Any] {
                for p in parts.keys {
                    var x = parts[p] as! [String: Any]
                    try local(p, &x)
                    parts[p] = x
                }
                l["parts"] = parts
            }
            all[id] = l
        }
        j["languages"] = all
        try JSONSerialization.data(withJSONObject: j).write(to: base.appending(path: "languages.json"))
        Grammars.address = base.appending(path: "languages.json")
    }
    private func check() -> String? {
        var done = false
        var error: String?
        Grammars.check {
            error = $0
            done = true
        }
        #expect(spin(20) { done })
        return error
    }
    private func finishInstalling() { #expect(spin(60) { Toolbox.shared.installing.isEmpty }) }
    /// Takes languages away until the test is over, as if they had never been downloaded.
    private func without(_ ids: [String], _ body: () throws -> Void) throws {
        let fm = FileManager.default
        func at(_ id: String) -> URL { Toolbox.folder.appending(path: Grammars.prefix + id) }
        let links = try ids.map { ($0, try fm.destinationOfSymbolicLink(atPath: at($0).path)) }
        for id in ids {
            try fm.removeItem(at: at(id))
            Grammars.forget(id)
        }
        defer {
            for (id, to) in links {
                State.shared.accept(Grammars.prefix + id)
                Toolbox.shared.forget(failure: [Grammars.prefix + id])
                try? fm.removeItem(at: at(id))
                Grammars.forget(id)
                try? fm.createSymbolicLink(atPath: at(id).path, withDestinationPath: to)
                Grammars.updated(Grammars.prefix + id)
            }
            Grammars.address = Grammars.ownAddress
            Grammars.forgetNewest()
        }
        try body()
    }

    @Test func testFirstDownload() throws {
        Toolbox.shared.usePath(Self.shellPath)
        try publish(["json", "markdown", "css"])
        try without(["json", "markdown", "css"]) {
            #expect(check() == nil)
            try write("a.json", "{ \"a\": [true] }\n")
            let e = open("a.json")
            func colour() -> NSColor? {
                e.colour()
                return e.document.storage.attribute(.foregroundColor, at: 9, effectiveRange: nil) as? NSColor
            }
            // Plain text until then, and one question, about this language only.
            #expect(e.document.tree == nil)
            #expect(colour() != Theme.keyword)
            #expect(Grammars.offer(e.document) == .install(["grammar-json"]))
            #expect(
                Grammars.question(["grammar-json"])
                    == "Download highlighting for JSON? Pluto gets the source from GitHub and compiles it on this Mac.")
            #expect(Grammars.state("json").text == "Not downloaded")
            #expect(Grammars.state("json").button == "Download")
            let notes = open("notes.md")
            #expect(!notes.live.isOn)
            Grammars.decline(["json"])
            #expect(Grammars.offer(e.document) == nil)
            // No longer declined once the settings are used. It works at once in what is open.
            Grammars.state("json").action()
            #expect(Grammars.offer(e.document) == nil)
            finishInstalling()
            #expect(Toolbox.shared.failures == [:])
            #expect(e.document.tree != nil)
            open("a.json")
            #expect(spin { colour() !== Theme.plain }, "\(String(describing: colour()))")
            #expect(Grammars.state("json").text == "Downloaded")
            #expect(Grammars.offer(e.document) == nil)
            // Both of Markdown's come together, and live Markdown starts by itself.
            Grammars.install(["markdown"])
            finishInstalling()
            #expect(Grammars.grammar("markdown_inline") != nil)
            #expect(spin { notes.live.isOn })
            // Code in another language is asked about in the file that has it.
            try write("c.md", "# A\n\n```css\na { b: c }\n```\n\n```json\n{}\n```\n")
            let c = open("c.md")
            #expect(
                spin {
                    c.colour()
                    return Grammars.offer(c.document) == .install(["grammar-css"])
                }, "\(String(describing: Grammars.offer(c.document)))")
            Grammars.decline(["css"])
            #expect(Grammars.offer(c.document) == nil)
        }
        #expect(Language.named("css")!.grammar != nil)
    }

    /// A grammar without its parser needs another program, which is asked about once that is known.
    @Test func testGeneratedGrammar() throws {
        let box = Toolbox.shared
        box.usePath("/usr/bin:/bin")
        defer { box.usePath(Self.shellPath) }
        try publish(["json"], parser: false)
        try without(["json"]) {
            #expect(check() == nil)
            try write("a.json", "{}\n")
            let d = open("a.json").document
            #expect(Grammars.verb(["grammar-json"]) == "Download")
            Grammars.install(["json"])
            finishInstalling()
            #expect(box.failures == [:])
            #expect(Grammars.offer(d) == .install(["grammar-json"]))
            #expect(Grammars.verb(["grammar-json"]) == "Install")
            #expect(Grammars.question(["grammar-json"]).hasPrefix("Install tree-sitter too?"))
            #expect(Grammars.state("json").text == "Needs tree-sitter")
            Grammars.decline(["json"])
            #expect(Grammars.offer(d) == nil)
        }
        #expect(Grammars.needGenerator == [])
    }
    /// Only TypeScript 7 has a language server of its own, so an older one on PATH does not count.
    @Test func testMinimumVersion() throws {
        let box = Toolbox.shared
        let k = ServerKind.named("typescript")!
        #expect(k.command == ["tsc", "--lsp", "--stdio"])
        defer { box.usePath(Self.shellPath) }
        for (says, fits) in [("Version 7.0.2", true), ("Version 10.1.0-dev.3", true), ("Version 5.9.3", false), ("?", false)] {
            let bin = dir.appending(path: "bin-\(UUID().uuidString)")
            let tsc = bin.appending(path: "tsc").path
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try "#!/bin/sh\necho '\(says)'\n".write(toFile: tsc, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tsc)
            box.usePath(bin.path + ":/usr/bin:/bin")
            #expect(box.availability(k) == .checking, "nothing is offered before the answer")
            #expect(spin { box.availability(k) != .checking })
            #expect(box.availability(k) == (fits ? .command([tsc, "--lsp", "--stdio"]) : .missing), "\(says)")
        }
    }
    /// 4 spaces until a formatter wrote something else.
    @Test func testIndentationFollowsTheFormatter() throws {
        try write("a.go", "package a\n")
        let d = open("a.go").document
        #expect(d.indentation == .init(tabs: false, width: 4))
        d.apply([(.init(location: d.text.length, length: 0), "\nfunc a() {\n\tb()\n\tc()\n}\n")])
        d.followIndentation()
        #expect(d.indentation == .init(tabs: true, width: 4))
        try write("a.yaml", "a:\n  b: 1\n")
        let y = open("a.yaml").document
        #expect(y.indentation.width == 2)
        // A choice stays when there is nothing to see in the text.
        try write("b.txt", "a\n")
        let t = open("b.txt").document
        t.indentation = .init(tabs: true, width: 8)
        t.followIndentation()
        #expect(t.indentation == .init(tabs: true, width: 8))
    }

    @Test func testGrammarUpdates() throws {
        let box = Toolbox.shared
        box.usePath(Self.shellPath)
        #expect(Grammars.checker != nil)
        try write("a.json", "{}\n")
        let json = open("a.json").document
        let rust = open("src/main.rs").document
        try publish(["json"], query: "one")
        try without(["json"]) {
            #expect(check() == nil)
            Grammars.install(["json"])
            finishInstalling()
            #expect(box.failures == [:])
            let first = try #require(Grammars.installed("json"))
            let used = Grammars.grammar("json")
            #expect(check() == nil)
            #expect(Grammars.offer(json) == nil, "nothing is newer")
            // Only the language that changed is asked about.
            try publish(["json"], query: "two")
            #expect(check() == nil)
            #expect(Grammars.hasUpdate("json"))
            #expect(Grammars.offer(rust) == nil)
            #expect(Grammars.offer(nil) == nil)
            #expect(Grammars.offer(json) == .install(["grammar-json"]))
            #expect(Grammars.question(["grammar-json"]).hasPrefix("Update highlighting for JSON?"))
            Settings.updateGrammars = false
            #expect(Grammars.offer(json) == nil)
            #expect(!Settings.read(Settings.write(Settings.values)).updateGrammars)
            Settings.updateGrammars = true
            // Saying no is about this version.
            Grammars.decline(["json"])
            #expect(Grammars.offer(json) == nil)
            #expect(check() == nil)
            #expect(Grammars.offer(json) == nil)
            #expect(Grammars.state("json").text == "Update available")
            // The next one can't be used, so nothing changes.
            try publish(["json"], breaks: true)
            #expect(check() == nil)
            #expect(Grammars.offer(json) != nil)
            Grammars.install(["json"])
            finishInstalling()
            guard case .failed(["grammar-json"], let why)? = Grammars.offer(json) else {
                Issue.record("\(String(describing: Grammars.offer(json)))")
                return
            }
            #expect(why.contains("#new-rule?"), "\(why)")
            #expect(Grammars.state("json").text.hasPrefix("Updating failed: "), "\(Grammars.state("json").text)")
            #expect(Grammars.installed("json") == first)
            // A good one is used from the next start, since open files hold on to the old one.
            try publish(["json"], query: "three")
            #expect(check() == nil)
            Grammars.install(["json"])
            finishInstalling()
            #expect(Grammars.installed("json") != first)
            #expect(Grammars.grammar("json") == used)
            #expect(Grammars.state("json").text == "Updated. Used from Pluto’s next start.")
            #expect(Grammars.offer(json) == nil)
            // No connection, or something else than a list: what was known stays.
            Grammars.address = URL(filePath: "/nowhere")
            #expect(check() != nil)
            try "<html>".write(to: dir.appending(path: "x"), atomically: true, encoding: .utf8)
            Grammars.address = dir.appending(path: "x")
            #expect(check() != nil)
            #expect(!Grammars.hasUpdate("json"))
        }
        // Versions that Pluto twice did not survive are set aside, until one of them changes.
        #expect(Grammars.mayUse("x 1"))
        #expect(Grammars.mayUse("x 1"))
        #expect(!Grammars.mayUse("x 1"))
        #expect(Grammars.mayUse("x 2"))
        Grammars.settled()
        #expect(Grammars.mayUse("x 1"))
        Grammars.settled()
    }
    /// A grammar that crashes or hangs does so in the program that tries it out.
    @Test func testBadGrammars() throws {
        func make(_ body: String) throws -> (Int32, String) {
            let f = dir.appending(path: "bad-\(UUID().uuidString)")
            let to = f.appending(path: "json")
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            try body.write(to: f.appending(path: "p.c"), atomically: true, encoding: .utf8)
            try #"{"function": "tree_sitter_json", "example": "{}"}"#.write(
                to: to.appending(path: "part.json"), atomically: true, encoding: .utf8)
            let c = try Process.run(
                URL(filePath: "/usr/bin/xcrun"),
                arguments: [
                    "clang", "-w", "-dynamiclib", "-o", to.appending(path: "parser.dylib").path,
                    f.appending(path: "p.c").path,
                ])
            c.waitUntilExit()
            let p = Process()
            let e = Pipe()
            p.executableURL = Grammars.checker
            p.arguments = ["--check-grammar", f.path, "json"]
            p.standardError = e
            try p.run()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: e.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        #expect(try make("void *tree_sitter_json(void) { __builtin_trap(); }").0 != 0)
        let old = try make("static int l[100] = {3}; void *tree_sitter_json(void) { return l; }")
        #expect(old.0 == 1)
        #expect(old.1.contains("could not be loaded"), "\(old.1)")
        #expect(try make("int other;").0 == 1)
    }
    /// A newer grammar that calls something by another name is refused, since Pluto looks for it.
    @Test func testRenamedParts() throws {
        let css = try #require(Grammars.installed("css"))
        let json = try #require(Grammars.installed("json"))
        #expect(Grammars.problem(json, "json", inUse: json) == nil)
        let f = dir.appending(path: "old")
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: css.appending(path: "css"), to: f.appending(path: "json"))
        #expect(Grammars.problem(json, "json", inUse: f)?.hasPrefix("It no longer has ") ?? false)
    }
    @Test func testIconsComeFromTheList() throws {
        for l in Language.list.logos {
            if let s = l.symbol {
                #expect(NSImage(systemSymbolName: s, accessibilityDescription: nil) != nil, "\(l.name)")
            } else {
                #expect(NSImage(contentsOf: Resources.icons.appending(path: "\(l.name).svg")) != nil, "\(l.name)")
            }
        }
    }
}
