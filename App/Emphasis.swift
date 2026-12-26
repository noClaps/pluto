import Foundation
import TreeSitter

extension Syntax {
    /// Bold and italic text, with the characters that make it so.
    struct Emphasis {
        let isStrong: Bool, range: NSRange, marks: [NSRange]
    }
    /// Asterisks or underscores next to each other.
    private struct Run {
        var at: Int, count: Int
        let whole: Int, isStar: Bool, opens: Bool, closes: Bool
    }
    /// The bold and italic text of a paragraph, found the way CommonMark describes. Markdown's grammar finds it too, but
    /// takes the underscore that ends `_in 2023_` for a part of the number, and typographic punctuation for letters.
    func emphasis(_ root: TSNode, _ text: NSString) -> [Emphasis] {
        guard let tree = root.tree else { return [] }
        if let known = emphases[tree] { return known }
        let found = findEmphasis(root, tree, text)
        emphases[tree] = found
        return found
    }
    private func findEmphasis(_ root: TSNode, _ tree: OpaquePointer, _ text: NSString) -> [Emphasis] {
        var n: UInt32 = 0
        guard let included = ts_tree_included_ranges(tree, &n) else { return [] }
        defer { free(included) }
        // The paragraph without what is in front of its lines, as in a quote.
        var units: [unichar] = []
        var places: [Int] = []
        for i in 0..<Int(n) {
            let a = Int(included[i].start_byte) / 2
            let b = min(Int(included[i].end_byte) / 2, text.length)
            guard a < b else { continue }
            var part = [unichar](repeating: 0, count: b - a)
            text.getCharacters(&part, range: .init(location: a, length: b - a))
            units += part
            places += a..<b
        }
        guard units.contains(where: { $0 == 42 || $0 == 95 }) else { return [] }
        // What the marks mean nothing in, and what they cannot reach out of.
        var closed: [NSRange] = []
        var boxes: [NSRange] = []
        // Asking for the name of every node would take most of the time.
        var known: [TSSymbol: Meaning] = [:]
        var cursor = ts_tree_cursor_new(root)
        defer { ts_tree_cursor_delete(&cursor) }
        walk: while true {
            let n = ts_tree_cursor_current_node(&cursor)
            let id = ts_node_symbol(n)
            let m = known[id] ?? Meaning(n.type)
            known[id] = m
            if m == .closed { closed.append(n.range) }
            if m == .box { boxes.append(n.range) }
            if m != .closed, ts_tree_cursor_goto_first_child(&cursor) { continue }
            while !ts_tree_cursor_goto_next_sibling(&cursor) {
                if !ts_tree_cursor_goto_parent(&cursor) { break walk }
            }
        }
        var groups: [Int: [Run]] = [:]
        var inside: [NSRange] = []
        var (c, b, i) = (0, 0, 0)
        /// Whether the closed part that a place is in or before holds it.
        func isClosed(_ o: Int) -> Bool {
            while c < closed.count, closed[c].upperBound <= o { c += 1 }
            return c < closed.count && closed[c].location <= o
        }
        while i < units.count {
            guard units[i] == 42 || units[i] == 95, !isClosed(places[i]) else {
                i += 1
                continue
            }
            var j = i + 1
            while j < units.count, units[j] == units[i], places[j] == places[j - 1] + 1, !isClosed(places[j]) { j += 1 }
            while b < boxes.count, boxes[b].location <= places[i] {
                inside.append(boxes[b])
                b += 1
            }
            inside.removeAll { $0.upperBound <= places[i] }
            let before = Self.kind(units, before: i)
            let after = Self.kind(units, at: j)
            let left = after != .space && (after != .punctuation || before != .other)
            let right = before != .space && (before != .punctuation || after != .other)
            let isStar = units[i] == 42
            groups[inside.last?.location ?? -1, default: []].append(
                .init(
                    at: places[i], count: j - i, whole: j - i, isStar: isStar,
                    opens: left && (isStar || !right || before == .punctuation),
                    closes: right && (isStar || !left || after == .punctuation)))
            i = j
        }
        var out: [Emphasis] = []
        for g in groups.values { Self.pair(g, &out) }
        return out.sorted { ($0.range.location, -$0.range.length) < ($1.range.location, -$1.range.length) }
    }
    private enum Meaning {
        case closed, box, none
        init(_ type: String) {
            switch type {
            case "code_span", "latex_block", "html_tag", "uri_autolink", "email_autolink", "backslash_escape",
                "link_destination", "link_title", "link_label", "image_description":
                self = .closed
            case "link_text", "strikethrough": self = .box
            default: self = .none
            }
        }
    }
    private enum Side { case space, punctuation, other }
    private static func kind(_ u: Unicode.Scalar?) -> Side {
        guard let u, !u.properties.isWhitespace else { return .space }
        if u.isASCII { return u.properties.isAlphabetic || (48...57).contains(u.value) ? .other : .punctuation }
        switch u.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
            .finalPunctuation, .otherPunctuation:
            return .punctuation
        default: return .other
        }
    }
    /// Two units may stand for one character.
    private static func scalar(_ a: unichar, _ b: unichar) -> Unicode.Scalar? {
        Unicode.Scalar(0x10000 + (UInt32(a) - 0xD800) << 10 + (UInt32(b) - 0xDC00))
    }
    private static func kind(_ s: [unichar], before i: Int) -> Side {
        guard i > 0 else { return .space }
        guard UTF16.isTrailSurrogate(s[i - 1]) else { return kind(Unicode.Scalar(s[i - 1])) }
        return i > 1 && UTF16.isLeadSurrogate(s[i - 2]) ? kind(scalar(s[i - 2], s[i - 1])) : .other
    }
    private static func kind(_ s: [unichar], at i: Int) -> Side {
        guard i < s.count else { return .space }
        guard UTF16.isLeadSurrogate(s[i]) else { return kind(Unicode.Scalar(s[i])) }
        return i + 1 < s.count && UTF16.isTrailSurrogate(s[i + 1]) ? kind(scalar(s[i], s[i + 1])) : .other
    }
    /// Each run that can end something looks back for the nearest one that can begin it.
    private static func pair(_ all: [Run], _ out: inout [Emphasis]) {
        var runs = all
        var open: [Int] = []
        // Where looking further back is known to be in vain.
        var bottom: [Int: Int] = [:]
        for i in runs.indices {
            while runs[i].closes, runs[i].count > 0 {
                let r = runs[i]
                let key = (r.isStar ? 1 : 0) + (r.opens ? 2 : 0) + r.whole % 3 * 4
                let k = open.lastIndex { j in
                    let o = runs[j]
                    return j >= bottom[key] ?? 0 && o.isStar == r.isStar
                        && !((o.closes || r.opens) && (o.whole + r.whole) % 3 == 0 && o.whole % 3 != 0)
                }
                guard let k else {
                    bottom[key] = i
                    break
                }
                open.removeSubrange((k + 1)...)
                let j = open[k]
                let n = min(2, runs[j].count, r.count)
                runs[j].count -= n
                let a = NSRange(location: runs[j].at + runs[j].count, length: n)
                let b = NSRange(location: r.at, length: n)
                out.append(
                    .init(
                        isStrong: n == 2, range: .init(location: a.location, length: b.upperBound - a.location),
                        marks: [a, b]))
                runs[i].at += n
                runs[i].count -= n
                if runs[j].count == 0 { open.removeLast() }
            }
            if runs[i].opens, runs[i].count > 0 { open.append(i) }
        }
    }
}
