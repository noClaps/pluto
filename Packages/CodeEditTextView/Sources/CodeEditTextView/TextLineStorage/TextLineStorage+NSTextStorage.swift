//
//  TextLineStorage+NSTextStorage.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 8/21/23.
//

import AppKit

extension TextLineStorage where Data == TextLine {
    /// Builds the line storage object from the given `NSTextStorage`.
    /// - Parameters:
    ///   - textStorage: The text storage object to use.
    ///   - estimatedLineHeight: The estimated height of each individual line.
    func buildFromTextStorage(_ textStorage: NSTextStorage, estimatedLineHeight: CGFloat) {
        let ends = Self.lineEnds(in: textStorage.mutableString)
        let length = textStorage.length
        // What follows the last line break is a line too, even if there is nothing.
        let count = ends.count + 1
        build(count: count, estimatedLineHeight: estimatedLineHeight) { index in
            let start = index > 0 ? ends[index - 1] : 0
            return BuildItem(
                data: TextLine(), length: (index < ends.count ? ends[index] : length) - start, height: estimatedLineHeight
            )
        }
    }

    /// Where the lines of a text end, after their line breaks. Large texts are gone through on all cores.
    static func lineEnds(in string: NSString) -> [Int] {
        let length = string.length
        var text = [unichar](repeating: 0, count: length)
        string.getCharacters(&text, range: NSRange(location: 0, length: length))
        let part = Swift.max(1 << 18, length / 16 + 1)
        let parts = LongText.onAllCores((length + part - 1) / part) { [text] number -> [Int] in
            var ends: [Int] = []
            text.withUnsafeBufferPointer { text in
                for index in (number * part)..<Swift.min(length, (number + 1) * part) {
                    let character = text[index]
                    // Nearly every character is past these.
                    guard character <= 13 || character == 0x85 || character == 0x2028 || character == 0x2029 else { continue }
                    if character == 10 || character >= 0x85
                        || character == 13 && !(index + 1 < length && text[index + 1] == 10) {
                        ends.append(index + 1)
                    }
                }
            }
            return ends
        }
        return parts.count == 1 ? parts[0] : Array(parts.joined())
    }
}
