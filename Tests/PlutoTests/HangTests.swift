import AppKit
import XCTest

@testable import CodeEditTextView
@testable import PlutoApp

/// Ends the tests with a message when the main thread is stuck, since a test that hangs would never fail.
private enum Watch {
    private static let lock = NSLock()
    private static var doing: (what: String, until: Date)?
    private static let dog: Void = Thread.detachNewThread {
        while true {
            usleep(200_000)
            if let d = lock.withLock({ doing }), Date() > d.until { fatalError("Stuck: \(d.what)") }
        }
    }
    static func set(_ what: String?) {
        _ = dog
        lock.withLock { doing = what.map { ($0, Date() + 120) } }
    }
}

/// Each of these once stopped the app for seconds or for good.
extension AppTests {
    /// Does something that must not hold up the main thread. The limits are far above what it takes, as tests are not optimized and
    /// GitHub's machines are slow, but far below what it took before.
    private func quickly(
        _ what: String, _ limit: Double = 2.5, line: UInt = #line, _ work: () throws -> Void
    ) rethrows {
        Watch.set(what)
        defer { Watch.set(nil) }
        let start = Date()
        try work()
        let took = Date().timeIntervalSince(start)
        XCTAssertLessThan(
            took, ProcessInfo.processInfo.environment["CI"] == nil ? limit : 4 * limit, what, line: line)
    }
    /// Work waits as briefly as in the app. Other tests wait until it is done.
    private func asInTheApp() { Document.patience = 0.006 }
    private func later(_ t: Double) { _ = spin(t) { false } }

    /// Ghostty reports a click while it holds a lock that taking the focus away from the terminal needs too.
    func testClickingAPathInTheTerminal() throws {
        let t = try startTerminal()
        run(t, "clear; echo \(dir.path)/src/other.rs")
        XCTAssertTrue(spin { t.read().contains("src/other.rs\n") })
        later(0.5)
        func mouse(_ k: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: k, location: t.convert(p, to: nil), modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: t.window!.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func isOpen() -> Bool { w.activePane.tab?.name == "other.rs" }
        for y in stride(from: 8.0, to: 80, by: 8) where !isOpen() {
            let p = NSPoint(x: 60, y: t.bounds.height - y)
            quickly("click a path") {
                t.mouseMoved(with: mouse(.mouseMoved, p))
                t.mouseDown(with: mouse(.leftMouseDown, p))
                t.mouseUp(with: mouse(.leftMouseUp, p))
            }
            _ = spin(0.3, until: isOpen)
        }
        XCTAssertTrue(isOpen())
        XCTAssertFalse(w.window?.firstResponder === t)
    }
    /// Reading a pipe waits until something writes to it, and some devices never end.
    func testPipesAndDevices() throws {
        for n in ["pipe", "pipe.rs", "pipe.png"] { XCTAssertEqual(mkfifo(dir.appending(path: n).path, 0o600), 0) }
        for u in ["pipe", "pipe.rs", "pipe.png"].map({ dir.appending(path: $0) }) + [URL(filePath: "/dev/zero")] {
            quickly("open \(u.path)") {
                _ = w.activePane.open(u, keep: true)
                w.windowDidBecomeKey(.init(name: NSWindow.didBecomeKeyNotification))
            }
        }
        try write("a.md", "![](pipe.png)\n\nb\n")
        quickly("a picture that is a pipe") {
            open("a.md")
            later(0.2)
        }
        // A file that becomes one while it is open.
        let e = open("src/other.rs")
        try FileManager.default.removeItem(at: e.document.url!)
        XCTAssertEqual(mkfifo(e.document.url!.path, 0o600), 0)
        quickly("a file that became a pipe") { e.document.checkDisk() }
        XCTAssertTrue(e.textView.string.contains("fn other"))
    }
    /// This expression would take years.
    func testSlowExpressions() throws {
        asInTheApp()
        let slow = "(a+)+$"
        let text = String(repeating: "a", count: 40) + "!"
        let e = try NSRegularExpression(pattern: slow)
        quickly("one match") { XCTAssertNil(e.match(in: text)) }
        quickly("all matches") { XCTAssertNil(e.matches(in: text, TimeLimit())) }
        XCTAssertEqual(try NSRegularExpression(pattern: "a").matches(in: text, TimeLimit())?.count, 40)
        quickly("globs") {
            XCTAssertFalse(
                Globs([String(repeating: "*a", count: 30) + "b"], .server).match("/" + String(repeating: "a", count: 80)))
        }
        try write("r.txt", text + "\nb\n")
        let v = open("r.txt").textView
        w.showFind(nil)
        func find(_ v: NSView) -> FindBar? { (v as? FindBar) ?? v.subviews.lazy.compactMap(find).first }
        func all<T: NSView>(_ v: NSView, _: T.Type) -> [T] { v.subviews.flatMap { ($0 as? T).map { [$0] } ?? all($0, T.self) } }
        let bar = try XCTUnwrap(find(w.window!.contentView!))
        let field = try XCTUnwrap(all(bar, NSSearchField.self).first)
        let usual = FindBar.longest
        FindBar.longest = 0.5
        defer { FindBar.longest = usual }
        func search(_ s: String) {
            field.stringValue = s
            bar.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: field))
        }
        func says(_ s: String) -> Bool { all(bar, NSTextField.self).contains { $0.stringValue == s } }
        let modes = try XCTUnwrap(all(bar, NSSegmentedControl.self).first { $0.segmentCount == SearchMode.allCases.count })
        modes.selectedSegment = try XCTUnwrap(SearchMode.allCases.firstIndex(of: .regex))
        field.stringValue = "a"
        XCTAssertTrue(modes.sendAction(modes.action, to: modes.target))
        quickly("find") { search(slow) }
        XCTAssertTrue(says("Searching…"), "\(all(bar, NSTextField.self).map(\.stringValue)) \(modes.selectedSegment)")
        XCTAssertTrue(spin(5) { says("This takes too long to find") })
        XCTAssertEqual(v.matches, [])
        // A search that is still going on is not in the way of the next.
        quickly("find again") { search(slow) }
        quickly("find something else") { search("b") }
        XCTAssertEqual(v.matches.count, 1)
        later(0.8)
        XCTAssertEqual(v.matches.count, 1, "the older search has nothing more to say")
    }
    /// Going through a tree takes longer the deeper it is, and some ways take the square of that.
    func testDeepNesting() throws {
        asInTheApp()
        let functions = String(repeating: "fn a(b: i32) -> i32 { b + 1 }\n", count: 20_000)
        for (n, s) in [
            ("a.json", String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)),
            ("b.js", "x = " + String(repeating: "(", count: 50_000) + "1"),
            ("c.rs", "fn a() {" + String(repeating: "{", count: 50_000)),
            ("d.html", String(repeating: "<div>", count: 40_000)),
            ("e.sh", String(repeating: "$(", count: 40_000)),
            // One letter in front of the first function makes a single expression of all of them, each `<` in the one after it.
            ("f.rs", "x" + functions),
        ] {
            try write(n, s)
            var e: EditorView!
            quickly("open \(n)") { e = open(n) }
            let d = e.document
            XCTAssertTrue(spin(20) { d.tree != nil && !d.isParsing }, n)
            quickly("type in \(n)") { type(e.textView, "a") }
            later(0.3)
            XCTAssertTrue(spin(20) { !d.isParsing }, n)
            let t = try XCTUnwrap(d.tree)
            for at in [1, d.text.length / 2] {
                let here = NSRange(location: at, length: 0)
                quickly("around \(at) in \(n)") {
                    _ = t.isText(at: at)
                    _ = t.node(at: at, length: 1)?.isInside(["nothing"])
                }
                quickly("larger at \(at) in \(n)") { _ = t.larger(than: here, d.text, d.lines) }
                quickly("next at \(at) in \(n)") { _ = t.sibling(of: here, next: true, d.text, d.lines) }
                quickly("draw at \(at) in \(n)") {
                    e.textView.selectionManager.setSelectedRange(here)
                    let r = e.textView.visibleRect
                    e.textView.bitmapImageRepForCachingDisplay(in: r).map { e.textView.cacheDisplay(in: r, to: $0) }
                }
            }
            quickly("close \(n)") {
                d.undo.undo()
                w.activePane.close(w.activePane.active)
            }
        }
    }
    /// The parser of Markdown's inline text can take ages, or go so deep that the usual background threads crash.
    func testHardMarkdown() throws {
        asInTheApp()
        let n = 10_000
        for (k, s) in [
            ("links", String(repeating: "[a](", count: n)), ("stars", String(repeating: "*a ", count: n)),
            ("mixed", String(repeating: "*a_ **b__ ", count: n / 3)), ("brackets", String(repeating: "[", count: n)),
            ("tags", String(repeating: "<a b=\"", count: n)), ("comments", String(repeating: "<!-- a ", count: n)),
            ("quotes", String(repeating: "> ", count: n) + "a"),
        ] {
            try write("\(k).md", s + "\n")
            var e: EditorView!
            quickly("open \(k)") { e = open("\(k).md") }
            quickly("show \(k)", 5) { later(0.5) }
            quickly("type in \(k)") { type(e.textView, "a") }
            quickly("wait for \(k)", 5) { later(0.5) }
            quickly("close \(k)") {
                e.document.undo.undo()
                w.activePane.close(w.activePane.active)
            }
        }
    }
    /// Starts, and answers nothing after that.
    private static let silent = #"""
        #!/usr/bin/python3
        import sys, json
        while True:
            n = 0
            while (l := sys.stdin.buffer.readline().strip()):
                if l.lower().startswith(b"content-length"): n = int(l.split(b":")[1])
            if not n: break
            m = json.loads(sys.stdin.buffer.read(n))
            if m.get("method") == "initialize":
                b = json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"capabilities": {}}}).encode()
                sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); sys.stdout.buffer.flush()
        """#
    /// Closing many files must not wait for a silent server once for each of them.
    func testSilentServer() throws {
        try program("rust-analyzer", Self.silent)
        Toolbox.shared.usePath(dir.appending(path: "bin").path + ":/usr/bin:/bin")
        defer {
            State.shared.trust(dir, false)
            Toolbox.shared.usePath(Self.shellPath)
        }
        open("src/main.rs")
        w.intelligence!.trust(true)
        XCTAssertTrue(spin(10) { self.w.intelligence!.servers["rust-analyzer"]?.phase == .ready })
        let s = try XCTUnwrap(w.intelligence!.servers["rust-analyzer"])
        quickly("wait for a silent server") {
            for _ in 0..<20 { XCTAssertNil(s.wait("textDocument/formatting", [:], seconds: 0.5)) }
        }
    }
}
