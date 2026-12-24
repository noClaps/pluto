//
//  TextView+ReplaceCharacters.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 9/3/23.
//

import AppKit
import TextStory

extension TextView {
    /// Replace the characters in the given ranges with the given string.
    /// - Parameters:
    ///   - ranges: The ranges to replace
    ///   - string: The string to insert in the ranges.
    ///   - skipUpdateSelection: Skips the selection update step
    public func replaceCharacters(
        in ranges: [NSRange],
        with string: String,
        skipUpdateSelection: Bool = false
    ) {
        guard isEditable else { return }
        NotificationCenter.default.post(name: Self.textWillChangeNotification, object: self)
        _undoManager?.setTextView(self) // views of the same text share one history
        _undoManager?.beginBatch(ranges: ranges, string: string)
        textStorage.beginEditing()

        func valid(range: NSRange, string: String) -> Bool {
            (!range.isEmpty || !string.isEmpty) &&
            (delegate?.textView(self, shouldReplaceContentsIn: range, with: string) ?? true)
        }

        var applied: [NSRange] = []
        // Can't insert an empty string into an empty range. One must be not empty
        for range in ranges.sorted(by: { $0.location > $1.location }) where valid(range: range, string: string) {
            delegate?.textView(self, willReplaceContentsIn: range, with: string)

            _undoManager?.registerMutation(
                TextMutation(string: string as String, range: range, limit: textStorage.length)
            )
            textStorage.replaceCharacters(
                in: range,
                with: NSAttributedString(string: string, attributes: attributesForNewText(at: range.location))
            )
            layoutManager.replaced(range, length: (string as NSString).length)
            applied.append(range)

            delegate?.textView(self, didReplaceContentsIn: range, with: string)
        }

        textStorage.endEditing()

        if !skipUpdateSelection {
            selectionManager.didReplaceCharacters(
                inSorted: applied.reversed(),
                replacementLength: (string as NSString).length
            )
            selectionManager.notifyAfterEdit()
        }
        _undoManager?.endBatch()
        if !(_undoManager?.isUndoing ?? false), !(_undoManager?.isRedoing ?? false) {
            NotificationCenter.default.post(name: Self.textDidChangeNotification, object: self)
        }

        if !skipUpdateSelection { scrollSelectionToVisible() }
    }

    /// Makes several different replacements as one undo step.
    /// - Parameters:
    ///   - edits: Replacements that do not overlap, with ranges as they are before the edit.
    ///   - selections: The selections to leave behind, or nil to keep them on the same text.
    public func apply(
        _ edits: [(range: NSRange, string: String)],
        selections: [(range: NSRange, pivot: Int?)]? = nil
    ) {
        guard isEditable, !edits.isEmpty else { return }
        NotificationCenter.default.post(name: Self.textWillChangeNotification, object: self)
        _undoManager?.setTextView(self)
        _undoManager?.beginBatch(ranges: edits.map(\.range), string: "", alone: true)
        textStorage.beginEditing()
        for (range, string) in edits.sorted(by: { $0.range.location > $1.range.location }) {
            guard !range.isEmpty || !string.isEmpty,
                  delegate?.textView(self, shouldReplaceContentsIn: range, with: string) ?? true else { continue }
            let length = (string as NSString).length
            delegate?.textView(self, willReplaceContentsIn: range, with: string)
            _undoManager?.registerMutation(TextMutation(string: string, range: range, limit: textStorage.length))
            textStorage.replaceCharacters(
                in: range,
                with: NSAttributedString(string: string, attributes: attributesForNewText(at: range.location))
            )
            layoutManager.replaced(range, length: length)
            if selections == nil { selectionManager.shift(for: range, replacementLength: length) }
            delegate?.textView(self, didReplaceContentsIn: range, with: string)
        }
        textStorage.endEditing()
        if let selections { selectionManager.setSelections(selections) }
        selectionManager.notifyAfterEdit(force: true)
        _undoManager?.endBatch(endsGroup: true)
        NotificationCenter.default.post(name: Self.textDidChangeNotification, object: self)
    }

    /// Replace the characters in a range with a new string.
    /// - Parameters:
    ///   - range: The range to replace.
    ///   - string: The string to insert in the range.
    ///   - skipUpdateSelection: Skips the selection update step
    public func replaceCharacters(
        in range: NSRange,
        with string: String,
        skipUpdateSelection: Bool = false
    ) {
        replaceCharacters(in: [range], with: string, skipUpdateSelection: skipUpdateSelection)
    }

    /// Iterates over all text selections in the `TextView` and applies the provided callback.
    ///
    /// This method is typically used when you need to perform an operation on each text selection in the editor,
    /// such as adjusting indentation, or other selection-based operations. The callback
    /// is executed for each selection, and you can modify the selection or perform related tasks.
    ///
    /// - Parameters:
    /// - callback: A closure that will be executed for each selection in the `TextView`. It takes two parameters:
    /// a `TextView` instance, allowing access to the view's properties and methods and a
    /// `TextSelectionManager.TextSelection` representing the current selection to operate on.
    ///
    /// - Note: The selections are iterated in reverse order, so modifications to earlier selections won't affect later
    ///   ones. The method automatically calls `notifyAfterEdit()` on the `selectionManager` after all
    ///   selections are processed.
    public func editSelections(callback: (TextView, TextSelectionManager.TextSelection) -> Void) {
        for textSelection in selectionManager.textSelections.reversed() {
            callback(self, textSelection)
        }
        selectionManager.notifyAfterEdit(force: true)
    }
}
