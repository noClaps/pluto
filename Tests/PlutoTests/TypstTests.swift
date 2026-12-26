import AppKit
import XCTest

@testable import PlutoApp

extension AppTests {
    /// Stands in for tinymist: its PDF has the text of the file it is asked for, and calls every `#bad` an error.
    static let fakeTinymist = #"""
        #!/usr/bin/python3
        import sys, json, base64
        if sys.argv[1:] == ["--version"]: print("tinymist\nTypst Version: 0.15.0"); sys.exit()
        log = open(sys.argv[0] + ".log", "a", buffering=1); texts = {}
        def send(m): b = json.dumps({"jsonrpc": "2.0", **m}).encode(); sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); sys.stdout.buffer.flush()
        def check(u, t): texts[u] = t; send({"method": "textDocument/publishDiagnostics", "params": {"uri": u, "diagnostics": [{"range": {"start": {"line": n, "character": 0}, "end": {"line": n, "character": 4}}, "severity": 1, "message": "unknown variable: bad"} for n, l in enumerate(t.split("\n")) if "#bad" in l]}})
        def pdf(t):
            pages = t.split("#pagebreak()"); n = len(pages); o = ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[%s]/Count %d>>" % (" ".join("%d 0 R" % (4 + 2 * i) for i in range(n)), n), "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"]
            for i, p in enumerate(pages):
                s = "BT /F 20 Tf 40 780 Td (%s) Tj ET" % " ".join(p.split()); o += ["<</Type/Page/Parent 2 0 R/MediaBox[0 0 595 842]/Resources<</Font<</F 3 0 R>>>>/Contents %d 0 R>>" % (5 + 2 * i), "<</Length %d>>stream\n%s\nendstream" % (len(s), s)]
            b = "%PDF-1.4\n"; at = []
            for i, x in enumerate(o): at.append(len(b)); b += "%d 0 obj%s endobj\n" % (i + 1, x)
            x = len(b); b += "xref\n0 %d\n0000000000 65535 f \n" % (len(o) + 1) + "".join("%010d 00000 n \n" % a for a in at) + "trailer<</Size %d/Root 1 0 R>>\nstartxref\n%d\n%%%%EOF" % (len(o) + 1, x)
            return base64.b64encode(b.encode()).decode()
        def export(i, f):
            t = next((t for u, t in texts.items() if u.endswith("/" + f.split("/")[-1])), None) or open(f).read()
            send({"id": i, "error": {"code": -32603, "message": "not available"}} if "#bad" in t else {"id": i, "result": {"data": pdf(t)}})
        while True:
            n = 0
            while (l := sys.stdin.buffer.readline().strip()):
                if l.lower().startswith(b"content-length"): n = int(l.split(b":")[1])
            if not n: break
            m = json.loads(sys.stdin.buffer.read(n)); k = m.get("method"); p = m.get("params", {})
            if k == "initialize": send({"id": m["id"], "result": {"capabilities": {"textDocumentSync": 1}}})
            elif k == "workspace/executeCommand":
                log.write(json.dumps([p["command"], p["arguments"]]) + "\n")
                if "exportPdf" in p["command"]: export(m["id"], p["arguments"][0])
                else: send({"id": m["id"], "result": None})
            elif k == "textDocument/didOpen": check(p["textDocument"]["uri"], p["textDocument"]["text"])
            elif k == "textDocument/didChange": check(p["textDocument"]["uri"], p["contentChanges"][-1]["text"])
            elif "id" in m and k: send({"id": m["id"], "result": None})
        """#
    func testTypstPreview() throws {
        try program("tinymist", Self.fakeTinymist)
        try write("paper.typ", "= Paper\n")
        try write("one.typ", "= One\n")
        Toolbox.shared.usePath(dir.appending(path: "bin").path + ":/usr/bin:/bin")
        let e = open("one.typ")
        w.showPreviewAside(nil)
        let p = try XCTUnwrap(w.allPanes.last?.preview as? TypstPreview)
        XCTAssertTrue(w.activePane.editor === e, "the code keeps the focus")
        XCTAssertEqual(p.message, "Trust this project to preview Typst.")
        w.intelligence!.trust(true)
        defer { State.shared.trust(dir, false) }
        func text() -> String { p.pdf.document?.string ?? "" }
        XCTAssertTrue(spin(10) { text().contains("One") }, text())
        XCTAssertNil(p.message)
        XCTAssertNil(p.error)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix("pdf") }, [])
        // It follows the typing without saving, and stays where it is.
        put(e, "= One", 5)
        type(e.textView, " more" + String(repeating: "\n#pagebreak()\npage", count: 8))
        XCTAssertTrue(spin { p.pdf.document?.pageCount == 9 })
        _ = spin(0.2) { false }
        XCTAssertEqual(p.pdf.scaleFactor, p.pdf.scaleFactorForSizeToFit, accuracy: 0.01, "fits the width")
        p.pdf.place = .init(x: 0, y: 1500)
        let was = p.pdf.place.y
        XCTAssertEqual(was, 1500, accuracy: 2)
        type(e.textView, " typed")
        XCTAssertTrue(spin { text().contains("typed") })
        XCTAssertEqual(p.pdf.place.y, was, accuracy: 2)
        // The text size shortcuts change only the pages.
        let size = Settings.fontSize
        let fit = p.pdf.scaleFactor
        p.fontBigger(nil)
        p.fontBigger(nil)
        XCTAssertEqual(p.pdf.scaleFactor, fit * 1.21, accuracy: 0.01)
        p.pdf.tryToPerform(#selector(AppDelegate.fontSmaller(_:)), with: nil)
        XCTAssertEqual(p.pdf.scaleFactor, fit * 1.1, accuracy: 0.01)
        type(e.textView, " zoomed")
        XCTAssertTrue(spin { text().contains("zoomed") })
        XCTAssertEqual(p.pdf.scaleFactor, fit * 1.1, accuracy: 0.01)
        p.fontReset(nil)
        XCTAssertEqual(p.pdf.scaleFactor, fit, accuracy: 0.01)
        XCTAssertEqual(Settings.fontSize, size)
        // The last good pages stay below an error.
        put(e, "= One")
        type(e.textView, "#bad\n")
        XCTAssertTrue(spin { p.error == "one.typ:1: unknown variable: bad" }, p.error ?? "none")
        _ = spin(0.3) { false }
        XCTAssertTrue(text().contains("zoomed"))
        XCTAssertFalse(p.pdf.isHidden)
        while text().isEmpty || e.document.text.contains("#bad") { e.textView.undoManager?.undo() }
        XCTAssertTrue(spin { p.error == nil })
        w.setTypstMain(dir.appending(path: "paper.typ"))
        XCTAssertTrue(
            spin {
                self.disk("bin/tinymist.log").contains("tinymist.pinMain")
                    && self.disk("bin/tinymist.log").contains("paper.typ")
            }, disk("bin/tinymist.log"))
        XCTAssertEqual(w.typstTarget?.lastPathComponent, "paper.typ")
        XCTAssertTrue(spin { text().contains("Paper") })
        w.setTypstMain(nil)
        XCTAssertEqual(w.typstTarget?.lastPathComponent, "one.typ")
    }
    /// Live Markdown shows everything itself.
    func testPreviewIsNotForMarkdown() throws {
        try write("one.typ", "= One\n")
        func can(_ s: Selector) -> Bool { w.validateMenuItem(.init(title: "", action: s, keyEquivalent: "")) }
        for n in ["notes.md", "src/main.rs"] {
            open(n)
            XCTAssertFalse(can(#selector(ProjectWindow.showPreview(_:))), n)
            XCTAssertFalse(can(#selector(ProjectWindow.showPreviewAside(_:))), n)
        }
        open("one.typ")
        XCTAssertTrue(can(#selector(ProjectWindow.showPreview(_:))))
        XCTAssertTrue(can(#selector(ProjectWindow.showPreviewAside(_:))))
        let n = w.activePane.tabs.count
        w.showPreview(nil)
        XCTAssertEqual(w.activePane.tabs.count, n + 1)
        XCTAssertEqual(w.activePane.tab?.name, "Preview one.typ")
        XCTAssertNotNil(w.activePane.preview)
        let i = w.activePane.tabs.firstIndex { $0.name == "one.typ" }!
        w.activePane.select(i)
        w.showPreview(nil)
        XCTAssertEqual(w.activePane.tabs.count, n + 1)
        w.closeTab(nil)
        XCTAssertEqual(w.activePane.tabs.count, n)
        w.reopenTab(nil)
        XCTAssertNotNil(w.activePane.preview)
    }
    /// Links stay inside the project.
    func testDocumentLinks() throws {
        let d = open("notes.md").document
        XCTAssertEqual(w.file("src/main.rs", from: d)?.lastPathComponent, "main.rs")
        XCTAssertEqual(w.file("/src/main.rs#L2", from: d)?.lastPathComponent, "main.rs")
        XCTAssertNil(w.file("../../../../etc/hosts", from: d))
        XCTAssertNil(w.file("/etc/hosts", from: d))
        XCTAssertNil(w.file("nothing.md", from: d))
    }
    func testTypstExport() throws {
        typealias X = TypstExport
        XCTAssertEqual(X.pages(" 1-3, 5,9- "), "1-3,5,9-")
        for bad in ["a", "3-1", "0", "1,,2", "-", "1-2-3"] { XCTAssertNil(X.pages(bad), bad) }
        XCTAssertEqual(X.pages(""), "")
        let m = dir.appending(path: "paper.typ")
        let pdf = dir.appending(path: "out.pdf")
        let png = dir.appending(path: "out.png")
        XCTAssertEqual(
            X.arguments(m, to: pdf, root: dir, .init(pages: "1-2", standard: "a-2b")),
            [
                "compile", "--root", dir.path, "--format", "pdf", "--pages", "1-2", "--pdf-standard", "a-2b", m.path,
                pdf.path,
            ])
        XCTAssertEqual(
            X.arguments(m, to: png, root: dir, .init(format: .png, scale: 3, standard: "a-2b")),
            ["compile", "--root", dir.path, "--format", "png", "--ppi", "216", m.path, dir.path + "/out-{p}.png"])
        let made = dir.appending(path: "made")
        let fm = FileManager.default
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        var asked: [String] = []
        func pages(_ n: [Int], _ yes: Bool = true) throws {
            for i in n { try write("made/out-\(i).png", "new \(i)") }
            try X.place(X.made(made), at: png) {
                asked = $0
                return yes
            }
        }
        try write("out.png", "old")
        try pages([1])
        XCTAssertEqual(disk("out.png"), "new 1", "one page gets the chosen name")
        XCTAssertEqual(asked, [])
        XCTAssertEqual(disk("out-1.png"), "<missing>")
        try write("out-2.png", "old")
        try pages([1, 2, 10], false)
        XCTAssertEqual(asked, ["out-2.png"])
        XCTAssertEqual(disk("out-2.png"), "old")
        XCTAssertEqual(disk("out-1.png"), "<missing>", "all or nothing")
        XCTAssertEqual(X.made(made).map(\.lastPathComponent), ["out-1.png", "out-2.png", "out-10.png"])
        try pages([])
        XCTAssertEqual(["out-1.png", "out-2.png", "out-10.png"].map(disk), ["new 1", "new 2", "new 10"])
        XCTAssertEqual(
            X.values(
                " <STD>\n    One or more\n\n    Possible values:\n    - 1.7:  PDF 1.7\n    - a-2b: PDF/A-2b\n    - ua-1: PDF/UA-1\n\n    --no-pdf-tags\n      x [possible values: 9]"
            ), ["1.7", "a-2b", "ua-1"])
        XCTAssertEqual(
            X.values(" <STD>  Standards [possible values: 1.7, 2.0, a-4f]\n  -h, --help"), ["1.7", "2.0", "a-4f"])
        XCTAssertEqual(X.version(in: "typst 0.14.2 (abc)"), "0.14.2")
        XCTAssertEqual(X.title("a-2b"), "PDF/A-2b")
        XCTAssertEqual(X.title("ua-1"), "PDF/UA-1")
        try program("typst", "#!/bin/sh\necho \"$@\"; echo oops >&2; exit 3\n")
        var got: (Int32, String)?
        X.run(dir.path + "/bin/typst", ["a b"], in: dir) { got = ($0, $1) }
        XCTAssertTrue(spin { got != nil })
        XCTAssertEqual(got?.0, 3)
        XCTAssertEqual(got?.1, "a b\noops\n")
    }
    func testTypstExportDialog() throws {
        guard Self.shots != nil else { throw XCTSkip("no folder given") }
        try program("tinymist", Self.fakeTinymist)
        try program("typst", "#!/bin/sh\necho 'typst 0.14.2 (abc)'\n")
        try write("paper.typ", "= Paper\n")
        Toolbox.shared.usePath(dir.appending(path: "bin").path)
        open("paper.typ")
        w.exportTypst(nil)
        XCTAssertTrue(spin { self.w.window!.attachedSheet != nil })
        _ = spin(2) { false }
        shoot(w.window!.attachedSheet, "p-export")
        w.window!.endSheet(w.window!.attachedSheet!, returnCode: .cancel)
    }
}
