//
//  TextView+ScrollToVisible.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 6/15/24.
//

import Foundation
import AppKit

extension TextView {
    fileprivate typealias Direction = TextSelectionManager.Direction
    fileprivate typealias TextSelection = TextSelectionManager.TextSelection

    /// Scrolls the upmost selection to the visible rect if `scrollView` is not `nil`.
    public func scrollSelectionToVisible() {
        guard let scrollView else {
            return
        }

        // Laying out lines can move the cursor, so repeat until it stays where we scrolled to.
        var last: CGRect?
        for _ in 0..<5 {
            guard let head = getSelection()?.head, let rect = layoutManager.rectForOffset(head), rect != last else { break }
            last = rect
            let margin = min(rect.height * scrollMarginLines, max(0, (visibleRect.height - rect.height) / 2))
            let target = CGRect(x: rect.minX - 20, y: rect.minY - margin, width: 40, height: rect.height + margin * 2)
            if !visibleRect.contains(target.intersection(bounds)) {
                scrollView.contentView.scrollToVisible(target)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            layoutManager.layoutLines()
        }
        selectionManager.updateSelectionViews()
    }

    /// Scrolls the view to the specified range.
    ///
    /// - Parameters:
    ///   - range: The range to scroll to.
    ///   - center: A flag that determines if the range should be centered in the view. Defaults to `true`.
    ///
    /// If `center` is `true`, the range will be centered in the visible area.
    /// If `center` is `false`, the range will be aligned at the top-left of the view.
    public func scrollToRange(_ range: NSRange, center: Bool = true) {
        guard let scrollView else { return }

        guard let boundingRect = layoutManager.rectForOffset(range.location) else { return }

        // Check if the range is already visible
        if visibleRect.contains(boundingRect) {
            return // No scrolling needed
        }

        // Calculate the target offset based on the center flag
        let targetOffset: CGPoint
        if center {
            targetOffset = CGPoint(
                // Sideways only when it wouldn't be seen from the left edge.
                x: boundingRect.maxX + 20 <= visibleRect.width ? 0 : max(boundingRect.midX - visibleRect.width / 2, 0),
                y: max(boundingRect.midY - visibleRect.height / 2, 0)
            )
        } else {
            targetOffset = CGPoint(
                x: max(boundingRect.origin.x, 0),
                y: max(boundingRect.origin.y, 0)
            )
        }

        var lastFrame: CGRect = .zero

        // Set a timeout to avoid an infinite loop
        let timeout: TimeInterval = 0.5
        let startTime = Date()

        // Adjust layout until stable
        while let newRect = layoutManager.rectForOffset(range.location),
              lastFrame != newRect,
              Date().timeIntervalSince(startTime) < timeout {
            lastFrame = newRect
            layoutManager.layoutLines()
            selectionManager.updateSelectionViews()
        }

        // Scroll to make the range appear at the desired position
        if lastFrame != .zero {
            let animated = false // feature flag
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.15 // Adjust duration as needed
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    scrollView.contentView.animator().setBoundsOrigin(targetOffset)
                }
            } else {
                scrollView.contentView.scroll(to: targetOffset)
            }
        }
    }

    /// Get the selection that should be scrolled to visible for the current text selection.
    /// - Returns: The the selection to scroll to.
    private func getSelection() -> TextSelection? {
        selectionManager
            .textSelections
            .sorted(by: { $0.range.max > $1.range.max }) // Get the lowest one.
            .first
    }

    /// Returns the offset that isn't the pivot of the selection.
    /// - Parameter selection: The selection to use.
    /// - Returns: The offset suitable for scrolling to.
    private func offsetNotPivot(_ selection: TextSelection) -> Int {
        guard let pivot = selection.pivot else {
            return selection.range.location
        }
        if selection.range.location == pivot {
            return selection.range.max
        } else {
            return selection.range.location
        }
    }
}
