//
//  LineIndent.swift
//  CodeEditTextView
//

import AppKit

/// Where a line's text starts, and that of the lines it wraps into. Set with `.lineIndent` on the line's first character.
///
/// What stands before the text, such as the marker of a list item, ends right where the text starts. How wide it is can
/// differ between the views of one text, since each has attachments of its own.
public final class LineIndent: NSObject {
    public let width: CGFloat
    /// How many characters stand before the text.
    public let prefix: Int
    /// How much earlier than others the line wraps.
    public let trailing: CGFloat
    /// Which part of the free space stands before the text: 0 for none, 0.5 to centre it, 1 to move it to the right.
    public let leading: CGFloat
    /// How wide a line whose text is moved like that can be.
    public let column: CGFloat

    public init(
        _ width: CGFloat, prefix: Int, trailing: CGFloat = 0, leading: CGFloat = 0, column: CGFloat = .infinity
    ) {
        self.leading = leading
        self.column = column
        self.trailing = trailing
        self.width = width
        self.prefix = prefix
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? LineIndent else { return false }
        return other.width == width && other.prefix == prefix && other.trailing == trailing
            && other.leading == leading && other.column == column
    }

    public override var hash: Int { width.hashValue ^ prefix }

    /// Where the fragments of a line start.
    struct Starts: Equatable {
        var first: CGFloat, rest: CGFloat, trailing: CGFloat, leading: CGFloat, column: CGFloat
    }

    func starts(in range: NSRange, of storage: NSTextStorage, attachments: [AnyTextAttachment]) -> Starts {
        let end = range.location + min(prefix, range.length)
        var position = range.location
        var taken: CGFloat = 0
        func text(to stop: Int) {
            guard stop > position else { return }
            let text = storage.attributedSubstring(from: NSRange(start: position, end: stop))
            taken += CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
        }
        for attachment in attachments where attachment.range.location >= position && attachment.range.location < end {
            text(to: attachment.range.location)
            taken += attachment.width
            position = attachment.range.max
        }
        text(to: end)
        return Starts(
            first: max(0, (width - taken) * 2).rounded() / 2, rest: width, trailing: trailing, leading: leading,
            column: column
        )
    }
}

public extension NSAttributedString.Key {
    static let lineIndent = NSAttributedString.Key("CodeEditLineIndent")
}
