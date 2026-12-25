//
//  TypesetContext.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 4/24/25.
//

import AppKit

/// Represents partial parsing state for typesetting a line. Used once during typesetting and then discarded.
/// Contains a few methods for appending data or popping the current line data.
struct TypesetContext {
    let documentRange: NSRange
    let displayData: TextLine.DisplayData

    /// Accumulated generated line fragments.
    var lines: [TextLineStorage<LineFragment>.BuildItem] = []
    var maxHeight: CGFloat = 0
    /// The current fragment typesetting context.
    /// The tallest attachment on the current fragment.
    var attachmentHeight: CGFloat = 0
    /// The furthest that attachments with a baseline reach above and below it.
    var attachmentReach: (above: CGFloat, below: CGFloat) = (0, 0)
    var fragmentContext = LineFragmentTypesetContext(start: 0, width: 0.0, height: 0.0, descent: 0.0)

    /// Tracks the current position when laying out runs
    var currentPosition: Int = 0

    /// Where the current fragment starts, and how wide it may be.
    var indent: CGFloat { (lines.isEmpty ? displayData.indent?.first : displayData.indent?.rest) ?? 0 }
    var maxWidth: CGFloat {
        guard let starts = displayData.indent else { return displayData.maxWidth }
        let room = indent + starts.trailing > 0
            ? max(40, displayData.maxWidth - indent - starts.trailing) : displayData.maxWidth
        return starts.leading > 0 ? min(room, starts.column) : room
    }
    /// How far the text of the current fragment is moved, when it doesn't start at the left.
    private var shift: CGFloat {
        guard let leading = displayData.indent?.leading, leading > 0, maxWidth.isFinite else { return 0 }
        var width = fragmentContext.width
        if case .text(let line) = fragmentContext.contents.last?.data { width -= CTLineGetTrailingWhitespaceWidth(line) }
        return max(0, (maxWidth - width) * leading * 2).rounded() / 2
    }

    // MARK: - Fragment Context Modification

    /// Appends an attachment to the current ``fragmentContext``
    /// - Parameter attachment: The type-erased attachment to append.
    mutating func appendAttachment(_ attachment: AnyTextAttachment) {
        // Check if we can append this attachment to the current line
        if !fragmentContext.contents.isEmpty, fragmentContext.width + attachment.width > maxWidth {
            popCurrentData()
        }
        if let height = attachment.attachment.height {
            if let below = attachment.attachment.descent {
                attachmentReach = (max(attachmentReach.above, height - below), max(attachmentReach.below, below))
            } else {
                attachmentHeight = max(attachmentHeight, height)
            }
        }

        // Add the attachment to the current line
        fragmentContext.contents.append(
            .init(data: .attachment(attachment: attachment), width: attachment.width)
        )
        fragmentContext.width += attachment.width
        currentPosition += attachment.range.length
        if attachment.attachment.endsLine { popCurrentData() }
    }

    /// Appends a text range to the current ``fragmentContext``
    /// - Parameters:
    ///   - typesettingRange: The range relative to the typesetter for the current fragment context.
    ///   - lineBreak: The position that the text fragment should end at, relative to the typesetter's range.
    ///   - typesetData: Data received from the typesetter.
    mutating func appendText(typesettingRange: NSRange, lineBreak: Int, typesetData: CTLineTypesetData) {
        fragmentContext.contents.append(
            .init(data: .text(line: typesetData.ctLine), width: typesetData.width)
        )
        fragmentContext.width += typesetData.width
        fragmentContext.height = max(typesetData.height, fragmentContext.height)
        fragmentContext.descent = max(typesetData.descent, fragmentContext.descent)
        currentPosition = lineBreak + typesettingRange.location
    }

    // MARK: - Pop Fragments

    /// Pop the current fragment state into a new line fragment, and reset the fragment state.
    mutating func popCurrentData() {
        let multiplier = displayData.lineHeightMultiplier
        let textHeight = fragmentContext.height == 0
            ? displayData.estimatedLineHeight / multiplier
            : fragmentContext.height
        // The blank part of a line is kept as it is, and used first.
        let blank = textHeight * (multiplier - 1) / 2
        let above = max(0, attachmentReach.above - (textHeight - fragmentContext.descent) - blank)
        let below = max(0, attachmentReach.below - fragmentContext.descent - blank)
        let start = indent + shift
        let fragment = LineFragment(
            contents: fragmentContext.contents,
            width: start + fragmentContext.width,
            height: max(textHeight + above + below, attachmentHeight / multiplier),
            descent: fragmentContext.descent + below,
            lineHeightMultiplier: multiplier
        )
        fragment.indent = start
        if above + below > 0 && attachmentHeight <= fragment.height + 2 * blank {
            fragment.scaledHeight = fragment.height + 2 * blank
        }
        lines.append(
            .init(data: fragment, length: currentPosition - fragmentContext.start, height: fragment.scaledHeight)
        )
        maxHeight = max(maxHeight, fragment.scaledHeight)
        attachmentHeight = 0
        attachmentReach = (0, 0)

        fragmentContext.clear()
        fragmentContext.start = currentPosition
    }
}
