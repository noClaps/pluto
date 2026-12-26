//
//  TextSelectionManager+Update.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 10/22/23.
//

import Foundation

extension TextSelectionManager {
    public func didReplaceCharacters(in range: NSRange, replacementLength: Int) {
        let delta = replacementLength - range.length
        for textSelection in self.textSelections {
            if textSelection.range.location > range.max {
                textSelection.range.location = max(0, textSelection.range.location + delta)
                textSelection.range.length = 0
            } else if textSelection.range.intersection(range) != nil
                        || textSelection.range == range
                        || (textSelection.range.isEmpty && textSelection.range.location == range.max) {
                if replacementLength > 0 {
                    textSelection.range.location = range.location + replacementLength
                } else {
                    textSelection.range.location = range.location
                }
                textSelection.range.length = 0
            } else {
                textSelection.range.length = 0
            }
        }

        // Clean up duplicate selection ranges
        var allRanges: Set<NSRange> = []
        for (idx, selection) in self.textSelections.enumerated().reversed() {
            if allRanges.contains(selection.range) {
                self.textSelections.remove(at: idx)
            } else {
                allRanges.insert(selection.range)
            }
        }
    }

    /// Updates selections after replacing several ranges at once, in one pass over both.
    /// - Parameter ranges: The replaced ranges, ascending, as they were before the edit.
    func didReplaceCharacters(inSorted ranges: [NSRange], replacementLength: Int) {
        var next = 0, delta = 0
        var seen: Set<Int> = []
        var kept: [TextSelection] = []
        for selection in textSelections.sorted(by: { $0.range.location < $1.range.location }) {
            let old = selection.range
            while next < ranges.count, ranges[next].max < old.location {
                delta += replacementLength - ranges[next].length
                next += 1
            }
            var location = old.location + delta
            if next < ranges.count {
                let range = ranges[next]
                let touches = range == old || range.intersection(old) != nil || (old.isEmpty && old.location == range.max)
                if touches { location = range.location + delta + replacementLength }
            }
            selection.range = NSRange(location: location, length: 0)
            if seen.insert(location).inserted { kept.append(selection) } else { selection.view?.removeFromSuperview() }
        }
        textSelections = kept
    }

    /// Keeps selections on the same text after an edit made somewhere else.
    public func shift(for range: NSRange, replacementLength: Int) {
        func moved(_ offset: Int) -> Int {
            if offset <= range.location { return offset }
            return offset >= range.max ? offset + replacementLength - range.length : range.location + replacementLength
        }
        for selection in textSelections {
            let start = moved(selection.range.location), end = moved(selection.range.max)
            let pivot = selection.pivot.map(moved)
            selection.range = NSRange(location: start, length: end - start)
            selection.pivot = pivot
        }
        updateSelectionViews(skipTimerReset: true)
    }

    public func notifyAfterEdit(force: Bool = false) {
        updateSelectionViews(force: force)
        NotificationCenter.default.post(Notification(name: Self.selectionChangedNotification, object: self))
    }
}
