//
//  SelectionManipulation+Vertical.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 5/11/24.
//

import Foundation

package extension TextSelectionManager {
    // MARK: - Vertical Methods

    /// Extends a selection from the given offset vertically to the destination.
    /// - Parameters:
    ///   - offset: The offset to extend from.
    ///   - destination: The destination to extend to.
    ///   - up: Set to true if extending up.
    ///   - suggestedXPos: The suggested x position to stick to.
    /// - Returns: The range of the extended selection.
    func extendSelectionVertical(
        from offset: Int,
        destination: Destination,
        up: Bool,
        suggestedXPos: CGFloat?
    ) -> NSRange {
        // From the first row up is the beginning of the document, and from the last one down is its end.
        if destination == .character || destination == .page, isOnLastRow(offset, up: up) {
            return up ? NSRange(location: 0, length: offset) : NSRange(start: offset, end: textStorage?.length ?? offset)
        }

        switch destination {
        case .character:
            return extendSelectionVerticalCharacter(from: offset, up: up, suggestedXPos: suggestedXPos)
        case .word, .line, .visualLine:
            return extendSelectionVerticalLine(from: offset, up: up)
        case .page:
            return extendSelectionPage(from: offset, delta: up ? 1 : -1, suggestedXPos: suggestedXPos)
        case .document:
            if up {
                return NSRange(location: 0, length: offset)
            } else {
                return NSRange(start: offset, end: (textStorage?.length ?? offset))
            }
        }
    }

    /// Whether there is no row further up or down. A wrapped line has several rows.
    private func isOnLastRow(_ offset: Int, up: Bool) -> Bool {
        guard let layoutManager, let line = layoutManager.textLineForOffset(offset),
              line.index == (up ? 0 : layoutManager.lineStorage.count - 1) else { return false }
        layoutManager.restore(line)
        let rows = line.data.typesetter.lineFragments
        // The end of the document is behind the last row.
        let row = rows.getLine(atOffset: offset - line.range.location)?.index ?? rows.count - 1
        return up ? row <= 0 : row == rows.count - 1
    }

    /// Extends the selection to the nearest character vertically.
    /// - Parameters:
    ///   - offset: The offset to extend from.
    ///   - up: Set to true if extending up.
    ///   - suggestedXPos: The suggested x position to stick to.
    /// - Returns: The range of the extended selection.
    private func extendSelectionVerticalCharacter(
        from offset: Int,
        up: Bool,
        suggestedXPos: CGFloat?
    ) -> NSRange {
        guard let layoutManager, let rect = layoutManager.rectForOffset(offset),
              var newOffset = layoutManager.textOffsetAtPoint(
                CGPoint(
                    x: suggestedXPos ?? rect.minX,
                    // Just past this row, since rows can have any height.
                    y: layoutManager.skippingSpace(up ? rect.minY - 1 : rect.maxY + 1, up: up)
                )
              ) else {
            return NSRange(location: offset, length: 0)
        }
        // Several lines drawn as one thing are entered from below at the last of them.
        if up, let text = textStorage?.string as? NSString,
           let block = layoutManager.attachments.getAttachmentsStartingIn(NSRange(location: newOffset, length: 1)).first,
           !block.attachment.isAtomic, block.range.location == newOffset, block.range.max <= offset {
            let last = text.lineRange(for: NSRange(location: block.range.max - 1, length: 0)).location
            if last > newOffset { newOffset = last }
        }

        return NSRange(
            location: up ? newOffset : offset,
            length: up ? offset - newOffset : newOffset - offset
        )
    }

    /// Extends the selection to the beginning or end of the *entire* line, not the row. There, it stays.
    ///
    /// - Parameters:
    ///   - offset: The offset to extend from.
    ///   - up: Set to true for the beginning of the line.
    /// - Returns: The range of the extended selection.
    private func extendSelectionVerticalLine(
        from offset: Int,
        up: Bool
    ) -> NSRange {
        guard let line = layoutManager?.textLineForOffset(offset),
              let text = textStorage?.substring(from: line.range) else {
            return NSRange(location: offset, length: 0)
        }
        let end = line.range.max - (LineEnding(line: text)?.length ?? 0)
        return up ? NSRange(start: line.range.location, end: offset) : NSRange(start: offset, end: max(offset, end))
    }

    /// Extends a selection one "page" long.
    /// - Parameters:
    ///   - offset: The location to start extending the selection from.
    ///   - delta: The direction the selection should be extended. `1` for forwards, `-1` for backwards.
    /// - Returns: The range of the extended selection.
    private func extendSelectionPage(from offset: Int, delta: Int, suggestedXPos: CGFloat?) -> NSRange {
        guard let textView = textView,
              let layoutManager,
              let currentYPos = layoutManager.rectForOffset(offset)?.origin.y else {
            return NSRange(location: offset, length: 0)
        }

        let pageHeight = textView.visibleRect.height

        // Grab the line where the next selection should be. Then use the suggestedXPos to find where in the line the
        // selection should be extended to.
        layoutManager.layoutLines(
            in: NSRect(x: 0, y: currentYPos, width: layoutManager.maxLineWidth, height: pageHeight)
        )
        guard let nextPageOffset = layoutManager.textOffsetAtPoint(CGPoint(
            x: suggestedXPos ?? 0,
            y: min(textView.frame.height, max(0, currentYPos + (delta > 0 ? -pageHeight : pageHeight)))
        )) else {
            return NSRange(location: offset, length: 0)
        }

        if delta > 0 {
            return NSRange(start: nextPageOffset, end: offset)
        } else {
            return NSRange(location: offset, length: nextPageOffset - offset)
        }
    }
}
