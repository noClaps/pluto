import XCTest
@testable import CodeEditTextView

private final class Break: TextAttachment {
    var width: CGFloat = 0
    var isSelected = false
    var endsLine: Bool { true }
    func draw(in context: CGContext, rect: NSRect) {}
}

@MainActor
class LineIndentTests: XCTestCase {
    private var scrolls: [NSScrollView] = []

    private func view(_ text: String, _ indent: LineIndent?) -> TextView {
        let view = TextView(string: text, font: .monospacedSystemFont(ofSize: 12, weight: .regular), wrapLines: true)
        if let indent {
            view.textStorage.addAttribute(.lineIndent, value: indent, range: NSRange(location: 0, length: 1))
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 1000))
        scroll.documentView = view
        scrolls.append(scroll)
        view.frame = scroll.bounds
        view.updateFrameIfNeeded()
        view.layoutManager.layoutLines(in: NSRect(x: 0, y: 0, width: 300, height: 1000))
        return view
    }

    func test_wrappedLinesStartAtTheText() throws {
        let text = "- " + String(repeating: "word ", count: 60)
        let view = view(text, LineIndent(40, prefix: 2))
        let line = try XCTUnwrap(view.layoutManager.textLineForOffset(0))
        XCTAssertGreaterThan(line.data.lineFragments.count, 1)
        let left = view.layoutManager.edgeInsets.left
        XCTAssertEqual(try XCTUnwrap(view.layoutManager.rectForOffset(2)).minX - left, 40, accuracy: 0.6)
        for fragment in line.data.lineFragments {
            XCTAssertLessThanOrEqual(fragment.data.width, view.layoutManager.wrapLinesWidth + 0.5)
            guard fragment.range.location > 0 else { continue }
            let start = fragment.range.location
            XCTAssertEqual(try XCTUnwrap(view.layoutManager.rectForOffset(start)).minX - left, 40, accuracy: 0.1)
            // Clicks before the text go to its start, and those on a letter to that letter.
            let y = line.yPos + fragment.yPos + fragment.height / 2
            XCTAssertEqual(view.layoutManager.textOffsetAtPoint(NSPoint(x: left + 3, y: y)), start)
            let third = try XCTUnwrap(view.layoutManager.rectForOffset(start + 3))
            XCTAssertEqual(view.layoutManager.textOffsetAtPoint(NSPoint(x: third.minX + 1, y: y)), start + 3)
        }
    }

    func test_trailingWrapsEarlier() throws {
        let text = String(repeating: "a", count: 300)
        let plain = view(text, nil), narrow = view(text, LineIndent(0, prefix: 0, trailing: 100))
        func widest(_ view: TextView) -> CGFloat {
            view.layoutManager.textLineForOffset(0)?.data.lineFragments.map(\.data.width).max() ?? 0
        }
        XCTAssertGreaterThan(widest(plain), widest(narrow) + 85)
    }

    func test_longLinesKeepTheirIndent() throws {
        let view = view(String(repeating: "word ", count: 20_000), LineIndent(30, prefix: 0))
        view.replaceCharacters(in: NSRange(location: 20, length: 0), with: "more ")
        view.layoutManager.layoutLines(in: NSRect(x: 0, y: 0, width: 300, height: 1000))
        let line = try XCTUnwrap(view.layoutManager.textLineForOffset(0))
        XCTAssertEqual(line.data.lineFragments.count { $0.data.indent != 30 }, 0)
    }

    func test_attachmentEndsTheLine() throws {
        let view = view("one<br>two", nil)
        view.layoutManager.attachments.add(Break(), for: NSRange(location: 3, length: 4))
        view.layoutManager.layoutLines(in: NSRect(x: 0, y: 0, width: 300, height: 1000))
        XCTAssertEqual(try XCTUnwrap(view.layoutManager.textLineForOffset(0)).data.lineFragments.map(\.range.length), [7, 3])
    }
}
