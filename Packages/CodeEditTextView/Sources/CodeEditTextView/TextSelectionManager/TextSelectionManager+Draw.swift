//
//  TextSelectionManager+Draw.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 1/12/25.
//

import AppKit

extension TextSelectionManager {
    /// Draws line backgrounds and selection rects for each selection in the given rect.
    /// - Parameter rect: The rect to draw in.
    public func drawSelections(in rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        var highlightedLines: Set<TextLine.ID> = []
        // For each selection in the rect
        for textSelection in textSelections {
            if textSelection.range.isEmpty {
                drawHighlightedLine(
                    in: rect,
                    for: textSelection,
                    context: context,
                    highlightedLines: &highlightedLines
                )
            } else {
                drawSelectedRange(in: rect, for: textSelection, context: context)
            }
        }
        context.restoreGState()
    }

    /// Draws a highlighted line in the given rect.
    /// - Parameters:
    ///   - rect: The rect to draw in.
    ///   - textSelection: The selection to draw.
    ///   - context: The context to draw in.
    ///   - highlightedLines: The set of all lines that have already been highlighted, used to avoid highlighting lines
    ///                       twice and updated if this function comes across a new line id.
    private func drawHighlightedLine(
        in rect: NSRect,
        for textSelection: TextSelection,
        context: CGContext,
        highlightedLines: inout Set<TextLine.ID>
    ) {
        guard let linePosition = layoutManager?.textLineForOffset(textSelection.range.location),
              !highlightedLines.contains(linePosition.data.id) else {
            return
        }
        highlightedLines.insert(linePosition.data.id)
        context.saveGState()

        let insetXPos = max(rect.minX, edgeInsets.left)
        let maxWidth = (textView?.frame.width ?? 0) - insetXPos - edgeInsets.right

        let selectionRect = CGRect(
            x: insetXPos,
            y: linePosition.textY,
            width: min(rect.width, maxWidth),
            height: linePosition.textHeight
        ).pixelAligned

        if selectionRect.intersects(rect) {
            context.setFillColor(selectedLineBackgroundColor.cgColor)
            context.fill(selectionRect)
        }
        context.restoreGState()
    }

    /// Draws a selected range in the given context.
    /// - Parameters:
    ///   - rect: The rect to draw in.
    ///   - range: The range to highlight.
    ///   - context: The context to draw in.
    private func drawSelectedRange(in rect: NSRect, for textSelection: TextSelection, context: CGContext) {
        context.saveGState()

        let fillColor = (textView?.isFirstResponder ?? false)
        ? selectionBackgroundColor.cgColor
        : selectionBackgroundColor.grayscale.cgColor

        NSGraphicsContext.current?.cgContext.setFillColor(fillColor)

        for path in outlines(for: textSelection.range) { path.fill() }
        context.restoreGState()
    }

    /// The visible part of a range as rounded shapes, one per run of touching lines. A selected line break shows as
    /// one extra character.
    public func outlines(for range: NSRange, radius: CGFloat = 4) -> [NSBezierPath] {
        guard let layoutManager, let range = range.intersection(delegate?.visibleTextRange ?? .zero) else { return [] }
        let breakWidth = ("0" as NSString).size(withAttributes: textView?.typingAttributes ?? [:]).width
        var shapes: [NSBezierPath] = [], group: [CGRect] = []
        for line in layoutManager.linesInRange(range) {
            layoutManager.restore(line)
            for fragment in line.data.lineFragments {
                let full = NSRange(location: line.range.location + fragment.range.location, length: fragment.range.length)
                let start = max(full.location, range.location), end = min(full.max, range.max)
                guard start < end else { continue }
                let left = start == full.location ? 0 : fragment.data._xPos(for: start - full.location)
                let right = end < full.max ? fragment.data._xPos(for: end - full.location) : fragment.data.width
                let isLast = full.max == line.range.max
                let hasBreak = isLast && end == full.max && end < layoutManager.lineStorage.length
                let rect = CGRect(
                    x: left + layoutManager.edgeInsets.left,
                    y: line.textY + fragment.yPos,
                    width: right - left + (hasBreak ? breakWidth : 0),
                    height: fragment.height
                )
                guard rect.width > 0 else { continue }
                if let previous = group.last, previous.minX >= rect.maxX || previous.maxX <= rect.minX {
                    shapes.append(Self.outline(group, radius: radius))
                    group = []
                }
                group.append(rect)
            }
        }
        if !group.isEmpty { shapes.append(Self.outline(group, radius: radius)) }
        return shapes
    }

    /// One outline around stacked line rectangles, rounding both outer and inner corners.
    private static func outline(_ rects: [CGRect], radius: CGFloat) -> NSBezierPath {
        var points = rects.flatMap { [CGPoint(x: $0.maxX, y: $0.minY), CGPoint(x: $0.maxX, y: $0.maxY)] }
        points += rects.reversed().flatMap { [CGPoint(x: $0.minX, y: $0.maxY), CGPoint(x: $0.minX, y: $0.minY)] }
        var kept: [CGPoint] = []
        for point in points { // drop repeated points and points in the middle of a straight edge
            while kept.count >= 1 {
                let previous = kept[kept.count - 1]
                if previous == point { kept.removeLast(); continue }
                guard kept.count >= 2 else { break }
                let before = kept[kept.count - 2]
                let straight = (before.x == previous.x && previous.x == point.x)
                    || (abs(before.y - previous.y) < 0.01 && abs(previous.y - point.y) < 0.01)
                if straight { kept.removeLast() } else { break }
            }
            kept.append(point)
        }
        let path = NSBezierPath(), count = kept.count
        guard count > 2 else { return path }
        path.move(to: CGPoint(x: (kept[count - 1].x + kept[0].x) / 2, y: (kept[count - 1].y + kept[0].y) / 2))
        for index in 0..<count {
            let before = kept[(index + count - 1) % count], point = kept[index], after = kept[(index + 1) % count]
            path.appendArc(from: point, to: after, radius: min(
                radius,
                hypot(point.x - before.x, point.y - before.y) / 2,
                hypot(after.x - point.x, after.y - point.y) / 2
            ))
        }
        path.close()
        return path
    }
}
