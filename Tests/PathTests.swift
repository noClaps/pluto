import AppKit
import XCTest

@testable import PlutoApp

extension AppTests {
    private func labels(_ v: CodeTextView) -> [String] { v.editor!.assist.completion.shown.map(\.label) }
    private func tree() throws {
        for p in ["src/deep/a.txt", "src/b c.md", "src/.hidden", "top-one.sh", "top_two.sh"] {
            try FileManager.default.createDirectory(
                at: dir.appending(path: p).deletingLastPathComponent(), withIntermediateDirectories: true)
            try write(p, "x\n")
        }
    }
    func testTypedPaths() {
        for (s, folder, name) in [
            ("./", "./", ""), ("a ../", "../", ""), ("from \"./src/ma", "./src/", "ma"), ("(../../x/.e", "../../x/", ".e"),
            ("=./a-b", "./", "a-b"),
        ] {
            let p = TypedPath(endOf: s)
            XCTAssertEqual(p?.folder, folder, s)
            XCTAssertEqual(p?.name, name, s)
        }
        for s in ["", ".", "..", "a/b", "a./", ".../", "/../", "~/../", "${x}/../", "./a b", "./a\"", "./a)"] {
            XCTAssertNil(TypedPath(endOf: s), s)
        }
    }
    func testFilePaths() throws {
        try tree()
        // Folders come first, and choosing one goes on inside it.
        let v = try rust("run |", "src/x.sh")
        type(v, ".")
        XCTAssertFalse(v.editor!.assist.completion.isOpen)
        type(v, "/")
        XCTAssertEqual(labels(v), ["deep/", ".hidden", "b c.md", "main.rs", "other.rs", "x.sh"])
        type(v, "de")
        XCTAssertEqual(labels(v), ["deep/"])
        key(v, tab)
        XCTAssertEqual(shown(v), "run ./deep/|")
        XCTAssertEqual(labels(v), ["a.txt"])
        key(v, enter)
        XCTAssertEqual(shown(v), "run ./deep/a.txt|")
        XCTAssertFalse(v.editor!.assist.completion.isOpen)
        // Upwards, with a hyphen in the name and in a string.
        let u = try rust("x = \"|\"", "src/y.sh")
        type(u, "../top-")
        XCTAssertEqual(labels(u), ["top-one.sh"])
        key(u, tab)
        XCTAssertEqual(shown(u), "x = \"../top-one.sh|\"")
        // Hidden files, and nothing where there is no such folder or no path.
        let h = try rust("|", "src/z.txt")
        type(h, "./.h")
        XCTAssertEqual(labels(h), [".hidden"])
        type(h, "x")
        XCTAssertEqual(labels(h), [])
        for s in [" ./none/", " and/"] {
            type(h, s)
            XCTAssertFalse(h.editor!.assist.completion.isOpen, s)
        }
        // Addresses in Markdown have no spaces.
        let m = try rust("[a](|)", "src/m.md")
        type(m, "./b")
        XCTAssertEqual(labels(m), ["b c.md"])
        key(m, tab)
        XCTAssertEqual(shown(m), "[a](./b%20c.md|)")
        let f = try rust("$a|$", "src/n.md")
        type(f, " ./")
        XCTAssertFalse(f.editor!.assist.completion.isOpen, "in a formula it is a fraction")
    }
    /// Stands in for rust-analyzer, and counts how often it is asked.
    private static let completer = #"""
        #!/usr/bin/python3
        import sys, json
        log = open(sys.argv[0] + ".log", "a", buffering=1); text = ""
        def send(m): b = json.dumps({"jsonrpc": "2.0", **m}).encode(); sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); sys.stdout.buffer.flush()
        while True:
            n = 0
            while (l := sys.stdin.buffer.readline().strip()):
                if l.lower().startswith(b"content-length"): n = int(l.split(b":")[1])
            if not n: break
            m = json.loads(sys.stdin.buffer.read(n)); k = m.get("method"); p = m.get("params", {})
            if k == "initialize": send({"id": m["id"], "result": {"capabilities": {"textDocumentSync": 1, "completionProvider": {"triggerCharacters": TRIGGERS}}}})
            elif k == "textDocument/didOpen": text = p["textDocument"]["text"]
            elif k == "textDocument/didChange": text = p["contentChanges"][-1]["text"]
            elif k == "textDocument/completion":
                log.write("asked\n"); send({"id": m["id"], "result": [{"label": "own.rs"}] if "own" in text else [] if TRIGGERS else [{"label": "everything"}]})
            elif "id" in m and k: send({"id": m["id"], "result": None})
        """#
    func testFilePathsWithServers() throws {
        try tree()
        defer { State.shared.trust(dir, false) }
        for (triggers, asks) in [("[\"/\"]", true), ("[]", false)] {
            w.intelligence!.trust(false)
            try program("rust-analyzer", Self.completer.replacingOccurrences(of: "TRIGGERS", with: triggers))
            Toolbox.shared.usePath(dir.appending(path: "bin").path + ":/usr/bin:/bin")
            let v = try rust("|\n", "src/\(asks).rs")
            w.intelligence!.trust(true)
            XCTAssertTrue(spin(10) { self.w.intelligence!.servers["rust-analyzer"]?.phase == .ready })
            type(v, "\"../")
            XCTAssertTrue(spin(5) { self.labels(v).contains("top-one.sh") }, triggers)
            XCTAssertFalse(labels(v).contains("everything"))
            let log = try? String(contentsOf: dir.appending(path: "bin/rust-analyzer.log"), encoding: .utf8)
            if asks { XCTAssertNotNil(log) }
            key(v, #selector(NSResponder.cancelOperation(_:)))
            // What the server offers comes instead of the files.
            guard asks else { continue }
            v.insertText("own ./", replacementRange: v.selectedRange())
            v.editor!.assist.complete(trigger: "/")
            XCTAssertTrue(spin(5) { self.labels(v) == ["own.rs"] }, "\(labels(v))")
        }
    }
}
