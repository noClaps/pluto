//
//  CaretTable.swift
//  CodeEditTextView
//

import CoreText
import Foundation

/// Where the cursor goes at every offset of a laid out line, found in one go.
///
/// Core Text answers that one offset at a time, going through the whole line for each. In a line of a hundred thousand
/// characters that took seconds.
final class CaretTable {
    let line: CTLine
    /// The leading edge of the character at each offset, and the end of the line last.
    private var edges: [CGFloat]
    /// What can be clicked, from left to right.
    private var cells: [(left: CGFloat, right: CGFloat, start: Int, end: Int, isRightToLeft: Bool)] = []

    init(_ line: CTLine) {
        self.line = line
        let range = CTLineGetStringRange(line)
        edges = Array(repeating: -1, count: range.length + 1)
        cells.reserveCapacity(range.length)
        let runs = CTLineGetGlyphRuns(line)
        for number in 0..<CFArrayGetCount(runs) {
            let run = unsafeBitCast(CFArrayGetValueAtIndex(runs, number), to: CTRun.self)
            let count = CTRunGetGlyphCount(run), text = CTRunGetStringRange(run)
            guard count > 0 else { continue }
            var positions = [CGPoint](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            let isRightToLeft = CTRunGetStatus(run).contains(.rightToLeft)
            let end = positions[0].x + CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil)

            // Glyphs of the same character belong together, and a character without a glyph belongs to the one before.
            var next = [CFIndex](repeating: 0, count: text.length + 1)
            for index in indices { next[index - text.location] = 1 }
            var following = text.location + text.length
            for index in stride(from: text.length - 1, through: 0, by: -1) {
                let hasGlyph = next[index] == 1
                next[index] = following
                if hasGlyph { following = text.location + index }
            }
            var glyph = 0
            while glyph < count {
                var last = glyph
                while last + 1 < count, indices[last + 1] == indices[glyph] { last += 1 }
                let left = positions[glyph].x, right = last + 1 < count ? positions[last + 1].x : end
                let start = indices[glyph] - range.location, stop = next[indices[glyph] - text.location] - range.location
                cells.append((left, max(left, right), start, stop, isRightToLeft))
                glyph = last + 1
            }
        }
        for cell in cells {
            // Several characters drawn as one share its width.
            let count = max(1, cell.end - cell.start), step = (cell.right - cell.left) / CGFloat(count)
            for index in 0..<count where cell.start + index < edges.count - 1 {
                edges[cell.start + index] = cell.isRightToLeft
                    ? cell.right - CGFloat(index) * step
                    : cell.left + CGFloat(index) * step
            }
        }
        // Between two directions the cursor stays with the character before it, as in Core Text.
        for cell in cells where cell.end > 0 && cell.end < range.length {
            edges[cell.end] = cell.isRightToLeft ? cell.left : cell.right
        }
        for index in edges.indices.dropLast() where edges[index] < 0 { edges[index] = index > 0 ? edges[index - 1] : 0 }
        edges[range.length] = CTLineGetTypographicBounds(line, nil, nil, nil)
        // Runs come from left to right, so it is nearly always in order already.
        if zip(cells, cells.dropFirst()).contains(where: { $0.left > $1.left }) { cells.sort { $0.left < $1.left } }
    }

    func x(at offset: Int) -> CGFloat {
        edges[min(max(0, offset), edges.count - 1)]
    }

    func offset(atX xPos: CGFloat) -> Int {
        var low = 0, high = cells.count
        while low < high {
            let middle = (low + high) / 2
            if cells[middle].left <= xPos { low = middle + 1 } else { high = middle }
        }
        guard let cell = low > 0 ? cells[low - 1] : cells.first else { return 0 }
        let isLeftHalf = xPos < (cell.left + cell.right) / 2
        return isLeftHalf == cell.isRightToLeft ? cell.end : cell.start
    }
}
