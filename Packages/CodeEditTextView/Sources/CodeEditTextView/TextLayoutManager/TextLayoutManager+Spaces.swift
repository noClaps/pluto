//
//  TextLayoutManager+Spaces.swift
//  CodeEditTextView
//

import AppKit

extension TextLineStorage.TextLinePosition where Data == TextLine {
    /// Where the line's text starts, below the space above it.
    public var textY: CGFloat { yPos + data.spaceAbove }
    /// How tall the line's text is, without the space around it.
    public var textHeight: CGFloat { max(0, height - data.spaceAbove - data.spaceBelow) }
}

extension TextLayoutManager {
    /// Room to leave above and below the line with an index.
    public struct Space {
        public var line: Int, above: CGFloat, below: CGFloat
        public init(line: Int, above: CGFloat, below: CGFloat = 0) {
            self.line = line
            self.above = above
            self.below = below
        }
    }

    /// Leaves room for something else around some lines, and takes back what was left around others. The space stays
    /// with its line while the text changes.
    public func setSpaces(_ spaces: [Space]) {
        var new: [(line: TextLine, space: Space)] = []
        for space in spaces {
            guard let position = lineStorage.getLine(atIndex: space.line) else { continue }
            new.append((position.data, space))
        }
        let kept = Set(new.map(\.line.id))
        var changed = false
        // Lines don't know where they are. One that has space and isn't among the new ones is found by going through all.
        let old = spaced.filter { !kept.contains($0.id) && ($0.spaceAbove != 0 || $0.spaceBelow != 0) }
        if !old.isEmpty {
            let gone = Set(old.map(\.id))
            for position in lineStorage where gone.contains(position.data.id) {
                changed = set(0, 0, at: position) || changed
            }
        }
        for item in new {
            guard let position = lineStorage.getLine(atIndex: item.space.line) else { continue }
            changed = set(item.space.above, item.space.below, at: position) || changed
        }
        spaced = new.map(\.line)
        guard changed else { return }
        setNeedsLayout()
        layoutView?.needsLayout = true
    }

    private func set(_ above: CGFloat, _ below: CGFloat, at position: TextLineStorage<TextLine>.TextLinePosition) -> Bool {
        let line = position.data
        let delta = above + below - line.spaceAbove - line.spaceBelow
        guard above != line.spaceAbove || below != line.spaceBelow else { return false }
        line.spaceAbove = above
        line.spaceBelow = below
        // A folded line has no height, and gets it back when it is laid out again.
        if delta != 0, position.height > 0 {
            lineStorage.update(atOffset: position.range.location, delta: 0, deltaHeight: delta)
        }
        return true
    }

    /// Moves a point that is in the space around a line on to where there is text again.
    public func skippingSpace(_ posY: CGFloat, up: Bool) -> CGFloat {
        guard let line = textLineForPosition(posY), posY >= line.yPos, posY < line.textY else { return posY }
        return up && line.yPos > 0 ? line.yPos - 1 : line.textY + 1
    }
}
