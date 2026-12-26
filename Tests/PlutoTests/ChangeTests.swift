import AppKit
import XCTest

@testable import CodeEditTextView
@testable import PlutoApp

extension AppTests {
    func testReverting() throws {
        try git("init", "-q")
        try git("add", ".")
        try git("commit", "-qm", "x")
        let before = "a\nb\nc\nd\ne\nf"
        for (i, now) in [
            "a\nB\nc\nd\ne\nf", "a\nb\nd\ne\nf", "b\nc\nd\ne\nf", "a\nb\nc\nd", "a\nb\nc\nd\ne\nf\ng\nh",
            "x\na\nb\nc\nd\ne\nf", "a\nb\nx\ny\nc\nd\ne\nf", "a\nX\nY\nc\nd\ne\nf", "a\nb\nc\nd\ne\nF",
        ].enumerated() {
            let f = "r\(i).txt"
            try write(f, before)
            try git("add", f)
            try git("commit", "-qm", f)
            try write(f, now)
            let e = open(f)
            XCTAssertTrue(spin { !e.hunks.isEmpty }, now)
            XCTAssertEqual(e.hunks.count, 1)
            let h = e.hunks[0]
            let line = min(h.start, e.document.lines.count - 1)
            XCTAssertEqual(e.hunk(at: line), h, now)
            let layout = e.textView.layoutManager!
            let height = layout.estimatedHeight()
            e.changes.toggle([h])
            XCTAssertEqual(
                layout.estimatedHeight(), height + CGFloat(h.oldCount) * layout.estimateLineHeight(), accuracy: 0.01, now)
            e.revert(h)
            XCTAssertEqual(e.textView.string, before, now)
            XCTAssertTrue(spin { e.hunks.isEmpty && e.changes.open.isEmpty })
            XCTAssertEqual(layout.estimatedHeight(), 6 * layout.estimateLineHeight(), accuracy: 0.01, now)
            e.document.undo.undo()
            XCTAssertEqual(e.textView.string, now)
        }
    }
    func testChangesInTheText() throws {
        try git("init", "-q")
        let before = (0..<200).map { "let line\($0) = \($0);" }
        try write("a.rs", before.joined(separator: "\n"))
        try git("add", ".")
        try git("commit", "-qm", "x")
        var now = before
        now[150] = "let line150 = 7;"
        now.removeSubrange(100..<103)
        now.insert(contentsOf: ["// new", "// lines"], at: 50)
        now[10] = "let other = 10;"
        try write("a.rs", now.joined(separator: "\n"))
        let e = open("a.rs")
        let v = e.textView
        let layout = v.layoutManager!
        let h = layout.estimateLineHeight()
        XCTAssertTrue(spin { e.hunks.count == 4 })
        func old() -> [String] {
            v.layoutSubtreeIfNeeded()
            return e.changes.views.compactMap { $0 as? NSTextView }.filter { !$0.isHidden && $0.superview === v }.map(\.string)
        }
        func y(_ line: Int) -> CGFloat { layout.rectForOffset(e.document.lines.start(line))!.minY }

        // The command opens and closes the change with the cursor, and only that.
        e.reveal(line: 10)
        let place = y(10)
        v.toggleChange(nil)
        XCTAssertEqual(e.changes.open.count, 1)
        XCTAssertEqual(old(), ["let line10 = 10;"])
        XCTAssertEqual(y(10), place + h, accuracy: 0.01)
        XCTAssertEqual(y(9), place - h, accuracy: 0.01)
        XCTAssertEqual(v.string, now.joined(separator: "\n"), "the text itself stays as it is")
        // The cursor goes along with its line. It glides there, but not while the screen is asleep.
        w.window!.makeFirstResponder(v)
        v.selectionManager.updateSelectionViews()
        XCTAssertEqual(v.selectionManager.textSelections[0].boundingRect.minY, place + h + 1, accuracy: 0.5)
        // Clicks on old lines are theirs, and the lines around them are found where they are.
        let point = NSPoint(x: 60, y: place + h / 2)
        XCTAssertTrue(v.hitTest(v.convert(point, to: v.superview)) is NSTextView)
        XCTAssertEqual(layout.textOffsetAtPoint(.init(x: 0, y: place + h * 1.5)), e.document.lines.start(10))
        // The cursor passes over them.
        v.moveUp(nil)
        XCTAssertEqual(e.document.lines.line(at: e.cursor), 9)
        v.moveDown(nil)
        XCTAssertEqual(e.document.lines.line(at: e.cursor), 10)
        v.addCursorAbove(nil)
        XCTAssertEqual(v.selectionManager.textSelections.map { e.document.lines.line(at: $0.range.location) }, [9, 10])
        e.reveal(line: 10)
        // They stay with their line while the text changes.
        e.reveal(line: 5)
        v.insertText("let more = 0;\n", replacementRange: .init(location: NSNotFound, length: 0))
        XCTAssertEqual(y(11), place + h * 2, accuracy: 0.01)
        XCTAssertTrue(spin { e.hunks.count == 5 })
        XCTAssertEqual(e.changes.open.map(\.start), [11])
        XCTAssertEqual(old(), ["let line10 = 10;"])
        // Escape closes them.
        v.cancelOperation(nil)
        XCTAssertEqual(old(), [])
        XCTAssertEqual(y(11), place + h, accuracy: 0.01)

        // All at once, with what is seen staying in place.
        e.reveal(line: 151)
        v.layoutSubtreeIfNeeded()
        let seen = y(151) - v.visibleRect.minY
        v.showAllChanges(nil)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(e.changes.open.count, 5)
        XCTAssertEqual(y(151) - v.visibleRect.minY, seen + h, accuracy: 1)
        XCTAssertEqual(layout.estimatedHeight(), CGFloat(200 + 5) * h, accuracy: 0.01)
        // Through all of them, and around.
        var stops: [Int] = []
        for _ in 0..<6 {
            v.nextChange(nil)
            stops.append(e.document.lines.line(at: e.cursor))
        }
        XCTAssertEqual(stops, [5, 11, 51, 103, 150, 5])
        v.previousChange(nil)
        XCTAssertEqual(e.document.lines.line(at: e.cursor), 150)
        v.cancelOperation(nil)
        XCTAssertEqual(layout.estimatedHeight(), 200 * h, accuracy: 0.01)
    }
    func testFoldedChanges() throws {
        try git("init", "-q")
        try write("f.rs", "fn a() {\n    one();\n    two();\n    three();\n}\nfn b() {}\n")
        try git("add", ".")
        try git("commit", "-qm", "x")
        try write("f.rs", "fn a() {\n    one();\n    TWO();\n    three();\n}\nfn b() {}\n")
        let e = open("f.rs")
        let v = e.textView
        let layout = v.layoutManager!
        let h = layout.estimateLineHeight()
        XCTAssertTrue(spin { e.hunks.count == 1 })
        e.changes.open(e.hunks)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(layout.estimatedHeight(), 8 * h, accuracy: 0.01)
        v.toggleFold(line: 0)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(layout.estimatedHeight(), 3 * h, accuracy: 0.01)
        XCTAssertTrue(e.changes.views.allSatisfy { $0.isHidden })
        v.toggleFold(line: 0)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(layout.estimatedHeight(), 8 * h, accuracy: 0.01)
        // Closed while folded.
        v.toggleFold(line: 0)
        e.changes.closeAll()
        v.toggleFold(line: 0)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(layout.estimatedHeight(), 7 * h, accuracy: 0.01)
        // Opening unfolds.
        v.toggleFold(line: 0)
        e.changes.open(e.hunks)
        v.layoutSubtreeIfNeeded()
        XCTAssertFalse(v.isFolded(0))
        XCTAssertEqual(layout.estimatedHeight(), 8 * h, accuracy: 0.01)
    }
    /// The pointer can cross other names on its way to what is shown.
    func testReachingTheHover() throws {
        try write("h.rs", "one two three four\n\n\n\n\n\n")
        let e = open("h.rs")
        let v = e.textView
        v.layoutSubtreeIfNeeded()
        let j = JSON([
            "range": ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 3]], "message": "Wrong",
        ])
        e.document.problems = Marks([(.init(location: 0, length: 3), Problem(j, by: .init(server: "test")))])
        func point(_ o: Int, _ dy: CGFloat = 0) -> NSPoint {
            let r = v.layoutManager.rectForOffset(o)!
            return .init(x: r.midX, y: r.midY + dy)
        }
        e.assist.pointer(at: point(1))
        XCTAssertTrue(spin(2) { e.assist.hovered.contains("Wrong") })
        // Onto the next name, which used to hide it at once.
        e.assist.pointer(at: point(5))
        XCTAssertTrue(e.assist.hovered.contains("Wrong"))
        // Closer and closer for longer than it would stay.
        for i in 1...8 {
            _ = spin(0.1) { false }
            e.assist.pointer(at: point(5, CGFloat(i)))
        }
        XCTAssertTrue(e.assist.hovered.contains("Wrong"))
        // Away from it, and it goes.
        e.assist.pointer(at: point(5, 60))
        e.assist.pointer(at: .init(x: 500, y: 90))
        XCTAssertTrue(e.assist.hovered.contains("Wrong"))
        XCTAssertTrue(spin(2) { e.assist.hovered.isEmpty })
    }
    func testChangedWords() {
        func words(_ a: String, _ b: String) -> [[String]] {
            let d = Changes.differences(a, b)
            return [d.old.map { (a as NSString).substring(with: $0) }, d.new.map { (b as NSString).substring(with: $0) }]
        }
        XCTAssertEqual(words("let a = one(2);", "let a = two(2);"), [["one"], ["two"]])
        XCTAssertEqual(words("a b", "a b"), [[], []])
        XCTAssertEqual(words("f(a)", "f(a, b)"), [[], [", b"]])
        XCTAssertEqual(words("é1 x", "é1 y"), [["x"], ["y"]])
    }
}
