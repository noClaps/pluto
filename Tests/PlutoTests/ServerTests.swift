import AppKit
import XCTest

@testable import CodeEditTextView
@testable import PlutoApp

extension AppTests {
    func testHintPlaces() throws {
        let v = try rust("let ab = f(12)|")
        let d = open("t.rs").document
        func x(_ i: Int) -> CGFloat { v.layoutManager.rectForOffset(i)!.minX }
        v.layoutSubtreeIfNeeded()
        let before = (6...12).map(x)
        let wide = CodeTextView.hintText(": i32").size().width + 4
        let named = CodeTextView.hintText("count:").size().width + 4
        d.show(hints: [(6, ": i32"), (11, "count:")])
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(x(6), before[0], accuracy: 1, "before a type")
        XCTAssertEqual(x(7), before[1] + wide, accuracy: 1.5)
        XCTAssertEqual(x(11), before[5] + wide + named, accuracy: 1.5, "after a parameter's name")
        d.show(hints: [(14, ": T")])
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(x(14), before[5] + (before[6] - before[5]) * 3, accuracy: 1.5, "at the very end")
        d.show(hints: [])
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(x(12), before[6], accuracy: 0.5)
    }
    func testDocumentation() {
        XCTAssertEqual(
            Markup.markdown("One\ntwo.\n\nThree\n- a\n  b\n- c\n```\nx\ny\n```\n# H\nend  \nlast").string,
            "One two.\n\nThree\n•  a b\n•  c\nx\ny\n\nH\nend\nlast")
    }
    func testPicturesInDocumentation() throws {
        let svg = #"<svg width="18" height="10" xmlns="http://www.w3.org/2000/svg"><path d="M0 0H18V10H0Z"/></svg>"#
        let u = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        let s = Markup.markdown("![Baseline icon](\(u)) _Widely available_")
        XCTAssertEqual(s.string, "\u{FFFC} Widely available")
        let a = try XCTUnwrap(s.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertEqual(a.bounds.size, .init(width: 18, height: 10))
        XCTAssertEqual(a.image?.accessibilityDescription, "Baseline icon")
        for u in ["https://example.invalid/a.png", "file:///a.png", "data:image/png;base64,AAAA"] {
            let s = Markup.markdown("![alt](\(u)) text")
            XCTAssertEqual(s.string, "alt text", "nothing is loaded from elsewhere")
        }
    }
    /// Trusts the project, using the servers already on this Mac.
    func serve(_ id: String) throws -> Intelligence {
        let i = w.intelligence!
        Toolbox.shared.usePath(Self.shellPath)
        guard case .command = Toolbox.shared.availability(ServerKind.named(id)!) else {
            throw XCTSkip("\(id) is not installed")
        }
        i.trust(true)
        XCTAssertTrue(spin(30) { i.servers[id]?.phase == .ready })
        return i
    }
    /// Asks until the server has loaded the project.
    func eventually(_ t: Double = 60, _ what: String = "", _ f: @escaping (@escaping (Bool) -> Void) -> Void) {
        var ok = false
        let end = Date() + t
        while !ok, Date() < end {
            var back = false
            f {
                ok = ok || $0
                back = true
            }
            _ = spin(10) { back }
            if !ok { _ = spin(0.3) { false } }
        }
        XCTAssertTrue(ok, what)
    }
    func testFormatFile() throws {
        func can() -> Bool {
            w.validateMenuItem(NSMenuItem(title: "", action: #selector(ProjectWindow.format(_:)), keyEquivalent: ""))
        }
        let ugly = "fn main( ) {\nlet x=1;\n}\n"
        let neat = "fn main() {\n    let x = 1;\n}\n"
        try write("Cargo.toml", "[package]\nname = \"t\"\nversion = \"0.1.0\"\nedition = \"2021\"\n")
        try write("src/main.rs", ugly)
        defer { Settings.change { $0.languages["rust"] = nil } }
        Settings.change { $0.languages["rust"] = .init(formatOnSave: false) }
        let e = open("src/main.rs")
        XCTAssertFalse(can(), "nothing can format it yet")
        _ = try serve("rust-analyzer")
        XCTAssertTrue(spin(30) { can() })
        type(e.textView, " ")
        w.save(nil)
        _ = spin(1) { false }
        XCTAssertEqual(disk("src/main.rs"), " " + ugly, "saving does not format")
        w.format(nil)
        XCTAssertTrue(spin(12) { e.textView.string == neat }, e.textView.string)
        XCTAssertEqual(disk("src/main.rs"), " " + ugly, "formatting does not save")
        e.textView._undoManager?.undo()
        XCTAssertEqual(e.textView.string, " " + ugly, "one step back")
        try write("a.txt", "a")
        open("a.txt")
        XCTAssertFalse(can())
    }
    func testRustServer() throws {
        try write("Cargo.toml", "[package]\nname = \"t\"\nversion = \"0.1.0\"\nedition = \"2021\"\n")
        try write(
            "src/main.rs",
            "mod util;\nuse util::double;\n\nstruct Point {\n    across: i32,\n}\n\nfn main() {\n    let p = Point { across: double(2) };\n    println!(\"{}\", p.across);\n    let wrong: i32 = \"text\";\n}\n"
        )
        try write("src/util.rs", "/// Twice as much.\npub fn double(n: i32) -> i32 {\n    n * 2\n}\n")
        let e = open("src/main.rs")
        let v = e.textView
        let d = e.document
        let i = try serve("rust-analyzer")
        func at(_ s: String, _ n: Int = 0) -> Int { d.text.range(of: s).location + n }
        func cursor(_ o: Int) { v.selectionManager.setSelectedRange(.init(location: o, length: 0)) }
        eventually { back in
            i.servers["rust-analyzer"]!.ask(
                "textDocument/hover", i.servers["rust-analyzer"]!.about(d, at: at("double(2)", 1))
            ) { back($0?.contents.value.string?.contains("Twice") ?? false) }
        }
        XCTAssertTrue(
            spin(60) { d.problems.list().contains { $0.value.severity == 1 && $0.range.location == at("\"text\"") } },
            "\(d.problems.list().map(\.value.message))")
        XCTAssertEqual(i.counts.errors, 1)
        XCTAssertTrue(spin { !d.tokens.isEmpty })
        // Completion, narrowed by typing, with its snippet.
        cursor(at("    let wrong"))
        type(v, "dou")
        let c = e.assist.completion
        XCTAssertTrue(spin(20) { c.shown.contains { $0.label.hasPrefix("double") } })
        XCTAssertTrue(c.shown[0].label.hasPrefix("double"), "\(c.shown.prefix(4).map(\.label))")
        XCTAssertTrue(spin { c.documentation.contains("Twice") }, c.documentation)
        key(v, tab)
        XCTAssertTrue(d.text.contains("double(n)"), v.string)
        XCTAssertTrue(spin(10) { e.assist.signatureShown.contains("double") }, "help with the arguments")
        type(v, "4")
        key(v, tab)
        type(v, ";\n")
        XCTAssertTrue(v.string.contains("double(4);\n"), v.string)
        // Problems stay on their text while typing.
        XCTAssertTrue(spin(20) { d.problems.list().contains { $0.range.location == at("\"text\"") } })  // the server may take them back for a moment while it works
        // Other uses, definition, references.
        cursor(at("across", 2))
        XCTAssertTrue(spin(20) { e.assist.uses?.count == 3 }, "\(e.assist.uses ?? [])")
        cursor(at("double(4)", 2))
        w.goToDefinition(nil)
        XCTAssertTrue(spin(20) { self.w.activePane.tab?.name == "util.rs" })
        XCTAssertEqual(w.activePane.editor!.position.line, 1)
        w.goBack(nil)
        XCTAssertEqual(w.activePane.tab?.name, "main.rs")
        w.findReferences(nil)
        XCTAssertTrue(spin(20) { if case .list? = self.w.activePane.tab?.kind { true } else { false } })
        XCTAssertEqual(w.activePane.editor!.excerpts!.allMatches.count, 4, w.activePane.editor!.textView.string)
        // Renaming from inside an excerpt changes and saves every file.
        let x = w.activePane.editor!
        x.textView.selectionManager.setSelectedRange(.init(location: x.excerpts!.allMatches[1].location + 1, length: 0))
        w.rename(nil)
        XCTAssertTrue(spin(8) { x.textView.subviews.contains { $0 is NSTextField } })
        x.assist.commitRename("twice")
        XCTAssertTrue(
            spin(20) {
                self.disk("src/util.rs").contains("fn twice(") && self.disk("src/main.rs").contains("use util::twice;")
            }, disk("src/util.rs") + w.activePane.tab!.name + "\(x.position) \(x.assist.window != nil)")
        XCTAssertTrue(disk("src/main.rs").contains("twice(4);"), disk("src/main.rs"))
        // Formatting on save, and not when asked not to.
        w.activePane.open(dir.appending(path: "src/main.rs"), keep: true)
        cursor(at("    let wrong"))
        type(v, "let   a=1;")
        w.saveWithoutFormatting(nil)
        XCTAssertTrue(disk("src/main.rs").contains("let   a=1;"))
        w.save(nil)
        XCTAssertTrue(spin(20) { self.disk("src/main.rs").contains("    let a = 1;\n") }, disk("src/main.rs"))
        w.showProblems(nil)
        let l = w.activePane.tab!.view as! ListView
        XCTAssertTrue(
            spin(30) {
                l.editor.textView.string.contains("mismatched types")
                    || l.editor.textView.string.contains("expected i32")
            }, l.editor.textView.string)
        XCTAssertFalse(l.editor.problems().isEmpty)
        w.activePane.open(dir.appending(path: "src/main.rs"), keep: true)
        cursor(0)
        w.nextProblem(nil)
        XCTAssertGreaterThan(e.cursor, 0)
        Settings.inlayHints = true
        defer { Settings.inlayHints = false }
        i.hint(d)
        XCTAssertTrue(
            spin(20) {
                var n = 0
                d.storage.enumerateAttribute(.hint, in: .init(location: 0, length: d.storage.length)) { v, _, _ in
                    if v != nil { n += 1 }
                }
                return n > 0
            })
        Settings.inlayHints = false
        i.hint(d)
        d.storage.enumerateAttribute(.hint, in: .init(location: 0, length: d.storage.length)) { v, _, _ in
            XCTAssertNil(v)
        }
        i.trust(false)
        XCTAssertTrue(i.servers.isEmpty)
        XCTAssertTrue(d.problems.isEmpty)
    }
    func testClangServer() throws {
        try write(
            "a.c",
            "#include <stdio.h>\nint add(int a, int b) { return a + b; }\nint main(void) {\n    int unused = 1\n    return add(1, 2);\n}\n"
        )
        let e = open("a.c")
        let d = e.document
        let i = try serve("clangd")
        XCTAssertTrue(spin(30) { i.counts.errors == 1 })
        e.reveal(line: 4, column: 4)
        XCTAssertTrue(spin(20) { e.assist.fixes == [4] }, "lightbulb")
        var names: [String] = []
        e.assist.fixNames { names = $0 }
        XCTAssertTrue(spin { !names.isEmpty })
        e.assist.performFix(names.first { $0.contains("';'") } ?? "")
        XCTAssertTrue(spin { d.text.contains("int unused = 1;") }, "\(names)")
        XCTAssertTrue(spin(20) { i.counts.errors == 0 })
        type(e.textView, "\n    add(")
        XCTAssertTrue(spin(20) { e.assist.signatureShown.contains("add(int a, int b)") }, e.assist.signatureShown)
        // A server that dies comes back and knows the file.
        kill(pid(of: "clangd"), SIGKILL)
        XCTAssertTrue(spin(10) { i.servers["clangd"] == nil })
        XCTAssertTrue(spin(20) { i.servers["clangd"]?.phase == .ready })
        XCTAssertTrue(spin(20) { i.counts.errors > 0 })
    }
    func pid(of n: String) -> Int32 {
        let p = Process()
        let o = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/pgrep")
        p.arguments = ["-P", "\(getpid())", n]
        p.standardOutput = o
        try? p.run()
        return Int32(
            String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").first
                ?? "") ?? 0
    }
    func testSwiftServer() throws {
        try write(
            "Package.swift",
            "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"T\", targets: [.executableTarget(name: \"T\", path: \"Sources\")])\n"
        )
        try FileManager.default.createDirectory(at: dir.appending(path: "Sources"), withIntermediateDirectories: true)
        try write(
            "Sources/main.swift", "struct Box { var width = 1 }\nlet b = Box()\nprint(b.width)\nlet n: Int = \"no\"\n")
        let e = open("Sources/main.swift")
        let i = try serve("sourcekit-lsp")
        XCTAssertTrue(spin(60) { i.counts.errors == 1 })
        e.reveal(.init(location: e.document.text.length, length: 0))
        type(e.textView, "b.")
        XCTAssertTrue(spin(30) { e.assist.completion.shown.contains { $0.label == "width" } })
    }
    /// Puts a script where Pluto installs a helper.
    func standIn(_ id: String, _ script: String) throws {
        let f = Toolbox.folder.appending(path: id)
        try FileManager.default.createDirectory(at: f.appending(path: "v-1"), withIntermediateDirectories: true)
        let p = f.appending(path: "v-1/\(id)").path
        try ("#!/bin/sh\n" + script).write(toFile: p, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: p)
        try #"{"version":"1","folder":"v-1"}"#.write(
            to: f.appending(path: "installed.json"), atomically: true, encoding: .utf8)
    }
    /// Programs a server does more with are offered with it, and it starts again once they are there.
    func testHelpers() throws {
        let i = w.intelligence!
        let box = Toolbox.shared
        let k = ServerKind.named("bash-language-server")!
        let all = ["bash-language-server", "shellcheck", "shfmt"]
        defer {
            for id in all { try? FileManager.default.removeItem(at: Toolbox.folder.appending(path: id)) }
            State.shared.trust(dir, false)
            box.usePath(Self.shellPath)
        }
        try write("a.sh", "echo a\n")
        let d = open("a.sh").document
        box.usePath("/nowhere")
        i.trust(true)
        XCTAssertEqual(i.offer(d), .install(all))
        // Without the server they are of no use.
        State.shared.decline(["bash-language-server"])
        defer { all.forEach(State.shared.accept) }
        XCTAssertNil(i.offer(d))
        State.shared.accept("bash-language-server")
        // A server from PATH that writes down the PATH it was given. Its own output stays open, or it would count as crashed.
        let bin = dir.appending(path: "bin")
        let seen = dir.appending(path: "seen").path
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let server = bin.appending(path: "bash-language-server").path
        try "#!/bin/sh\necho \"$PATH\" >> '\(seen)'\n/bin/cat > /dev/null\n".write(
            toFile: server, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server)
        func starts() -> [String] {
            ((try? String(contentsOfFile: seen, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        box.usePath(bin.path + ":/usr/bin:/bin")
        XCTAssertTrue(spin(10) { starts().count == 1 })
        XCTAssertEqual(i.offer(d), .install(["shellcheck", "shfmt"]))
        XCTAssertEqual(box.path(for: k), bin.path + ":/usr/bin:/bin")
        try standIn("shfmt", "cat\n")
        box.settingsChanged()
        XCTAssertTrue(spin(10) { starts().count == 2 }, "it starts again to find it")
        XCTAssertTrue(starts()[1].hasSuffix("/servers/shfmt/v-1"), starts()[1])
        XCTAssertTrue(starts()[1].hasPrefix(bin.path + ":"), "the user's own programs come first")
        XCTAssertEqual(i.offer(d), .install(["shellcheck"]))
        box.settingsChanged()
        _ = spin(1.5) { false }
        XCTAssertEqual(starts().count, 2, "and only then")
        State.shared.decline(["shellcheck"])
        XCTAssertNil(i.offer(d))
    }
    func testOffers() throws {
        let i = w.intelligence!
        try write("a.py", "x = 1\n")
        try write("b.go", "package p\n")
        let p = open("a.py").document
        Toolbox.shared.usePath("/nowhere")
        XCTAssertNil(i.offer(p), "nothing before trust")
        i.trust(true)
        XCTAssertEqual(i.offer(p), .install(["ty", "ruff"]))
        State.shared.decline(["ty"])
        XCTAssertEqual(i.offer(p), .install(["ruff"]))
        XCTAssertEqual(
            i.offer(open("b.go").document), .advice("Install Go from go.dev to get completion and errors here."))
        XCTAssertNil(i.offer(open("src/main.rs").document).flatMap { if case .install = $0 { $0 } else { nil } })
        XCTAssertNil(ProjectWindow(root: nil).intelligence)
    }
    /// Stands in for rust-analyzer. It answers the first rename for text that changed meanwhile and gives up on the second.
    static let slowRenamer = #"""
        #!/usr/bin/python3
        import sys, json
        texts = {}; renames = 0; late = None
        def send(m): b = json.dumps({"jsonrpc": "2.0", **m}).encode(); sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); sys.stdout.buffer.flush()
        def answer(i, u, name):
            t = texts[u].split("\n"); e = [{"range": {"start": {"line": n, "character": l.index("double")}, "end": {"line": n, "character": l.index("double") + 6}}, "newText": name} for n, l in enumerate(t) if "double" in l]
            return {"id": i, "result": {"changes": {u: e}}}
        while True:
            n = 0
            while (l := sys.stdin.buffer.readline().strip()):
                if l.lower().startswith(b"content-length"): n = int(l.split(b":")[1])
            if not n: break
            m = json.loads(sys.stdin.buffer.read(n)); k = m.get("method"); p = m.get("params", {})
            if k == "initialize": send({"id": m["id"], "result": {"capabilities": {"textDocumentSync": 1, "renameProvider": True}}})
            elif k == "textDocument/didOpen": texts[p["textDocument"]["uri"]] = p["textDocument"]["text"]
            elif k == "textDocument/didChange":
                texts[p["textDocument"]["uri"]] = p["contentChanges"][-1]["text"]
                if late: send(late); late = None
            elif k == "textDocument/rename":
                renames += 1; u = p["textDocument"]["uri"]; at = p["position"]
                if not texts[u].split("\n")[at["line"]][at["character"]:].startswith("ouble"): send({"id": m["id"], "result": None})
                elif renames == 1: late = answer(m["id"], u, p["newName"])
                elif renames == 2: send({"id": m["id"], "error": {"code": -32801, "message": "content modified"}})
                else: send(answer(m["id"], u, p["newName"]))
            elif "id" in m and k: send({"id": m["id"], "result": None})
        """#
    func testRenamingWhileTheTextChanges() throws {
        try program("rust-analyzer", Self.slowRenamer)
        try write("a.rs", "fn double() {}\nfn main() {\ndouble();\n}\n")
        Toolbox.shared.usePath(dir.appending(path: "bin").path + ":/usr/bin:/bin")
        let e = open("a.rs")
        w.intelligence!.trust(true)
        defer { State.shared.trust(dir, false) }
        XCTAssertTrue(spin(10) { self.w.intelligence!.servers["rust-analyzer"]?.phase == .ready })
        put(e, "double();", 1)
        w.rename(nil)
        XCTAssertTrue(spin(5) { e.textView.subviews.contains { $0 is NSTextField } })
        // Formatting that arrives while the name is typed, and again while the server works.
        e.document.apply([(e.document.text.range(of: "double();"), "  double();")])
        e.assist.commitRename("twice")
        e.document.apply([(e.document.text.range(of: "  double();"), "    double();")])
        XCTAssertTrue(spin(10) { e.document.text.contains("twice") }, e.textView.string)
        XCTAssertEqual(e.textView.string, "fn twice() {}\nfn main() {\n    twice();\n}\n")
        XCTAssertEqual(disk("a.rs"), e.textView.string)
    }
}
