//
//  LineFragment.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 6/29/23.
//

import AppKit
import CodeEditTextViewObjC

/// A ``LineFragment`` represents a subrange of characters in a line. Every text line contains at least one line
/// fragments, and any lines that need to be broken due to width constraints will contain more than one fragment.
public final class LineFragment: Identifiable, Equatable {
    public struct FragmentContent: Equatable {
        public enum Content: Equatable {
            case text(line: CTLine)
            case attachment(attachment: AnyTextAttachment)
        }

        public let data: Content
        public let width: CGFloat

        public var length: Int {
            switch data {
            case .text(let line):
                CTLineGetStringRange(line).length
            case .attachment(let attachment):
                attachment.range.length
            }
        }

        var isText: Bool {
            switch data {
            case .text:
                true
            case .attachment:
                false
            }
        }
    }

    public struct ContentPosition {
        let xPos: CGFloat
        let offset: Int
    }

    public let id = SerialID()
    public var documentRange: NSRange = .notFound
    public var contents: [FragmentContent] {
        get {
            if let makeContents {
                self.makeContents = nil
                madeContents = makeContents()
            }
            return madeContents
        }
        set { (madeContents, makeContents) = (newValue, nil) }
    }
    private var madeContents: [FragmentContent]
    /// Lays out the text of a stopgap in case it is looked at after all.
    var makeContents: (() -> [FragmentContent])?
    public var width: CGFloat
    public var height: CGFloat
    public var descent: CGFloat
    public var scaledHeight: CGFloat
    /// Where the contents start. Part of the width.
    public internal(set) var indent: CGFloat = 0

    /// The difference between the real text height and the scaled height
    public var heightDifference: CGFloat {
        scaledHeight - height
    }

    init(
        contents: [FragmentContent],
        width: CGFloat,
        height: CGFloat,
        descent: CGFloat,
        lineHeightMultiplier: CGFloat
    ) {
        madeContents = contents
        self.width = width
        self.height = height
        self.descent = descent
        self.scaledHeight = height * lineHeightMultiplier
    }

    public static func == (lhs: LineFragment, rhs: LineFragment) -> Bool {
        lhs.id == rhs.id
    }

    /// Finds the x position of the offset in the string the fragment represents.
    ///
    /// Underscored, because although this needs to be accessible outside this class, the relevant layout manager method
    /// should be used.
    ///
    /// - Parameter offset: The offset, relative to the start of the *line*.
    /// - Returns: The x position of the character in the drawn line, from the left.
    func _xPos(for offset: Int) -> CGFloat {
        guard let (content, position) = findContent(at: offset) else {
            if case .text(let ctLine) = contents.last?.data {
                let range = CTLineGetStringRange(ctLine)
                return gapEdge(in: ctLine, after: range.location + range.length - 1).map { $0 + width - contents.last!.width } ?? width
            }
            return width
        }
        switch content.data {
        case .text(let ctLine):
            let index = CTLineGetStringRange(ctLine).location + offset - position.offset
            if let edge = gapEdge(in: ctLine, after: index - 1) { return edge + position.xPos }
            if let carets = carets(in: ctLine) { return carets.x(at: offset - position.offset) + position.xPos }
            return CTLineGetOffsetForStringIndex(ctLine, index, nil) + position.xPos
        case .attachment:
            return position.xPos
        }
    }

    /// The offset closest to a horizontal position, from the start of the text that was laid out as `line`.
    func offset(in line: CTLine, atX xPos: CGFloat) -> Int {
        if let carets = carets(in: line) { return carets.offset(atX: xPos) }
        return CTLineGetStringIndexForPosition(line, CGPoint(x: xPos, y: height / 2)) - CTLineGetStringRange(line).location
    }

    /// Made once for text that is too long for Core Text to find a place in it quickly.
    private var caretTables: [CaretTable] = []
    private func carets(in line: CTLine) -> CaretTable? {
        CTLineGetStringRange(line).length > LongText.threshold ? table(of: line) : nil
    }

    /// The places in a part of a line. The last two are kept, for both edges of what is in sight.
    func table(of line: CTLine) -> CaretTable {
        if let table = caretTables.first(where: { $0.line === line }) { return table }
        let table = CaretTable(line)
        caretTables = caretTables.suffix(1) + [table]
        return table
    }

    /// Core Text places positions in the middle of extra space made with `.kern`. This gives the edge of the space
    /// instead: where it starts, or where it ends if the character is marked `.caretAfterGap`.
    private func gapEdge(in line: CTLine, after index: Int) -> CGFloat? {
        guard index >= 0 else { return nil }
        for run in line.runs {
            let range = CTRunGetStringRange(run)
            guard range.location + range.length - 1 == index else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let kern = (attributes[NSAttributedString.Key.kern] as? NSNumber)?.doubleValue, kern > 0 else { return nil }
            var start = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &start)
            let end = start.x + CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil)
            return attributes[NSAttributedString.Key.caretAfterGap] == nil ? end - kern : end
        }
        return nil
    }

    /// Whether this only stands in for text that still has to be wrapped, or wrapped again.
    var isStopgap = false

    /// Whether the contents, which are in the order of the text, are placed from right to left.
    var isReversed = false {
        didSet {
            guard isReversed, case .text(let line) = contents.last?.data else { return }
            overhang = Self.overhang(of: line)
        }
    }

    /// How far spaces at the end of a right-to-left line hang over its left edge. The rest of the line starts there.
    private(set) var overhang: CGFloat = 0
    static func overhang(of line: CTLine) -> CGFloat {
        guard let run = line.runs.first(where: { _ in true }) else { return 0 }
        var start = CGPoint.zero
        CTRunGetPositions(run, CFRange(location: 0, length: 1), &start)
        return max(0, -start.x)
    }

    /// Finds a part of the line by its place. Parts are gone through in the order of the text.
    func findContent(
        where matches: (FragmentContent, ContentPosition) -> Bool
    ) -> (content: FragmentContent, position: ContentPosition)? {
        let start = isReversed ? contents.reduce(indent) { $0 + $1.width } - overhang : indent
        var position = ContentPosition(xPos: start, offset: 0)
        for content in contents {
            // The last one draws its own overhang.
            if isReversed { position = ContentPosition(xPos: max(0, position.xPos - content.width), offset: position.offset) }
            if matches(content, position) { return (content, position) }
            position = ContentPosition(
                xPos: isReversed ? position.xPos : position.xPos + content.width, offset: position.offset + content.length
            )
        }
        return nil
    }

    package func findContent(at location: Int) -> (content: FragmentContent, position: ContentPosition)? {
        findContent { (($1.offset)..<($1.offset + $0.length)).contains(location) }
    }

    package func findContent(atX xPos: CGFloat) -> (content: FragmentContent, position: ContentPosition)? {
        findContent { ($1.xPos..<($1.xPos + $0.width)).contains(xPos) }
    }
}

public extension NSAttributedString.Key {
    /// On a character with `.kern`: the cursor goes after the extra space rather than before it.
    static let caretAfterGap = NSAttributedString.Key("CodeEditCaretAfterGap")
}

extension CTLine {
    /// The line's runs, one at a time. Turning them all into a Swift array takes longer than looking at them.
    var runs: some Sequence<CTRun> {
        let runs = CTLineGetGlyphRuns(self)
        return (0..<CFArrayGetCount(runs)).lazy.map {
            Unmanaged<CTRun>.fromOpaque(CFArrayGetValueAtIndex(runs, $0)!).takeUnretainedValue()
        }
    }
}
