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
    public var id: ObjectIdentifier { ObjectIdentifier(self) }

    /// Everything about how the line is laid out. A large file has hundreds of thousands of lines of which few are ever
    /// shown, so only those have this.
    private final class Layout {
        let typesetter = Typesetter()
        /// A very long line's last layout, of which parts still hold.
        var kept: LongLayout?
        /// What a very long line that can't be laid out in parts was last laid out for.
        var whole: (length: Int, display: DisplayData)?
    }
    private var layout: Layout?
    /// A line that isn't laid out has no fragments, and nothing changes these.
    private static let nothing = Typesetter()

    /// Room for something else around the line's text, set with ``TextLayoutManager/setSpaces(_:)``. The line's position and
    /// height include it.
    public internal(set) var spaceAbove: CGFloat = 0, spaceBelow: CGFloat = 0

    /// How wide the line was when last laid out. Kept when its layout is thrown away, so the view doesn't narrow
    /// because a line out of sight changed colour.
    private(set) var width: CGFloat = 0
    /// Not a number until it is known.
    private var lastMaxWidth = CGFloat.nan
    var maxWidth: CGFloat? { lastMaxWidth.isNaN ? nil : lastMaxWidth }
    private var needsLayout: Bool = true
    /// Whether the line was laid out, and that was thrown away since because the line went out of sight. The layout
    /// manager makes it again when something asks about the line.
    private(set) var isAway = false
    var hasLayout: Bool { layout != nil }

    var typesetter: Typesetter {
        assert(!isAway, "The layout manager has to restore the line first.")
        return layout?.typesetter ?? Self.nothing
    }

    /// The line fragments contained by this text line.
    public var lineFragments: TextLineStorage<LineFragment> {
        typesetter.lineFragments
    }

    /// Marks this line as needing layout and clears all typesetting data.
    public func setNeedsLayout() {
        needsLayout = true
        isAway = false
        layout = nil
    }

    /// Throws the layout away once the line is out of sight. It would be made again before it is shown in any case, but
    /// not that of a very long line.
    func putAway() {
        guard let layout, !needsLayout, layout.typesetter.long == nil, layout.whole == nil else { return }
        self.layout = nil
        isAway = true
    }

    /// Whether this is a very long line that was laid out in parts.
    var isLong: Bool { layout?.typesetter.long != nil }

    /// Marks this line as needing layout because of a change in only a part of it.
    /// - Parameters:
    ///   - range: What changed, relative to the line as it is now.
    ///   - length: The line's length now.
    func setNeedsLayout(in range: NSRange, length: Int) {
        let last = layout?.kept ?? layout?.typesetter.long
        setNeedsLayout()
        guard var last else { return }
        last.prefix = min(last.prefix, max(0, range.location))
        last.suffix = min(last.suffix, max(0, length - range.max))
        keep(last)
    }

    /// Whether some of the line, out of sight, still has to be wrapped again after an edit.
    var isUnfinished: Bool { (layout?.kept ?? layout?.typesetter.long)?.stopgap != nil }

    private func keep(_ last: LongLayout) {
        let new = Layout()
        new.kept = last
        layout = new
    }

    /// Marks this line as needing layout from where the last one stopped.
    func continueLayout() {
        guard var last = layout?.kept ?? layout?.typesetter.long, let stopgap = last.stopgap else { return }
        // Everything holds but the stopgap itself.
        last.prefix = min(last.prefix, stopgap.end + 1)
        last.suffix = min(last.suffix, last.length - stopgap.start)
        setNeedsLayout()
        keep(last)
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
        let layout = self.layout ?? Layout()
        let typesetter = layout.typesetter
        // Nothing changed in a very long line, so its layout is as good as new.
        if !needsLayout, markedRanges == nil, let long = typesetter.long, long.length == range.length,
           long.fits(displayData) { return }
        // The same for one that had to be laid out whole.
        let isPlain = markedRanges == nil && attachments.isEmpty && range.length > LongText.threshold
        if !needsLayout, isPlain, let whole = layout.whole, whole.length == range.length,
           whole.display == displayData { return }

        // Text being composed is marked, and only for as long as it is.
        if markedRanges != nil || !typesetter.typesetLong(
            stringRef, documentRange: range, displayData: displayData, attachments: attachments, reusing: layout.kept
        ) {
            typesetter.typeset(
                stringRef.attributedSubstring(from: range),
                documentRange: range,
                displayData: displayData,
                markedRanges: markedRanges,
                attachments: attachments
            )
        }
        layout.kept = nil
        layout.whole = isPlain && typesetter.long == nil ? (range.length, displayData) : nil
        self.layout = layout
        isAway = false
        lastMaxWidth = displayData.maxWidth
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
