import AppKit
import XCTest

@testable import PlutoApp

/// Popups go away once what they are about does.
extension AppTests {
    /// Stands in for rust-analyzer. It has help with a call everywhere, and takes a while to answer.
    private static let helper = #"""
        #!/usr/bin/python3
        import sys, json, time
        def send(m): b = json.dumps({"jsonrpc": "2.0", **m}).encode(); sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); sys.stdout.buffer.flush()
        while True:
            n = 0
            while (l := sys.stdin.buffer.readline().strip()):
                if l.lower().startswith(b"content-length"): n = int(l.split(b":")[1])
            if not n: break
            m = json.loads(sys.stdin.buffer.read(n)); k = m.get("method"); at = m.get("params", {}).get("position", {})
            if k == "initialize": send({"id": m["id"], "result": {"capabilities": {"textDocumentSync": 1, "hoverProvider": True, "completionProvider": {"triggerCharacters": ["."]}, "signatureHelpProvider": {"triggerCharacters": ["(", ",", "<"]}}}})
            elif k == "textDocument/signatureHelp": time.sleep(0.2); send({"id": m["id"], "result": {"signatures": [{"label": "call(config)", "parameters": [{"label": "config"}]}]}})
            elif k == "textDocument/hover": time.sleep(0.2); send({"id": m["id"], "result": {"contents": "about " + str(at["character"])}})
            elif k == "textDocument/completion": time.sleep(0.2); send({"id": m["id"], "result": [{"label": "alpha"}, {"label": "beta"}]})
            elif "id" in m and k: send({"id": m["id"], "result": None})
        """#
    private func helped(_ s: String) throws -> EditorView {
        try program("rust-analyzer", Self.helper)
        Toolbox.shared.usePath(dir.appending(path: "bin").path + ":/usr/bin:/bin")
        let v = try rust(s)
        w.intelligence!.trust(true)
        XCTAssertTrue(spin(10) { self.w.intelligence!.servers["rust-analyzer"]?.phase == .ready })
        w.window!.makeFirstResponder(v)
        v.layoutSubtreeIfNeeded()
        return v.editor!
    }
    private func untrust() { State.shared.trust(dir, false) }
    private func signature(_ e: EditorView, _ line: UInt = #line) {
        XCTAssertTrue(spin(5) { !e.assist.signatureShown.isEmpty }, "help with the call", line: line)
    }
    private func names(_ e: EditorView, _ line: UInt = #line) {
        XCTAssertTrue(spin(5) { e.assist.completion.isOpen }, "completion", line: line)
    }
    private func point(_ e: EditorView, _ o: Int) -> NSPoint {
        let r = e.textView.layoutManager.rectForOffset(o)!
        return .init(x: r.midX + 1, y: r.midY)
    }
    private static let escape = #selector(NSResponder.cancelOperation(_:))

    func testSignatureLeavesInsideOfArguments() throws {
        defer { untrust() }
        let e = try helped("fn a() {\n    |\n}\n")
        let v = e.textView
        type(v, "call(")
        signature(e)
        // An object on the line of the call is still about the call.
        type(v, "{ a: 1,")
        _ = spin(0.5) { false }
        signature(e)
        v.insertNewline(nil)
        XCTAssertTrue(spin(1) { e.assist.signatureShown.isEmpty }, "inside of an object over several lines")
        type(v, "b: [1,")
        _ = spin(0.6) { false }
        XCTAssertEqual(e.assist.signatureShown, "", "and it doesn't come back there")
        // Another call in there has its own help, also for its type.
        type(v, "other(")
        signature(e)
        key(v, Self.escape)
        type(v, "1), Map<")
        signature(e)
    }
    func testSignatureOverSeveralLines() throws {
        defer { untrust() }
        let e = try helped("fn a() {\n    |\n}\n")
        type(e.textView, "call(")
        signature(e)
        e.textView.insertNewline(nil)
        type(e.textView, "\"(]{\",")
        _ = spin(0.6) { false }
        signature(e)
    }
    func testPopupsLeaveWithTheFocus() throws {
        defer { untrust() }
        let e = try helped("fn a() {\n    |\n}\n")
        let v = e.textView
        type(v, "call(")
        signature(e)
        type(v, "a")
        names(e)
        w.window!.makeFirstResponder(nil)
        XCTAssertEqual(e.assist.signatureShown, "")
        XCTAssertFalse(e.assist.completion.isOpen)
        // Nor do answers that come only then bring anything back.
        w.window!.makeFirstResponder(v)
        type(v, ",")
        e.assist.complete(asked: true)
        w.window!.makeFirstResponder(nil)
        _ = spin(0.8) { false }
        XCTAssertEqual(e.assist.signatureShown, "")
        XCTAssertFalse(e.assist.completion.isOpen)
        // To another window or app, wherever the keyboard was.
        e.assist.pointer(at: point(e, 0))
        XCTAssertTrue(spin(3) { !e.assist.hovered.isEmpty })
        v.link = .init(location: 0, length: 2)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: w.window)
        XCTAssertEqual(e.assist.hovered, "")
        XCTAssertNil(v.link, "⌘ is let go of elsewhere, after ⌘Tab")
    }
    func testEscapeAlsoStopsWhatIsOnItsWay() throws {
        defer { untrust() }
        let e = try helped("fn a() {\n    |\n}\n")
        type(e.textView, "call(")
        signature(e)
        type(e.textView, "a")
        key(e.textView, Self.escape)
        key(e.textView, Self.escape)
        _ = spin(0.8) { false }
        XCTAssertEqual(e.assist.signatureShown, "")
        XCTAssertFalse(e.assist.completion.isOpen)
    }
    func testPopupsFollowTheText() throws {
        defer { untrust() }
        let e = try helped("fn a() {\n\n\n\n\n\n\n\n\n\n    |\n}\n" + String(repeating: "\n", count: 200))
        w.window!.setContentSize(.init(width: 900, height: 600))
        w.window!.layoutIfNeeded()
        let v = e.textView
        type(v, "call(")
        signature(e)
        type(v, "a")
        names(e)
        func panels() -> [NSRect] {
            (w.window!.childWindows ?? []).filter(\.isVisible).map(\.frame).sorted { $0.minY < $1.minY }
        }
        let clip = e.scroll.contentView
        let before = panels(), top = clip.bounds.minY
        XCTAssertEqual(before.count, 2)
        clip.scroll(to: .init(x: 0, y: top + 40))
        XCTAssertTrue(spin(1) { zip(panels(), before).allSatisfy { abs($0.minY - $1.minY - 40) < 1 } }, "\(panels())")
        XCTAssertEqual(panels().count, 2)
        clip.scroll(to: .init(x: 0, y: top + 1500))
        XCTAssertTrue(spin(1) { panels().isEmpty }, "out of sight: \(panels())")
    }
    func testHoverIsAboutWhatThePointerIsOn() throws {
        defer { untrust() }
        let e = try helped("one two three\n\n\n\n\nfour|\n")
        func quiet(_ line: UInt = #line) {
            _ = spin(0.8) { false }
            XCTAssertEqual(e.assist.hovered, "", line: line)
        }
        // Gone again before the server answered.
        e.assist.pointer(at: point(e, 1))
        _ = spin(0.35) { false }
        e.assist.pointer(at: .init(x: 500, y: 90))
        quiet()
        // The keyboard moved on.
        e.assist.pointer(at: point(e, 5))
        XCTAssertTrue(spin(3) { !e.assist.hovered.isEmpty })
        key(e.textView, #selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(e.assist.hovered, "")
        e.assist.pointerLeft()
        // Scrolled away from under the pointer.
        e.assist.pointer(at: point(e, 5))
        XCTAssertTrue(spin(3) { !e.assist.hovered.isEmpty })
        e.scroll.contentView.scroll(to: .init(x: 0, y: e.scroll.contentView.bounds.minY + 60))
        XCTAssertTrue(spin(1.5) { e.assist.hovered.isEmpty })
    }
    func testCompletionLeavesWithItsWord() throws {
        defer { untrust() }
        let e = try helped("fn a() {\n    |\n}\n")
        let v = e.textView
        type(v, "a")
        names(e)
        key(v, #selector(NSResponder.deleteBackward(_:)))
        XCTAssertFalse(e.assist.completion.isOpen, "nothing is typed any more")
        type(v, "x.")
        names(e)
        type(v, "a")
        key(v, #selector(NSResponder.deleteBackward(_:)))
        names(e)
        // A snippet taking its place.
        e.assist.expand(Snippet("alph$1 $0"), [.init(location: e.cursor, length: 0)])
        XCTAssertFalse(e.assist.completion.isOpen)
    }
    func testNoPopupsOfClosedWindows() throws {
        defer { untrust() }
        let e = try helped("fn a() {\n    |\n}\n")
        type(e.textView, "call(")
        signature(e)
        type(e.textView, ",")
        let closed = w.window!
        closed.close()
        _ = spin(0.8) { false }
        XCTAssertEqual(e.assist.signatureShown, "")
        XCTAssertTrue((closed.childWindows ?? []).filter(\.isVisible).isEmpty)
    }
    func testMathPreviewIsOfThisFormula() throws {
        let e = try rust("$x^2$ and $\\frac{$|\n", "m.md").editor!
        let v = e.textView
        w.window!.makeFirstResponder(v)
        v.selectionManager.setSelectedRange(.init(location: 2, length: 0))
        XCTAssertTrue(spin(15) { MathPreview.shared.isShown })
        w.window!.makeFirstResponder(nil)
        XCTAssertFalse(MathPreview.shared.isShown)
        w.window!.makeFirstResponder(v)
        XCTAssertTrue(spin(2) { MathPreview.shared.isShown }, "and it comes back")
        v.selectionManager.setSelectedRange(.init(location: 14, length: 0))
        XCTAssertFalse(MathPreview.shared.isShown, "not the one from before, when this can't be drawn")
    }
}
