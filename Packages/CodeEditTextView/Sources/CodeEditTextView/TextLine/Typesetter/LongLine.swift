//
//  LongLine.swift
//  CodeEditTextView
//

import AppKit
import CoreText

/// What was laid out of a very long line, kept so that an edit only lays out what it touched.
///
/// Not wrapped, a line is one fragment made of many pieces. Wrapped, it is many fragments.
struct LongLayout {
    typealias Item = TextLineStorage<LineFragment>.BuildItem

    var pieces: [Piece] = []
    var items: [Item] = []
    var length: Int
    var maxWidth: CGFloat
    var lineHeightMultiplier: CGFloat
    var estimatedLineHeight: CGFloat
    /// Whether the line as a whole runs from left to right, which its first letter decides.
    var runsLeftToRight: Bool

    /// How much text at either end of the line is the same since.
    var prefix: Int
    var suffix: Int
    var indent: LineIndent.Starts?

    /// A laid out part of a line that isn't wrapped.
    struct Piece {
        let length: Int
        let data: CTLineTypesetData
        /// What stood around it while it was laid out.
        var surroundings = Surroundings()
    }

    /// The other ends of brackets that a piece has only one end of, without which that end could face the wrong way.
    struct Surroundings: Equatable {
        var before: [unichar] = []
        var after: [unichar] = []
    }

    /// How many fragments are wrapped at once after an edit, if there is no end to it. More than a pane can show.
    static let step = 120

    /// Where text starts that still has to be wrapped again.
    var stopgap: (start: Int, end: Int)? {
        var start = 0
        for item in items {
            if item.data.isStopgap { return (start, start + item.length) }
            start += item.length
        }
        return nil
    }

    func fits(_ displayData: TextLine.DisplayData) -> Bool {
        maxWidth == displayData.maxWidth && indent == displayData.indent && lineHeightMultiplier == displayData.lineHeightMultiplier
            && estimatedLineHeight == displayData.estimatedLineHeight
    }
}

/// The text of a very long line, and where it can be taken apart.
///
/// Core Text takes time growing with the square of a line's length to place a cursor in it, so a line that isn't wrapped
/// is laid out in pieces.
///
/// Pieces only meet between plain characters, where neither the shape nor the place of any letter changes. Tabs are
/// measured from the start of a piece, so while tabs follow, pieces end right after one, where the grid starts anew.
struct LongText {
    static let size = 1024, threshold = 4096

    /// The whole document. Only the parts that are laid out are taken from it, since copying a long line with all its
    /// colours takes longer than laying out what an edit touched.
    private let document: NSAttributedString
    private let location: Int
    let text: [unichar]
    /// Whether some of it runs from right to left.
    let hasRightToLeft: Bool
    /// Whether it has invisible characters that change the direction of what follows.
    let hasControls: Bool
    private let lastTab: Int
    /// The brackets of a line with right-to-left text, by where they start.
    private var pairs: [(start: Int, end: Int)] = []
    /// Whether it has brackets that make it impossible to take it apart.
    private var isUnbreakable = false
    /// Whether the line as a whole runs from left to right, though parts of it may not.
    private(set) var runsLeftToRight = true

    init?(_ document: NSAttributedString, range: NSRange) {
        guard range.length > Self.threshold else { return nil }
        var text = [unichar](repeating: 0, count: range.length)
        (document.string as NSString).getCharacters(&text, range: range)
        var rightToLeft = false, controls = false, tab = -1
        text.withUnsafeBufferPointer { text in
            for index in 0..<text.count {
                let character = text[index]
                if character == 9 { tab = index }
                guard character >= 0x0590 else { continue }
                if Self.isRightToLeft(character) { rightToLeft = true }
                if (0x200E...0x200F).contains(character) || (0x202A...0x202E).contains(character)
                    || (0x2066...0x2069).contains(character) { controls = true }
            }
        }
        self.document = document
        location = range.location
        self.text = text
        hasRightToLeft = rightToLeft
        hasControls = controls
        lastTab = tab
        guard rightToLeft else { return }
        let style = attribute(.paragraphStyle, at: 0) as? NSParagraphStyle
        let direction = style?.baseWritingDirection ?? .natural
        runsLeftToRight = (direction == .natural ? baseDirection : direction) == .leftToRight
        if let pairs = Self.brackets(in: text) {
            self.pairs = pairs.sorted { $0.start < $1.start }
        } else {
            isUnbreakable = true
        }
    }

    func substring(_ range: NSRange) -> NSAttributedString {
        document.attributedSubstring(from: NSRange(location: location + range.location, length: range.length))
    }

    /// Text whose attributes were looked up, which is all that has to happen on the main thread.
    ///
    /// This goes through Core Foundation. AppKit's strings look the attributes of every run up in a table that all
    /// threads wait for, and Swift would copy every dictionary, twice.
    struct Part: @unchecked Sendable {
        fileprivate let units: ArraySlice<unichar>
        fileprivate let runs: [(range: CFRange, attributes: CFDictionary)]

        /// Putting it together takes longer than looking it up, and can happen anywhere.
        var string: NSAttributedString {
            let text = units.withUnsafeBufferPointer { CFStringCreateWithCharacters(nil, $0.baseAddress!, $0.count) }
            let string = CFAttributedStringCreateMutable(nil, 0)!
            CFAttributedStringBeginEditing(string)
            CFAttributedStringReplaceString(string, CFRange(location: 0, length: 0), text)
            for run in runs { CFAttributedStringSetAttributes(string, run.range, run.attributes, true) }
            CFAttributedStringEndEditing(string)
            return string as NSAttributedString
        }
    }

    /// Takes a part from the document, with a paragraph style for all of it, or its own.
    func part(_ range: NSRange, _ style: NSParagraphStyle?) -> Part {
        let document = document as CFAttributedString
        var runs: [(range: CFRange, attributes: CFDictionary)] = [], position = range.location
        // Most runs share a few dictionaries. The originals are kept, so that no other one gets the same address.
        var styled: [ObjectIdentifier: (original: CFDictionary, styled: CFDictionary)] = [:]
        while position < range.max {
            var run = CFRange()
            var attributes: CFDictionary = CFAttributedStringGetAttributes(document, location + position, &run)
            if let style {
                let id = ObjectIdentifier(attributes)
                if let known = styled[id] { attributes = known.styled } else {
                    let copy = NSMutableDictionary(dictionary: attributes as NSDictionary)
                    copy[NSAttributedString.Key.paragraphStyle.rawValue as NSString] = style
                    styled[id] = (attributes, copy)
                    attributes = copy
                }
            }
            let end = min(range.max, run.location + run.length - location)
            runs.append((CFRange(location: position - range.location, length: end - position), attributes))
            position = end
        }
        return Part(units: text[range.location..<range.max], runs: runs)
    }

    func attribute(_ key: NSAttributedString.Key, at index: Int) -> Any? {
        document.attribute(key, at: location + index, effectiveRange: nil)
    }

    /// The start of the character at an index, looking back a little.
    func characterStart(at index: Int, after start: Int) -> Int {
        let from = max(start, index - 64), to = min(text.count, index + 64)
        let part = String(decoding: text[from..<to], as: UTF16.self) as NSString
        guard index - from < part.length else { return index }
        let cluster = part.rangeOfComposedCharacterSequence(at: index - from)
        return cluster.location > 0 ? from + cluster.location : index
    }

    /// Finds which brackets belong together, the way Unicode does. Brackets take the direction of what is in them, so
    /// one end can look different without the other.
    /// - Returns: The pairs, or nil if the line can't be taken apart.
    private static func brackets(in text: [unichar]) -> [(start: Int, end: Int)]? {
        var result: [(start: Int, end: Int)] = [], open: [Int] = []
        for index in 0..<text.count {
            switch text[index] {
            case 40, 91, 123:
                // Unicode only pairs brackets up to this deep.
                guard open.count < 63 else { return nil }
                open.append(index)
            case 41, 93, 125:
                let opening = text[index] == 41 ? 40 : text[index] - 2
                guard let match = open.lastIndex(where: { text[$0] == opening }) else { continue }
                result.append((open[match], index))
                open.removeSubrange(match...)
            case 0x2045...0x2046, 0x2308...0x230B, 0x2329...0x232A, 0x2768...0x2775, 0x27C5...0x27EF, 0x2983...0x29FD,
                 0x2E22...0x2E29, 0x3008...0x301B, 0xFE59...0xFE5E, 0xFF08...0xFF63:
                return nil
            default: break
            }
        }
        return result
    }

    private static func isLetter(_ character: unichar) -> Bool {
        (65...90).contains(character) || (97...122).contains(character)
    }

    private static func isRightToLeft(_ character: unichar) -> Bool {
        (0x0590...0x08FF).contains(character) || (0xFB1D...0xFDFF).contains(character)
            || (0xFE70...0xFEFC).contains(character) || (0xD802...0xD803).contains(character)
            || (0xD83A...0xD83B).contains(character)
    }

    /// The line's paragraph style with its direction spelled out, since a part of the line doesn't know it.
    var directedStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle((attribute(.paragraphStyle, at: 0) as? NSParagraphStyle) ?? .default)
        style.baseWritingDirection = runsLeftToRight ? .leftToRight : .rightToLeft
        return style
    }

    /// The direction of the whole line, which is that of its first letter.
    var baseDirection: NSWritingDirection {
        for (index, character) in text.enumerated() {
            if Self.isRightToLeft(character) { return .rightToLeft }
            if let scalar = Unicode.Scalar(character), scalar.properties.isAlphabetic { return .leftToRight }
            if UTF16.isLeadSurrogate(character), index + 1 < text.count {
                let pair = String(decoding: text[index...(index + 1)], as: UTF16.self)
                if pair.unicodeScalars.first?.properties.isAlphabetic ?? false { return .leftToRight }
            }
        }
        return .leftToRight
    }

    private func mayEnd(at index: Int) -> Bool {
        func isPlain(_ character: unichar) -> Bool { (32..<127).contains(character) }
        if !runsLeftToRight {
            // A space takes the line's direction whatever follows it. It can't be last, because spaces at the end of a
            // line hang over its edge.
            return index > lastTab && text[index] == 32
                && ((0x05D0...0x05EA).contains(text[index - 1]) || (0x0620...0x064A).contains(text[index - 1]))
                && !isUnbreakable && attribute(.kern, at: index - 1) == nil
        }
        if hasRightToLeft {
            // Between two Latin letters the direction starts anew.
            return index > lastTab && Self.isLetter(text[index - 1]) && Self.isLetter(text[index])
                && !isUnbreakable && attribute(.kern, at: index - 1) == nil
        }
        if index <= lastTab { return text[index - 1] == 9 }
        return (isPlain(text[index - 1]) || text[index - 1] == 9) && isPlain(text[index])
            && attribute(.kern, at: index - 1) == nil
    }

    private func split(_ range: NSRange) -> [NSRange] {
        var pieces: [NSRange] = []
        var start = range.location
        while start < range.max {
            var end = start + Self.size
            while end < range.max, !mayEnd(at: end) { end += 1 }
            // Don't leave a scrap.
            if range.max - end < Self.size / 2 { end = range.max }
            pieces.append(NSRange(start: start, end: end))
            start = end
        }
        return pieces
    }

    /// What must stand around each piece for its brackets to face the right way.
    private func surroundings(of lengths: [Int]) -> [LongLayout.Surroundings] {
        var result = [LongLayout.Surroundings](repeating: .init(), count: lengths.count)
        guard hasRightToLeft, lengths.count > 1 else { return result }
        var ends: [Int] = [], total = 0
        for length in lengths {
            total += length
            ends.append(total)
        }
        func piece(at index: Int) -> Int {
            var low = 0, high = ends.count - 1
            while low < high {
                let middle = (low + high) / 2
                if ends[middle] > index { high = middle } else { low = middle + 1 }
            }
            return low
        }
        for pair in pairs {
            let first = piece(at: pair.start), last = piece(at: pair.end)
            guard first != last else { continue }
            result[last].before.append(text[pair.start])
            result[first].after.append(text[pair.end])
        }
        for index in result.indices {
            result[index].after.reverse()
            guard index > 0 else { continue }
            // Pieces only meet where there is text in the line's direction, which is what brackets around it take on.
            // Numbers after an Arabic letter are put together in another way than those after a Hebrew one.
            let isArabic = (0x0620...0x064A).contains(self.text[ends[index - 1] - 1])
            if isArabic { result[index].before.append(0x0627) } else if !result[index].before.isEmpty {
                result[index].before += runsLeftToRight ? [97, 32] : [0x05D0]
            }
        }
        return result
    }

    /// Text to lay out, and which part of it is wanted.
    private func string(_ part: NSAttributedString, in around: LongLayout.Surroundings)
        -> (NSAttributedString, NSRange) {
        guard around != .init() else { return (part, NSRange(location: 0, length: part.length)) }
        let string = NSMutableAttributedString(attributedString: part)
        func text(_ units: [unichar]) -> String { String(decoding: units, as: UTF16.self) }
        let before = text(around.before)
        let after = around.after.isEmpty ? "" : (runsLeftToRight ? " a" : " \u{05D0}") + text(around.after)
        if !after.isEmpty {
            string.append(NSAttributedString(string: after, attributes: string.attributes(at: string.length - 1, effectiveRange: nil)))
        }
        if !before.isEmpty {
            string.insert(NSAttributedString(string: before, attributes: string.attributes(at: 0, effectiveRange: nil)), at: 0)
        }
        return (string, NSRange(location: before.utf16.count, length: part.length))
    }

    /// Lays the line out in pieces, taking what still holds from an earlier layout.
    func pieces(reusing kept: LongLayout?, layOut: @escaping (NSAttributedString, NSRange) -> CTLineTypesetData) -> [LongLayout.Piece] {
        let length = text.count
        var head: [LongLayout.Piece] = [], tail: [LongLayout.Piece] = []
        var start = 0, end = length
        if let kept {
            for piece in kept.pieces {
                // The last character's neighbour must be the same too.
                guard start + piece.length < kept.prefix else { break }
                head.append(piece)
                start += piece.length
            }
            for piece in kept.pieces.dropFirst(head.count).reversed() {
                guard length - end + piece.length < kept.suffix, end - piece.length >= start else { break }
                tail.append(piece)
                end -= piece.length
            }
            // Keep pieces from getting ever smaller as text is deleted.
            if end - start < Self.size / 2, let last = head.popLast() { start -= last.length }

            // The edit may have put a tab or an accent where a border can't be any more.
            var border = 0, isValid = true
            for piece in head {
                border += piece.length
                isValid = isValid && (border == length || mayEnd(at: border))
            }
            border = length
            for piece in tail {
                border -= piece.length
                isValid = isValid && (border == 0 || mayEnd(at: border))
            }
            if !isValid { (head, tail, start, end) = ([], [], 0, length) }
        }
        let fresh = split(NSRange(start: start, end: end)).map(\.length)
        let kept: [LongLayout.Piece?] = head + fresh.map { _ in nil } + tail.reversed()
        let lengths = head.map(\.length) + fresh + tail.reversed().map(\.length)
        let around = surroundings(of: lengths)

        // The document can only be read from here, but what is taken from it can be laid out anywhere.
        let style = runsLeftToRight ? nil : directedStyle
        var missing: [(index: Int, part: Part)] = [], position = 0
        for (index, length) in lengths.enumerated() {
            // A bracket far away can change how one in here looks.
            if kept[index]?.surroundings != around[index] {
                missing.append((index, part(NSRange(location: position, length: length), style)))
            }
            position += length
        }
        let made = Self.onAllCores(missing.count) { [missing] in
            let (string, part) = string(missing[$0].part.string, in: around[missing[$0].index])
            return layOut(string, part)
        }
        var pieces = kept
        for (item, data) in zip(missing, made) {
            pieces[item.index] = LongLayout.Piece(length: lengths[item.index], data: data, surroundings: around[item.index])
        }
        return pieces.map { $0! }
    }

    /// Makes several things at once when there are enough to be worth it. Core Text allows that.
    static func onAllCores<Result>(_ count: Int, _ make: @escaping (Int) -> Result) -> [Result] {
        guard count > 3 else { return (0..<count).map(make) }
        var results = [Result?](repeating: nil, count: count)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer, make = make
            DispatchQueue.concurrentPerform(iterations: count) { buffer[$0] = make($0) }
        }
        return results.map { $0! }
    }
}
