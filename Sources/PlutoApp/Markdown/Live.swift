import AppKit
import CodeEditTextView
import TreeSitter

/// Pictures that documents show, from the disk or, for trusted projects, the web.
final class LivePictures {
    static let shared = LivePictures(), changed = Notification.Name("PlutoLivePictures"), limit = 30_000_000
    private struct Entry { var image: NSImage?, date: Date?, loading: Bool }
    private var all: [URL: Entry] = [:]
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()
    func picture(_ u: URL) -> NSImage? {
        let date = u.isFileURL ? u.modified : nil
        if let e = all[u], e.loading || e.date == date { return e.image }
        if u.isFileURL, date == nil { return nil }
        all[u] = .init(image: all[u]?.image, date: date, loading: true)
        func done(_ d: Data?) {
            let i = d.flatMap { $0.count < Self.limit ? NSImage(data: $0) : nil }
            let good = i.map { $0.isValid && $0.size.width > 0 && $0.size.height > 0 } ?? false
            DispatchQueue.main.async {
                self.all[u] = .init(image: good ? i : nil, date: date, loading: false)
                NotificationCenter.default.post(name: Self.changed, object: nil)
            }
        }
        if u.isFileURL {
            DispatchQueue.global(qos: .userInitiated).async { done(try? Data(contentsOf: u)) }
        } else {
            session.dataTask(with: u) { d, _, _ in done(d) }.resume()
        }
        return nil
    }
}

/// Something drawn in place of Markdown's own characters.
class LiveMark: TextAttachment {
    let key: String
    var isSelected = false
    /// How far from the edge of the text it starts.
    var inset: CGFloat = 0
    init(_ k: String) { key = k }
    var width: CGFloat { 0 }
    var height: CGFloat? { nil }
    var descent: CGFloat? { nil }
    var isAtomic: Bool { false }
    var endsLine: Bool { false }
    func attachmentAction() -> TextAttachmentAction { .none }
    func draw(in c: CGContext, rect: NSRect) {}
    func flipped(_ c: CGContext, _ f: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        f()
        NSGraphicsContext.restoreGraphicsState()
    }
    func tint(_ r: NSRect) {
        if isSelected {
            NSColor.selectedTextBackgroundColor.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        }
    }
}
/// A formula on the text's baseline.
private final class LiveMath: LiveMark {
    let p: MathPictures.Picture
    init(_ k: String, _ p: MathPictures.Picture) {
        self.p = p
        super.init(k)
    }
    override var width: CGFloat { p.size.width }
    override var height: CGFloat? { p.size.height }
    override var descent: CGFloat? { p.size.height - p.baseline }
    override func draw(in c: CGContext, rect r: NSRect) {
        flipped(c) {
            p.image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
/// A formula or picture that has its lines to itself, with a caption under a picture.
final class LiveBlock: LiveMark {
    static let widest: CGFloat = 720, gap: CGFloat = 6
    unowned let view: NSView
    let image: NSImage, natural: NSSize, caption: NSAttributedString?
    var isRight = false
    init(_ k: String, _ i: NSImage, _ s: NSSize, caption c: NSAttributedString?, in v: NSView) {
        image = i
        natural = s
        caption = c
        view = v
        super.init(k)
    }
    override var width: CGFloat {
        max(80, min(Self.widest, (view.enclosingScrollView?.contentSize.width ?? 600) - Metrics.liveMargin - inset))
    }
    private var size: NSSize {
        let k = min(1, (width - 8) / natural.width, 600 / natural.height)
        return .init(width: natural.width * k, height: natural.height * k)
    }
    private var captionHeight: CGFloat {
        caption.map {
            ceil(
                $0.boundingRect(with: .init(width: width - 40, height: 400), options: [.usesLineFragmentOrigin]).height)
                + Self.gap
        } ?? 0
    }
    override var height: CGFloat? { ceil(size.height + captionHeight + 2 * Self.gap) }
    /// Where the caption goes under a picture that starts at `y`.
    private func captionBox(_ y: CGFloat) -> NSRect {
        .init(x: 20, y: y + size.height + Self.gap, width: width - 40, height: captionHeight)
    }
    func link(at p: NSPoint) -> String? {
        let b = captionBox(((height ?? 0) - size.height - captionHeight) / 2)
        guard let caption, b.contains(p) else { return nil }
        return Self.link(in: caption, width: b.width, at: .init(x: p.x - b.minX, y: p.y - b.minY))
    }
    override func draw(in c: CGContext, rect r: NSRect) {
        flipped(c) {
            let s = size
            let all = s.height + captionHeight
            let at = NSRect(
                x: r.minX + (width - s.width) * (isRight ? 1 : 0.5), y: r.midY - all / 2, width: s.width,
                height: s.height)
            image.draw(
                in: at, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high.rawValue])
            tint(at)
            caption?.draw(
                with: captionBox(at.minY).offsetBy(dx: r.minX, dy: 0),
                options: [.usesLineFragmentOrigin])
        }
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
/// A picture between words.
private final class LivePicture: LiveMark {
    let image: NSImage, natural: NSSize
    unowned let view: NSView
    init(_ k: String, _ i: NSImage, size s: NSSize? = nil, in v: NSView) {
        image = i
        natural = s ?? i.size
        view = v
        super.init(k)
    }
    private var size: NSSize {
        let s = natural
        let w = max(80, (view.enclosingScrollView?.contentSize.width ?? 600) - Metrics.liveMargin - inset)
        let f = min(1, w / s.width, 600 / s.height)
        return .init(width: s.width * f, height: s.height * f)
    }
    override var width: CGFloat { size.width }
    override var height: CGFloat? { size.height }
    override var descent: CGFloat? { 3 }
    override func draw(in c: CGContext, rect at: NSRect) {
        flipped(c) {
            image.draw(in: at, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            tint(at)
        }
    }
}

extension Syntax {
    /// A name like `^some-name` that ends a paragraph, so that links can go there.
    func mark(endOf paragraph: NSRange, _ text: NSString) -> NSRange? {
        let space = CharacterSet.whitespacesAndNewlines
        let last = text.rangeOfCharacter(from: space.inverted, options: .backwards, range: paragraph)
        guard last.length > 0 else { return nil }
        let before = text.rangeOfCharacter(
            from: space, options: .backwards,
            range: .init(location: paragraph.location, length: last.location - paragraph.location))
        let a = before.length > 0 ? before.upperBound : paragraph.location
        let r = NSRange(location: a, length: last.upperBound - a)
        guard r.length > 1, text.character(at: a) == 94 else { return nil }
        return text.substring(with: r).utf8.dropFirst().allSatisfy {
            switch $0 {
            case 45, 48...57, 65...90, 97...122: true
            default: false
            }
        } ? r : nil
    }
    /// Where the block starts that a name belongs to. A name in a paragraph of its own is that of the block before it.
    func block(named name: String, _ text: NSString) -> Int? {
        func find(_ n: TSNode) -> Int? {
            var before: Int?
            for k in n.namedChildren {
                switch k.type {
                case "block_continuation", "block_quote_marker": continue
                case "section", "block_quote", "list", "list_item":
                    if let i = find(k) { return i }
                case "paragraph":
                    guard let m = mark(endOf: k.range, text) else { break }
                    let isAlone = text.substring(with: k.range).trimmingCharacters(in: .whitespacesAndNewlines).utf16
                        .count == m.length
                    if text.substring(with: m).dropFirst().lowercased() == name.lowercased() {
                        return isAlone ? before ?? m.location : k.range.location
                    }
                    if isAlone { continue }
                default: if k.type.hasPrefix("list_marker") || k.type.hasPrefix("task_list_marker") { continue }
                }
                before = k.range.location
            }
            return nil
        }
        return root.flatMap(find)
    }
    /// A piece of Markdown that live Markdown shows differently.
    struct Live {
        enum Kind {
            case heading(Int)
            case strong, emphasis, strike, code, underline, key, raised, lowered
            /// Only its tags are hidden.
            case plain
            case link(String)
            case image(String, alt: NSRange)
            case escape, source
            /// A block of code between lines of backticks.
            case fence(open: NSRange, close: NSRange?, language: String, inside: NSRange)
            case html, comment, rule, lineBreak
            case picture(HTMLPage.Picture)
            /// The mention of a footnote, or the start of its text.
            case note(String, isText: Bool)
            /// The address of a reference link, or the name of a block.
            case definition
            case table([[NSRange]], [NSTextAlignment])
        }
        var kind: Kind, range: NSRange, hidden: [NSRange] = []
        /// Whether it is in a table, which is drawn as a whole or shown as source.
        var table = false
        /// The whole paragraph, when it holds only this.
        var alone: NSRange?
    }
    /// What moves whole lines to the right: quotes, items of lists, and code. Outer ones come first.
    struct LiveBox {
        enum Kind {
            case quote(LiveCallout?)
            case item(LiveItem)
            case code
        }
        var kind: Kind
        /// Its first and last line.
        var lines: ClosedRange<Int>
    }
    struct LiveItem {
        /// The marker with the spaces and the box behind it.
        var marker: NSRange
        /// How many characters of the lines that follow belong to the indentation.
        var column: Int
        var isOrdered: Bool, task: NSRange?, depth: Int
        /// The first and last number of the list, which decide how much room all get.
        var ends: [String] = []
    }
    func live(in range: NSRange, _ text: NSString, _ lines: LineIndex) -> (items: [Live], boxes: [LiveBox]) {
        tidy()
        guard let root else { return ([], []) }
        var out: [Live] = []
        var boxes: [LiveBox] = []
        /// Without what only continues on the next line.
        func end(_ n: TSNode) -> Int {
            var n = n
            while ["list", "list_item", "block_quote", "paragraph"].contains(n.type),
                let last = n.namedChildren.last(where: { $0.type != "block_continuation" })
            {
                n = last
            }
            return trimmed(n.range).upperBound
        }
        func span(_ from: Int, _ to: Int) -> ClosedRange<Int> {
            let a = lines.line(at: from)
            return a...max(a, lines.line(at: max(from, to - 1)))
        }
        func marker(_ n: TSNode) -> NSRange? {
            n.namedChildren.first { $0.type.hasPrefix("list_marker") }.map { trimmed($0.range) }
        }
        var tables: [NSRange] = []
        var paragraphs: [NSRange] = []
        func block(_ n: TSNode, _ depth: Int, _ ends: [String]) {
            guard n.range.location <= range.upperBound, n.range.upperBound >= range.location else { return }
            let kids = n.namedChildren
            let r = n.range
            switch n.type {
            case "atx_heading":
                guard let mark = kids.first, let level = mark.type.dropFirst(5).first.flatMap({ Int(String($0)) })
                else { return }
                let l = lines.content(lines.line(at: mark.range.location), in: text)
                let body = kids.first { $0.type == "inline" }?.range
                out.append(
                    .init(
                        kind: .heading(level),
                        range: .init(location: r.location, length: max(0, l.upperBound - r.location)),
                        hidden: body.map {
                            [.init(location: mark.range.location, length: $0.location - mark.range.location)]
                        } ?? []))
                return
            case "setext_heading":
                guard let line = kids.last, let p = kids.first else { return }
                out.append(
                    .init(
                        kind: .heading(line.type.contains("h1") ? 1 : 2),
                        range: .init(
                            location: p.range.location,
                            length: lines.content(
                                lines.line(at: max(p.range.location, line.range.location - 1)), in: text
                            ).upperBound - p.range.location)))
                return
            case "pipe_table":
                tables.append(r)
                out.append(.init(kind: .source, range: r))
                guard r.length < 100_000 else { return }
                /// The parts between bars, but not the escaped ones.
                func cells(_ n: TSNode) -> [NSRange] {
                    let r = trimmed(n.range)
                    var a = r.location
                    var out: [NSRange] = []
                    var i = a
                    if r.length > 0, text.character(at: a) == 124 {
                        a += 1
                        i = a
                    }
                    while i < r.upperBound {
                        let c = text.character(at: i)
                        if c == 92 {
                            i += 2
                            continue
                        }
                        if c == 124 {
                            out.append(trimmed(.init(location: a, length: i - a)))
                            a = i + 1
                        }
                        i += 1
                    }
                    if a < r.upperBound { out.append(trimmed(.init(location: a, length: r.upperBound - a))) }
                    return out
                }
                guard let head = kids.first(where: { $0.type == "pipe_table_header" }),
                    let line = kids.first(where: { $0.type == "pipe_table_delimiter_row" })
                else { return }
                let first = cells(head)
                guard !first.isEmpty else { return }
                let sides = cells(line).map { c -> NSTextAlignment in
                    let s = text.substring(with: c)
                    let l = s.hasPrefix(":")
                    let r = s.hasSuffix(":")
                    return l && r ? .center : r ? .right : .natural
                }
                // As on GitHub, a row has as many cells as the first one.
                let rows =
                    [first]
                    + kids.filter { $0.type == "pipe_table_row" }.map { n in
                        let c = cells(n)
                        let end = trimmed(n.range).upperBound
                        return first.indices.map { $0 < c.count ? c[$0] : .init(location: end, length: 0) }
                    }
                out.append(
                    .init(
                        kind: .table(rows, first.indices.map { $0 < sides.count ? sides[$0] : .natural }),
                        range: trimmed(r)))
                return
            case "paragraph":
                paragraphs.append(r)
                if let m = mark(endOf: r, text) { out.append(.init(kind: .definition, range: m)) }
                return
            case "fenced_code_block":
                out.append(.init(kind: .source, range: r))
                let marks = kids.filter { $0.type == "fenced_code_block_delimiter" }
                guard let open = marks.first?.range else { return }
                boxes.append(.init(kind: .code, lines: span(r.location, trimmed(r).upperBound)))
                let l = lines.content(lines.line(at: open.location), in: text)
                out.append(
                    .init(
                        kind: .fence(
                            open: .init(location: open.location, length: l.upperBound - open.location),
                            close: marks.count > 1 ? marks.last!.range : nil,
                            language: kids.first { $0.type == "info_string" }?.namedChildren.first.map {
                                text.substring(with: $0.range)
                            } ?? "", inside: kids.first { $0.type == "code_fence_content" }?.range ?? .init()),
                        range: trimmed(r)))
                return
            case "indented_code_block":
                out.append(.init(kind: .source, range: r))
                boxes.append(.init(kind: .code, lines: span(r.location, trimmed(r).upperBound)))
                return
            case "html_block":
                out.append(.init(kind: .source, range: r))
                out.append(.init(kind: .html, range: trimmed(r)))
                return
            case "minus_metadata", "plus_metadata":
                out.append(.init(kind: .source, range: r))
                return
            case "thematic_break":
                out.append(.init(kind: .rule, range: trimmed(r)))
                return
            case "link_reference_definition":
                let l = kids.first { $0.type == "link_label" }?.range
                if let l, l.length > 3, text.character(at: l.location + 1) == 94 {
                    note(l, in: r)
                } else {
                    out.append(.init(kind: .definition, range: trimmed(r)))
                }
                return
            case "block_quote":
                var callout: LiveCallout?
                if let p = kids.first(where: { $0.type != "block_quote_marker" && $0.type != "block_continuation" }),
                    p.type == "paragraph"
                {
                    let l = lines.content(lines.line(at: p.range.location), in: text)
                    let t = trimmed(.init(location: p.range.location, length: max(0, l.upperBound - p.range.location)))
                    callout = LiveCallout(text, t)
                    if let title = callout?.title { out.append(.init(kind: .strong, range: title)) }
                }
                boxes.append(.init(kind: .quote(callout), lines: span(r.location, trimmed(r).upperBound)))
                kids.forEach { block($0, depth, ends) }
            case "list":
                let items = kids.filter { $0.type == "list_item" }
                let ends = [items.first, items.last].compactMap { $0.flatMap(marker) }.map(text.substring)
                kids.forEach { block($0, depth, ends) }
            case "list_item":
                guard let m = marker(n) else { return }
                let rest = kids.dropFirst().first { $0.type != "block_continuation" }
                let task = rest.flatMap { $0.type.hasPrefix("task_list_marker") ? $0.range : nil }
                let l = lines.content(lines.line(at: m.location), in: text)
                func after(_ at: Int) -> Int {
                    var i = at
                    while i < l.upperBound, [9, 32].contains(text.character(at: i)) { i += 1 }
                    // More than four spaces are code.
                    return i - at > 4 ? at + 1 : i
                }
                let content = after(m.upperBound)
                let start = task.map { after($0.upperBound) } ?? content
                let isOrdered = (48...57).contains(text.character(at: m.location))
                boxes.append(
                    .init(
                        kind: .item(
                            .init(
                                marker: .init(location: m.location, length: start - m.location),
                                column: max(content, m.upperBound + 1) - l.location, isOrdered: isOrdered, task: task,
                                depth: depth, ends: ends)), lines: span(m.location, max(end(n), start))))
                kids.forEach { block($0, isOrdered ? depth : depth + 1, []) }
            default: kids.forEach { block($0, depth, ends) }
            }
        }
        func trimmed(_ r: NSRange) -> NSRange {
            var a = r.location
            var b = r.upperBound
            while a < b, [9, 10, 13, 32].contains(text.character(at: a)) { a += 1 }
            while b > a, [9, 10, 13, 32].contains(text.character(at: b - 1)) { b -= 1 }
            return .init(location: a, length: b - a)
        }
        func note(_ l: NSRange, in line: NSRange) {
            let name = text.substring(with: .init(location: l.location + 2, length: l.length - 3)).lowercased()
            var b = l.upperBound
            let full = lines.content(lines.line(at: l.location), in: text)
            let before = text.substring(with: .init(location: full.location, length: l.location - full.location))
            let isText = b < full.upperBound && text.character(at: b) == 58 && before.allSatisfy(\.isWhitespace)
            if isText {
                b += 1
                while b < full.upperBound, [9, 32].contains(text.character(at: b)) { b += 1 }
            }
            let r = NSRange(location: l.location, length: b - l.location)
            out.append(.init(kind: .note(name, isText: isText), range: r))
        }
        block(root, 0, [])
        var tags: [(tag: HTMLTag, range: NSRange)] = []
        func inline(_ n: TSNode, _ table: Bool, _ outer: NSRange?) {
            let r = n.range
            lazy var kids = n.children
            var item: Live?
            /// The grammar gives "**" as two of one character.
            func delimiters(_ t: String) -> [NSRange] {
                kids.filter { $0.type == t }.map(\.range).reduce(into: []) {
                    if let l = $0.last, l.upperBound == $1.location {
                        $0[$0.count - 1].length += $1.length
                    } else {
                        $0.append($1)
                    }
                }
            }
            switch n.type {
            case "strikethrough":
                // The grammar reads "~~a~~" as one inside another.
                let k =
                    n.namedChildren.contains {
                        $0.type == "strikethrough" && $0.range == .init(location: r.location + 1, length: r.length - 2)
                    } ? 2 : 1
                if outer == .init(location: r.location - 1, length: r.length + 2) { break }
                item = .init(
                    kind: .strike, range: r,
                    hidden: [.init(location: r.location, length: k), .init(location: r.upperBound - k, length: k)])
            case "code_span": item = .init(kind: .code, range: r, hidden: delimiters("code_span_delimiter"))
            case "backslash_escape":
                item = .init(kind: .escape, range: r, hidden: [.init(location: r.location, length: 1)])
            case "inline_link":
                guard let t = kids.first(where: { $0.type == "link_text" })?.range,
                    let d = kids.first(where: { $0.type == "link_destination" })?.range
                else { break }
                item = .init(
                    kind: .link(text.substring(with: d)), range: r,
                    hidden: [
                        .init(location: r.location, length: t.location - r.location),
                        .init(location: t.upperBound, length: r.upperBound - t.upperBound),
                    ])
            case "full_reference_link", "collapsed_reference_link", "shortcut_link":
                guard let t = kids.first(where: { $0.type == "link_text" })?.range else { break }
                if n.type == "shortcut_link", t.length > 1, text.character(at: t.location) == 94 {
                    note(r, in: r)
                    out[out.count - 1].table = table
                    return
                }
                if n.type == "shortcut_link", r.upperBound < text.length, text.character(at: r.upperBound) == 58 {
                    let full = lines.content(lines.line(at: r.location), in: text)
                    let before = NSRange(location: full.location, length: r.location - full.location)
                    if text.substring(with: before).allSatisfy(\.isWhitespace) {
                        out.append(
                            .init(
                                kind: .definition,
                                range: .init(location: r.location, length: full.upperBound - r.location)))
                        return
                    }
                }
                let l =
                    kids.first { $0.type == "link_label" }.map {
                        NSRange(location: $0.range.location + 1, length: max(0, $0.range.length - 2))
                    } ?? t
                guard let to = notes(text).addresses[LiveNotes.label(text.substring(with: l))] else { break }
                item = .init(
                    kind: .link(to), range: r,
                    hidden: [
                        .init(location: r.location, length: t.location - r.location),
                        .init(location: t.upperBound, length: r.upperBound - t.upperBound),
                    ])
            case "uri_autolink", "email_autolink":
                let to = text.substring(with: .init(location: r.location + 1, length: max(0, r.length - 2)))
                item = .init(
                    kind: .link(n.type == "email_autolink" ? "mailto:" + to : to), range: r,
                    hidden: [.init(location: r.location, length: 1), .init(location: r.upperBound - 1, length: 1)])
            case "html_tag":
                if let t = HTMLTag(text.substring(with: r)) {
                    tags.append((t, r))
                } else if text.substring(with: r).hasPrefix("<!--") {
                    item = .init(kind: .comment, range: r)
                }
            case "image":
                let label = kids.first { $0.type == "link_label" }?.range
                let address =
                    kids.first { $0.type == "link_destination" }.map { text.substring(with: $0.range) }
                    ?? label.flatMap {
                        notes(text).addresses[
                            LiveNotes.label(text.substring(with: $0).trimmingCharacters(in: .init(charactersIn: "[]")))]
                    }
                guard let address else { break }
                let whole = outer.map { [33, 91].contains(text.character(at: $0.location)) ? $0 : r } ?? r
                let alone = paragraphs.first { trimmed($0) == whole }.map { _ in whole }
                item = .init(
                    kind: .image(
                        address,
                        alt: kids.first { $0.type == "image_description" }?.range
                            ?? .init(location: r.location + 2, length: 0)), range: r, alone: alone)
            default: break
            }
            if var item {
                item.table = table
                out.append(item)
                if case .code = item.kind { return }
                if case .image = item.kind { return }
            }
            for k in n.namedChildren(in: range) {
                inline(k, table, ["inline_link", "strikethrough"].contains(n.type) ? r : nil)
            }
        }
        for i in injections(root, language, in: range, text, lines) where i.language.id == "markdown_inline" {
            guard let tree = inner(i, text, lines) else { continue }
            let at = i.ranges[0].location
            let table = tables.contains { $0.location <= at && at < $0.upperBound }
            tags = []
            inline(ts_tree_root_node(tree), table, nil)
            for e in emphasis(ts_tree_root_node(tree), text)
            where e.range.location <= range.upperBound && e.range.upperBound >= range.location {
                out.append(.init(kind: e.isStrong ? .strong : .emphasis, range: e.range, hidden: e.marks, table: table))
            }
            let missed = missedTags(ts_tree_root_node(tree), in: range, text)
            if !missed.isEmpty {
                tags += missed.compactMap { r in HTMLTag(text.substring(with: r)).map { ($0, r) } }
                tags.sort { $0.range.location < $1.range.location }
            }
            pair(table)
        }
        /// Turns the tags in a paragraph into what they mean, each opening one with the one that closes it.
        func pair(_ table: Bool) {
            var open: [(tag: HTMLTag, range: NSRange)] = []
            for (t, r) in tags {
                func add(_ k: Live.Kind, _ range: NSRange, _ hidden: [NSRange] = []) {
                    out.append(.init(kind: k, range: range, hidden: hidden, table: table))
                }
                if t.name == "br" {
                    add(.lineBreak, r)
                } else if let p = HTMLPage.Picture(t) {
                    add(.picture(p), r)
                } else if !t.isClosing {
                    open.append((t, r))
                } else if let i = open.lastIndex(where: { $0.tag.name == t.name }),
                    let look = HTMLStyle.look(open[i].tag)
                {
                    let a = open[i].range
                    let kind: Live.Kind =
                        switch look {
                        case .bold: .strong
                        case .italic: .emphasis
                        case .struck: .strike
                        case .underlined: .underline
                        case .code: .code
                        case .key: .key
                        case .raised: .raised
                        case .lowered: .lowered
                        case .link(let to): .link(to)
                        case .plain: .plain
                        }
                    add(kind, .init(location: a.location, length: r.upperBound - a.location), [a, r])
                    open.removeSubrange(i...)
                }
            }
        }
        return (out, boxes)
    }
}

extension NSAttributedString.Key {
    /// The font that was asked for. AppKit replaces `.font` where it has no letters for the text, as in Hebrew or emoji.
    static let askedFont = Self("PlutoAskedFont")
}
/// Shows Markdown the way it reads: styled, and with its own characters hidden wherever the cursor is not.
final class LiveMarkdown {
    private unowned let editor: EditorView
    private var observers: [Any] = [], cursors: [NSRange] = [], waiting = IndexSet(), later = false, updating = false
    static let limit = 200_000, longLine = 8000
    init(_ e: EditorView) {
        editor = e
        observers.append(
            NotificationCenter.default.addObserver(forName: LivePictures.changed, object: nil, queue: nil) {
                [weak self] _ in self?.arrived()
            })
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    private var doc: Document { editor.document }
    private var view: CodeTextView { editor.textView }
    var isWanted: Bool { doc.isLive && editor.isMarkdown }
    var isOn: Bool { isWanted && doc.tree != nil }
    private var dark: Bool { editor.effectiveAppearance.isDark }

    // MARK: When
    /// The document was opened, or how it is shown changed.
    func refresh() {
        let whole = NSRange(location: 0, length: doc.storage.length)
        for a in view.layoutManager.attachments.getAttachmentsStartingIn(whole) where a.attachment is LiveMark {
            view.layoutManager.attachments.remove(atOffset: a.range.location)
        }
        waiting = []
        fresh = (-1, [])
        cursors = ends
        if isOn {
            let seen = view.visibleTextRange ?? whole
            update(doc.storage.length <= Self.limit && longLine(in: seen) == nil ? whole : seen)
        } else {
            settle()
        }
    }
    /// An edit moves everything behind it.
    func edited(_ r: NSRange, _ n: Int) {
        waiting.shift(startingAt: r.upperBound, by: n - r.length)
        closed = Set(closed.map { $0 >= r.upperBound ? $0 + n - r.length : $0 })
        cursors = cursors.map {
            $0.location >= r.upperBound
                ? .init(location: $0.location + n - r.length, length: 0)
                : $0.location > r.location ? .init(location: r.location, length: 0) : $0
        }
    }
    private var ends: [NSRange] {
        view.selectionManager.textSelections.flatMap { [$0.range.location, $0.range.upperBound] }.map {
            .init(location: $0, length: 0)
        }
    }
    /// Whether the mouse is down. The tests say no, whatever the user is doing meanwhile.
    static var isDragging = { NSEvent.pressedMouseButtons & 1 != 0 }
    /// What the cursor left is drawn again, and what it reached shows its source.
    func moved() {
        guard isOn else { return }
        let now = ends
        guard now != cursors else { return }
        // While the mouse is down nothing may move under it.
        if Self.isDragging() {
            if !later {
                later = true
                again()
            }
            return
        }
        now.forEach { unfold($0.location) }
        let old = cursors
        cursors = now
        var lines = IndexSet()
        for c in old + now { lines.insert(doc.lines.line(at: min(c.location, doc.storage.length))) }
        for l in lines.rangeView {
            let a = doc.lines.start(l.lowerBound)
            let b = doc.lines.full(l.upperBound - 1).upperBound
            if b - a > Self.longLine {
                for c in old + now where c.location >= a && c.location <= b {
                    let x = max(a, c.location - 200)
                    update(.init(location: x, length: min(b, c.location + 200) - x))
                }
            } else {
                update(.init(location: a, length: b - a))
            }
        }
    }
    private func again() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self else { return }
            if Self.isDragging() {
                again()
            } else {
                later = false
                moved()
            }
        }
    }
    private func arrived() {
        guard isOn, !waiting.isEmpty else { return }
        let all = waiting
        waiting = []
        for r in all.rangeView {
            let b = min(r.upperBound, doc.storage.length)
            if r.lowerBound < b { update(.init(location: r.lowerBound, length: b - r.lowerBound)) }
        }
    }

    // MARK: What
    private var math: (version: Int, ranges: [MathRange]) = (-1, [])
    /// Every formula with its dollar signs.
    private func formulas() -> [MathRange] {
        if math.version == doc.version { return math.ranges }
        let t = doc.text
        let n = t.length
        math = (
            doc.version,
            MathScan.ranges(t, latex: false).compactMap { m in
                let k = m.display ? 2 : 1
                let b = m.range.upperBound + k
                guard m.range.length > 0, b <= n, t.character(at: b - 1) == 36 else { return nil }
                return .init(
                    range: .init(location: m.range.location - k, length: m.range.length + 2 * k), display: m.display)
            }
        )
        return math.ranges
    }
    /// The whole lines around a range, with every formula and paragraph it cuts into.
    private func widen(_ r: NSRange) -> NSRange {
        var r = NSIntersectionRange(r, .init(location: 0, length: doc.storage.length))
        if r.length == 0 { r.location = min(r.location, doc.storage.length) }
        // Of a very long paragraph only a part is worth looking at.
        func full(_ x: NSRange) -> NSRange {
            let a = doc.lines.full(doc.lines.line(at: x.location))
            let b = doc.lines.full(doc.lines.line(at: max(x.location, x.upperBound - 1)))
            let from = a.length > Self.longLine ? x.location : a.location
            let to = b.length > Self.longLine ? x.upperBound : b.upperBound
            return .init(location: from, length: max(0, to - from))
        }
        r = full(r)
        for m in formulas() where m.range.location < r.upperBound && m.range.upperBound > r.location {
            r = full(r.union(m.range))
        }
        return r
    }
    private func touches(_ r: NSRange) -> Bool {
        cursors.contains { $0.location >= r.location && $0.location <= r.upperBound }
    }
    private func lines(_ r: NSRange) -> NSRange {
        doc.lines.content(
            doc.lines.line(at: r.location)...doc.lines.line(at: max(r.location, r.upperBound - 1)), in: doc.text)
    }

    /// What was brought up to date since the last edit, so that scrolling through a long paragraph doesn't parse it again.
    private var fresh: (version: Int, ranges: IndexSet) = (-1, [])
    /// Some text got its colours, after an edit or because it came into view.
    func painted(_ r: NSRange) {
        if fresh.version != doc.version || !fresh.ranges.contains(integersIn: Range(r)!) { update(r) }
    }
    func reread() { fresh = (-1, []) }
    func update(_ range: NSRange) {
        guard isOn, !updating, let tree = doc.tree, editor.window != nil else { return }
        updating = true
        defer { updating = false }
        var r = widen(range)
        let text = doc.text
        guard r.length > 0 else { return }
        if fresh.version != doc.version { fresh = (doc.version, []) }
        fresh.ranges.insert(integersIn: Range(r)!)
        // What is folded is never cut in two either, and no table with blank lines.
        let folds = folded(text)
        let split = splits(text)
        func whole(_ r: NSRange) -> NSRange {
            var r = r
            for s in split where NSIntersectionRange(s.range, r).length > 0 { r = r.union(lines(s.range)) }
            for f in folds where NSIntersectionRange(f.body, r).length > 0 || NSIntersectionRange(f.head, r).length > 0
            {
                r = r.union(lines(f.head.union(f.body)))
            }
            return r
        }
        r = whole(r)
        var (found, boxes) = tree.live(in: r, text, doc.lines)
        // Nothing may be cut in two.
        for _ in 0..<3 {
            let all = found.reduce(r) { NSIntersectionRange($1.range, r).length > 0 ? $0.union($1.range) : $0 }
            let wide = whole(NSIntersectionRange(all, .init(location: 0, length: text.length)))
            if wide == r { break }
            r = widen(wide)
            (found, boxes) = tree.live(in: r, text, doc.lines)
        }
        var maths = formulas().filter { NSIntersectionRange($0.range, r).length > 0 }
        for s in split where NSIntersectionRange(s.range, r).length > 0 && !touches(lines(s.range)) {
            // The table draws everything that is in it.
            let all = doc.lines.line(at: s.range.location)...doc.lines.line(at: s.range.upperBound - 1)
            found.removeAll { NSIntersectionRange($0.range, s.range).length > 0 }
            boxes.removeAll { all.contains($0.lines.lowerBound) && all.contains($0.lines.upperBound) }
            maths.removeAll { NSIntersectionRange($0.range, s.range).length > 0 }
            found.append(.init(kind: .source, range: s.range))
            found.append(.init(kind: .html, range: s.range))
        }
        // What looks like Markdown inside a formula belongs to the formula.
        let items = found.filter { i in
            NSIntersectionRange(i.range, r).length > 0
                && !maths.contains {
                    NSIntersectionRange($0.range, i.range).length > 0
                        && NSIntersectionRange($0.range, i.range) != $0.range
                }
        }
        style(items, maths, r)
        let placed = Boxes(boxes, doc.lines, in: r)
        var want: [(range: NSRange, key: String, make: () -> LiveMark)] = []
        var taken = IndexSet()
        func add(_ x: NSRange, _ key: String, wide: Bool = false, _ make: @escaping () -> LiveMark) {
            guard x.length > 0, x.upperBound <= text.length, !taken.intersects(integersIn: Range(x)!) else { return }
            taken.insert(integersIn: Range(x)!)
            // What reaches across the text depends on where it starts.
            let inset = wide ? placed.x(doc.lines.line(at: x.location)) : 0
            want.append(
                (
                    x, inset > 0 ? "\(key) \(inset)" : key,
                    {
                        let m = make()
                        m.inset = inset
                        return m
                    }
                ))
        }
        let size = Settings.fontSize
        let view = view
        for f in folds where !touches(lines(f.head)) { add(f.body, "folded") { LiveMark("folded") } }
        let notes = tree.notes(text)
        if tree.hasOldNotes(text) { recount() }
        var tables: [NSRange] = []
        for i in items {
            guard case .table(let rows, let sides) = i.kind else { continue }
            tables.append(i.range)
            if touches(lines(i.range)) { continue }
            let words = rows.map {
                $0.map { linked(text.substring(with: $0).replacingOccurrences(of: "\\|", with: "|")) }
            }
            var key = "table \(words) \(sides.map(\.rawValue)) \(dark) \(size)"
            // Pictures that are still loading are drawn once they are here.
            for w in words.joined() where w.contains("![") || w.contains("<img") {
                _ = inline(w, size, in: i.range, &key)
            }
            add(i.range, key, wide: true) { [unowned self, key] in
                LiveTable(
                    key,
                    zip(rows, words).enumerated().map { r, row in
                        zip(row.0, row.1).enumerated().map { c, x in
                            var unused = ""
                            let t = inline(x.1, size, bold: r == 0, in: i.range, &unused)
                            let p = NSMutableParagraphStyle()
                            p.alignment = sides[c]
                            t.addAttribute(.paragraphStyle, value: p, range: .init(location: 0, length: t.length))
                            return .init(text: t, start: x.0.location - i.range.location)
                        }
                    }, in: view)
            }
        }
        let images = items.filter { if case .image = $0.kind { true } else { false } }.map(\.range)
        for m in maths
        where !images.contains(where: { NSIntersectionRange($0, m.range).length > 0 })
            && !tables.contains(where: { NSIntersectionRange($0, lines(m.range)).length > 0 })
        {
            let line = lines(m.range)
            let alone =
                m.display
                && text.substring(with: line).dropFirst(MathScan.quote(text, at: line.location).count)
                    .trimmingCharacters(in: .whitespacesAndNewlines).utf16.count == m.range.length
            if touches(alone ? line : m.range) { continue }
            if !m.display && text.substring(with: line).contains("|") && isTable(line, tree) { continue }
            let k = m.display ? 2 : 1
            let tex = MathScan.tex(text, .init(location: m.range.location + k, length: m.range.length - 2 * k))
            let key = MathPictures.Key(tex: tex, display: m.display, size: Settings.fontSize, dark: dark)
            guard let p = MathPictures.shared.picture(key) else { continue }
            let name = "math \(key.hashValue)"
            if alone {
                add(m.range, name + " block", wide: true) {
                    LiveBlock(name + " block", p.image, p.size, caption: nil, in: view)
                }
            } else {
                add(m.range, name) { LiveMath(name, p.display(m.display)) }
            }
        }
        for i in items {
            if case .image(let to, let alt) = i.kind, !i.table {
                let whole = i.alone ?? i.range
                if touches(lines(whole)) { continue }
                guard let u = address(to) else { continue }
                guard let p = LivePictures.shared.picture(u) else {
                    waiting.insert(integersIn: Range(whole)!)
                    continue
                }
                if i.alone != nil {
                    let c = text.substring(with: alt)
                    let key = "picture \(ObjectIdentifier(p).hashValue) \(c) \(dark)"
                    let isRight = sides(at: whole.location, text).last?.side == .right
                    add(whole, isRight ? key + " right" : key, wide: true) { [unowned self] in
                        let b = LiveBlock(key, p, p.size, caption: caption(c), in: view)
                        b.isRight = isRight
                        return b
                    }
                } else {
                    let key = "picture \(ObjectIdentifier(p).hashValue)"
                    add(i.range, key, wide: true) { LivePicture(key, p, in: view) }
                }
            }
        }
        for i in items where !i.table {
            switch i.kind {
            case .rule where !touches(lines(i.range)):
                add(i.range, "rule", wide: true) { LiveRule("rule", in: view) }
            case .fence(let open, let close, let language, let inside) where !touches(lines(i.range)):
                if language == "math", close != nil,
                    let p = MathPictures.shared.picture(
                        .init(tex: code(inside, in: text), display: true, size: size, dark: dark))
                {
                    let key = "math \(ObjectIdentifier(p.image).hashValue) block"
                    add(i.range, key, wide: true) { LiveBlock(key, p.image, p.size, caption: nil, in: view) }
                    continue
                }
                for h in [open, close].compactMap(\.self) { add(h, "hidden") { LiveMark("hidden") } }
            case .html where !touches(lines(i.range)):
                let around = sides(at: i.range.location, text)
                guard let page = read(i.range, text, in: around), !page.isComment else {
                    continue
                }
                let parts = html(page, at: i.range)
                if parts.all.isEmpty {
                    add(i.range, "hidden") { LiveMark("hidden") }
                } else {
                    let key =
                        "html \(around.last?.side.rawValue ?? 0) \(text.substring(with: i.range)) \(parts.key) \(dark) \(size)"
                    add(i.range, key, wide: true) { LiveHTML(key, parts.all, size: size, in: view) }
                }
            case .lineBreak where !touches(i.range):
                let rest = NSRange(location: i.range.upperBound, length: lines(i.range).upperBound - i.range.upperBound)
                let ends = !text.substring(with: rest).allSatisfy(\.isWhitespace)
                add(i.range, ends ? "break" : "hidden") { ends ? LiveBreak("break") : LiveMark("hidden") }
            case .picture(let p) where !touches(i.range):
                guard let u = address(p.source) else { continue }
                guard let image = LivePictures.shared.picture(u) else {
                    waiting.insert(integersIn: Range(i.range)!)
                    continue
                }
                let s = sized(p, image)
                let key = "picture \(ObjectIdentifier(image).hashValue) \(s)"
                add(i.range, key, wide: true) { LivePicture(key, image, size: s, in: view) }
            case .note(let label, let isText) where !touches(i.range):
                guard let n = notes.numbers[label] else { continue }
                if isText {
                    let key = "note \(n) \(size) text"
                    let room = placed.step
                    add(i.range, key) {
                        LiveText(key, "\(n).", Self.font(size), Theme.quote, room: room)
                    }
                } else {
                    let key = "note \(n) \(size)"
                    add(i.range, key) {
                        LiveText(key, "\(n)", Self.font((size * 0.75).rounded()), Theme.link, raise: size * 0.35)
                    }
                }
            default: break
            }
            var reach = i.range
            if case .heading = i.kind { reach = lines(i.range) }
            if !touches(reach) {
                let isKey = if case .key = i.kind { true } else { false }
                for h in i.hidden { add(h, isKey ? "gap" : "hidden") { isKey ? LiveGap("gap") : LiveMark("hidden") } }
            }
        }
        place(placed, items, maths.filter(\.display).map(\.range), r) { x, key, make in add(x, key, make) }
        apply(want, in: r)
        if recolours {
            recolours = false
            DispatchQueue.main.async { [weak self] in self?.editor.recolour() }
        }
        catchUp(r)
    }
    /// The first very long paragraph that reaches into a range and isn't up to date.
    private func longLine(in r: NSRange) -> NSRange? {
        for n in doc.lines.line(at: r.location)...doc.lines.line(at: max(r.location, r.upperBound - 1)) {
            let l = doc.lines.full(n)
            if l.length > Self.longLine, l.upperBound <= Self.limit, !fresh.ranges.contains(integersIn: Range(l)!) {
                return l
            }
        }
        return nil
    }
    /// Whether something out of sight still has to follow the last edit.
    var isBehind: Bool {
        isOn && doc.storage.length > 0
            && (doc.isParsing || fresh.version != doc.version
                || longLine(in: .init(location: 0, length: doc.storage.length)) != nil)
    }
    private var catching = 0
    /// An edit can change how a very long paragraph reads to its end. What is out of sight follows once nothing is typed.
    private func catchUp(_ r: NSRange) {
        guard let l = longLine(in: r) else { return }
        catching += 1
        let turn = catching
        let version = doc.version
        DispatchQueue.main.asyncAfter(deadline: .now() + (sweeping ? 0.01 : 0.3)) { [weak self] in
            guard let self, catching == turn, doc.version == version, fresh.version == version,
                let gap = IndexSet(integersIn: Range(l)!).subtracting(fresh.ranges).rangeView.first
            else { return }
            sweeping = true
            update(.init(location: gap.lowerBound, length: min(4000, gap.count)))
            sweeping = false
        }
    }
    private var sweeping = false
    /// Whether a line shows a picture or formula and no text.
    func isBlock(_ l: Int) -> Bool {
        let r = doc.lines.full(l)
        return isOn
            && view.layoutManager.attachments.getAttachmentsStartingIn(r).contains {
                $0.attachment is LiveBlock || $0.attachment is LiveTable || $0.attachment is LiveHTML
            }
    }
    private func isTable(_ l: NSRange, _ t: Syntax) -> Bool {
        t.node(at: l.location)?.isInside(["pipe_table"]) ?? false
    }
    private func apply(_ want: [(range: NSRange, key: String, make: () -> LiveMark)], in r: NSRange) {
        let all = view.layoutManager.attachments
        let here = all.getAttachmentsOverlapping(r)
        let folds = here.filter { !($0.attachment is LiveMark) }.map(\.range)
        var old: [NSRange: String] = [:]
        for a in here { if let m = a.attachment as? LiveMark { old[a.range] = m.key } }
        let new = want.filter { w in
            NSIntersectionRange(w.range, r).length > 0
                && !folds.contains { NSIntersectionRange($0, w.range).length > 0 }
        }
        let keep = Dictionary(new.map { ($0.range, $0.key) }) { a, _ in a }
        var changed = false
        for a in here
        where a.attachment is LiveMark && NSIntersectionRange(a.range, r).length > 0 && keep[a.range] != old[a.range] {
            all.remove(atOffset: a.range.location)
            changed = true
        }
        for w in new where old[w.range] != w.key {
            all.add(w.make(), for: w.range)
            view.layoutManager.invalidateLayoutForRange(w.range)
            changed = true
        }
        if changed { settle() }
    }
    private func settle() {
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        view.updateFrameIfNeeded()
        view.selectionManager.updateSelectionViews()
        view.needsDisplay = true
        editor.gutter.needsDisplay = true
    }

    // MARK: Styles
    static func headingScale(_ level: Int) -> CGFloat { [1.6, 1.4, 1.2, 1.1, 1, 1][max(0, min(5, level - 1))] }
    private static var fonts: [String: NSFont] = [:]
    /// Prose is in the system's own font. Code, formulas and the source of tables are monospaced, tables so that their columns line up.
    static func font(_ size: CGFloat, bold: Bool = false, italic: Bool = false, mono: Bool = false) -> NSFont {
        let k = "\(size) \(bold) \(italic) \(mono)"
        if let f = fonts[k] { return f }
        let weight: NSFont.Weight = bold ? .bold : .regular
        var f =
            mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        if italic {
            f =
                NSFont(
                    descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.italic)),
                    size: size) ?? f
        }
        fonts[k] = f
        return f
    }
    private func style(_ items: [Syntax.Live], _ maths: [MathRange], _ r: NSRange) {
        var size = [UInt8](repeating: 0, count: r.length)
        var flags = size  // 1 bold, 2 italic, 4 struck, 8 underlined, 16 monospaced, 32 raised, 64 lowered, 128 a key
        func each(_ x: NSRange, _ f: (Int) -> Void) {
            let x = NSIntersectionRange(x, r)
            for i in x.location..<x.upperBound { f(i - r.location) }
        }
        for i in items {
            switch i.kind {
            case .heading(let l):
                each(i.range) {
                    size[$0] = UInt8(l)
                    flags[$0] |= 1
                }
            case .strong: each(i.range) { flags[$0] |= 1 }
            case .emphasis: each(i.range) { flags[$0] |= 2 }
            case .strike: each(i.range) { flags[$0] |= 4 }
            case .code, .source: each(i.range) { flags[$0] |= 16 }
            case .underline: each(i.range) { flags[$0] |= 8 }
            case .key: each(i.range) { flags[$0] |= 16 }
            case .raised: each(i.range) { flags[$0] |= 32 }
            case .lowered: each(i.range) { flags[$0] |= 64 }
            case .link:
                if i.hidden.count == 2 {
                    each(.init(location: i.hidden[0].upperBound, length: i.hidden[1].location - i.hidden[0].upperBound))
                    { flags[$0] |= 8 }
                }
            default: break
            }
        }
        // The key itself, without its tags.
        for i in items where i.hidden.count == 2 {
            guard case .key = i.kind else { continue }
            let a = i.hidden[0].upperBound
            each(.init(location: a, length: i.hidden[1].location - a)) { flags[$0] |= 128 }
        }
        for m in maths { each(m.range) { flags[$0] = 16 } }
        changes = []
        var a = 0
        while a < r.length {
            var b = a + 1
            while b < r.length, size[b] == size[a], flags[b] == flags[a] { b += 1 }
            let x = NSRange(location: r.location + a, length: b - a)
            let f = flags[a]
            var s = size[a] == 0 ? Settings.fontSize : (Settings.fontSize * Self.headingScale(Int(size[a]))).rounded()
            let shift = f & 32 != 0 ? s * 0.35 : f & 64 != 0 ? -s * 0.15 : 0
            if shift != 0 { s = (s * 0.75).rounded() }
            set(.baselineOffset, shift == 0 ? nil : shift as NSNumber, x)
            set(.liveKey, f & 128 != 0 ? 1 : nil, x)
            set(.font, Self.font(s, bold: f & 1 != 0, italic: f & 2 != 0, mono: f & 16 != 0), x)
            set(.strikethroughStyle, f & 4 != 0 ? 1 : nil, x)
            set(.underlineStyle, f & 8 != 0 ? 1 : nil, x)
            a = b
        }
        write()
    }
    private func write() {
        guard !changes.isEmpty else { return }
        let s = doc.storage
        s.beginEditing()
        defer { s.endEditing() }
        for (k, v, r) in changes {
            if let v {
                s.addAttributes(k == .font ? [k: v, .askedFont: v] : [k: v], range: r)
            } else {
                s.removeAttribute(k, range: r)
            }
        }
    }
    private var changes: [(NSAttributedString.Key, NSObject?, NSRange)] = []
    /// Only touches what differs, because every change lays its line out again. Written once everything is read, because AppKit
    /// checks all attributes again on every read that follows a write.
    private func set(_ k: NSAttributedString.Key, _ v: NSObject?, _ r: NSRange) {
        var at = r.location
        let s = doc.storage
        while at < r.upperBound {
            var run = NSRange()
            var old =
                s.attribute(k, at: at, longestEffectiveRange: &run, in: .init(location: at, length: r.upperBound - at))
                as? NSObject
            if k == .font, old != v,
                let was = s.attribute(.askedFont, at: at, longestEffectiveRange: &run, in: run) as? NSObject
            {
                old = was
            }
            if old != v { changes.append((k, v, run)) }
            at = max(at + 1, run.upperBound)
        }
    }
    private func set(_ k: NSAttributedString.Key, _ v: Int?, _ r: NSRange) { set(k, v.map { $0 as NSNumber }, r) }

    // MARK: Lines
    /// Which quotes, lists and code each line is in, and how far that moves it.
    private struct Boxes {
        private(set) var by: [Int: [Syntax.LiveBox]] = [:]
        /// How much room the marker of a list gets, and the bar of a quote.
        let step = (Settings.fontSize * 1.55).rounded(), bar = Settings.fontSize + 3
        static let code: CGFloat = 10
        init(_ all: [Syntax.LiveBox], _ lines: LineIndex, in r: NSRange) {
            guard !all.isEmpty else { return }
            let seen = lines.line(at: r.location)...lines.line(at: max(r.location, r.upperBound - 1))
            for b in all where b.lines.overlaps(seen) {
                for l in b.lines.clamped(to: seen) { by[l, default: []].append(b) }
            }
        }
        func room(_ i: Syntax.LiveItem) -> CGFloat {
            let marks = i.task == nil ? i.ends.map { $0 + " " } : ["- [x] ", "- [ ] "]
            return ceil(marks.map(LiveMarkdown.wide).max().map { max($0, step) } ?? step)
        }
        /// Where the text of a line starts.
        func x(_ line: Int) -> CGFloat {
            by[line]?.reduce(0) { x, b in
                switch b.kind {
                case .quote: x + bar
                case .item(let i): x + room(i)
                case .code: x + Self.code
                }
            } ?? 0
        }
    }
    private static var widths: [String: CGFloat] = [:], widthsSize: CGFloat = 0
    fileprivate static func wide(_ s: String) -> CGFloat {
        if widthsSize != Settings.fontSize { (widths, widthsSize) = ([:], Settings.fontSize) }
        if let w = widths[s] { return w }
        let w = (s as NSString).size(withAttributes: [.font: font(Settings.fontSize)]).width
        widths[s] = w
        return w
    }
    private var counting: Timer?
    /// Finds the footnotes and addresses of a large document again once nothing is typed.
    private func recount() {
        counting?.invalidate()
        counting = .scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
            guard let self, isOn, let t = doc.tree else { return }
            let old = t.notes(doc.text)
            if t.notes(doc.text, exact: true).looksLike(old) { return }
            reread()
            refresh()
        }
    }
    private var recolours = false
    /// Moves lines to where they belong, and draws what stands before their text.
    private func place(
        _ placed: Boxes, _ items: [Syntax.Live], _ maths: [NSRange], _ r: NSRange,
        _ add: (NSRange, String, @escaping () -> LiveMark) -> Void
    ) {
        let text = doc.text
        let size = Settings.fontSize
        var starts: [Int: NSRange] = [:]
        /// Lines that start at the left whatever is around them: source, and what already fills the width.
        var fixed = IndexSet()
        func fix(_ x: NSRange) {
            fixed.insert(
                integersIn: doc.lines.line(at: x.location)...doc.lines.line(at: max(x.location, x.upperBound - 1)))
        }
        maths.forEach(fix)
        /// Parts of lines with another colour than the rest.
        var parts: [(NSRange, LiveTone)] = []
        for i in items {
            switch i.kind {
            case .note(let l, isText: true) where doc.tree?.notes(text).numbers[l] != nil:
                starts[doc.lines.line(at: i.range.location)] = i.range
            case .definition, .comment: parts.append((i.range, .dim))
            case .table where touches(lines(i.range)): fix(i.range)
            case .html:
                fix(i.range)
                if read(i.range, text)?.isComment ?? false { parts.append((i.range, .dim)) }
            default: break
            }
        }
        changes = []
        var tones: [(NSRange, LiveTone?)] = []
        let last = doc.lines.line(at: max(r.location, r.upperBound - 1))
        for line in doc.lines.line(at: r.location)...last {
            let full = doc.lines.full(line)
            let part = NSIntersectionRange(full, r)
            guard part.length > 0 else { continue }
            let boxes = placed.by[line] ?? []
            let note = starts[line]
            guard !boxes.isEmpty || note != nil else {
                let side = fixed.contains(line) ? .natural : sides(at: full.location, text).last?.side
                let leading: CGFloat = side == .center ? 0.5 : side == .right ? 1 : 0
                set(
                    .lineIndent,
                    leading == 0
                        ? nil
                        : LineIndent(0, prefix: 0, trailing: 0, leading: leading, column: LiveBlock.widest), part)
                set(.liveDecor, nil as NSObject?, part)
                tones.append((part, nil))
                continue
            }
            let stop = doc.lines.content(line, in: text).upperBound
            let isHere = touches(.init(location: full.location, length: stop - full.location))
            var at = full.location
            var x: CGFloat = 0
            var bars: [LiveDecor.Bar] = []
            var code: CGFloat?
            var tone: LiveTone?
            var isTop = false
            var isBottom = false
            func blank(_ most: Int) -> Int {
                var n = at
                while n < stop, n - at < most, [9, 32].contains(text.character(at: n)) { n += 1 }
                return n
            }
            for b in boxes {
                switch b.kind {
                case .quote(let callout):
                    bars.append(.init(x: x, colour: callout?.look.colour ?? Theme.quoteBar))
                    tone = callout == nil ? .quote : nil
                    x += placed.bar
                    let n = blank(3)
                    if n < stop, text.character(at: n) == 62 {
                        let to = n + 1 < stop && text.character(at: n + 1) == 32 ? n + 2 : n + 1
                        if !isHere { add(.init(location: at, length: to - at), "hidden") { LiveMark("hidden") } }
                        at = to
                    }
                    guard let callout, doc.lines.line(at: callout.mark.location) == line else { continue }
                    if let title = callout.title { parts.append((title, callout.look.tone)) }
                    if isHere { continue }
                    if callout.title == nil {
                        let key = "alert \(callout.name) \(size)"
                        add(callout.mark, key) {
                            LiveText(key, callout.name.capitalized, Self.font(size, bold: true), callout.look.colour)
                        }
                    } else {
                        add(callout.mark, "hidden") { LiveMark("hidden") }
                    }
                case .item(let i):
                    let room = placed.room(i)
                    x += room
                    guard line == b.lines.lowerBound else {
                        var n = at
                        while n < stop, n - full.location < i.column, [9, 32].contains(text.character(at: n)) { n += 1 }
                        at = n
                        continue
                    }
                    if (i.task != nil || !i.isOrdered) && !touches(i.marker) {
                        let shape: LiveBullet.Shape =
                            i.task.map { .box([88, 120].contains(text.character(at: $0.location + 1))) }
                            ?? .bullet(i.depth)
                        let colour = tone?.colour ?? Theme.plain
                        let key = "bullet \(shape) \(size) \(room) \(tone != nil)"
                        add(i.marker, key) { LiveBullet(key, shape, size: size, room: room, colour) }
                    }
                    at = max(at, i.marker.upperBound)
                case .code:
                    code = x
                    x += Boxes.code
                    isTop = line == b.lines.lowerBound
                    isBottom = line == b.lines.upperBound
                }
            }
            if let note, note.location >= at {
                x += placed.step
                at = note.upperBound
            }
            set(
                .lineIndent, LineIndent(x, prefix: at - full.location, trailing: code == nil ? 0 : Boxes.code),
                part)
            set(.liveDecor, LiveDecor(bars: bars, code: code, isTop: isTop, isBottom: isBottom), part)
            tones.append((part, tone))
        }
        // Later ones win, piece by piece.
        for (d, tone) in parts {
            let d = NSIntersectionRange(d, r)
            guard d.length > 0 else { continue }
            tones = tones.flatMap { t -> [(NSRange, LiveTone?)] in
                let both = NSIntersectionRange(t.0, d)
                guard both.length > 0 else { return [t] }
                return [
                    (NSRange(location: t.0.location, length: both.location - t.0.location), t.1), (both, tone),
                    (NSRange(location: both.upperBound, length: t.0.upperBound - both.upperBound), t.1),
                ].filter { $0.0.length > 0 }
            }
        }
        let s = doc.storage
        for (x, tone) in tones {
            s.enumerateAttribute(.liveTone, in: x) { old, run, _ in
                let old = old as? LiveTone
                guard old !== tone else { return }
                changes.append((.liveTone, tone, run))
                // The colours it hid are found again.
                if old?.isForAll ?? false { recolours = true }
                s.enumerateAttribute(.foregroundColor, in: run) { c, run, _ in
                    let c = c as? NSColor
                    let isPlain = c === Theme.plain || c == nil || c === old?.colour
                    guard isPlain || tone?.isForAll ?? false else { return }
                    changes.append((.foregroundColor, tone?.colour ?? Theme.plain, run))
                }
            }
        }
        write()
    }
    /// Lets go of everything that only live Markdown shows.
    func clear() {
        let s = doc.storage
        let all = NSRange(location: 0, length: s.length)
        s.beginEditing()
        for k in [
            .underlineStyle, .strikethroughStyle, .baselineOffset, .lineIndent, .liveDecor, .liveTone, .liveKey,
        ] as [NSAttributedString.Key] { s.removeAttribute(k, range: all) }
        s.endEditing()
    }

    // MARK: HTML
    /// The details that were folded, by where their tags start.
    private var closed: Set<Int> = []
    private var bodies: (version: Int, closed: Set<Int>, all: [(head: NSRange, body: NSRange)]) = (-1, [], [])
    /// What is folded: the HTML that starts it, and everything from there to the end of the details.
    private func folded(_ text: NSString) -> [(head: NSRange, body: NSRange)] {
        guard !closed.isEmpty, let root = doc.tree?.root else { return [] }
        if bodies.version == doc.version, bodies.closed == closed { return bodies.all }
        var blocks: [NSRange] = []
        func find(_ n: TSNode) {
            if n.type == "html_block", let r = whole(n.range, text) { blocks.append(r) }
            if ["document", "section", "block_quote", "list", "list_item"].contains(n.type) {
                n.namedChildren.forEach(find)
            }
        }
        find(root)
        var out: [(NSRange, NSRange)] = []
        for (k, b) in blocks.enumerated() {
            let head = b
            guard let page = read(head, text), page.open.contains(where: { closed.contains(head.location + $0) })
            else { continue }
            var depth = page.open.count
            for c in blocks[(k + 1)...] {
                guard let p = read(c, text) else { continue }
                depth += p.open.count - p.ends
                if depth <= 0 {
                    out.append((head, .init(location: head.upperBound, length: c.upperBound - head.upperBound)))
                    break
                }
            }
        }
        // Of those inside each other only the outermost counts.
        out = out.filter { f in !out.contains { $0.1.location < f.0.location && f.0.location < $0.1.upperBound } }
        bodies = (doc.version, closed, out)
        return out
    }
    private var tables: (version: Int, all: [SplitTable]) = (-1, [])
    /// The HTML tables with blank lines that can be drawn.
    private func splits(_ text: NSString) -> [SplitTable] {
        if tables.version != doc.version {
            tables = (
                doc.version,
                SplitTable.all(in: text, doc.tree?.root).filter {
                    HTMLPage.read(text.substring(with: $0.range), masked: $0.masked) != nil
                }
            )
        }
        return tables.all
    }
    /// The HTML that starts with a block: the block, or the table that goes on after it. Nil when it is further inside one.
    private func whole(_ r: NSRange, _ text: NSString) -> NSRange? {
        let r = text.tight(r)
        guard let s = splits(text).first(where: { NSLocationInRange(r.location, $0.range) }) else { return r }
        return s.range.location == r.location ? s.range : nil
    }
    private func read(_ r: NSRange, _ text: NSString, in sides: [HTMLSide] = []) -> HTMLPage? {
        HTMLPage.read(text.substring(with: r), masked: splits(text).first { $0.range == r }?.masked, in: sides)
    }
    /// Code without what its block's quote or list puts before each line.
    private func code(_ r: NSRange, in text: NSString) -> String {
        text.substring(with: r).split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.replacing(#/^\s*(?:>\s?)+/#, with: "")
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func sized(_ p: HTMLPage.Picture, _ i: NSImage) -> NSSize {
        let room = min(LiveBlock.widest, LiveMark.room(view, 0))
        func length(_ s: String?) -> CGFloat? {
            guard let s, let n = Double(s.prefix { $0.isNumber || $0 == "." }), n > 0 else { return nil }
            return s.hasSuffix("%") ? room * n / 100 : n
        }
        let n = i.size
        let w = length(p.width)
        let h = length(p.height)
        var s = NSSize(
            width: w ?? h.map { $0 * n.width / n.height } ?? n.width,
            height: h ?? w.map { $0 * n.height / n.width } ?? n.height)
        if s.width > room { s = .init(width: room, height: s.height * room / s.width) }
        return s
    }
    private static var sources: [String: NSAttributedString] = [:]
    static func forgetSources() { sources = [:] }
    /// HTML that isn't drawn, in the colours it has in the editor.
    private static func source(_ s: String, _ size: CGFloat, _ language: String = "html") -> NSAttributedString {
        let key = "\(size) \(language) \(s)"
        if let a = sources[key] { return a }
        let out = NSMutableAttributedString(
            string: s, attributes: [.font: font(size, mono: true), .foregroundColor: Theme.plain])
        if let x = Language.named(language).flatMap(Syntax.init), s.utf16.count < 100_000 {
            // A closing tag only has colours after the one it closes.
            let start = s.firstMatch(of: #/^\s*<\/([\w:-]+)/#).map { "<\($0.1)>" } ?? ""
            let t = (start + s) as NSString
            let own = NSRange(location: start.utf16.count, length: s.utf16.count)
            x.parse(t)
            for (r, c) in x.colours(in: .init(location: 0, length: t.length), of: t, lines: LineIndex(t)) {
                let r = NSIntersectionRange(r, own)
                guard r.length > 0 else { continue }
                out.addAttribute(
                    .foregroundColor, value: c, range: .init(location: r.location - own.location, length: r.length))
            }
        }
        if sources.count > 500 { sources = [:] }
        sources[key] = out
        return out
    }
    private var turns: (version: Int, all: [(at: Int, sides: [HTMLSide])]) = (-1, [])
    /// The tags around a place that began in HTML above it and decide which side it is on.
    private func sides(at o: Int, _ text: NSString) -> [HTMLSide] {
        if turns.version != doc.version { turns = (doc.version, findTurns(text)) }
        let a = turns.all.firstSorted { $0.at > o }
        return a == 0 ? [] : turns.all[a - 1].sides
    }
    /// Every place where that changes.
    private func findTurns(_ text: NSString) -> [(at: Int, sides: [HTMLSide])] {
        guard let root = doc.tree?.root else { return [] }
        // Most documents have few or none, which has to be found out for every letter that is typed.
        let hits = text.places(of: ["lign", "LIGN", "<center", "<CENTER"])
        if hits.isEmpty { return [] }
        func hit(from o: Int) -> Int? {
            let a = hits.firstSorted { $0 >= o }
            return a < hits.count ? hits[a] : nil
        }
        var out: [(Int, [HTMLSide])] = []
        var now: [HTMLSide] = []
        func turn(_ at: Int, _ new: [HTMLSide]) {
            // Tags that move nothing don't matter by themselves.
            let new = new.contains { [.center, .right].contains($0.side) } ? new : []
            if new != now { out.append((at, new)) }
            now = new
        }
        func walk(_ n: TSNode) {
            let all = n.range
            var at = all.location
            // Where nothing is moved, it goes straight to the next tag that could.
            while at < all.upperBound {
                if now.isEmpty {
                    guard let h = hit(from: at), h < all.upperBound else { return }
                    at = h
                }
                let start = at
                var isDone = true
                n.eachNamedChild(from: start) { k, r in
                    guard r.upperBound > start else { return true }
                    if now.isEmpty, hit(from: max(start, r.location)).map({ $0 >= r.upperBound }) ?? true {
                        at = r.upperBound
                        isDone = false
                        return false
                    }
                    switch k.type {
                    case "html_block":
                        if let r = whole(r, text), let p = read(r, text, in: now) { turn(r.upperBound, p.sides) }
                    case "section": walk(k)
                    case "block_quote", "list", "list_item":
                        // What begins in here ends in here.
                        let was = now
                        walk(k)
                        turn(r.upperBound, was)
                    default: break
                    }
                    return true
                }
                if isDone { return }
            }
        }
        walk(root)
        return out
    }
    private static func align(_ s: NSMutableAttributedString, _ side: NSTextAlignment) {
        s.enumerateAttribute(.paragraphStyle, in: .init(location: 0, length: s.length)) { p, r, _ in
            let p = (p as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? .init()
            p.alignment = side
            s.addAttribute(.paragraphStyle, value: p, range: r)
        }
    }
    /// A picture for a cell. Nil while it is loading, after which the text at `r` is drawn again.
    private func cellPicture(_ p: HTMLPage.Picture, _ r: NSRange, _ key: inout String) -> NSTextAttachment? {
        guard let u = address(p.source) else { return nil }
        guard let i = LivePictures.shared.picture(u) else {
            waiting.insert(integersIn: Range(r)!)
            return nil
        }
        let a = LiveCellPicture(i, .init(origin: .init(x: 0, y: -3), size: sized(p, i)))
        key += " \(ObjectIdentifier(i).hashValue) \(a.bounds.size)"
        return a
    }
    /// The Markdown in a cell of an HTML table.
    private func markdown(
        _ blocks: [SplitTable.Block], _ size: CGFloat, bold: Bool, isFirst: Bool, _ whole: NSRange,
        _ key: inout String
    ) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let text = doc.text
        let step = (size * 1.55).rounded()
        for (n, b) in blocks.enumerated() {
            var s = text.substring(with: b.range)
            // What a quote or list puts before each line isn't part of it.
            if b.lists + b.quotes > 0 {
                let indent = b.range.location - doc.lines.start(doc.lines.line(at: b.range.location))
                s = s.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { i, l in
                    guard i > 0 else { return String(l) }
                    var l = b.quotes > 0 ? l.replacing(#/^\s*(?:>\s?)+/#, with: "")[...] : l
                    if b.quotes == 0 {
                        var k = 0
                        while k < indent, l.first?.isWhitespace ?? false {
                            l = l.dropFirst()
                            k += 1
                        }
                    }
                    return String(l)
                }.joined(separator: "\n")
            }
            let t: NSMutableAttributedString
            switch b.kind {
            case .text, .heading:
                // A line only ends where Markdown says so.
                s = s.replacing(#/(?: {2,}|\\)\n[ \t]*/#, with: "\u{2028}").replacing(#/[ \t]*\n[ \t]*/#, with: " ")
                s = linked(s)
                key += s
                if case .heading(let l) = b.kind {
                    t = inline(s, (size * Self.headingScale(l)).rounded(), bold: true, in: whole, &key)
                } else {
                    t = inline(s, size, bold: bold, in: whole, &key)
                }
            case .code(let language): t = .init(attributedString: Self.source(s, size, language))
            case .source: t = .init(attributedString: Self.source(s, size))
            case .rule:
                t = .init(string: "———", attributes: [.font: Self.font(size), .foregroundColor: Theme.quoteBar])
            }
            if b.quotes > 0 {
                t.enumerateAttribute(.foregroundColor, in: .init(location: 0, length: t.length)) { c, r, _ in
                    if c as? NSColor === Theme.plain { t.addAttribute(.foregroundColor, value: Theme.quote, range: r) }
                }
            }
            let x = step * CGFloat(b.lists) + (size + 3) * CGFloat(b.quotes)
            let p = NSMutableParagraphStyle()
            p.firstLineHeadIndent = x
            p.headIndent = x
            if !b.isTight, n > 0 || !isFirst { p.paragraphSpacingBefore = (size * 0.6).rounded() }
            if let m = b.marker {
                p.firstLineHeadIndent = x - step
                p.tabStops = [.init(textAlignment: .natural, location: x)]
                let start = NSMutableAttributedString()
                switch m {
                case .shape(let shape):
                    let mark = LiveBullet("", shape, size: size, room: step, b.quotes > 0 ? Theme.quote : Theme.plain)
                    let a = NSTextAttachment()
                    // A box reaches a little below the line the letters stand on.
                    let below = (size * 0.3).rounded(.up)
                    a.image = NSImage(size: .init(width: step, height: size + below), flipped: true) { r in
                        let r = NSRect(x: r.minX, y: r.minY, width: r.width, height: size)
                        if let c = NSGraphicsContext.current?.cgContext { mark.draw(in: c, rect: r) }
                        return true
                    }
                    a.bounds = .init(x: 0, y: -below, width: step, height: size + below)
                    start.append(.init(attachment: a))
                case .number(let n):
                    start.append(
                        .init(string: n + "\t", attributes: [.font: Self.font(size), .foregroundColor: Theme.plain]))
                }
                t.insert(start, at: 0)
            }
            if n < blocks.count - 1 { t.append(.init(string: "\n", attributes: [.font: Self.font(size)])) }
            // The lines of code are paragraphs, but there is no gap between them.
            let first = (t.string as NSString).paragraphRange(for: .init(location: 0, length: 0))
            let rest = p.mutableCopy() as! NSMutableParagraphStyle
            rest.paragraphSpacingBefore = 0
            rest.firstLineHeadIndent = x
            t.addAttribute(.paragraphStyle, value: rest, range: .init(location: 0, length: t.length))
            t.addAttribute(.paragraphStyle, value: p, range: first)
            out.append(t)
        }
        return out
    }
    /// Markdown whose reference links have their addresses in them.
    private func linked(_ s: String) -> String {
        guard s.contains("["), let all = doc.tree?.notes(doc.text).addresses, !all.isEmpty else { return s }
        return s.replacing(#/\[([^\[\]]+)\](?:\[([^\[\]]*)\])?(?![\(\[:])/#) { m in
            let name = m.2.flatMap { $0.isEmpty ? nil : $0 } ?? m.1
            return all[LiveNotes.label(String(name))].map { "[\(m.1)](<\($0)>)" } ?? String(m.0)
        }
    }
    private func html(_ page: HTMLPage, at r: NSRange) -> (all: [LiveHTML.Part], key: String) {
        let size = Settings.fontSize
        let parts = splits(doc.text).first { $0.range == r }?.parts ?? [:]
        var key = ""
        func words(_ pieces: [HTMLPage.Piece], _ size: CGFloat, bold: Bool = false, _ side: NSTextAlignment)
            -> NSMutableAttributedString
        {
            let out = NSMutableAttributedString()
            var needsBreak = false
            for p in pieces {
                if needsBreak { out.append(.init(string: "\n", attributes: HTMLStyle().attributes(size))) }
                needsBreak = false
                switch p {
                case .text(let s, let k): out.append(.init(string: s, attributes: k.attributes(size, bold: bold)))
                case .lineBreak: out.append(.init(string: "\n", attributes: HTMLStyle().attributes(size)))
                case .source(let s): out.append(Self.source(s, size))
                case .markdown(let o):
                    guard let all = parts[r.location + o] else { continue }
                    while out.string.hasSuffix(" ") {
                        out.deleteCharacters(in: .init(location: out.length - 1, length: 1))
                    }
                    if out.length > 0, !out.string.hasSuffix("\n") { out.append(.init(string: "\n")) }
                    out.append(markdown(all, size, bold: bold, isFirst: out.length == 0, r, &key))
                    needsBreak = true
                case .picture(let p, let k):
                    if let a = cellPicture(p, r, &key) {
                        let s = NSMutableAttributedString(attachment: a)
                        s.addAttributes(k.attributes(size), range: .init(location: 0, length: s.length))
                        s.removeAttribute(.underlineStyle, range: .init(location: 0, length: s.length))
                        out.append(s)
                        continue
                    }
                    var a = k.attributes(size)
                    a[.foregroundColor] = Theme.quote
                    out.append(.init(string: p.alt, attributes: a))
                }
            }
            Self.align(out, side)
            return out
        }
        var all: [LiveHTML.Part] = []
        for b in page.blocks where !b.inside.contains(where: { closed.contains(r.location + $0) }) {
            switch b.kind {
            case .rule: all.append(.rule)
            case .text(let level):
                let t = words(
                    b.pieces, level == 0 ? size : (size * Self.headingScale(level)).rounded(), bold: level > 0, b.side)
                if t.length > 0 { all.append(.text(t, isCentred: b.side == .center || b.side == .right)) }
            case .summary(let at):
                let isOpen = !closed.contains(r.location + at)
                key += " \(isOpen)"
                all.append(.summary(words(b.pieces, size, .natural), at, isOpen: isOpen))
            case .table(let rows):
                let cells = HTMLPage.grid(rows) { x in
                    words(x.pieces, size, bold: x.isHead, x.isHead && x.side == .natural ? .center : x.side)
                }
                all.append(
                    .table(
                        LiveTable(
                            "table",
                            cells.map { row in
                                row.map { x in
                                    .init(
                                        text: x.cell ?? .init(), start: 0,
                                        merged: x.across * x.down == 1 ? nil : (x.row, x.column, x.across, x.down))
                                }
                            }, in: view), b.side))
            }
        }
        return (all, key)
    }

    // MARK: Clicks
    private func mark(at p: NSPoint) -> (mark: LiveMark, range: NSRange, at: NSPoint)? {
        guard isOn, let l = view.layoutManager.textLineForPosition(p.y) else { return nil }
        for a in view.layoutManager.attachments.getAttachmentsStartingIn(l.range) {
            guard let m = a.attachment as? LiveMark, m.width > 0,
                let q = view.layoutManager.rectForOffset(a.range.location), p.x >= q.minX - 2, p.x <= q.minX + m.width
            else { continue }
            if m is LiveHTML || p.y >= q.minY && p.y <= q.maxY {
                return (m, a.range, .init(x: p.x - q.minX, y: p.y - l.textY))
            }
        }
        return nil
    }
    /// Ticks a box or folds details. False when neither is there.
    func click(at p: NSPoint) -> Bool {
        guard let m = mark(at: p) else { return false }
        if let b = m.mark as? LiveBullet, case .box(let on) = b.shape, b.isBox(at: m.at) {
            let i = doc.text.range(of: "[", options: [], range: m.range).location
            guard i != NSNotFound, view.isEditable else { return false }
            view.apply(
                [(.init(location: i + 1, length: 1), on ? " " : "x")],
                selections: view.selectionManager.textSelections.map { ($0.range, $0.pivot) })
            return true
        }
        if let h = m.mark as? LiveHTML, let s = h.summary(at: m.at) {
            let at = m.range.location + s
            if closed.remove(at) == nil { closed.insert(at) }
            let text = doc.text
            let all = folded(text) + bodiesOpen(m.range, text)
            // The cursor would be lost inside.
            if closed.contains(at), let f = all.first(where: { $0.head == m.range }),
                cursors.contains(where: { $0.location > f.body.location && $0.location < f.body.upperBound })
            {
                view.selectionManager.setSelectedRange(.init(location: f.body.upperBound, length: 0))
            }
            update(all.reduce(m.range) { $1.head == m.range ? $0.union($1.body) : $0 })
            return true
        }
        return false
    }
    /// Where details that were just opened reach to.
    private func bodiesOpen(_ head: NSRange, _ text: NSString) -> [(head: NSRange, body: NSRange)] {
        view.layoutManager.attachments.getAttachmentsStartingIn(
            .init(location: head.upperBound, length: min(1, text.length - head.upperBound))
        ).filter { ($0.attachment as? LiveMark)?.key == "folded" }.map { (head, $0.range) }
    }
    /// Shows what is folded around a place, before the cursor goes there.
    func unfold(_ o: Int) {
        guard let f = folded(doc.text).first(where: { $0.body.location < o && o < $0.body.upperBound }) else { return }
        read(f.head, doc.text)?.open.forEach { closed.remove(f.head.location + $0) }
        update(f.head.union(f.body))
    }
    /// The other end of the footnote at a place: its text, or where it is mentioned.
    func note(at o: Int) -> Int? {
        guard isWanted, let t = doc.tree else { return nil }
        let notes = t.notes(doc.text, exact: true)
        guard !notes.texts.isEmpty else { return nil }
        for i in t.live(in: doc.lines.full(doc.lines.line(at: min(o, doc.storage.length))), doc.text, doc.lines).items {
            if case .note(let l, let isText) = i.kind, o >= i.range.location, o < i.range.upperBound {
                return isText ? notes.mentions[l] : notes.texts[l]
            }
        }
        return nil
    }

    /// Where a link like `#some-title` goes, with headings named as on GitHub, or one like `#^some-name`.
    func target(_ link: String) -> Int? {
        guard link.hasPrefix("#"), let t = doc.tree else { return nil }
        let name = String(link.dropFirst()).removingPercentEncoding?.lowercased() ?? ""
        if name.hasPrefix("^") { return t.block(named: String(name.dropFirst()), doc.text) }
        var seen: [String: Int] = [:]
        for s in t.symbols(in: doc.text) {
            var n = s.name.lowercased().replacing(#/\]\([^)]*\)/#, with: "")
            n.removeAll { !($0.isLetter || $0.isNumber || " -_".contains($0)) }
            n = n.replacing(" ", with: "-")
            let k = seen[n, default: 0]
            seen[n] = k + 1
            if (k == 0 ? n : "\(n)-\(k)") == name { return s.nameRange.location }
        }
        return nil
    }

    // MARK: Pictures
    private var owner: ProjectWindow? { editor.window?.delegate as? ProjectWindow }
    private func address(_ s: String) -> URL? {
        if let u = URL(string: s), let scheme = u.scheme?.lowercased() {
            return ["http", "https"].contains(scheme) && owner?.intelligence?.trusted == true
                ? URL(string: "https" + s.dropFirst(scheme.count)) : nil
        }
        let p = s.removingPercentEncoding ?? s
        guard !p.isEmpty, let base = doc.url?.deletingLastPathComponent() ?? owner?.root else { return nil }
        return
            (p.hasPrefix("/") && owner?.root != nil
            ? owner!.root!.appending(path: String(p.dropFirst())) : URL(filePath: p, relativeTo: base))
            .standardizedFileURL
    }
    private func captionMath(_ s: String, _ size: CGFloat) -> [(MathRange, MathPictures.Key)] {
        let t = s as NSString
        return MathScan.ranges(t, latex: false).filter { !$0.display && $0.range.upperBound < t.length }.map {
            ($0, .init(tex: t.substring(with: $0.range), display: false, size: size, dark: dark))
        }
    }
    private func caption(_ s: String) -> NSAttributedString? {
        guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let out = inline(s, Settings.fontSize - 1)
        let c = NSMutableParagraphStyle()
        c.alignment = .center
        let all = NSRange(location: 0, length: out.length)
        out.addAttribute(.paragraphStyle, value: c, range: all)
        out.enumerateAttribute(.liveLink, in: all) { to, r, _ in
            if to == nil { out.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r) }
        }
        return out
    }
    /// Markdown without blocks, as it reads: a caption or a cell of a table.
    private func inline(_ s: String, _ size: CGFloat, bold: Bool = false) -> NSMutableAttributedString {
        var unused = ""
        return inline(s, size, bold: bold, in: nil, &unused)
    }
    /// With pictures as well, when it is known which text to draw again once they are loaded.
    private func inline(_ s: String, _ size: CGFloat, bold: Bool = false, in whole: NSRange?, _ key: inout String)
        -> NSMutableAttributedString
    {
        let t = s as NSString
        let out = NSMutableAttributedString()
        var at = 0
        var tags = HTMLStyle()
        func words(_ x: String) {
            guard
                let a = try? AttributedString(
                    markdown: x, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            else {
                out.append(
                    .init(
                        string: x, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: Theme.plain]))
                return
            }
            for run in a.runs {
                let i = run.inlinePresentationIntent ?? []
                func picture(_ p: HTMLPage.Picture) -> Bool {
                    guard let whole, let a = cellPicture(p, whole, &key) else { return false }
                    let s = NSMutableAttributedString(attachment: a)
                    if let l = run.link {
                        s.addAttribute(.liveLink, value: l.relativeString, range: .init(location: 0, length: s.length))
                    }
                    out.append(s)
                    return true
                }
                if let u = run.imageURL,
                    picture(.init(source: u.relativeString, alt: "", width: nil, height: nil))
                {
                    continue
                }
                if i.contains(.inlineHTML), let g = HTMLTag(String(a[run.range].characters)) {
                    if g.name == "br" {
                        out.append(.init(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: size)]))
                        continue
                    }
                    if tags.take(g) { continue }
                    if let p = HTMLPage.Picture(g), picture(p) { continue }
                }
                var f =
                    i.contains(.code)
                    ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular)
                    : NSFont.systemFont(
                        ofSize: size, weight: bold || i.contains(.stronglyEmphasized) ? .semibold : .regular)
                if i.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                var all: [NSAttributedString.Key: Any] = [
                    .font: f, .strikethroughStyle: i.contains(.strikethrough) ? 1 : 0, .foregroundColor: Theme.plain,
                ]
                if let l = run.link {
                    all[.liveLink] = l.relativeString
                    all[.foregroundColor] = Theme.link
                    all[.underlineStyle] = 1
                }
                if !tags.isEmpty {
                    all.merge(
                        tags.attributes(
                            size, bold: bold || i.contains(.stronglyEmphasized), italic: i.contains(.emphasized),
                            mono: i.contains(.code))
                    ) { $1 }
                }
                out.append(.init(string: String(a[run.range].characters), attributes: all))
            }
        }
        for (m, k) in captionMath(s, size) {
            words(t.substring(with: .init(location: at, length: m.range.location - 1 - at)))
            at = m.range.upperBound + 1
            if let p = MathPictures.shared.picture(k) {
                let a = NSTextAttachment()
                a.image = p.image
                a.bounds = .init(x: 0, y: p.baseline - p.size.height, width: p.size.width, height: p.size.height)
                out.append(.init(attachment: a))
            } else {
                out.append(
                    .init(
                        string: "$" + k.tex + "$",
                        attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: Theme.plain]))
            }
        }
        words(t.substring(from: at))
        return out
    }
    /// The drawn table at a point of the text, with where the point is in it.
    private func table(at p: NSPoint) -> (mark: LiveTable, start: Int, at: NSPoint)? {
        guard isOn, let l = view.layoutManager.textLineForPosition(p.y) else { return nil }
        for a in view.layoutManager.attachments.getAttachmentsStartingIn(l.range) {
            if let t = a.attachment as? LiveTable, let q = view.layoutManager.rectForOffset(a.range.location) {
                return (t, a.range.location, .init(x: p.x - q.minX, y: p.y - l.textY))
            }
        }
        return nil
    }
    /// Where the source of the clicked cell starts.
    func cell(at p: NSPoint) -> Int? {
        table(at: p).flatMap { t in t.mark.cell(at: t.at).map { t.start + t.mark.cells[$0.row][$0.column].start } }
    }
    func drawnLink(at p: NSPoint) -> String? {
        if let t = table(at: p) { return t.mark.link(at: t.at) }
        guard let m = mark(at: p) else { return nil }
        return (m.mark as? LiveHTML)?.link(at: m.at) ?? (m.mark as? LiveBlock)?.link(at: m.at)
    }
    /// The address of the link at a position.
    func link(at o: Int) -> (range: NSRange, to: String)? {
        guard editor.isMarkdown, let t = doc.tree else { return nil }
        let l = doc.lines.full(doc.lines.line(at: min(o, doc.storage.length)))
        for i in t.live(in: l, doc.text, doc.lines).items {
            if case .link(let to) = i.kind, o >= i.range.location, o < i.range.upperBound {
                return (
                    .init(location: i.hidden[0].upperBound, length: i.hidden[1].location - i.hidden[0].upperBound), to
                )
            }
        }
        return nil
    }
}
extension MathPictures.Picture {
    /// Display math between words has no baseline of its own, so it is centred on theirs.
    fileprivate func display(_ on: Bool) -> Self {
        var p = self
        if on || baseline == 0 { p.baseline = size.height / 2 + 4 }
        return p
    }
}
