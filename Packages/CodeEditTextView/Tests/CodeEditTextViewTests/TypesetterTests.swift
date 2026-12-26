import XCTest
@testable import CodeEditTextView

final class DemoTextAttachment: TextAttachment {
    var width: CGFloat
    var isSelected: Bool = false

    init(width: CGFloat = 100) {
        self.width = width
    }

    func draw(in context: CGContext, rect: NSRect) {
        context.saveGState()
        context.setFillColor(NSColor.red.cgColor)
        context.fill(rect)
        context.restoreGState()
    }
}

class TypesetterTests: XCTestCase {
    // NOTE: makes chars that are ~6.18 pts wide
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)]
    var typesetter: Typesetter!

    override func setUp() {
        typesetter = Typesetter()
        continueAfterFailure = false
    }

    func test_LineFeedBreak() {
        typesetter.typeset(
            NSAttributedString(string: "testline\n"),
            documentRange: NSRange(location: 0, length: 9),
            displayData: TextLine.DisplayData(
                maxWidth: .infinity,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .word
            ),
            markedRanges: nil
        )

        XCTAssertEqual(typesetter.lineFragments.count, 1, "Typesetter typeset incorrect number of lines.")

        typesetter.typeset(
            NSAttributedString(string: "testline\n"),
            documentRange: NSRange(location: 0, length: 9),
            displayData: TextLine.DisplayData(
                maxWidth: .infinity,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .character
            ),
            markedRanges: nil
        )

        XCTAssertEqual(typesetter.lineFragments.count, 1, "Typesetter typeset incorrect number of lines.")
    }

    func test_carriageReturnBreak() {
        typesetter.typeset(
            NSAttributedString(string: "testline\r"),
            documentRange: NSRange(location: 0, length: 9),
            displayData: TextLine.DisplayData(
                maxWidth: .infinity,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .word
            ),
            markedRanges: nil
        )

        XCTAssertEqual(typesetter.lineFragments.count, 1, "Typesetter typeset incorrect number of lines.")

        typesetter.typeset(
            NSAttributedString(string: "testline\r"),
            documentRange: NSRange(location: 0, length: 9),
            displayData: TextLine.DisplayData(
                maxWidth: .infinity,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .character
            ),
            markedRanges: nil
        )

        XCTAssertEqual(typesetter.lineFragments.count, 1, "Typesetter typeset incorrect number of lines.")
    }

    func test_carriageReturnLineFeedBreak() {
        typesetter.typeset(
            NSAttributedString(string: "testline\r\n"),
            documentRange: NSRange(location: 0, length: 10),
            displayData: TextLine.DisplayData(
                maxWidth: .infinity,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .word
            ),
            markedRanges: nil
        )

        XCTAssertEqual(typesetter.lineFragments.count, 1, "Typesetter typeset incorrect number of lines.")

        typesetter.typeset(
            NSAttributedString(string: "testline\r\n"),
            documentRange: NSRange(location: 0, length: 10),
            displayData: TextLine.DisplayData(
                maxWidth: .infinity,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .character
            ),
            markedRanges: nil
        )

        XCTAssertEqual(typesetter.lineFragments.count, 1, "Typesetter typeset incorrect number of lines.")
    }

    func test_wrapLinesReturnsValidFragmentRanges() throws {
        // Ensure that when wrapping, each wrapped line fragment has correct ranges.
        typesetter.typeset(
            NSAttributedString(string: String(repeating: "A", count: 1000), attributes: attributes),
            documentRange: NSRange(location: 0, length: 1000),
            displayData: TextLine.DisplayData(
                maxWidth: 150,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .character
            ),
            markedRanges: nil,
            attachments: []
        )

        let firstFragment = try XCTUnwrap(typesetter.lineFragments.first)

        for fragment in typesetter.lineFragments {
            // The end of the fragment shouldn't extend beyond the valid document range
            XCTAssertLessThanOrEqual(fragment.range.max, 1000)
            // Because we're breaking on characters, and filling each line with the same char
            // Each fragment should be as long or shorter than the first fragment.
            XCTAssertLessThanOrEqual(fragment.range.length, firstFragment.range.length)
        }
    }

    // MARK: - Attachments

    func test_layoutSingleFragmentWithAttachment() throws {
        let attachment = DemoTextAttachment()
        typesetter.typeset(
            NSAttributedString(string: "ABC"),
            documentRange: NSRange(location: 0, length: 3),
            displayData: TextLine.DisplayData(
                maxWidth: .infinity,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .character
            ),
            markedRanges: nil,
            attachments: [AnyTextAttachment(range: NSRange(location: 1, length: 1), attachment: attachment)]
        )

        XCTAssertEqual(typesetter.lineFragments.count, 1)
        let fragment = try XCTUnwrap(typesetter.lineFragments.first?.data)
        XCTAssertEqual(fragment.contents.count, 3)
        XCTAssertTrue(fragment.contents[0].isText)
        XCTAssertFalse(fragment.contents[1].isText)
        XCTAssertTrue(fragment.contents[2].isText)
        XCTAssertEqual(
            fragment.contents[1],
            .init(
                data: .attachment(attachment: .init(range: NSRange(location: 1, length: 1), attachment: attachment)),
                width: attachment.width
            )
        )
    }

    func test_layoutSingleFragmentEntirelyAttachment() throws {
        let attachment = DemoTextAttachment()
        typesetter.typeset(
            NSAttributedString(string: "ABC"),
            documentRange: NSRange(location: 0, length: 3),
            displayData: TextLine.DisplayData(
                maxWidth: .infinity,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .character
            ),
            markedRanges: nil,
            attachments: [AnyTextAttachment(range: NSRange(location: 0, length: 3), attachment: attachment)]
        )

        XCTAssertEqual(typesetter.lineFragments.count, 1)
        let fragment = try XCTUnwrap(typesetter.lineFragments.first?.data)
        XCTAssertEqual(fragment.contents.count, 1)
        XCTAssertFalse(fragment.contents[0].isText)
        XCTAssertEqual(
            fragment.contents[0],
            .init(
                data: .attachment(attachment: .init(range: NSRange(location: 0, length: 3), attachment: attachment)),
                width: attachment.width
            )
        )
    }

    func test_wrapLinesWithAttachment() throws {
        let attachment = DemoTextAttachment(width: 130)

        // Total should be slightly > 160px, breaking off 2 and 3
        typesetter.typeset(
            NSAttributedString(string: "ABC123", attributes: attributes),
            documentRange: NSRange(location: 0, length: 6),
            displayData: TextLine.DisplayData(
                maxWidth: 150,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .character
            ),
            markedRanges: nil,
            attachments: [.init(range: NSRange(location: 1, length: 1), attachment: attachment)]
        )

        XCTAssertEqual(typesetter.lineFragments.count, 2)

        var fragment = try XCTUnwrap(typesetter.lineFragments.first?.data)
        XCTAssertEqual(fragment.contents.count, 3) // First fragment includes the attachment and characters after
        XCTAssertTrue(fragment.contents[0].isText)
        XCTAssertFalse(fragment.contents[1].isText)
        XCTAssertTrue(fragment.contents[2].isText)

        fragment = try XCTUnwrap(typesetter.lineFragments.getLine(atIndex: 1)?.data)
        XCTAssertEqual(fragment.contents.count, 1) // Second fragment is only text
        XCTAssertTrue(fragment.contents[0].isText)
    }

    func test_wrapLinesWithWideAttachment() throws {
        // Attachment takes up more than the available room.
        // Expected result: attachment is on it's own line fragment with no other text.
        let attachment = DemoTextAttachment(width: 150)

        typesetter.typeset(
            NSAttributedString(string: "ABC123", attributes: attributes),
            documentRange: NSRange(location: 0, length: 6),
            displayData: TextLine.DisplayData(
                maxWidth: 150,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .character
            ),
            markedRanges: nil,
            attachments: [.init(range: NSRange(location: 1, length: 1), attachment: attachment)]
        )

        XCTAssertEqual(typesetter.lineFragments.count, 3)

        var fragment = try XCTUnwrap(typesetter.lineFragments.first?.data)
        XCTAssertEqual(fragment.contents.count, 1)
        XCTAssertTrue(fragment.contents[0].isText)

        fragment = try XCTUnwrap(typesetter.lineFragments.getLine(atIndex: 1)?.data)
        XCTAssertEqual(fragment.contents.count, 1)
        XCTAssertFalse(fragment.contents[0].isText)

        fragment = try XCTUnwrap(typesetter.lineFragments.getLine(atIndex: 2)?.data)
        XCTAssertEqual(fragment.contents.count, 1)
        XCTAssertTrue(fragment.contents[0].isText)
    }

    func test_wrapLinesDoesNotBreakOnLastNewline() throws {
        let attachment = DemoTextAttachment(width: 50)
        let string =  NSAttributedString(string: "AB CD\n12 34\nWX YZ\n", attributes: attributes)
        typesetter.typeset(
            string,
            documentRange: NSRange(location: 0, length: 15),
            displayData: TextLine.DisplayData(
                maxWidth: .infinity,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .word
            ),
            markedRanges: nil,
            attachments: [.init(range: NSRange(start: 4, end: 15), attachment: attachment)]
        )

        XCTAssertEqual(typesetter.lineFragments.count, 1)
    }

    /// How text is wrapped where 8 characters fit.
    private func wrapped(_ text: String) -> [String] {
        typesetter.typeset(
            NSAttributedString(string: text, attributes: attributes),
            documentRange: NSRange(location: 0, length: (text as NSString).length),
            displayData: TextLine.DisplayData(
                maxWidth: 6.19 * 8.2,
                lineHeightMultiplier: 1.0,
                estimatedLineHeight: 20.0,
                breakStrategy: .word
            ),
            markedRanges: nil
        )
        return Array(typesetter.lineFragments).map { (text as NSString).substring(with: $0.range) }
    }

    func test_wrappingKeepsWordsWhole() {
        continueAfterFailure = true
        for lines in [
            // Apostrophes
            ["I'm ", "don't go"], ["abc ", "don\u{2019}t"], ["a l'\u{e9}t\u{e9} ", "b"], ["abcd ef' ", "gh"],
            ["aaaaaa'b", "bbb"],
            // Numbers, abbreviations and names
            ["about ", "3.14159"], ["and, ", "e.g. so"], ["paid ", "1,000 "], ["at ", "12:30:45"],
            ["in ", "main.rs "], ["see ", "to_do_it"], ["ask ", "me@a.b "],
            // What opens stays with what follows, what closes with what it closes
            ["he said ", "\"hello\""], ["then ", "(maybe) "], ["then ", "(\"yes\")."], ["say ", "\u{ab}oui\u{bb} "],
            ["so ", "**bold**"], ["with ", "--force "], ["then ", "\\alpha "], ["it ", "ended.\" "],
            ["wait ", "for..."],
            // Still between the parts of longer ones
            ["a well-", "known "], ["/usr/", "local/", "share/"], ["one,two,", "three"], ["\"a\",\"b\",", "\"c\""],
            ["aaaaaaaa", "aaaa"],
            // Exact fits
            ["abcdefgh ", "i"], ["abc efgh ", "i"], ["abcdefgh ", " i"], ["abcdefg. ", "i"], ["abcdefgh\n"],
            ["abcdefgh\r\n"], ["abcdefgh "]
        ] {
            XCTAssertEqual(wrapped(lines.joined()), lines)
        }
    }

    func test_wordsStayWholeAfterAttachments() {
        // An attachment instead of the X, and then room for about 2 or 3 characters.
        for (text, lines) in [
            ("Xa b", ["Xa ", "b"]), ("Xcode b", ["X", "code b"]), ("X code b", ["X ", "code b"]),
            ("Xaaaaaaaaaaaa", ["Xaa", "aaaaaaaa", "aa"])
        ] {
            typesetter.typeset(
                NSAttributedString(string: text, attributes: attributes),
                documentRange: NSRange(location: 0, length: (text as NSString).length),
                displayData: TextLine.DisplayData(
                    maxWidth: 6.19 * 8.2, lineHeightMultiplier: 1.0, estimatedLineHeight: 20.0, breakStrategy: .word
                ),
                markedRanges: nil,
                attachments: [
                    .init(range: NSRange(location: 0, length: 1), attachment: DemoTextAttachment(width: 6.19 * 6))
                ]
            )
            let found = Array(typesetter.lineFragments).map { (text as NSString).substring(with: $0.range) }
            XCTAssertEqual(found, lines)
        }
    }
}
