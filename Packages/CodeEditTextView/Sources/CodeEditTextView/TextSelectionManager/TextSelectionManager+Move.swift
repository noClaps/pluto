//
//  TextSelectionManager+Move.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 9/20/23.
//

import AppKit

extension TextSelectionManager {
    /// Moves all selections, determined by the direction and destination provided.
    ///
    /// Also handles updating the selection views and marks the view as needing display.
    ///
    /// - Parameters:
    ///   - direction: The direction to modify all selections.
    ///   - destination: The destination to move the selections by.
    ///   - modifySelection: Set to `true` to modify the selections instead of replacing it.
    public func moveSelections(
        direction: TextSelectionManager.Direction,
        destination: TextSelectionManager.Destination,
        modifySelection: Bool = false
    ) {
        textSelections.forEach {
            moveSelection(
                selection: $0,
                direction: direction,
                destination: destination,
                modifySelection: modifySelection
            )
        }
        mergeSelections()
        updateSelectionViews()
        delegate?.setNeedsDisplay()
        NotificationCenter.default.post(Notification(name: Self.selectionChangedNotification, object: self))
    }

    /// Moves a single selection determined by the direction and destination provided.
    /// - Parameters:
    ///   - selection: The selection to modify.
    ///   - direction: The direction to move in.
    ///   - destination: The destination of the move.
    ///   - modifySelection: Set to `true` to modify the selection instead of replacing it.
    private func moveSelection(
        selection: TextSelectionManager.TextSelection,
        direction: TextSelectionManager.Direction,
        destination: TextSelectionManager.Destination,
        modifySelection: Bool = false
    ) {
        if !selection.range.isEmpty
            && !modifySelection
            && (direction == .backward || direction == .forward)
            && destination == .character {
            if direction == .forward {
                selection.range.location = selection.range.max
            }
            selection.range.length = 0
            return
        }

        // Update pivot if necessary
        if modifySelection {
            updateSelectionPivot(selection, direction: direction)
        }

        // Find where to modify the selection from.
        let startLocation = findSelectionStartLocation(
            selection,
            direction: direction,
            modifySelection: modifySelection
        )

        // Going up or down stays in the column it began in.
        var column: CGFloat?
        if direction == .up || direction == .down, destination == .character || destination == .page {
            column = (startLocation == selection.head ? selection.suggestedXPos : nil)
                ?? layoutManager?.rectForOffset(startLocation)?.minX
        }
        let range = rangeOfSelection(
            from: startLocation,
            direction: direction,
            destination: destination,
            suggestedXPos: column
        )

        // Update the selection range
        updateSelectionRange(
            selection,
            newRange: range,
            modifySelection: modifySelection,
            direction: direction,
            destination: destination
        )
        selection.suggestedXPos = column
    }

    /// Cursors that meet become one, or typing would insert everything twice there.
    private func mergeSelections() {
        guard textSelections.count > 1 else { return }
        var merged: [TextSelection] = []
        for next in textSelections.sorted(by: { ($0.range.location, $0.range.max) < ($1.range.location, $1.range.max) }) {
            guard let last = merged.last,
                  next.range.location < last.range.max
                    || next.range.location == last.range.max && (next.range.isEmpty || last.range.isEmpty) else {
                merged.append(next)
                continue
            }
            next.view?.removeFromSuperview()
            let union = last.range.union(next.range)
            guard union != last.range else { continue }
            let source = last.range.isEmpty ? next : last
            let isBackwards = !source.range.isEmpty && source.head == source.range.location
            last.range = union
            last.pivot = isBackwards ? union.max : union.location
        }
        if merged.count < textSelections.count { textSelections = merged }
    }

    private func findSelectionStartLocation(
        _ selection: TextSelectionManager.TextSelection,
        direction: TextSelectionManager.Direction,
        modifySelection: Bool
    ) -> Int {
        if modifySelection {
            guard let pivot = selection.pivot else {
                assertionFailure("Pivot should always exist when modifying a selection.")
                return 0
            }
            return pivot == selection.range.location ? selection.range.max : selection.range.location
        } else {
            if direction == .forward || (direction == .down && !selection.range.isEmpty) {
                return selection.range.max
            } else {
                return selection.range.location
            }
        }
    }

    private func updateSelectionPivot(
        _ selection: TextSelectionManager.TextSelection,
        direction: TextSelectionManager.Direction
    ) {
        guard selection.pivot == nil else { return }
        switch direction {
        case .up:
            selection.pivot = selection.range.max
        case .down:
            selection.pivot = selection.range.location
        case .forward:
            selection.pivot = selection.range.location
        case .backward:
            selection.pivot = selection.range.max
        }
    }

    private func updateSelectionRange(
        _ selection: TextSelectionManager.TextSelection,
        newRange range: NSRange,
        modifySelection: Bool,
        direction: TextSelectionManager.Direction,
        destination: TextSelectionManager.Destination
    ) {
        if modifySelection {
            guard let pivot = selection.pivot else {
                assertionFailure("Pivot should always exist when modifying a selection.")
                return
            }
            let head = direction == .up || direction == .backward ? range.location : range.max
            selection.range = NSRange(start: min(pivot, head), end: max(pivot, head))
        } else {
            switch direction {
            case .up, .backward:
                selection.range = NSRange(location: range.location, length: 0)
                selection.pivot = range.location
            case .down, .forward:
                selection.range = NSRange(location: range.max, length: 0)
                selection.pivot = range.max
            }
        }
    }
}
