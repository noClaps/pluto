//
//  TextView+Layout.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 6/15/24.
//

import CoreText
import Foundation

extension TextView {
    open override func layout() {
        super.layout()
        layoutManager.layoutLines()
        selectionManager.updateSelectionViews(skipTimerReset: true)
    }

    open override class var isCompatibleWithResponsiveScrolling: Bool {
        true
    }

    open override func prepareContent(in rect: NSRect) {
        needsLayout = true
        super.prepareContent(in: rect)
    }

    open override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isSelectable {
            selectionManager.drawSelections(in: dirtyRect)
        }
        emphasisManager?.updateLayerBackgrounds()
    }

    override open var isFlipped: Bool {
        true
    }

    override public var visibleRect: NSRect {
        if let scrollView {
            var rect = scrollView.documentVisibleRect
            rect.origin.y += scrollView.contentInsets.top
            return rect.pixelAligned
        } else {
            return super.visibleRect
        }
    }

    public var visibleTextRange: NSRange? {
        let minY = max(visibleRect.minY, 0)
        let maxY = min(visibleRect.maxY, layoutManager.estimatedHeight())
        guard let minYLine = layoutManager.textLineForPosition(minY),
              let maxYLine = layoutManager.textLineForPosition(maxY) else {
            return nil
        }
        // Of a very long line only the part in sight counts, and a little more so that no shape ends at the edge.
        var start = minYLine.range.location, end = maxYLine.range.max
        if !wrapLines {
            if minYLine.range.length > Self.longLine, let piece = piece(atX: startX(of: minYLine), in: minYLine) {
                start = piece.location
            }
            if maxYLine.range.length > Self.longLine, let piece = piece(atX: endX(of: maxYLine), in: maxYLine) {
                end = max(start, min(end, piece.max))
            }
        } else {
            if minYLine.range.length > Self.longLine, let range = fragment(atY: minY, in: minYLine) {
                start = range.location
            }
            if maxYLine.range.length > Self.longLine, let range = fragment(atY: maxY, in: maxYLine) {
                end = max(start, range.max)
            }
        }
        return NSRange(start: start, end: end)
    }

    /// Lays out very long lines in the view now, so that ``visibleTextRange`` can tell which part of them shows.
    public func layOutLongLines() {
        for line in layoutManager.linesStartingAt(max(visibleRect.minY, 0), until: visibleRect.maxY)
            where line.range.length > Self.longLine && line.data.lineFragments.isEmpty {
            layoutManager.layoutLines()
            return
        }
    }

    /// What is visible, without the parts of very long lines that are out of sight.
    public var visibleTextRanges: [NSRange] {
        guard let whole = visibleTextRange else { return [] }
        guard !wrapLines else { return [whole] }
        var ranges: [NSRange] = []
        for line in layoutManager.linesInRange(whole) {
            var range = line.range
            if range.length > Self.longLine {
                let start = piece(atX: startX(of: line), in: line)?.location ?? range.location
                let isPast = line.data.lineFragments.first.map { $0.data.width <= visibleRect.minX - 100 } ?? false
                let end = piece(atX: endX(of: line), in: line)?.max ?? range.max
                range = isPast ? NSRange(location: range.max, length: 0) : NSRange(start: start, end: max(start, end))
            }
            if let last = ranges.last, last.max == range.location {
                ranges[ranges.count - 1] = last.union(range)
            } else {
                ranges.append(range)
            }
        }
        return ranges
    }

    /// Lines longer than this are treated as visible only in part.
    static let longLine = 4096

    /// A little outside the edge of the view where the text in sight starts, and where it ends.
    private func startX(of line: TextLineStorage<TextLine>.TextLinePosition) -> CGFloat {
        line.data.lineFragments.first?.data.isReversed ?? false ? visibleRect.maxX + 100 : visibleRect.minX - 100
    }
    private func endX(of line: TextLineStorage<TextLine>.TextLinePosition) -> CGFloat {
        line.data.lineFragments.first?.data.isReversed ?? false ? visibleRect.minX - 100 : visibleRect.maxX + 100
    }

    /// The character at a horizontal position in a line, or its whole piece if some of that runs from right to left, since
    /// it isn't in the order it's seen in then. Or nil if it's past the line's end or not laid out.
    private func piece(atX xPos: CGFloat, in line: TextLineStorage<TextLine>.TextLinePosition) -> NSRange? {
        guard let fragment = line.data.lineFragments.first, xPos >= 0, xPos < fragment.data.width else { return nil }
        guard let (content, position) = fragment.data.findContent(atX: xPos - layoutManager.edgeInsets.left) else {
            return nil
        }
        let start = line.range.location + fragment.range.location + position.offset
        if case .text(let ctLine) = content.data, content.length <= LongText.threshold,
           !ctLine.runs.contains(where: {
               CTRunGetStatus($0).contains(.rightToLeft)
           }) {
            let offset = fragment.data.table(of: ctLine).offset(atX: xPos - layoutManager.edgeInsets.left - position.xPos)
            return NSRange(location: start + min(max(0, offset), content.length - 1), length: 1)
        }
        return NSRange(location: start, length: content.length)
    }

    /// The range of the fragment at a vertical position in a wrapped line.
    private func fragment(atY yPos: CGFloat, in line: TextLineStorage<TextLine>.TextLinePosition) -> NSRange? {
        line.data.lineFragments.getLine(atPosition: min(max(0, yPos - line.textY), line.textHeight - 0.5))?
            .range.translate(location: line.range.location)
    }

    public func updatedViewport(_ newRect: CGRect) {
        if !updateFrameIfNeeded() {
            layoutManager.layoutLines()
        }
        // Only matters while characters are being composed here, and the first call in a program loads a lot.
        if isFirstResponder, hasMarkedText() { inputContext?.invalidateCharacterCoordinates() }
    }

    /// Updates the view's frame if needed depending on wrapping lines, a new maximum width, or changed available size.
    /// - Returns: Whether or not the view was updated.
    @discardableResult
    public func updateFrameIfNeeded() -> Bool {
        var availableSize = scrollView?.contentSize ?? .zero
        availableSize.height -= (scrollView?.contentInsets.top ?? 0) + (scrollView?.contentInsets.bottom ?? 0)

        let extraHeight = availableSize.height * overscrollAmount
        let newHeight = max(layoutManager.estimatedHeight() + extraHeight, availableSize.height, 0)
        // Room for the cursor after the longest line, as much as scrolling to it asks for.
        let newWidth = layoutManager.estimatedWidth() + 20

        var didUpdate = false

        if newHeight >= availableSize.height && frame.size.height != newHeight {
            frame.size.height = newHeight
            // No need to update layout after height adjustment
        }

        if wrapLines && frame.size.width != availableSize.width {
            frame.size.width = availableSize.width
            didUpdate = true
        } else if !wrapLines && frame.size.width != max(newWidth, availableSize.width) {
            frame.size.width = max(newWidth, availableSize.width)
            didUpdate = true
        }

        if didUpdate {
            needsLayout = true
            needsDisplay = true
            // Only wrapped lines depend on the width.
            if wrapLines { layoutManager.setNeedsLayout() }
        }

        if isSelectable {
            selectionManager?.updateSelectionViews()
        }

        return didUpdate
    }
}
