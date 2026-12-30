import AppKit
import Testing

@testable import PlutoApp

extension AppTests {
    @Test func testTyping() throws {
        var v = try rust("fn a() |")
        type(v, "{\nlet x = f(1")
        #expect(shown(v) == "fn a() {\n    let x = f(1|)\n}")
        type(v, ");")
        #expect(shown(v) == "fn a() {\n    let x = f(1);|\n}")
        v = try rust("a|\nb|\n", "b.rs")
        type(v, "(x")
        #expect(shown(v) == "a(x|)\nb(x|)\n")
        v._undoManager?.undo()
        #expect(!v.string.contains("x"))
        v = try rust("(|)", "c.rs")
        v.deleteBackward(nil)
        #expect(shown(v) == "|")
        v = try rust("a\n    b\n        |x", "d.rs")
        v.deleteBackward(nil)
        #expect(shown(v) == "a\n    b\n    |x")
        v = try rust("// hi|", "e.rs")
        type(v, "\n")
        #expect(shown(v) == "// hi\n// |")
        v = try rust("- one|", "f.md")
        type(v, "\ntwo\n\n")
        #expect(shown(v) == "- one\n- two\n|")
        v = try rust("fn a() {\n    x\n    |\n}", "g.rs")
        type(v, "}")
        #expect(shown(v) == "fn a() {\n    x\n}|\n}")
        v = try rust("|abc", "h.rs")
        v.selectionManager.setSelectedRange(.init(location: 0, length: 3))
        type(v, "\"")
        #expect(v.string == "\"abc\"")
    }
    @Test func testLineCommands() throws {
        var v = try rust("a\n|b\nc")
        v.moveLinesUp(nil)
        #expect(shown(v) == "|b\na\nc")
        v.moveLinesDown(nil)
        v.moveLinesDown(nil)
        #expect(shown(v) == "a\nc\n|b")
        v.duplicateLines(nil)
        #expect(shown(v) == "a\nc\nb\n|b")
        v.deleteLines(nil)
        #expect(v.string == "a\nc\nb")
        v = try rust("    a|\n    b|", "b.rs")
        v.toggleComment(nil)
        #expect(v.string == "    // a\n    // b")
        v.toggleComment(nil)
        #expect(v.string == "    a\n    b")
        v.indentLines(nil)
        #expect(v.string == "        a\n        b")
        v.outdentLines(nil)
        v.outdentLines(nil)
        #expect(v.string == "a\nb")
        v = try rust("a|\n    b", "c.rs")
        v.joinLines(nil)
        #expect(shown(v) == "a| b")
        v.newlineAbove(nil)
        #expect(shown(v) == "|\na b")
        v.newlineBelow(nil)
        #expect(shown(v) == "\n|\na b")
    }
    @Test func testCursors() throws {
        let v = try rust("fo|o food foo\nfoo")
        v.selectNextOccurrence(nil)
        v.selectNextOccurrence(nil)
        v.selectNextOccurrence(nil)
        #expect(v.selectionManager.textSelections.map(\.range.location) == [0, 9, 13])
        type(v, "x")
        #expect(v.string == "x food x\nx")
        let u = try rust("fo|o food foo\nfoo", "u.rs")
        u.selectAllOccurrences(nil)
        #expect(u.selectionManager.textSelections.count == 3)
        let c = try rust("a|b\ncd\nef", "c.rs")
        c.addCursorBelow(nil)
        c.addCursorBelow(nil)
        type(c, "-")
        #expect(c.string == "a-b\nc-d\ne-f")
    }
    @Test func testClipboard() throws {
        let p = Self.clipboard
        let before = p.string(forType: .string)
        defer {
            p.clearContents()
            if let before { p.setString(before, forType: .string) }
        }
        let v = try rust("on|e\ntwo")
        v.copy(self)
        v.paste(self)
        #expect(v.string == "one\none\ntwo")
        let m = try rust("|a |b", "m.rs")
        m.selectionManager.setSelectedRanges([.init(location: 0, length: 1), .init(location: 2, length: 1)])
        m.copy(self)
        m.selectionManager.setSelectedRanges([.init(location: 1, length: 0), .init(location: 3, length: 0)])
        m.paste(self)
        #expect(m.string == "aa bb")
    }
    @Test func testFolding() throws {
        let v = open("src/main.rs").textView
        let before = v.layoutManager.estimatedHeight()
        v.toggleFold(line: 0)
        #expect(v.isFolded(0))
        #expect(v.layoutManager.estimatedHeight() < before - 30)
        v.toggleFold(line: 0)
        #expect(abs(v.layoutManager.estimatedHeight() - before) <= 1)
        v.foldAll(nil)
        #expect(v.isFolded(5))
        v.unfoldAll(nil)
        #expect(!v.isFolded(5))
    }
    @Test func testTwoViewsOfOneFile() throws {
        let a = open("src/main.rs")
        let other = w.split(w.activePane, .maxXEdge)
        let b = other.open(dir.appending(path: "src/main.rs"), keep: true)!.editor!
        #expect(a.document === b.document)
        let start = b.textView.string
        b.textView.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        type(b.textView, "// top\n")
        a.textView.selectionManager.setSelectedRange(.init(location: a.document.storage.length, length: 0))
        type(a.textView, "// end")
        #expect(a.textView.string == "// top\n// " + start + "// end")
        #expect(a.textView.layoutManager.lineCount == b.textView.layoutManager.lineCount)
        while b.document.undo.canUndo { b.textView.tryToPerform(NSSelectorFromString("undo:"), with: nil) }
        #expect(a.textView.string == start)
        #expect(b.textView.layoutManager.lineCount == a.document.lines.count)
        #expect(a.textView.layoutManager.lineCount == a.document.lines.count)
    }
    @Test func testClosingRightAfterTyping() throws {
        for _ in 0..<5 {
            let n = ProjectWindow(root: dir)
            let e = n.activePane.open(dir.appending(path: "notes.md"), keep: true)!.editor!
            e.reveal(line: 0)
            n.showFind(nil)
            type(e.textView, "a")
            n.searchProject(nil)
            let s = n.activePane.tab!.view as! SearchView
            s.field.stringValue = "add"
            s.search()
            n.autosave(n.activePane.tabs[0])
            n.window?.close()
        }
        _ = spin(1.5) { false }
    }
    /// Slow parses move to the background, and must end up the same as parsing afresh.
    @Test func testColoursAfterFastTyping() throws {
        let v = try rust((0..<3000).map { "fn f\($0)(a: i32) -> i32 { let b = a + \($0); b }\n" }.joined(), "big.rs")
        let e = w.activePane.editor!
        let d = e.document
        v.selectionManager.setSelectedRanges((0..<40).map { .init(location: d.lines.start($0 * 50), length: 0) })
        type(v, "/* x */ struct A; ")
        #expect(
            spin(3) {
                let s = Syntax(d.language!)!
                s.parse(d.text)
                let r = NSRange(location: 0, length: 4000)
                return d.tree!.colours(in: r, of: d.text, lines: d.lines).map(\.0)
                    == s.colours(in: r, of: d.text, lines: d.lines).map(\.0)
            })
    }
    @Test func testMarks() {
        var m = Marks([
            (NSRange(location: 2, length: 3), "a"), (NSRange(location: 8, length: 2), "b"),
            (NSRange(location: 12, length: 0), "c"),
        ])
        m.edit(.init(location: 8, length: 0), "xx")
        m.edit(.init(location: 0, length: 1), "")
        #expect(
            m.list().map(\.range) == [
                .init(location: 1, length: 3), .init(location: 9, length: 2), .init(location: 13, length: 0),
            ])
        m.edit(.init(location: 4, length: 0), "n")
        #expect(m.list()[0].range.length == 4)
        m.edit(.init(location: 5, length: 0), " ")
        #expect(m.list()[0].range.length == 4)
        m.edit(.init(location: 0, length: 6), "")
        #expect(m.list().map(\.value) == ["b", "c"])
    }
    @Test func testSmallestChanges() {
        func apply(_ a: String, _ b: String) -> (String, Int) {
            let e = Intelligence.changes(from: a as NSString, to: b as NSString)
            let s = NSMutableString(string: a)
            for x in e.reversed() { s.replaceCharacters(in: x.range, with: x.string) }
            return (s as String, e.reduce(0) { $0 + $1.range.length + $1.string.utf16.count })
        }
        for (a, b, n) in [
            ("a\n  b\nc\n", "a\n    b\nc\n", 2), ("x\ny\n", "x\ny\nz\n", 2), ("a\nb\nc", "a\nc", 2),
            ("é😀x\n", "é😁x\n", 4), ("", "a\n", 2), ("a", "", 1),
            ("a\0b\nc\nd\n", "a\0b\nC\nd\n", 2),
        ] {
            let r = apply(a, b)
            #expect(r.0 == b)
            #expect(r.1 <= n, "\(a) → \(b)")
        }
    }
    @Test func testSpots() throws {
        try write("a.txt", "one two(one)\n")
        let d = open("a.txt").document
        func after(_ r: NSRange, _ s: String) -> Int? {
            d.apply([(.init(location: 0, length: d.text.length), "one two(one)\n")])
            let x = Spot(d, 5, in: .init(location: 4, length: 3))
            d.apply([(r, s)])
            return x.offset
        }
        #expect(after(.init(location: 4, length: 0), "  ") == 7, "right before it")
        #expect(after(.init(location: 0, length: 4), "") == 1)
        #expect(after(.init(location: 7, length: 1), " (") == 5, "right after it")
        #expect(after(.init(location: 0, length: 12), " one  two( one )") == 7, "the whole line")
        #expect(after(.init(location: 0, length: 12), "two two") == nil, "either could be it")
        #expect(after(.init(location: 5, length: 1), "x") == nil, "it changed itself")
    }
}
