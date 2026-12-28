//
//  TextSelection.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 8/20/24.
//

import Foundation
import AppKit

public extension TextSelectionManager {
    class TextSelection: Hashable, Equatable {
        public var range: NSRange { didSet { suggestedXPos = nil } }
        weak var view: NSView?
        /// Where the cursor belongs, whether or not it has finished gliding there.
        var boundingRect: CGRect = .zero
        /// Where moving up and down began, so that a short line in between doesn't change the column. Any other change of the
        /// range forgets it.
        var suggestedXPos: CGFloat?
        /// The position this selection should 'rotate' around when modifying selections.
        ///
        /// Always one of the two ends: edits and collapsing change the range without it, and a leftover one would
        /// make the next extension run past the selection.
        public internal(set) var pivot: Int? {
            get { anchor == range.location || anchor == range.max ? anchor : nil }
            set { anchor = newValue }
        }
        private var anchor: Int?
        /// The end of the selection that moves, where the cursor is drawn.
        public var head: Int {
            guard !range.isEmpty, let pivot, pivot >= range.max else { return range.max }
            return range.location
        }

        init(range: NSRange, view: CursorView? = nil) {
            self.range = range
            self.view = view
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(range)
        }

        public static func == (lhs: TextSelection, rhs: TextSelection) -> Bool {
            lhs.range == rhs.range
        }
    }
}
