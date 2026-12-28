import AppKit
import XCTest

@testable import CodeEditTextView
@testable import PlutoApp

/// Moving the cursor with the keyboard.
extension AppTests {
    /// Each case is a text with | at its cursors, commands, and what it is afterwards. 'abc types.
    func testCursorKeys() throws {
        let long = "let abcdefghijklmnop = 1;"
        let cases = [
            // The column stays through shorter lines, also when nothing was drawn before the cursor was placed.
            ("let abcdefgh|ijk = 1;\nab\n\(long)\n", "moveDown moveDown", "let abcdefghijk = 1;\nab\nlet abcdefgh|ijklmnop = 1;\n"),
            ("\(long)\nab\nlet abcdefgh|ijk = 1;\n", "moveUp moveUp", "let abcdefgh|ijklmnop = 1;\nab\nlet abcdefghijk = 1;\n"),
            ("|\(long)\n\(long)\n", "moveRight 'xyzxyz moveDown", "lxyzxyzet abcdefghijklmnop = 1;\nlet abc|defghijklmnop = 1;\n"),
            // Not after going somewhere else.
            ("ab|\n\(long)\n", "moveDown moveToBeginningOfDocument moveDown", "ab\n|\(long)\n"),
            ("ab\nab|cd", "moveToEndOfDocument moveUp moveToBeginningOfDocument moveDown", "ab\n|abcd"),
            // From the empty last line.
            ("ab\ncd\n|", "moveUp moveUp", "|ab\ncd\n"),
            // Words end at any other character.
            ("|foo=bar+baz\n", "moveWordRight", "foo|=bar+baz\n"),
            ("|foo=bar+baz\n", "moveWordRight moveWordRight", "foo=bar|+baz\n"),
            ("foo=bar+baz|\n", "moveWordLeft", "foo=bar+|baz\n"),
            ("|a🙂b c\n", "moveWordRight", "a|🙂b c\n"),
            ("foo=bar|\n", "deleteWordBackward", "foo=|\n"),
            // The parts of names are words too, and ⇧ and ⌥⌫ stop at the same places.
            ("|fooBar baz\n", "moveWordRight", "foo|Bar baz\n"),
            ("fooBar| baz\n", "moveWordLeft", "foo|Bar baz\n"),
            ("foo|_bar\n", "moveWordRight", "foo_bar|\n"),
            ("foo_|bar\n", "moveWordLeft", "|foo_bar\n"),
            ("|fooBar\n", "moveWordRightAndModifySelection 'x", "x|Bar\n"),
            ("fooBar|\n", "deleteWordBackward", "foo|\n"),
            ("|foo_bar\n", "deleteWordForward", "|_bar\n"),
            // Cursors that meet become one.
            ("|ab\n|ab\n", "moveToBeginningOfDocument 'x", "x|ab\nab\n"),
            ("a|b|\n", "moveToEndOfDocument 'x", "ab\nx|"),
            ("a|b|c", "moveRight moveRight 'x", "abcx|"),
            ("a|b|cd\n", "moveRightAndModifySelection moveRightAndModifySelection 'x", "ax|\n"),
            ("ab|c|d\n", "moveLeftAndModifySelection moveLeftAndModifySelection moveRightAndModifySelection 'x", "ax|d\n"),
            // ⌃A and ⌃E stay in their line, ⌃F and ⌃B are the arrows.
            ("ab|\ncd\n", "moveToEndOfParagraph", "ab|\ncd\n"),
            ("ab\n|cd\n", "moveToBeginningOfParagraph", "ab\n|cd\n"),
            ("ab\nc|d", "moveToEndOfParagraph moveToEndOfParagraph", "ab\ncd|"),
            ("a|b\n", "moveForward", "ab|\n"),
            ("a|b\n", "moveBackward", "|ab\n"),
            // A Windows line break is one step.
            ("a|b\r\ncd\r\n", "moveRight moveRight", "ab\r\n|cd\r\n"),
            ("ab\r\n|cd\r\n", "moveLeft", "ab|\r\ncd\r\n"),
            ("ab|\r\ncd\r\n", "deleteForward", "ab|cd\r\n"),
            ("ab\r\n|cd\r\n", "deleteBackward", "ab|cd\r\n"),
        ]
        for (i, (text, keys, want)) in cases.enumerated() {
            let v = try rust(text, "c\(i).txt")
            w.window!.makeFirstResponder(v)
            for k in keys.split(separator: " ") {
                if k.hasPrefix("'") { type(v, String(k.dropFirst())) } else { v.doCommand(by: Selector(k + ":")) }
                _ = spin(0.02) { false }
            }
            XCTAssertEqual(shown(v), want, "\(text.debugDescription) \(keys)")
        }
    }
    /// The first and last line of a file can have several rows too.
    func testArrowsInWrappedLines() throws {
        let p = (0..<60).map { "word\($0)" }.joined(separator: " ")
        try write("w.md", p + "\n\nmid\n\n" + p)
        let v = open("w.md").textView
        w.window!.makeFirstResponder(v)
        _ = spin(0.4) { false }
        let m = v.layoutManager!
        let rows = try XCTUnwrap(m.textLineForOffset(0)).data.lineFragments.count
        XCTAssertGreaterThan(rows, 2)
        let all = 2 * rows + 3, end = v.ns.length
        for (from, to, key) in [
            (10, end, #selector(NSResponder.moveDown(_:))), (end - 10, 0, #selector(NSResponder.moveUp(_:))),
        ] {
            v.selectionManager.setSelectedRange(.init(location: from, length: 0))
            var seen = Set([m.rectForOffset(from)!.minY])
            for _ in 0..<(all - 1) {
                v.doCommand(by: key)
                seen.insert(m.rectForOffset(v.selectedRange().location)!.minY)
            }
            XCTAssertEqual(seen.count, all, "one row at a time")
            XCTAssertNotEqual(v.selectedRange().location, to)
            v.doCommand(by: key)
            XCTAssertEqual(v.selectedRange().location, to)
        }
    }
    /// What is drawn instead of its lines opens where the cursor comes from.
    func testArrowsReachEveryLine() throws {
        try write(
            "a.md",
            "a\n\n$$\n\\frac{1}{2}\n$$\n\nb\n\n|a|b|\n|-|-|\n|c|d|\n\n> q\n> r\n\n<details>\n<summary>s</summary>\n\nc\n\n</details>\n\nd")
        let v = open("a.md").textView
        w.window!.makeFirstResponder(v)
        _ = spin(0.6) { false }
        let lines = v.editor!.document.lines
        for (from, key) in [
            (0, #selector(NSResponder.moveDown(_:))), (v.ns.length, #selector(NSResponder.moveUp(_:))),
        ] {
            v.selectionManager.setSelectedRange(.init(location: from, length: 0))
            _ = spin(0.1) { false }
            var seen = [lines.line(at: from)]
            for _ in 1..<lines.count {
                v.doCommand(by: key)
                _ = spin(0.03) { false }
                seen.append(lines.line(at: v.selectedRange().location))
            }
            XCTAssertEqual(seen, from == 0 ? Array(0..<lines.count) : (0..<lines.count).reversed())
        }
    }
}
