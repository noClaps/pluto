//
//  SelectionManipulation+Horizontal.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 5/11/24.
//

import Foundation

package extension TextSelectionManager {
    /// Extends a selection from the given offset determining the length by the destination.
    ///
    /// Returns a new range that needs to be merged with an existing selection range using `NSRange.formUnion`
    ///
    /// - Parameters:
    ///   - offset: The location to start extending the selection from.
    ///   - destination: Determines how far the selection is extended.
    ///   - delta: The direction the selection should be extended. `1` for forwards, `-1` for backwards.
    ///   - decomposeCharacters: Set to `true` to treat grapheme clusters as individual characters.
    /// - Returns: A new range to merge with a selection.
    func extendSelectionHorizontal(
        from offset: Int,
        destination: Destination,
        delta: Int,
        decomposeCharacters: Bool = false
    ) -> NSRange {
        guard let string = textStorage?.string as NSString? else { return NSRange(location: offset, length: 0) }

        switch destination {
        case .character:
            return extendSelectionCharacter(
                string: string,
                from: offset,
                delta: delta,
                decomposeCharacters: decomposeCharacters
            )
        case .word:
            return extendSelectionWord(string: string, from: offset, delta: delta)
        case .line:
            return extendSelectionLine(string: string, from: offset, delta: delta)
        case .visualLine:
            return extendSelectionVisualLine(string: string, from: offset, delta: delta)
        case .document:
            if delta > 0 {
                return NSRange(start: offset, end: string.length)
            } else {
                return NSRange(location: 0, length: offset)
            }
        case .page: // Not a valid destination horizontally.
            return NSRange(location: offset, length: 0)
        }
    }

    // MARK: - Horizontal Methods

    /// Extends the selection by a single character.
    ///
    /// The range returned from this method can be longer than `1` character if the character in the extended direction
    /// is a member of a grapheme cluster.
    ///
    /// - Parameters:
    ///   - string: The reference string to use.
    ///   - offset: The location to start extending the selection from.
    ///   - delta: The direction the selection should be extended. `1` for forwards, `-1` for backwards.
    ///   - decomposeCharacters: Set to `true` to treat grapheme clusters as individual characters.
    /// - Returns: The range of the extended selection.
    private func extendSelectionCharacter(
        string: NSString,
        from offset: Int,
        delta: Int,
        decomposeCharacters: Bool
    ) -> NSRange {
        // A Windows line break is two characters, but one step.
        let lineBreak = NSRange(location: delta > 0 ? offset : offset - 2, length: 2)
        if lineBreak.location >= 0, lineBreak.max <= string.length, string.character(at: lineBreak.location) == 13,
           string.character(at: lineBreak.location + 1) == 10 {
            return lineBreak
        }
        let range = delta > 0 ? NSRange(location: offset, length: 1) : NSRange(location: offset - 1, length: 1)
        if delta > 0 && offset == string.length {
            return NSRange(location: offset, length: 0)
        } else if delta < 0 && offset == 0 {
            return NSRange(location: 0, length: 0)
        }

        return decomposeCharacters ? range : string.rangeOfComposedCharacterSequences(for: range)
    }

    /// Extends the selection by one "word", or one part of a name like `camelCase` or `snake_case`.
    ///
    /// Words in this case begin after encountering an alphanumeric character, and extend until any other character.
    ///
    /// - Parameters:
    ///   - string: The reference string to use.
    ///   - offset: The location to start extending the selection from.
    ///   - delta: The direction the selection should be extended. `1` for forwards, `-1` for backwards.
    /// - Returns: The range of the extended selection.
    private func extendSelectionWord(string: NSString, from offset: Int, delta: Int) -> NSRange {
        var enumerationOptions: NSString.EnumerationOptions = .byCaretPositions
        if delta < 0 {
            enumerationOptions.formUnion(.reverse)
        }
        var rangeToDelete = NSRange(location: offset, length: 0)

        var hasFoundValidWordChar = false
        string.enumerateSubstrings(
            in: NSRange(location: delta > 0 ? offset : 0, length: delta > 0 ? string.length - offset : offset),
            options: enumerationOptions
        ) { substring, substringRange, _, stop in
            guard let substring = substring else {
                stop.pointee = true
                return
            }

            if Self.isInName(substring) {
                hasFoundValidWordChar = true
            } else if hasFoundValidWordChar {
                stop.pointee = true
                return
            }
            rangeToDelete.length += substringRange.length

            if delta < 0 {
                rangeToDelete.location -= substringRange.length
            }
        }

        return hasFoundValidWordChar ? firstPart(of: rangeToDelete, in: string, delta: delta) : rangeToDelete
    }

    private static func isInName(_ character: String) -> Bool {
        character.unicodeScalars.allSatisfy(CharacterSet.codeIdentifierCharacters.contains)
    }

    /// Shortens a range that reaches to the end of a name, to only reach to the end of the first part on the way.
    private func firstPart(of range: NSRange, in string: NSString, delta: Int) -> NSRange {
        // The whole name, which also goes on behind where the range starts.
        var start = delta > 0 ? range.max : range.location
        var end = start
        while start > 0 {
            let character = string.rangeOfComposedCharacterSequence(at: start - 1)
            guard Self.isInName(string.substring(with: character)) else { break }
            start = character.location
        }
        while end < string.length {
            let character = string.rangeOfComposedCharacterSequence(at: end)
            guard Self.isInName(string.substring(with: character)) else { break }
            end = character.max
        }
        let parts = Self.nameParts(string.substring(with: NSRange(start: start, end: end)))
        if delta > 0 {
            let stop = parts.first { start + $0.upperBound > range.location }
            return NSRange(start: range.location, end: stop.map { start + $0.upperBound } ?? range.max)
        } else {
            let stop = parts.last { start + $0.lowerBound < range.max }
            return NSRange(start: stop.map { start + $0.lowerBound } ?? range.location, end: range.max)
        }
    }

    /// The parts of a name in UTF-16 offsets: `parse`, `HTTP` and `Response` in `parseHTTPResponse`.
    ///
    /// Underscores between two parts belong to neither, others to the part beside them. Numbers like `0xFF` and
    /// `1_000` are one part.
    static func nameParts(_ name: String) -> [Range<Int>] {
        let characters = Array(name)
        guard let first = characters.first, !first.isNumber else { return [0..<name.utf16.count] }
        var parts: [Range<Int>] = []
        var start = 0, end = 0, offset = 0 // where this part starts, and ends if another one follows
        var hasLetters = false
        for (index, character) in characters.enumerated() {
            defer { offset += character.utf16.count }
            if character == "_" { continue }
            let previous = index > 0 ? characters[index - 1] : "_"
            var isNewPart = previous == "_"
            if !isNewPart, character.isUppercase {
                let next = characters.dropFirst(index + 1).prefix(2)
                // The last capital of several starts a word, but not in URLs.
                let isPlural = next.first == "s" && !(next.dropFirst().first?.isLowercase ?? false)
                isNewPart = !previous.isUppercase || (next.first?.isLowercase ?? false && !isPlural)
            }
            if isNewPart, hasLetters {
                parts.append(start..<end)
                start = offset
            }
            hasLetters = true
            end = offset + character.utf16.count
        }
        return parts + [start..<offset]
    }

    /// Extends the selection by one visual line in the direction specified (eg one line fragment).
    ///
    /// If extending backwards, this method will return the beginning of the leading non-whitespace characters
    /// in the line. If the offset is located in the leading whitespace it will return the real line beginning.
    /// For Example
    /// ```
    /// ^ = offset, ^--^ = returned range
    /// Line:
    ///      Loren Ipsum
    ///            ^
    /// Extend 1st Call:
    ///      Loren Ipsum
    ///      ^-----^
    /// Extend 2nd Call:
    ///      Loren Ipsum
    /// ^----^
    /// ```
    ///
    /// - Parameters:
    ///   - string: The reference string to use.
    ///   - offset: The location to start extending the selection from.
    ///   - delta: The direction the selection should be extended. `1` for forwards, `-1` for backwards.
    /// - Returns: The range of the extended selection.
    private func extendSelectionVisualLine(string: NSString, from offset: Int, delta: Int) -> NSRange {
        guard let line = layoutManager?.textLineForOffset(offset) else {
            return NSRange(location: offset, length: 0)
        }
        layoutManager?.restore(line)
        guard let lineFragment = line.data.typesetter.lineFragments.getLine(atOffset: offset - line.range.location)
        else {
            return NSRange(location: offset, length: 0)
        }
        let lineBound = delta > 0
        ? line.range.location + min(
            lineFragment.range.max,
            line.range.max - line.range.location - (layoutManager?.detectedLineEnding.length ?? 1)
        )
        : line.range.location + lineFragment.range.location

        return _extendSelectionLine(string: string, lineBound: lineBound, offset: offset, delta: delta)
    }

    /// Extends the selection by one real line in the direction specified.
    ///
    /// If extending backwards, this method will return the beginning of the leading non-whitespace characters
    /// in the line. If the offset is located in the leading whitespace it will return the real line beginning.
    ///
    /// - Parameters:
    ///   - string: The reference string to use.
    ///   - offset: The location to start extending the selection from.
    ///   - delta: The direction the selection should be extended. `1` for forwards, `-1` for backwards.
    /// - Returns: The range of the extended selection.
    private func extendSelectionLine(string: NSString, from offset: Int, delta: Int) -> NSRange {
        guard let line = layoutManager?.textLineForOffset(offset),
              let lineText = textStorage?.substring(from: line.range) else {
            return NSRange(location: offset, length: 0)
        }
        let lineBound = delta > 0
        ? line.range.max - (LineEnding(line: lineText)?.length ?? 0)
        : line.range.location

        return _extendSelectionLine(string: string, lineBound: lineBound, offset: offset, delta: delta)
    }

    /// Common code for `extendSelectionLine` and `extendSelectionVisualLine`
    private func _extendSelectionLine(
        string: NSString,
        lineBound: Int,
        offset: Int,
        delta: Int
    ) -> NSRange {
        var foundRange = NSRange(
            start: min(lineBound, offset),
            end: max(lineBound, offset)
        )
        let originalFoundRange = foundRange

        // Only do this if we're going backwards.
        if delta < 0 {
            foundRange = findBeginningOfLineText(string: string, initialRange: foundRange)
        }

        return foundRange.length == 0 ? originalFoundRange : foundRange
    }

    /// Finds the beginning of text in a line not including whitespace.
    /// - Parameters:
    ///   - string: The string to look in.
    ///   - initialRange: The range to begin looking from.
    /// - Returns: A new range to replace the given range for the line.
    private func findBeginningOfLineText(string: NSString, initialRange: NSRange) -> NSRange {
        var foundRange = initialRange
        string.enumerateSubstrings(in: foundRange, options: .byCaretPositions) { substring, _, _, stop in
            if let substring = substring as String? {
                if CharacterSet
                    .whitespacesAndNewlines.subtracting(.newlines)
                    .isSuperset(of: CharacterSet(charactersIn: substring)) {
                    foundRange.location += 1
                    foundRange.length -= 1
                } else {
                    stop.pointee = true
                }
            } else {
                stop.pointee = true
            }
        }
        return foundRange
    }
}
