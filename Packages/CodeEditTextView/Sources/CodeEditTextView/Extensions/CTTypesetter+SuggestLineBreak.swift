//
//  CTTypesetter+SuggestLineBreak.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 4/24/25.
//

import AppKit

extension CTTypesetter {
    /// Suggest a line break for the given line break strategy.
    /// - Parameters:
    ///   - typesetter: The typesetter to use.
    ///   - strategy: The strategy that determines a valid line break.
    ///   - startingOffset: Where to start breaking.
    ///   - constrainingWidth: The available space for the line.
    ///   - freshWidth: The space on a new line, if something is on this one already.
    /// - Returns: An offset relative to the entire string indicating where to break. It's the start of `subrange` if the
    ///   first word should go on a new line.
    func suggestLineBreak(
        using string: NSAttributedString,
        strategy: LineBreakStrategy,
        subrange: NSRange,
        constrainingWidth: CGFloat,
        freshWidth: CGFloat? = nil
    ) -> Int {
        switch strategy {
        case .character:
            return suggestLineBreakForCharacter(
                string: string,
                startingOffset: subrange.location,
                constrainingWidth: constrainingWidth
            )
        case .word:
            let suggested = suggestLineBreakForWord(
                string: string,
                subrange: subrange,
                constrainingWidth: constrainingWidth,
                isFresh: freshWidth == nil
            )
            // Rather than splitting a word after something else, start a line with it, if that keeps it whole.
            if !suggested.isBetweenWords, let freshWidth, suggestLineBreakForWord(
                string: string, subrange: subrange, constrainingWidth: freshWidth, isFresh: true
            ).isBetweenWords {
                return subrange.location
            }
            return suggested.index
        }
    }

    /// Suggest a line break for the character break strategy.
    /// - Parameters:
    ///   - typesetter: The typesetter to use.
    ///   - startingOffset: Where to start breaking.
    ///   - constrainingWidth: The available space for the line.
    /// - Returns: An offset relative to the entire string indicating where to break.
    private func suggestLineBreakForCharacter(
        string: NSAttributedString,
        startingOffset: Int,
        constrainingWidth: CGFloat
    ) -> Int {
        var breakIndex: Int
        // Check if we need to skip to an attachment

        breakIndex = startingOffset + CTTypesetterSuggestClusterBreak(self, startingOffset, constrainingWidth)
        guard breakIndex < string.length else {
            return breakIndex
        }
        let substring = string.attributedSubstring(from: NSRange(location: breakIndex - 1, length: 2)).string
        if substring == LineEnding.carriageReturnLineFeed.rawValue {
            // Breaking in the middle of the clrf line ending
            breakIndex += 1
        }

        return breakIndex
    }

    /// Suggest a line break for the word break strategy.
    /// - Parameters:
    ///   - typesetter: The typesetter to use.
    ///   - startingOffset: Where to start breaking.
    ///   - constrainingWidth: The available space for the line.
    ///   - isFresh: Whether nothing is on the line yet.
    /// - Returns: An offset relative to the entire string indicating where to break, and whether that leaves words whole.
    private func suggestLineBreakForWord(
        string: NSAttributedString,
        subrange: NSRange,
        constrainingWidth: CGFloat,
        isFresh: Bool
    ) -> (index: Int, isBetweenWords: Bool) {
        let start = subrange.location
        var breakIndex = start + CTTypesetterSuggestClusterBreak(self, start, constrainingWidth)
        if checkIfLineBreakOnCRLF(breakIndex, for: string) { breakIndex += 1 }
        guard breakIndex < subrange.max else { return (breakIndex, true) }

        let text = string.string as NSString
        // A word that just fits stays, and the space or line ending after it hangs over the edge. A single character
        // after something else is left out: it's also what is suggested when nothing fits.
        if breakIndex > start + (isFresh ? 0 : 1), !WordBreak.isSpace(text.character(at: breakIndex - 1)),
           WordBreak.isSpace(text.character(at: breakIndex)) {
            let isCRLF = text.character(at: breakIndex) == 13 && breakIndex + 1 < subrange.max
                && text.character(at: breakIndex + 1) == 10
            return (breakIndex + (isCRLF ? 2 : 1), true)
        }

        // Walk backwards to a place between words. A line with only a space on it is no use.
        var index = breakIndex - 1
        while breakIndex - index < 100 && (index > start || (index == start && !isFresh)) {
            if WordBreak.isAllowed(after: index, in: text) { return (index + 1, true) }
            index -= 1
        }
        return (breakIndex, false)
    }

    /// Check if the break index is on a CRLF (`\r\n`) character, indicating a valid break position.
    /// - Parameter breakIndex: The index to check in the string.
    /// - Returns: True, if the break index lies after the `\n` character in a `\r\n` sequence.
    private func checkIfLineBreakOnCRLF(_ breakIndex: Int, for string: NSAttributedString) -> Bool {
        guard breakIndex - 1 > 0 && breakIndex + 1 <= string.length else {
            return false
        }
        let text = string.string as NSString
        return text.character(at: breakIndex - 1) == 13 && text.character(at: breakIndex) == 10
    }
}

/// Where a line may break: after spaces, and after punctuation that doesn't belong to what follows it.
enum WordBreak {
    private static func table(_ set: CharacterSet) -> [Bool] {
        (0..<128).map { set.contains(Unicode.Scalar(UInt8($0))) }
    }
    private static let spaces = table(.whitespacesAndNewlines)
    private static let punctuation = table(.punctuationCharacters)
    private static let letters = table(.alphanumerics)
    private static let opening = table(CharacterSet(charactersIn: "([{"))
    private static let ending = table(CharacterSet(charactersIn: ")]}.,:;!?"))
    /// What may be left at the end of a line right before a letter or digit.
    private static let separators = table(CharacterSet(charactersIn: "-/,:;!?)]}"))

    private static func isIn(_ table: [Bool], _ set: CharacterSet, _ character: unichar) -> Bool {
        if character < 128 { return table[Int(character)] }
        return Unicode.Scalar(character).map(set.contains) ?? false
    }
    static func isSpace(_ character: unichar) -> Bool { isIn(spaces, .whitespacesAndNewlines, character) }
    private static func isPunctuation(_ character: unichar) -> Bool { isIn(punctuation, .punctuationCharacters, character) }
    private static func isLetter(_ character: unichar) -> Bool { isIn(letters, .alphanumerics, character) }
    private static func isDigit(_ character: unichar) -> Bool { (0x30...0x39).contains(character) }

    private static func category(_ character: unichar) -> Unicode.GeneralCategory? {
        Unicode.Scalar(character)?.properties.generalCategory
    }
    private static func isOpening(_ character: unichar) -> Bool {
        if character < 128 { return opening[Int(character)] }
        return [.openPunctuation, .initialPunctuation].contains(category(character))
    }
    private static func isEnding(_ character: unichar) -> Bool {
        if character < 128 { return ending[Int(character)] }
        return [.closePunctuation, .finalPunctuation].contains(category(character))
    }
    /// Accents and the like, which are drawn on the character before them.
    private static func isCombining(_ character: unichar) -> Bool {
        guard character >= 0x300 else { return false }
        return character == 0x200D || [.nonspacingMark, .spacingMark, .enclosingMark].contains(category(character))
    }

    static func isAllowed(after index: Int, in text: NSString) -> Bool {
        let character = text.character(at: index)
        let isSpace = isSpace(character)
        guard isSpace || isPunctuation(character) else { return false }
        guard index + 1 < text.length else { return true }
        let next = text.character(at: index + 1)
        if isCombining(next) { return false }
        if isSpace { return true }

        let isBackslash = character == 0x5C
        if isBackslash || isOpening(character) || isEnding(next) || next == character { return false }
        if next == 0x22 || next == 0x27 {
            // A closing quote stays with what it closes.
            guard index + 2 < text.length else { return false }
            let after = text.character(at: index + 2)
            if Self.isSpace(after) || isEnding(after) { return false }
        }
        // What starts a word belongs to it: quotes, **, --, # or a path's first slash.
        var before = index - 1
        while before >= 0, index - before < 16, isPunctuation(text.character(at: before)) { before -= 1 }
        if before < 0 || Self.isSpace(text.character(at: before)) { return false }

        guard isLetter(next) else { return true }
        if character == 0x2C || character == 0x3A {  // 1,000 and 12:30
            return !(isDigit(next) && isDigit(text.character(at: index - 1)))
        }
        // Not in 3.14, e.g., don't or snake_case.
        return character < 128 ? separators[Int(character)] : character != 0x2019
    }
}
