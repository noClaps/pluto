//
//  TextSelectionManager.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 7/17/23.
//

import AppKit

public protocol TextSelectionManagerDelegate: AnyObject {
    var visibleTextRange: NSRange? { get }

    func setNeedsDisplay()
    func estimatedLineHeight() -> CGFloat
}

/// Manages an array of text selections representing cursors (0-length ranges) and selections (>0-length ranges).
///
/// Draws selections using a draw method similar to the `TextLayoutManager` class, and adds cursor views when
/// appropriate.
public class TextSelectionManager: NSObject {
    // MARK: - Properties

    // swiftlint:disable:next line_length
    public static let selectionChangedNotification: Notification.Name = Notification.Name("com.CodeEdit.TextSelectionManager.TextSelectionChangedNotification")

    public var insertionPointColor: NSColor = NSColor.labelColor {
        didSet {
            textSelections.compactMap({ $0.view as? CursorView }).forEach { $0.color = insertionPointColor }
        }
    }
    public var highlightSelectedLine: Bool = true
    public var selectedLineBackgroundColor: NSColor = NSColor.selectedTextBackgroundColor.withSystemEffect(.disabled)
    public var selectionBackgroundColor: NSColor = NSColor.selectedTextBackgroundColor
    public var useSystemCursor: Bool = false

    /// Determines how far inset to draw selection content.
    public var edgeInsets: HorizontalEdgeInsets = .zero {
        didSet {
            delegate?.setNeedsDisplay()
        }
    }

    internal(set) public var textSelections: [TextSelection] = []
    weak var layoutManager: TextLayoutManager?
    weak var textStorage: NSTextStorage?
    weak var textView: TextView?
    weak var delegate: TextSelectionManagerDelegate?
    var cursorTimer: CursorTimer

    public init(
        layoutManager: TextLayoutManager,
        textStorage: NSTextStorage,
        textView: TextView?,
        delegate: TextSelectionManagerDelegate?,
        useSystemCursor: Bool = false
    ) {
        self.layoutManager = layoutManager
        self.textStorage = textStorage
        self.textView = textView
        self.delegate = delegate
        self.cursorTimer = CursorTimer()
        super.init()
        textSelections = []
        updateSelectionViews()
    }

    // MARK: - Selected Ranges

    /// Whether the current move comes from a held key.
    public var isRepeating = false

    /// Set the selected ranges to a single range. Overrides any existing selections.
    /// - Parameters:
    ///   - range: The range to set.
    ///   - pivot: The end that stays put when the selection is extended.
    public func setSelectedRange(_ range: NSRange, pivot: Int? = nil) {
        setSelections([(range, pivot)])
    }

    /// Set the selected ranges to new ranges. Overrides any existing selections.
    /// - Parameter range: The selected ranges to set.
    public func setSelectedRanges(_ ranges: [NSRange]) {
        setSelections(ranges.map { ($0, nil) })
    }

    public func setSelections(_ selections: [(range: NSRange, pivot: Int?)]) {
        let old = textSelections
        let limit = textStorage?.length ?? 0
        var seen: Set<NSRange> = []
        textSelections = selections
            .filter { $0.range.location >= 0 && $0.range.max <= limit && seen.insert($0.range).inserted }
            .sorted { $0.range.location < $1.range.location }
            .map { item in
                let selection = TextSelection(range: item.range)
                selection.pivot = item.pivot
                selection.suggestedXPos = layoutManager?.rectForOffset(selection.head)?.minX
                return selection
            }
        // Hand existing cursors over, so they glide instead of being replaced.
        for (previous, next) in zip(old, textSelections) {
            next.view = previous.view
            next.boundingRect = previous.boundingRect
        }
        old.dropFirst(textSelections.count).forEach { $0.view?.removeFromSuperview() }
        updateSelectionViews()
        delegate?.setNeedsDisplay()

        if old.map(\.range) != textSelections.map(\.range) {
            NotificationCenter.default.post(Notification(name: Self.selectionChangedNotification, object: self))
        }
    }

    /// Append a new selected range to the existing ones.
    /// - Parameter range: The new range to add.
    public func addSelectedRange(_ range: NSRange) {
        let newTextSelection = TextSelection(range: range)
        var didHandle = false
        for textSelection in textSelections {
            if textSelection.range == newTextSelection.range {
                // Duplicate range, ignore
                return
            } else if (range.length > 0 && textSelection.range.intersection(range) != nil)
                        || textSelection.range.max == range.location {
                // Range intersects existing range, modify this range to be the union of both and don't add the new
                // selection
                textSelection.range = textSelection.range.union(range)
                didHandle = true
            }
        }
        if !didHandle {
            textSelections.append(newTextSelection)
            textSelections.sort(by: { $0.range.location < $1.range.location })
        }

        updateSelectionViews()
        NotificationCenter.default.post(Notification(name: Self.selectionChangedNotification, object: self))
        delegate?.setNeedsDisplay()
    }

    // MARK: - Selection Views

    /// Update all selection cursors. Placing them in the correct position for each text selection and
    /// optionally reseting the blink timer.
    public func updateSelectionViews(force: Bool = false, skipTimerReset: Bool = false) {
        guard textView?.isFirstResponder ?? false else { return }
        var didUpdate: Bool = false

        for textSelection in textSelections {
            // Reposition first: `||` would skip every cursor after the first one that moved.
            didUpdate = repositionCursorSelection(textSelection: textSelection) || didUpdate
        }

        if didUpdate || force {
            delegate?.setNeedsDisplay()
            if !skipTimerReset {
                cursorTimer.resetTimer()
            }
        }
    }

    private func repositionCursorSelection(textSelection: TextSelection) -> Bool {
        guard let rect = layoutManager?.textRectForOffset(textSelection.head) else { return false }
        // The space after a word that just fits hangs over the edge of a wrapped line, where the cursor would be out of sight.
        let limit = textView.map { $0.wrapLines && $0.frame.width > 2 ? $0.frame.width - 2 : .infinity } ?? .infinity
        let cursorRect = CGRect(
            x: min(rect.minX, limit), y: rect.minY + 1, width: 2, height: max(rect.height - 2, 1)
        )
        guard textSelection.view == nil || textSelection.boundingRect != cursorRect else { return false }
        let existing = textSelection.view as? CursorView
        let cursorView = existing ?? CursorView(color: insertionPointColor)
        if existing == nil {
            cursorTimer.register(cursorView)
            textView?.addSubview(cursorView, positioned: .above, relativeTo: nil)
        }
        cursorView.move(to: cursorRect, animated: existing != nil, repeating: isRepeating)
        textSelection.view = cursorView
        textSelection.boundingRect = cursorRect
        return true
    }

    /// Keeps the cursor on the pointer while dragging, or lets it settle when `point` is nil.
    func holdCursor(at point: CGPoint?) {
        for case let cursor as CursorView in textSelections.map(\.view) {
            if let point, textSelections.count == 1 { cursor.hold(at: point) } else { cursor.release() }
        }
    }

    /// Get the height for a cursor placed at the beginning of the given range.
    /// - Parameter range: The range the cursor is at.
    /// - Returns: The height the cursor should be to match the text at that location.
    fileprivate func heightForCursorAt(_ range: NSRange) -> CGFloat? {
        guard let selectedLine = layoutManager?.textLineForOffset(range.location) else {
            return layoutManager?.estimateLineHeight()
        }
        layoutManager?.restore(selectedLine)
        return selectedLine
            .data
            .lineFragments
            .getLine(atOffset: range.location - (selectedLine.range.location))?
            .height
        ?? layoutManager?.estimateLineHeight()
    }

    /// Removes all cursor views and stops the cursor blink timer.
    func removeCursors() {
        cursorTimer.stopTimer()
        for textSelection in textSelections {
            textSelection.view?.removeFromSuperview()
            textSelection.view = nil
        }
    }
}
