import AppKit
import PlutoCore
import XCTest

@testable import PlutoApp

extension AppTests {
    /// Neovim's list and the sources it names, made from what Pluto was built with and served from disk. `pin` can change a line of the list.
    private func neovim(
        _ ids: [String], _ sha: String, pin: ([String]) -> [String] = { $0 }, change: (URL) throws -> Void = { _ in }
    ) throws {
        let fm = FileManager.default
        let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let base = dir.appending(path: "github")
        let nvim = base.appending(path: "nvim")
        try fm.createDirectory(at: nvim.appending(path: "lua/nvim-treesitter"), withIntermediateDirectories: true)
        try fm.createDirectory(at: nvim.appending(path: "runtime"), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: nvim.appending(path: "runtime/queries").path) {
            try fm.copyItem(at: repo.appending(path: "Resources/queries"), to: nvim.appending(path: "runtime/queries"))
        }
        var lua = "return {\n"
        func tar(_ a: [String]) throws {
            let p = try Process.run(URL(filePath: "/usr/bin/tar"), arguments: a)
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
        }
        for l in try String(contentsOf: repo.appending(path: "Grammars/pins.txt"), encoding: .utf8).split(
            separator: "\n"
        ).map({ $0.split(separator: " ").map(String.init) }) where ids.contains(l[0]) {
            let l = pin(l)
            let name = l[1].components(separatedBy: "/").last!
            let to = base.appending(path: "\(name)/archive/\(l[2]).tar.gz")
            lua +=
                "  \(l[0]) = {\n    install_info = {\n      \(l[4] == "generate" ? "generate = true,\n      " : "")location = '\(l[3])',\n      revision = '\(l[2])',\n      url = '\(l[1])',\n    },\n  },\n"
            if l[1].hasPrefix("file:"), !fm.fileExists(atPath: to.path) {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try tar(
                    ["-czf", to.path, "--exclude", ".git"]
                        + (l[4] == "generate"
                            ? [
                                "--exclude", "\(name)/src/parser.c", "--exclude", "\(name)/src/grammar.json",
                                "--exclude", "\(name)/src/node-types.json", "--exclude", "\(name)/src/tree_sitter",
                            ] : []) + ["-C", repo.appending(path: "Grammars/repos").path, name])
            }
        }
        lua += "}\n"
        try lua.write(to: nvim.appending(path: "lua/nvim-treesitter/parsers.lua"), atomically: true, encoding: .utf8)
        try lua.write(to: base.appending(path: "\(sha).lua"), atomically: true, encoding: .utf8)
        try change(nvim)
        // Git's own names for the files, to check Pluto's against.
        let g = Process()
        let o = Pipe()
        let q = nvim.appending(path: "runtime/queries")
        let files = try fm.subpathsOfDirectory(atPath: q.path).filter { $0.hasSuffix(".scm") }
        g.executableURL = URL(filePath: "/usr/bin/git")
        g.currentDirectoryURL = q
        g.arguments = ["hash-object", "--no-filters"] + files
        g.standardOutput = o
        try g.run()
        let names = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(names.count, files.count)
        try JSONSerialization.data(withJSONObject: ["tree": zip(files, names).map { ["path": $0, "sha": $1] }]).write(
            to: base.appending(path: "\(sha).json"))
        try "{\"sha\": \"\(sha)\"}".write(to: base.appending(path: "latest"), atomically: true, encoding: .utf8)
        try tar(["-czf", base.appending(path: "\(sha).tar.gz").path, "-C", base.path, "nvim"])
        Grammars.source = .init(
            latest: "file://\(base.path)/latest", list: "file://\(base.path)/*.lua", tree: "file://\(base.path)/*.json",
            archive: "file://\(base.path)/*.tar.gz")
    }
    private func local(_ l: [String]) -> [String] {
        var l = l
        l[1] = "file://\(dir.path)/github/\(l[1].components(separatedBy: "/").last!)"
        return l
    }
    private func check() -> String? {
        var done = false
        var error: String?
        Grammars.check {
            error = $0
            done = true
        }
        XCTAssertTrue(spin(60) { done })
        return error
    }
    private func finishInstalling() { XCTAssertTrue(spin(280) { Toolbox.shared.installing.isEmpty }) }

    func testGrammarUpdates() throws {
        guard downloads == nil else { throw XCTSkip("it would delete the grammars in the folder") }
        let box = Toolbox.shared
        let fm = FileManager.default
        let old = Grammars.source
        box.usePath(Self.shellPath)
        XCTAssertNotNil(Grammars.checker)
        defer {
            Grammars.source = old
            Grammars.updates = [:]
            for id in Grammars.languages {
                try? fm.removeItem(at: Toolbox.folder.appending(path: Grammars.prefix + id))
            }
        }
        let all = Language.all.map(\.id)
        let rust = open("src/main.rs").document
        let notes = open("notes.md").document
        try write("a.json", "{}\n")
        let json = open("a.json").document
        // Nothing is newer than what Pluto came with, so it asks nothing.
        try neovim(all, "a1")
        XCTAssertNil(check())
        XCTAssertEqual(Grammars.updates, [:])
        XCTAssertNil(Grammars.offer(rust))
        XCTAssertEqual(Grammars.state("rust").text, "Came with Pluto")
        // Two languages changed. Each is asked about where one of its files is open.
        let changed = ["json", "markdown", "markdown_inline"]
        try neovim(all, "b2", pin: { changed.contains($0[0]) ? self.local($0) : $0 })
        XCTAssertNil(check())
        XCTAssertEqual(Set(Grammars.updates.keys), ["json", "markdown"])
        XCTAssertNil(Grammars.offer(rust))
        XCTAssertNil(Grammars.offer(nil))
        XCTAssertEqual(Grammars.offer(json), .install(["grammar-json"]))
        XCTAssertEqual(Grammars.offer(notes), .install(["grammar-markdown"]))
        XCTAssertTrue(Grammars.question("grammar-json").hasPrefix("Update highlighting for JSON?"))
        if Self.shots != nil {
            open("notes.md")
            both("g-offer")
            Grammars.updates["latex"] = .init(id: "x", version: "x", generate: true)
            try write("a.tex", "\\section{A}\n")
            open("a.tex")
            both("g-offer-latex")
            let s = SettingsWindow.shared
            s.show()
            both("g-general", s)
            s.tabs.selectedTabViewItemIndex = 1
            both("g-languages", s)
            s.close()
            Grammars.updates["latex"] = nil
        }
        Settings.updateGrammars = false
        XCTAssertNil(Grammars.offer(json))
        XCTAssertFalse(try Settings.read(Settings.write(Settings.values)).updateGrammars)
        Settings.updateGrammars = true
        // Saying no is about this version of this language.
        Grammars.decline("json")
        XCTAssertNil(Grammars.offer(json))
        XCTAssertNotNil(Grammars.offer(notes))
        XCTAssertNil(check())
        XCTAssertNil(Grammars.offer(json))
        Grammars.update("markdown")
        XCTAssertNil(Grammars.offer(notes))
        XCTAssertEqual(Grammars.name("grammar-markdown"), "the Markdown grammar")
        finishInstalling()
        XCTAssertEqual(box.failures, [:])
        XCTAssertNil(Grammars.offer(notes))
        XCTAssertTrue(Grammars.state("markdown").text.hasPrefix("Updated."))
        let one = try XCTUnwrap(Grammars.installed("markdown"))
        for p in Grammars.parts("markdown") {
            XCTAssertNotNil(Grammars.load(one, p))
            XCTAssertNil(Grammars.problem(one, p))
        }
        XCTAssertNil(Grammars.installed("json"))
        XCTAssertNil(check())
        XCTAssertEqual(Set(Grammars.updates.keys), ["json"], "Markdown is current now")
        // The next version of a declined language is asked about again. This one can't be used, so nothing changes.
        try neovim(all, "c3", pin: { changed.contains($0[0]) ? self.local($0) : $0 }) { n in
            for (l, s) in [("json", "((string) @string (#new-rule? @string))\n"), ("ecma", "\n; changed\n")] {
                let u = n.appending(path: "runtime/queries/\(l)/highlights.scm")
                try (String(contentsOf: u, encoding: .utf8) + s).write(to: u, atomically: true, encoding: .utf8)
            }
        }
        XCTAssertNil(check())
        XCTAssertEqual(
            Set(Grammars.updates.keys), ["json", "javascript", "typescript", "tsx"],
            "a change in shared queries reaches all that use them")
        XCTAssertNotNil(Grammars.offer(json))
        Grammars.update("json")
        finishInstalling()
        guard case .failed(["grammar-json"], let why)? = Grammars.offer(json) else {
            return XCTFail("\(String(describing: Grammars.offer(json)))")
        }
        XCTAssertTrue(why.contains("#new-rule?"), why)
        XCTAssertNil(Grammars.installed("json"))
        Grammars.decline("json")
        XCTAssertNil(Grammars.offer(json))
        XCTAssertTrue(Grammars.state("json").update)
        // No connection.
        Grammars.source.latest = "file:///nowhere"
        XCTAssertNotNil(check())
        XCTAssertNotNil(Grammars.updates["json"], "what was known stays")
        // Versions that Pluto twice did not survive are set aside, until one of them changes.
        XCTAssertTrue(Grammars.mayUse("x 1"))
        XCTAssertTrue(Grammars.mayUse("x 1"))
        XCTAssertFalse(Grammars.mayUse("x 1"))
        XCTAssertTrue(Grammars.mayUse("x 2"))
    }
    /// Every language, from GitHub or with PLUTO_GRAMMARS=local from the copies Pluto was built with. PLUTO_DOWNLOADS names an empty folder,
    /// which keeps them. All other tests can then run on them with the same folder, and the next test checks that they do.
    func testDownloadingGrammars() throws {
        guard downloads != nil, let from = ProcessInfo.processInfo.environment["PLUTO_GRAMMARS"] else {
            throw XCTSkip("no folder given")
        }
        Toolbox.shared.usePath(Self.shellPath)
        if from == "local" { try neovim(Language.all.map(\.id), "a1", pin: local) }
        XCTAssertNil(check())
        print("DBG newer than Pluto’s:", Grammars.updates.keys.sorted())
        let j = JSON(
            data: Data(
                (Core.take(
                    pluto_grammar_versions(Grammars.source.latest, Grammars.source.list, Grammars.source.tree, "rust"))
                    ?? "").utf8))
        let version = try XCTUnwrap(j.version.string)
        let one = ProcessInfo.processInfo.environment["PLUTO_GRAMMAR"]
        let generated = try String(
            contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Grammars/pins.txt"),
            encoding: .utf8
        ).split(separator: "\n").filter { $0.hasSuffix(" generate") }.map { String($0.prefix { $0 != " " }) }
        for id in Grammars.languages where one == nil || one == id {
            let t = Date()
            Grammars.updates[id] = .init(id: "x", version: version, generate: generated.contains(id))
            Grammars.update(id)
            finishInstalling()
            print(
                "DBG", id, Toolbox.shared.failures[Grammars.prefix + id] ?? "fine",
                String(format: "%.1f s", Date().timeIntervalSince(t)))
            XCTAssertNotNil(Grammars.installed(id))
        }
        XCTAssertEqual(Toolbox.shared.failures, [:])
        if from != "local" {
            XCTAssertNil(check())
            XCTAssertEqual(Grammars.updates, [:], "all are current now")
        }
    }
    func testNewerGrammarsAreUsed() throws {
        guard let downloads, FileManager.default.fileExists(atPath: downloads + "/servers/grammar-rust/installed.json")
        else { throw XCTSkip("no grammars given") }
        XCTAssertEqual(Set(Grammars.loaded.keys), Set(Language.all.map(\.id)))
        XCTAssertEqual(Grammars.state("rust").text, "Updated")
        for l in Language.all {
            XCTAssertNotEqual(l.grammar, l.builtIn)
            XCTAssertNotNil(Grammars.queries(l.id, "highlights"))
            XCTAssertNil(Grammars.queries(l.id, "symbols"))
            XCTAssertNotNil(Syntax.query(l, "highlights"))
        }
    }
    /// A grammar that crashes or hangs does so in the program that tries it out.
    func testBadGrammars() throws {
        func make(_ body: String) throws -> (Int32, String) {
            let f = dir.appending(path: "bad-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            try body.write(to: f.appending(path: "p.c"), atomically: true, encoding: .utf8)
            let c = try Process.run(
                URL(filePath: "/usr/bin/xcrun"),
                arguments: [
                    "clang", "-w", "-dynamiclib", "-o", f.appending(path: "parser.dylib").path,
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
        XCTAssertNotEqual(try make("void *tree_sitter_json(void) { __builtin_trap(); }").0, 0)
        let old = try make("static int l[100] = {3}; void *tree_sitter_json(void) { return l; }")
        XCTAssertEqual(old.0, 1)
        XCTAssertTrue(old.1.contains("could not be loaded"), old.1)
        XCTAssertEqual(try make("int other;").0, 1)
    }
}
