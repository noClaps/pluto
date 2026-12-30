import Foundation

/// Where every line starts, in UTF-16 units. Lines count from 0.
struct LineIndex {
    private var starts: [Int] = [0]
    /// Lines from `bend` on start `shift` later than noted, so that typing need not touch every line below.
    private var bend = 0, shift = 0
    private(set) var length = 0

    init(_ s: NSString) {
        length = s.length
        starts = [0] + Self.breaks(in: s, offset: 0)
    }

    private static func breaks(in s: NSString, offset: Int) -> [Int] {
        var out: [Int] = []
        var at = 0
        let n = s.length
        var buffer = [unichar](repeating: 0, count: min(n, 16384))
        while at < n {
            let count = min(buffer.count, n - at)
            s.getCharacters(&buffer, range: .init(location: at, length: count))
            for i in 0..<count where buffer[i] == 10 { out.append(offset + at + i + 1) }
            at += count
        }
        return out
    }
    var count: Int { starts.count }
    private subscript(i: Int) -> Int { i < bend ? starts[i] : starts[i] + shift }
    func line(at offset: Int) -> Int {
        var lo = 0
        var hi = starts.count
        while lo < hi {
            let m = (lo + hi) / 2
            if self[m] <= offset { lo = m + 1 } else { hi = m }
        }
        return lo - 1
    }
    func start(_ line: Int) -> Int { line >= starts.count ? length : self[max(0, line)] }
    /// The line's text without its line break.
    func content(_ line: Int, in s: NSString) -> NSRange {
        let a = start(line)
        var b = line + 1 < starts.count ? self[line + 1] - 1 : length
        if b > a, s.character(at: b - 1) == 13 { b -= 1 }
        return .init(location: a, length: max(0, b - a))
    }
    /// The text of some lines without the last one's line break.
    func content(_ lines: ClosedRange<Int>, in s: NSString) -> NSRange {
        let a = start(lines.lowerBound)
        return .init(location: a, length: content(lines.upperBound, in: s).upperBound - a)
    }
    func full(_ line: Int) -> NSRange {
        let a = start(line)
        return .init(location: a, length: (line + 1 < starts.count ? self[line + 1] : length) - a)
    }
    /// The same for the line that a place is in.
    func start(at o: Int) -> Int { start(line(at: o)) }
    func content(at o: Int, in s: NSString) -> NSRange { content(line(at: o), in: s) }
    func full(at o: Int) -> NSRange { full(line(at: o)) }
    /// Those that a range reaches into. The end of the last line break belongs to the line it ends.
    func lines(of r: NSRange) -> ClosedRange<Int> {
        line(at: r.location)...line(at: max(r.location, r.upperBound - 1))
    }
    func offset(line: Int, column: Int, in s: NSString) -> Int {
        let c = content(min(max(0, line), count - 1), in: s)
        return c.location + min(max(0, column), c.length)
    }

    mutating func edit(_ range: NSRange, _ replacement: NSString) {
        let first = line(at: range.location) + 1
        let last = line(at: range.upperBound) + 1
        let delta = replacement.length - range.length
        let added = Self.breaks(in: replacement, offset: range.location)
        // Edits come close to one another, so there is little between the old bend and the new one.
        if bend < last {
            for i in bend..<last { starts[i] += shift }
        } else if last < bend {
            for i in last..<bend { starts[i] -= shift }
        }
        shift += delta
        bend = first + added.count
        if first != last || !added.isEmpty { starts.replaceSubrange(first..<last, with: added) }
        length += delta
    }
}

extension RandomAccessCollection where Index == Int {
    /// Where the elements begin that pass a test, in a list where they all come last. Its end if none does.
    func firstSorted(_ test: (Element) -> Bool) -> Int {
        var lo = startIndex
        var hi = endIndex
        while lo < hi {
            let m = (lo + hi) / 2
            if test(self[m]) { hi = m } else { lo = m + 1 }
        }
        return lo
    }
}
extension [NSRange] {
    /// Keeps ranges that are in order with their text after an edit. The ones it changed go.
    mutating func follow(_ edited: NSRange, by d: Int) {
        let i = firstSorted { $0.upperBound > edited.location }
        let j = firstSorted { $0.location >= edited.upperBound && $0.upperBound > edited.location }
        if i < j { removeSubrange(i..<j) }
        if d != 0 { for k in i..<count { self[k].location += d } }
    }
}
