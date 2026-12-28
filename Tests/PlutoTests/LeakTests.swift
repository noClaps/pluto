import AppKit
import XCTest

@testable import CodeEditTextView
@testable import PlutoApp

/// Objects that should go away.
private final class Watched {
    private struct Entry {
        weak var object: AnyObject?
        let name: String
    }
    private var all: [Entry] = []
    var count: Int { all.count }
    var left: [String] { autoreleasepool { all.filter { $0.object != nil }.map(\.name) } }
    func add(_ objects: AnyObject?...) {
        all += objects.compactMap { $0 }.map { Entry(object: $0, name: String(describing: Swift.type(of: $0))) }
    }
    func forget(_ ids: ObjectIdentifier...) {
        all.removeAll { $0.object.map { ids.contains(.init($0)) } ?? false }
    }
    func add(_ p: PaneView) {
        add(p, p.strip)
        for t in p.tabs {
            add(t, t.view, t.document, t.document?.tree, t.excerpts)
            if let e = t.editor {
                add(e, e.textView, e.textView.layoutManager, e.textView.selectionManager, e.live, e.assist, e.changes)
            }
        }
    }
}

/// What was closed has to go away. A single forgotten reference can hold a whole window with every document in it.
extension AppTests {
    /// One tab of everything.
    private func openEverything() throws {
        let v = w!
        try write("a.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"5\"><g/></svg>\n")
        try write(
            "b.md",
            "# One *two*\n\n![](a.svg) $x^2$\n\n|a|b|\n|-|-|\n|c|<b>d</b>|\n\n- [ ] e\n\n```rust\nfn f() {}\n```\n")
        try Data([0, 1, 2, 255]).write(to: dir.appending(path: "c.bin"))
        let e = open("src/main.rs")
        type(e.textView, "ab\n")
        e.document.undo.undo()
        e.assist.complete(asked: true)
        v.showFind(nil)
        open("b.md")
        XCTAssertTrue(spin { LivePictures.shared.count == 1 })
        _ = spin(0.3) { false }
        open("a.svg")
        v.showPreviewAside(nil)
        _ = v.activePane.open(dir.appending(path: "c.bin"), keep: true)
        let s = SearchView(root: dir, query: "add")
        v.activePane.insert(Tab(s))
        XCTAssertTrue(spin { !s.isSearching })
        v.showProblems(nil)
        let below = v.split(v.activePane, .minYEdge)
        below.insert(Tab(e.document))
        v.goToFile(nil)
        v.finder.hide()
        XCTAssertGreaterThan(v.allPanes.count, 2)
    }
    private func closeEverything() {
        for p in w.allPanes.reversed() { while !p.tabs.isEmpty { p.close(p.tabs.count - 1) } }
    }
    func testClosedWindowsGoAway() throws {
        let all = Watched()
        autoreleasepool {
            w.window?.close()
            w = nil
        }
        defer { w = ProjectWindow(root: dir) }
        try autoreleasepool {
            let v = ProjectWindow(root: dir)
            w = v
            try openEverything()
            let t = try startTerminal()
            all.add(v, v.window, v.top, v.content, v.split, v.intelligence, v.sidebar, v.finder, v.terminal, t)
            v.allPanes.forEach(all.add)
            XCTAssertGreaterThan(all.count, 80)
            v.window!.close()
            w = nil
        }
        XCTAssertTrue(spin(10) { all.left.isEmpty }, "\(all.left)")
        XCTAssertTrue(autoreleasepool { Document.all.isEmpty })
        XCTAssertTrue(spin { LivePictures.shared.count == 0 }, "pictures that nothing shows")
    }
    /// The same while the window stays open.
    func testClosedTabsGoAway() throws {
        // The first pane that is ever taken out of a window stays, whatever was in it. macOS keeps that one, and no more.
        try autoreleasepool {
            try openEverything()
            closeEverything()
        }
        let all = Watched()
        try autoreleasepool {
            try openEverything()
            w.allPanes.forEach(all.add)
            closeEverything()
            XCTAssertEqual(w.allPanes.count, 1)
            all.forget(ObjectIdentifier(w.allPanes[0]), ObjectIdentifier(w.allPanes[0].strip))
            XCTAssertGreaterThan(all.count, 60)
        }
        XCTAssertTrue(spin(10) { all.left.isEmpty }, "\(all.left)")
        XCTAssertTrue(autoreleasepool { Document.all.isEmpty })
        XCTAssertTrue(spin { LivePictures.shared.count == 0 }, "pictures that nothing shows")
    }
    func testClosedTerminalsGoAway() throws {
        let all = Watched()
        try autoreleasepool {
            _ = try startTerminal()
            for _ in 0..<3 {
                w.terminal.add()
                all.add(w.terminal.current)
                _ = spin(0.2) { false }
                w.terminal.current?.onEnd()
            }
        }
        XCTAssertEqual(all.count, 3)
        XCTAssertTrue(spin { all.left.isEmpty }, "\(all.left)")
    }
}
