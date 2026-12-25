//
//  TextLine.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 6/21/23.
//

import Foundation
import AppKit

/// Represents a displayable line of text.
public final class TextLine: Identifiable, Equatable {
    /// Given out when it is first asked for. While a large file opens, all cores would wait for each other's numbers.
    public var id: SerialID {
        if let madeID { return madeID }
        let new = SerialID()
        madeID = new
        return new
    }
    private var madeID: SerialID?
    private var needsLayout: Bool = true
    var maxWidth: CGFloat?
    /// How wide the line was when last laid out. Kept when its layout is thrown away, so the view doesn't narrow
    /// because a line out of sight changed colour.
    private(set) var width: CGFloat = 0
    /// Made when it is first needed, since most lines of a large file never are.
    private var madeTypesetter: Typesetter?
    private(set) var typesetter: Typesetter {
        get {
            if let madeTypesetter { return madeTypesetter }
            let new = Typesetter()
            madeTypesetter = new
            return new
        }
        set { madeTypesetter = newValue }
    }

    /// The line fragments contained by this text line.
    public var lineFragments: TextLineStorage<LineFragment> {
        typesetter.lineFragments
    }

    /// Marks this line as needing layout and clears all typesetting data.
    public func setNeedsLayout() {
        needsLayout = true
        madeTypesetter = nil
        kept = nil
    }

    /// A very long line's last layout, of which parts still hold.
    private var kept: LongLayout?

    /// What a very long line that can't be laid out in parts was last laid out for.
    private var whole: (length: Int, display: DisplayData)?

    /// Whether this is a very long line that was laid out in parts.
    var isLong: Bool { typesetter.long != nil }

    /// Marks this line as needing layout because of a change in only a part of it.
    /// - Parameters:
    ///   - range: What changed, relative to the line as it is now.
    ///   - length: The line's length now.
    func setNeedsLayout(in range: NSRange, length: Int) {
        let last = kept ?? typesetter.long
        setNeedsLayout()
        guard var layout = last else { return }
        layout.prefix = min(layout.prefix, max(0, range.location))
        layout.suffix = min(layout.suffix, max(0, length - range.max))
        kept = layout
    }

    /// Whether some of the line, out of sight, still has to be wrapped again after an edit.
    var isUnfinished: Bool { (kept ?? typesetter.long)?.stopgap != nil }

    /// Marks this line as needing layout from where the last one stopped.
    func continueLayout() {
        guard var layout = kept ?? typesetter.long, let stopgap = layout.stopgap else { return }
        // Everything holds but the stopgap itself.
        layout.prefix = min(layout.prefix, stopgap.end + 1)
        layout.suffix = min(layout.suffix, layout.length - stopgap.start)
        setNeedsLayout()
        kept = layout
    }

    /// Determines if the line needs to be laid out again.
    /// - Parameter maxWidth: The new max width to check.
    /// - Returns: True, if this line has been marked as needing layout using ``TextLine/setNeedsLayout()`` or if the
    ///            line needs to find new line breaks due to a new constraining width.
    func needsLayout(maxWidth: CGFloat) -> Bool {
        needsLayout // Force layout
        || (
            // Both max widths we're comparing are finite
            maxWidth.isFinite
            && (self.maxWidth ?? 0.0).isFinite
            && maxWidth != (self.maxWidth ?? 0.0)
        )
    }

    /// Prepares the line for display, generating all potential line breaks and calculating the real height of the line.
    /// - Parameters:
    ///   - displayData: Information required to display a text line.
    ///   - range: The range this text range represents in the entire document.
    ///   - stringRef: A reference to the string storage for the document.
    ///   - markedRanges: Any marked ranges in the line.
    ///   - attachments: Any attachments overlapping the line range.
    public func prepareForDisplay(
        displayData: DisplayData,
        range: NSRange,
        stringRef: NSTextStorage,
        markedRanges: MarkedRanges?,
        attachments: [AnyTextAttachment]
    ) {
        var displayData = displayData
        if range.length > 0 {
            let indent = stringRef.attribute(.lineIndent, at: range.location, effectiveRange: nil) as? LineIndent
            displayData.indent = indent?.starts(in: range, of: stringRef, attachments: attachments)
        }
        // Nothing changed in a very long line, so its layout is as good as new.
        if !needsLayout, markedRanges == nil, let long = typesetter.long, long.length == range.length,
           long.fits(displayData) { return }
        // The same for one that had to be laid out whole.
        let isPlain = markedRanges == nil && attachments.isEmpty && range.length > LongText.threshold
        if !needsLayout, isPlain, let whole, whole.length == range.length, whole.display == displayData { return }

        // Text being composed is marked, and only for as long as it is.
        if markedRanges != nil || !typesetter.typesetLong(
            stringRef, documentRange: range, displayData: displayData, attachments: attachments, reusing: kept
        ) {
            typesetter.typeset(
                stringRef.attributedSubstring(from: range),
                documentRange: range,
                displayData: displayData,
                markedRanges: markedRanges,
                attachments: attachments
            )
        }
        kept = nil
        whole = isPlain && !isLong ? (range.length, displayData) : nil
        self.maxWidth = displayData.maxWidth
        width = lineFragments.reduce(0) { max($0, $1.data.width) }
        needsLayout = false
    }

    public static func == (lhs: TextLine, rhs: TextLine) -> Bool {
        lhs === rhs
    }

    /// Contains all required data to perform a typeset and layout operation on a text line.
    public struct DisplayData: Equatable {
        public let maxWidth: CGFloat
        public let lineHeightMultiplier: CGFloat
        public let estimatedLineHeight: CGFloat
        public let breakStrategy: LineBreakStrategy
        /// Where the line's fragments start, if not at the edge.
        var indent: LineIndent.Starts?

        public init(
            maxWidth: CGFloat,
            lineHeightMultiplier: CGFloat,
            estimatedLineHeight: CGFloat,
            breakStrategy: LineBreakStrategy = .character
        ) {
            self.maxWidth = maxWidth
            self.lineHeightMultiplier = lineHeightMultiplier
            self.estimatedLineHeight = estimatedLineHeight
            self.breakStrategy = breakStrategy
        }
    }
}
