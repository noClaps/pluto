import Testing
import AppKit
@testable import CodeEditTextView

/// Extending selections with the keyboard, after things that leave the old anchor behind.
@Suite
@MainActor
struct ExtendingSelectionTests {
    private func selected(_ view: TextView) -> [NSRange] { view.selectionManager.textSelections.map(\.range) }

    @Test
    func wordAfterCollapsing() {
        let view = TextView(string: "one two three")
        view.selectionManager.setSelectedRange(NSRange(location: 4, length: 0))
        for _ in 0..<3 { view.moveRightAndModifySelection(nil) }
        view.moveRight(nil)
        #expect(selected(view) == [NSRange(location: 7, length: 0)])
        view.moveWordLeftAndModifySelection(nil)
        #expect(selected(view) == [NSRange(location: 4, length: 3)])
    }

    @Test
    func wordAfterTyping() {
        let view = TextView(string: "one ")
        view.selectionManager.setSelectedRange(NSRange(location: 3, length: 0))
        view.moveRight(nil)
        view.insertText("two", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.moveWordLeftAndModifySelection(nil)
        #expect(selected(view) == [NSRange(location: 4, length: 3)])
    }

    @Test
    func wordsOfWideCharacters() {
        let view = TextView(string: "a 💯\r\nb")
        view.selectionManager.setSelectedRange(NSRange(location: 6, length: 0))
        view.moveWordLeftAndModifySelection(nil)
        #expect(selected(view) == [NSRange(location: 0, length: 6)])
        view.moveWordRightAndModifySelection(nil)
        #expect(selected(view) == [NSRange(location: 1, length: 5)])
    }

    @Test
    func anyOrderOfMoves() {
        let text = "one two  three\n\n\tfour(five) 💯 six\n"
        let moves: [(TextView) -> Void] = [
            { $0.moveLeft(nil) }, { $0.moveRight(nil) }, { $0.moveUp(nil) }, { $0.moveDown(nil) },
            { $0.moveWordLeft(nil) }, { $0.moveWordRight(nil) },
            { $0.moveLeftAndModifySelection(nil) }, { $0.moveRightAndModifySelection(nil) },
            { $0.moveUpAndModifySelection(nil) }, { $0.moveDownAndModifySelection(nil) },
            { $0.moveWordLeftAndModifySelection(nil) }, { $0.moveWordRightAndModifySelection(nil) },
            { $0.moveToLeftEndOfLineAndModifySelection(nil) }, { $0.moveToRightEndOfLineAndModifySelection(nil) },
            { $0.insertText("ab", replacementRange: NSRange(location: NSNotFound, length: 0)) },
            { $0.deleteBackward(nil) }, { $0.selectWord(nil) }
        ]
        var seed: UInt64 = 7
        for _ in 0..<60 {
            let view = TextView(string: text)
            view.selectionManager.setSelectedRange(NSRange(location: 5, length: 0))
            var done: [Int] = []
            for _ in 0..<40 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let move = Int(seed >> 33) % moves.count
                done.append(move)
                moves[move](view)
                let length = view.textStorage.length
                let fine = selected(view).allSatisfy { $0.location >= 0 && $0.length >= 0 && $0.max <= length }
                #expect(fine, "\(done): \(selected(view)) of \(length)")
                if !fine { return }
            }
        }
    }

    /// Every place where the cursor stops, from the start to the end and back.
    @Test(arguments: [
        ("parseHTTPResponse", "parse|HTTP|Response|", "|parse|HTTP|Response"),
        ("foo_bar__baz = 1", "foo|_bar|__baz| = 1|", "|foo_|bar__|baz = |1"),
        ("SNAKE_CASE", "SNAKE|_CASE|", "|SNAKE_|CASE"),
        ("__init__(_fooBar)", "__init__|(_foo|Bar|)|", "|__init__(|_foo|Bar)"),
        ("userIDs URLs utf8String", "user|IDs| URLs| utf8|String|", "|user|IDs |URLs |utf8|String"),
        ("0xFF 1_000", "0xFF| 1_000|", "|0xFF |1_000"),
        ("größeÄndern 💯aB", "größe|Ändern| 💯a|B|", "|größe|Ändern 💯|a|B"),
        ("___ x", "___| x|", "|___ |x")
    ])
    func partsOfNames(text: String, forwards: String, backwards: String) {
        let view = TextView(string: text)
        for (isForwards, want) in [(true, forwards), (false, backwards)] {
            let end = isForwards ? text.utf16.count : 0
            var at = text.utf16.count - end
            view.selectionManager.setSelectedRange(NSRange(location: at, length: 0))
            var stops: [Int] = []
            while at != end, stops.count < 20 {
                if isForwards { view.moveWordRight(nil) } else { view.moveWordLeft(nil) }
                at = selected(view)[0].location
                stops.append(at)
            }
            let marked = NSMutableString(string: text)
            for stop in stops.sorted(by: >) { marked.insert("|", at: stop) }
            #expect(marked as String == want)
        }
    }
}
