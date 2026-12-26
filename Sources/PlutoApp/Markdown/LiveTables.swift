import AppKit
import TreeSitter

extension NSString {
    /// Every place where one of some words stands.
    func places(of words: [String]) -> [Int] {
        var out: [Int] = []
        var letters = [unichar](repeating: 0, count: length)
        getCharacters(&letters, range: .init(location: 0, length: length))
        letters.withUnsafeBytes { all in
            guard let start = all.baseAddress else { return }
            for word in words {
                Array(word.utf16).withUnsafeBytes { w in
                    var from = 0
                    while let p = memmem(start + from, all.count - from, w.baseAddress!, w.count) {
                        let at = UnsafeRawPointer(p) - start
                        // Half of one letter and half of the next don't count.
                        if at % 2 == 0 { out.append(at / 2) }
                        from = at + 1
                    }
                }
            }
        }
        return out.sorted()
    }
    /// Every place where some text stands, none overlapping.
    func ranges(of s: String, in r: NSRange? = nil) -> [NSRange] {
        let r = r ?? .init(location: 0, length: length)
        var out: [NSRange] = []
        var at = r.location
        while at < r.upperBound {
            let hit = range(of: s, options: .literal, range: .init(location: at, length: r.upperBound - at))
            if hit.location == NSNotFound { break }
            out.append(hit)
            at = hit.upperBound
        }
        return out
    }
    /// A range without the space around it.
    func tight(_ r: NSRange) -> NSRange {
        var r = r
        while r.length > 0, [9, 10, 13, 32].contains(character(at: r.upperBound - 1)) { r.length -= 1 }
        while r.length > 0, [9, 10, 13, 32].contains(character(at: r.location)) {
            r.location += 1
            r.length -= 1
        }
        return r
    }
}

/// An HTML table with blank lines in it. Markdown ends the HTML at each of them and reads what follows as Markdown, and a browser puts it all together again.
struct SplitTable {
    /// One block of the Markdown in a cell.
    struct Block {
        enum Kind {
            case text, rule, source
            case heading(Int)
            case code(String)
        }
        var kind: Kind, range: NSRange
        /// The bullet or number of the list item that starts here.
        var marker: Marker?
        /// How many lists and quotes it is in.
        var lists = 0, quotes = 0
        /// It follows the one before without a gap, as list items do.
        var isTight = false
    }
    enum Marker {
        case shape(LiveBullet.Shape)
        case number(String)
    }

    var range: NSRange
    /// The HTML with everything else blanked out, as long as the text it stands for. A sign marks where Markdown starts.
    var masked: String
    /// The Markdown at each sign, by where it is in the text.
    var parts: [Int: [Block]]

    static let sign: unichar = 0xFDD0
    /// Longer ones, or ones that never end, stay as they are.
    private static let longest = 200_000
    private static let tags = try! NSRegularExpression(
        pattern: #"</?(?:table|thead|tbody|tfoot|tr|td|th)\b[^<>]*>"#, options: .caseInsensitive)

    static func all(in text: NSString, _ root: TSNode?) -> [SplitTable] {
        guard let root else { return [] }
        var out: [SplitTable] = []
        for h in text.places(of: ["<table", "<TABLE"]) where h >= out.last?.range.upperBound ?? 0 {
            if let t = SplitTable(at: h, text, root) { out.append(t) }
        }
        return out
    }
    /// Goes through the blocks from a place on, whichever sections they are in.
    @discardableResult private static func each(_ n: TSNode, from at: Int, _ next: (TSNode, NSRange) -> Bool) -> Bool {
        var goes = true
        n.eachNamedChild(from: at) { k, r in
            if r.upperBound <= at { return true }
            goes = k.type == "section" ? each(k, from: at, next) : next(k, r)
            return goes
        }
        return goes
    }
    private init?(at h: Int, _ text: NSString, _ root: TSNode) {
        // What the table stands in: the document or a list item.
        var home = root
        var first: NSRange?
        var n = root
        while first == nil {
            guard
                let k = n.namedChildren(in: .init(location: h, length: 0)).first(where: {
                    $0.range.location <= h && h < $0.range.upperBound
                })
            else { return nil }
            switch k.type {
            case "html_block": first = k.range
            case "section", "list": n = k
            case "list_item": (n, home) = (k, k)
            default: return nil
            }
        }
        let start = text.tight(first!).location
        var html: [NSRange] = []
        var found: [(NSRange, [Block])] = []
        var depth = 0
        var end: Int?
        func count(_ r: NSRange) {
            let part = text.substring(with: r)
            for m in HTMLTag.pattern.matches(in: part, range: .init(location: 0, length: r.length)) {
                if let g = HTMLTag(m, in: part as NSString), g.name == "table" {
                    depth = max(0, depth + (g.isClosing ? -1 : 1))
                }
            }
        }
        Self.each(home, from: start) { k, r in
            let r = text.tight(r)
            if r.upperBound - start > Self.longest { return false }
            switch k.type {
            case "html_block":
                html.append(r)
                count(r)
            case "paragraph":
                // A tag of the table can follow words on the same line.
                let ends = Self.tags.matches(
                    in: text.substring(with: r), range: .init(location: 0, length: r.length)
                ).map { NSRange(location: r.location + $0.range.location, length: $0.range.length) }
                var at = r.location
                for e in ends + [.init(location: r.upperBound, length: 0)] {
                    let words = text.tight(.init(location: at, length: e.location - at))
                    if words.length > 0 { found.append((words, [.init(kind: .text, range: words)])) }
                    if e.length > 0 {
                        html.append(e)
                        count(e)
                    }
                    at = e.upperBound
                }
            default:
                let b = Self.blocks(k, text)
                if !b.isEmpty, r.length > 0 { found.append((r, b)) }
            }
            if depth == 0 { end = r.upperBound }
            return depth > 0
        }
        // Most tables are in one piece.
        guard let end, html.count > 1 else { return nil }
        range = .init(location: start, length: end - start)
        var letters = [unichar](repeating: 32, count: range.length)
        for h in html {
            var part = [unichar](repeating: 0, count: h.length)
            text.getCharacters(&part, range: h)
            letters.replaceSubrange((h.location - start)..<(h.upperBound - start), with: part)
        }
        parts = [:]
        for (r, b) in found {
            letters[r.location - start] = Self.sign
            parts[r.location] = b
        }
        masked = String(utf16CodeUnits: letters, count: letters.count)
    }

    private static func blocks(_ n: TSNode, _ text: NSString) -> [Block] {
        var out: [Block] = []
        func read(_ n: TSNode, _ lists: Int, _ quotes: Int, _ depth: Int) {
            let kids = n.namedChildren
            func add(_ kind: Block.Kind, _ r: NSRange) {
                out.append(.init(kind: kind, range: text.tight(r), lists: lists, quotes: quotes))
            }
            switch n.type {
            case "paragraph": add(.text, n.range)
            case "atx_heading":
                let level = kids.first.flatMap { $0.type.first { $0.isNumber }.flatMap { Int(String($0)) } } ?? 1
                if let r = kids.first(where: { $0.type == "inline" })?.range { add(.heading(level), r) }
            case "setext_heading":
                if let r = kids.first?.range { add(.heading(kids.last!.type.contains("h1") ? 1 : 2), r) }
            case "fenced_code_block":
                add(
                    .code(
                        kids.first { $0.type == "info_string" }?.namedChildren.first.map {
                            text.substring(with: $0.range)
                        } ?? ""),
                    kids.first { $0.type == "code_fence_content" }?.range
                        ?? .init(location: n.range.location, length: 0)
                )
            case "indented_code_block": add(.code(""), n.range)
            case "thematic_break": add(.rule, n.range)
            case "html_block": if !text.substring(with: text.tight(n.range)).hasPrefix("<!--") { add(.source, n.range) }
            case "pipe_table": add(.source, n.range)
            case "block_quote": for k in kids { read(k, lists, quotes + 1, depth) }
            case "section": for k in kids { read(k, lists, quotes, depth) }
            case "list":
                for (i, item) in kids.filter({ $0.type == "list_item" }).enumerated() {
                    let first = out.count
                    var marker: Marker = .shape(.bullet(min(2, depth)))
                    var isOrdered = false
                    for k in item.namedChildren {
                        switch k.type {
                        case "task_list_marker_checked": marker = .shape(.box(true))
                        case "task_list_marker_unchecked": marker = .shape(.box(false))
                        case let t where t.hasPrefix("list_marker"):
                            isOrdered = t.contains("dot") || t.contains("parenthesis")
                            if isOrdered { marker = .number(text.substring(with: text.tight(k.range))) }
                        default: read(k, lists + 1, quotes, isOrdered ? depth : depth + 1)
                        }
                    }
                    if out.count == first {
                        out.append(
                            .init(
                                kind: .text, range: .init(location: item.range.location, length: 0), lists: lists + 1,
                                quotes: quotes))
                    }
                    // One with a list at its very start has two of them.
                    if out[first].marker == nil { out[first].marker = marker }
                    if i > 0 || depth > 0 || lists > 0 { out[first].isTight = true }
                }
            default: break
            }
        }
        read(n, 0, 0, 0)
        return out
    }
}

/// A picture in a cell, which gets smaller with its column.
final class LiveCellPicture: NSTextAttachment {
    let full: NSRect
    init(_ i: NSImage, _ b: NSRect) {
        full = b
        super.init(data: nil, ofType: nil)
        image = i
        bounds = b
    }
    required init?(coder: NSCoder) { nil }
    func fit(_ width: CGFloat) {
        let k = min(1, max(8, width) / max(1, full.width))
        bounds = .init(x: full.minX, y: full.minY, width: full.width * k, height: full.height * k)
    }
}

/// A table with its lines, in the place of its source.
final class LiveTable: LiveMark {
    /// A cell and where its source starts in the table's.
    struct Cell {
        var text: NSAttributedString, start: Int
        /// The first row and column of what it belongs to and how many it takes up, when cells are merged.
        var merged: (row: Int, column: Int, across: Int, down: Int)?
    }
    static let gap = NSSize(width: 10, height: 5)
    unowned let view: NSView
    let cells: [[Cell]]
    private let natural: [CGFloat], isMerged: Bool
    private var made: (room: CGFloat, x: [CGFloat], y: [CGFloat])?
    init(_ k: String, _ c: [[Cell]], in v: NSView) {
        cells = c
        view = v
        isMerged = c.contains { $0.contains { $0.merged != nil } }
        func need(_ x: Cell) -> CGFloat { ceil(x.text.size().width) + 1 + 2 * Self.gap.width }
        var widths = (0..<(c.first?.count ?? 0)).map { n in
            c.map { ($0[n].merged?.across ?? 1) > 1 ? 0 : need($0[n]) }.max() ?? 0
        }
        // What merged cells need beyond that is shared by their columns.
        for x in c.joined() where x.text.length > 0 {
            guard let m = x.merged, m.across > 1 else { continue }
            let own = m.column..<(m.column + m.across)
            let more = need(x) - widths[own].reduce(0, +)
            if more > 0 { for i in own { widths[i] += ceil(more / CGFloat(m.across)) } }
        }
        natural = widths.map { max($0, 1 + 2 * Self.gap.width) }
        super.init(k)
    }
    /// The lines between columns and rows. Columns get what they need, and when that is too much, the widest ones wrap.
    private var lines: (room: CGFloat, x: [CGFloat], y: [CGFloat]) {
        let room = Self.room(view, inset)
        if let made, made.room == room { return made }
        var widths = natural
        if natural.reduce(0, +) > room {
            var left = room
            var many = natural.count
            for i in natural.indices.sorted(by: { natural[$0] < natural[$1] }) {
                widths[i] = min(natural[i], floor(left / CGFloat(many)))
                left -= widths[i]
                many -= 1
            }
        }
        let x: [CGFloat] = widths.reduce(into: [0]) { $0.append($0.last! + $1) }
        for r in cells {
            for (k, c) in r.enumerated() where c.text.length > 0 {
                let room = x[k + (c.merged?.across ?? 1)] - x[k] - 2 * Self.gap.width - 1
                c.text.enumerateAttribute(.attachment, in: .init(location: 0, length: c.text.length)) { a, at, _ in
                    guard let a = a as? LiveCellPicture else { return }
                    let p = c.text.attribute(.paragraphStyle, at: at.location, effectiveRange: nil) as? NSParagraphStyle
                    a.fit(room - (p?.headIndent ?? 0))
                }
            }
        }
        /// How tall a cell is without the space around it.
        func tall(_ n: Int, _ k: Int) -> CGFloat {
            let c = cells[n][k]
            guard c.text.length > 0 else { return 0 }
            let w = x[k + (c.merged?.across ?? 1)] - x[k] - 2 * Self.gap.width
            return down(n, k)
                + c.text.boundingRect(with: .init(width: w, height: 1e6), options: .usesLineFragmentOrigin).height
        }
        var heights = cells.enumerated().map { n, r in
            let all = r.indices.filter { (r[$0].merged?.down ?? 1) == 1 }.map { tall(n, $0) }
            return ceil(max(all.max() ?? 0, Settings.fontSize * 1.2)) + 2 * Self.gap.height
        }
        if isMerged {
            for (n, r) in cells.enumerated() {
                for (k, c) in r.enumerated() where c.text.length > 0 {
                    guard let m = c.merged, m.down > 1 else { continue }
                    let more = ceil(tall(n, k)) + 2 * Self.gap.height - heights[n..<(n + m.down)].reduce(0, +)
                    if more > 0 { heights[n + m.down - 1] += more }
                }
            }
        }
        let new = (room, x, heights.reduce(into: [0]) { $0.append($0.last! + $1) })
        made = new
        return new
    }
    override var width: CGFloat { lines.x.last! + 1 }
    override var height: CGFloat? { lines.y.last! + 1 + 2 * LiveBlock.gap }
    /// How far a tall formula pushes down the baseline of its cell. The rest of the row follows.
    private static func rise(_ t: NSAttributedString) -> CGFloat {
        var top: CGFloat = 0
        t.enumerateAttribute(.attachment, in: .init(location: 0, length: t.length)) { a, _, _ in
            if let a = a as? NSTextAttachment, !(a is LiveCellPicture) { top = max(top, a.bounds.maxY) }
        }
        return max(0, top - NSFont.systemFont(ofSize: Settings.fontSize).ascender)
    }
    private lazy var rises: [[CGFloat]] = cells.map { $0.map { Self.rise($0.text) } }
    private lazy var tallest: [CGFloat] = zip(cells, rises).map { r, all in
        zip(r, all).map { ($0.merged?.down ?? 1) > 1 ? 0 : $1 }.max() ?? 0
    }
    private func down(_ r: Int, _ c: Int) -> CGFloat { max(0, tallest[r] - rises[r][c]) }
    private func box(_ r: Int, _ c: Int) -> NSRect {
        let l = lines
        let down = down(r, c)
        let m = cells[r][c].merged
        return .init(
            x: l.x[c] + Self.gap.width, y: LiveBlock.gap + l.y[r] + Self.gap.height + down,
            width: l.x[c + (m?.across ?? 1)] - l.x[c] - 2 * Self.gap.width,
            height: l.y[r + (m?.down ?? 1)] - l.y[r] - 2 * Self.gap.height - down)
    }
    func cell(at p: NSPoint) -> (row: Int, column: Int)? {
        let l = lines
        let y = p.y - LiveBlock.gap
        guard p.x >= 0, p.x <= l.x.last! else { return nil }
        let r = max(0, min(cells.count - 1, (l.y.firstIndex { $0 > y } ?? cells.count) - 1))
        let c = max(0, min(natural.count - 1, (l.x.firstIndex { $0 > p.x } ?? natural.count) - 1))
        return cells[r][c].merged.map { ($0.row, $0.column) } ?? (r, c)
    }
    func link(at p: NSPoint) -> String? {
        guard let (r, c) = cell(at: p), cells[r][c].text.length > 0 else { return nil }
        let b = box(r, c)
        return Self.link(in: cells[r][c].text, width: b.width, at: .init(x: p.x - b.minX, y: p.y - b.minY))
    }
    override func draw(in c: CGContext, rect r: NSRect) {
        flipped(c) {
            let l = lines
            let seen = c.boundingBoxOfClipPath.insetBy(dx: -2, dy: -2)
            let top = r.minY + LiveBlock.gap
            let w = l.x.last!
            let h = l.y.last!
            NSColor.separatorColor.setFill()
            if isMerged {
                // Each cell brings the lines above and before it.
                for (i, row) in cells.enumerated() {
                    for (k, x) in row.enumerated() where x.merged.map({ $0.row == i && $0.column == k }) ?? true {
                        let a = NSPoint(x: r.minX + l.x[k], y: top + l.y[i])
                        let b = NSPoint(
                            x: r.minX + l.x[k + (x.merged?.across ?? 1)], y: top + l.y[i + (x.merged?.down ?? 1)])
                        NSRect(x: a.x, y: a.y, width: b.x - a.x, height: 1).fill(using: .sourceOver)
                        NSRect(x: a.x, y: a.y + 1, width: 1, height: b.y - a.y - 1).fill(using: .sourceOver)
                    }
                }
                NSRect(x: r.minX + w, y: top, width: 1, height: h + 1).fill(using: .sourceOver)
                NSRect(x: r.minX, y: top + h, width: w, height: 1).fill(using: .sourceOver)
            } else {
                for x in l.x { NSRect(x: r.minX + x, y: top, width: 1, height: h + 1).fill(using: .sourceOver) }
                for y in l.y where top + y >= seen.minY && top + y <= seen.maxY {
                    NSRect(x: r.minX, y: top + y, width: w + 1, height: 1).fill(using: .sourceOver)
                }
            }
            for (i, row) in cells.enumerated()
            where isMerged || top + l.y[i + 1] >= seen.minY && top + l.y[i] <= seen.maxY {
                for (k, x) in row.enumerated() where x.text.length > 0 {
                    x.text.draw(with: box(i, k).offsetBy(dx: r.minX, dy: r.minY), options: .usesLineFragmentOrigin)
                }
            }
            tint(.init(x: r.minX, y: top, width: w + 1, height: h + 1))
        }
    }
}
