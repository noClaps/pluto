import AppKit
import CodeEditTextView
import TreeSitter

/// Pictures of formulas for the editor, drawn many at a time by the helper in `Formulas` and kept.
final class MathPictures {
    struct Key: Hashable { var tex: String, display: Bool, size: CGFloat, dark: Bool }
    struct Picture { var image: NSImage, size: NSSize, baseline: CGFloat }
    private struct Drawn: Decodable { var png: Data, width: Double, height: Double, baseline: Double }
    static let shared = MathPictures(), changed = Notification.Name("PlutoMathPictures")
    private var waiting: [Key] = [], asked: [Key] = [], done: [Key: Picture?] = [:], failures = 0
    private var helper: Process?, input: FileHandle?, starting = false
    private let queue = DispatchQueue(label: "formulas", qos: .userInitiated)
    static let program: URL? = [
        Bundle.main.bundleURL.appending(path: "Contents/Helpers/Formulas"),
        Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "Formulas"),
        Bundle(for: MathPictures.self).bundleURL.deletingLastPathComponent().appending(path: "Formulas"),
    ]
    .compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    /// Starts the helper, which takes a moment, so that it is ready for the first formula.
    func warmUp() {
        guard helper == nil, !starting, failures < 3, let program = Self.program else { return }
        starting = true
        queue.async { [self] in
            let p = Process()
            let into = Pipe()
            let out = Pipe()
            p.executableURL = program
            p.arguments = [Resources.root.appending(path: "katex").path]
            p.standardInput = into
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            // Writing to a helper that is gone must not end Pluto.
            _ = fcntl(into.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            let ok = (try? p.run()) != nil
            DispatchQueue.main.async { [self] in
                starting = false
                guard ok else {
                    ended()
                    return
                }
                helper = p
                input = into.fileHandleForWriting
                next()
            }
            guard ok else { return }
            Thread.detachNewThread {
                var rest = Data()
                while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
                    rest.append(d)
                    while let n = rest.firstIndex(of: 10) {
                        let all = (try? JSONDecoder().decode([Drawn?].self, from: rest[rest.startIndex..<n]))?.map {
                            $0.flatMap { d in
                                NSBitmapImageRep(data: d.png).map { r in
                                    let s = NSSize(width: d.width, height: d.height)
                                    let i = NSImage(size: s)
                                    r.size = s
                                    i.addRepresentation(r)
                                    return Picture(image: i, size: s, baseline: d.baseline)
                                }
                            }
                        }
                        rest = Data(rest[(n + 1)...])
                        DispatchQueue.main.async { self.answered(all ?? []) }
                    }
                }
                DispatchQueue.main.async { if self.helper === p { self.ended() } }
            }
        }
    }
    var helperForTests: Process? { helper }
    /// The helper is gone. Another one gets the same formulas, but not for ever.
    private func ended() {
        helper = nil
        input = nil
        failures += 1
        asked = []
        if failures < 3 {
            if !waiting.isEmpty { warmUp() }
        } else {
            finish(Dictionary(uniqueKeysWithValues: waiting.map { ($0, nil) }))
        }
    }
    /// The picture, nil while it is being made, or `.some(nil)` when the formula is wrong.
    func picture(_ k: Key) -> Picture?? {
        if let p = done[k] { return .some(p) }
        if !waiting.contains(k) {
            waiting.append(k)
            DispatchQueue.main.async { self.next() }
        }
        return nil
    }
    private func next() {
        guard asked.isEmpty, let first = waiting.first else { return }
        guard let input else {
            if failures < 3, Self.program != nil {
                warmUp()
            } else {
                finish(Dictionary(uniqueKeysWithValues: waiting.map { ($0, nil) }))
            }
            return
        }
        asked = Array(waiting.filter { $0.size == first.size && $0.dark == first.dark }.prefix(40))
        let line =
            try! JSONSerialization.data(
                withJSONObject: [
                    "size": Double(first.size), "dark": first.dark,
                    "list": asked.map { ["tex": $0.tex, "display": $0.display] as [String: Any] },
                ] as [String: Any]) + [10]
        queue.async { try? input.write(contentsOf: line) }
    }
    private func answered(_ all: [Picture?]) {
        let k = asked
        asked = []
        failures = 0
        finish(Dictionary(uniqueKeysWithValues: k.enumerated().map { ($1, $0 < all.count ? all[$0] : nil) }))
    }
    private func finish(_ all: [Key: Picture?]) {
        guard !all.isEmpty else { return }
        if done.count > 2000 { done = [:] }
        done.merge(all) { $1 }
        waiting.removeAll { all.keys.contains($0) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
        next()
    }
}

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
        let date =
            u.isFileURL ? (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date : nil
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
    init(_ k: String) { key = k }
    var width: CGFloat { 0 }
    var height: CGFloat? { nil }
    var descent: CGFloat? { nil }
    var isAtomic: Bool { false }
    func attachmentAction() -> TextAttachmentAction { .none }
    func draw(in c: CGContext, rect: NSRect) {}
    fileprivate func flipped(_ c: CGContext, _ f: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        f()
        NSGraphicsContext.restoreGraphicsState()
    }
    fileprivate func tint(_ r: NSRect) {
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
    init(_ k: String, _ i: NSImage, _ s: NSSize, caption c: NSAttributedString?, in v: NSView) {
        image = i
        natural = s
        caption = c
        view = v
        super.init(k)
    }
    override var width: CGFloat { max(80, min(Self.widest, (view.enclosingScrollView?.contentSize.width ?? 600) - 24)) }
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
    override func draw(in c: CGContext, rect r: NSRect) {
        flipped(c) {
            let s = size
            let all = s.height + captionHeight
            let at = NSRect(x: r.minX + (width - s.width) / 2, y: r.midY - all / 2, width: s.width, height: s.height)
            image.draw(
                in: at, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high.rawValue])
            tint(at)
            caption?.draw(
                with: .init(x: r.minX + 20, y: at.maxY + Self.gap, width: width - 40, height: captionHeight),
                options: [.usesLineFragmentOrigin])
        }
    }
}
/// A table with its lines, in the place of its source.
final class LiveTable: LiveMark {
    /// A cell and where its source starts in the table's.
    struct Cell { var text: NSAttributedString, start: Int }
    static let gap = NSSize(width: 10, height: 5)
    unowned let view: NSView
    let cells: [[Cell]], indent: CGFloat
    private let natural: [CGFloat]
    private var made: (room: CGFloat, x: [CGFloat], y: [CGFloat])?
    init(_ k: String, _ c: [[Cell]], indent i: CGFloat, in v: NSView) {
        cells = c
        view = v
        indent = i
        natural = (0..<(c.first?.count ?? 0)).map { n in
            ceil(c.map { $0[n].text.size().width }.max() ?? 0) + 1 + 2 * Self.gap.width
        }
        super.init(k)
    }
    /// The lines between columns and rows. Columns get what they need, and when that is too much, the widest ones wrap.
    private var lines: (room: CGFloat, x: [CGFloat], y: [CGFloat]) {
        let room = max(120, (view.enclosingScrollView?.contentSize.width ?? 600) - 24 - indent)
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
        var y: [CGFloat] = [0]
        for (n, r) in cells.enumerated() {
            y.append(
                y.last!
                    + ceil(
                        zip(r.indices, widths).map { k, w in
                            let c = r[k]
                            return c.text.length == 0
                                ? 0
                                : tallest[n] - rises[n][k]
                                    + c.text.boundingRect(
                                        with: .init(width: w - 2 * Self.gap.width, height: 1e6),
                                        options: .usesLineFragmentOrigin
                                    ).height
                        }.max()!.clamped(Settings.fontSize * 1.2)) + 2 * Self.gap.height)
        }
        let new = (room, widths.reduce(into: [0]) { $0.append($0.last! + $1) }, y)
        made = new
        return new
    }
    override var width: CGFloat { lines.x.last! + 1 }
    override var height: CGFloat? { lines.y.last! + 1 + 2 * LiveBlock.gap }
    /// How far a tall formula pushes down the baseline of its cell. The rest of the row follows.
    private static func rise(_ t: NSAttributedString) -> CGFloat {
        var top: CGFloat = 0
        t.enumerateAttribute(.attachment, in: .init(location: 0, length: t.length)) { a, _, _ in
            if let a = a as? NSTextAttachment { top = max(top, a.bounds.maxY) }
        }
        return max(0, top - NSFont.systemFont(ofSize: Settings.fontSize).ascender)
    }
    private lazy var rises: [[CGFloat]] = cells.map { $0.map { Self.rise($0.text) } }
    private lazy var tallest: [CGFloat] = rises.map { $0.max() ?? 0 }
    private func box(_ r: Int, _ c: Int) -> NSRect {
        let l = lines
        let down = tallest[r] - rises[r][c]
        return .init(
            x: l.x[c] + Self.gap.width, y: LiveBlock.gap + l.y[r] + Self.gap.height + down,
            width: l.x[c + 1] - l.x[c] - 2 * Self.gap.width, height: l.y[r + 1] - l.y[r] - 2 * Self.gap.height - down)
    }
    func cell(at p: NSPoint) -> (row: Int, column: Int)? {
        let l = lines
        let y = p.y - LiveBlock.gap
        guard p.x >= 0, p.x <= l.x.last! else { return nil }
        return (
            max(0, min(cells.count - 1, (l.y.firstIndex { $0 > y } ?? cells.count) - 1)),
            max(0, min(natural.count - 1, (l.x.firstIndex { $0 > p.x } ?? natural.count) - 1))
        )
    }
    func link(at p: NSPoint) -> String? {
        guard let (r, c) = cell(at: p), cells[r][c].text.length > 0 else { return nil }
        let b = box(r, c)
        let s = NSTextStorage(attributedString: cells[r][c].text)
        let m = NSLayoutManager()
        let t = NSTextContainer(size: .init(width: b.width, height: 1e6))
        t.lineFragmentPadding = 0
        m.addTextContainer(t)
        s.addLayoutManager(m)
        let q = NSPoint(x: p.x - b.minX, y: p.y - b.minY)
        let g = m.glyphIndex(for: q, in: t)
        guard m.boundingRect(forGlyphRange: .init(location: g, length: 1), in: t).contains(q) else { return nil }
        return s.attribute(.link, at: m.characterIndexForGlyph(at: g), effectiveRange: nil) as? String
    }
    override func draw(in c: CGContext, rect r: NSRect) {
        flipped(c) {
            let l = lines
            let seen = c.boundingBoxOfClipPath.insetBy(dx: -2, dy: -2)
            let top = r.minY + LiveBlock.gap
            let w = l.x.last!
            let h = l.y.last!
            NSColor.separatorColor.setFill()
            for x in l.x { NSRect(x: r.minX + x, y: top, width: 1, height: h + 1).fill(using: .sourceOver) }
            for y in l.y where top + y >= seen.minY && top + y <= seen.maxY {
                NSRect(x: r.minX, y: top + y, width: w + 1, height: 1).fill(using: .sourceOver)
            }
            for (i, row) in cells.enumerated() where top + l.y[i + 1] >= seen.minY && top + l.y[i] <= seen.maxY {
                for (k, x) in row.enumerated() where x.text.length > 0 {
                    x.text.draw(with: box(i, k).offsetBy(dx: r.minX, dy: r.minY), options: .usesLineFragmentOrigin)
                }
            }
            tint(.init(x: r.minX, y: top, width: w + 1, height: h + 1))
        }
    }
}
extension CGFloat { fileprivate func clamped(_ least: CGFloat) -> CGFloat { Swift.max(self, least) } }
/// A picture between words.
private final class LivePicture: LiveMark {
    let image: NSImage
    unowned let view: NSView
    init(_ k: String, _ i: NSImage, in v: NSView) {
        image = i
        view = v
        super.init(k)
    }
    private var size: NSSize {
        let s = image.size
        let w = max(80, (view.enclosingScrollView?.contentSize.width ?? 600) - 24)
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
    /// A piece of Markdown that live Markdown shows differently.
    struct Live {
        enum Kind {
            case heading(Int)
            case strong, emphasis, strike, code
            case link(String)
            case image(String, alt: NSRange)
            case escape, source
            case table([[NSRange]], [NSTextAlignment])
        }
        var kind: Kind, range: NSRange, hidden: [NSRange] = []
        /// Whether it is in a table, which is drawn as a whole or shown as source.
        var table = false
        /// The whole paragraph, when it holds only this.
        var alone: NSRange?
    }
    func live(in range: NSRange, _ text: NSString, _ lines: LineIndex) -> [Live] {
        tidy()
        guard let root else { return [] }
        var out: [Live] = []
        var tables: [NSRange] = []
        var paragraphs: [NSRange] = []
        func block(_ n: TSNode) {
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
                return
            case "fenced_code_block", "indented_code_block", "html_block", "minus_metadata", "plus_metadata":
                out.append(.init(kind: .source, range: r))
                return
            default: kids.forEach(block)
            }
        }
        func trimmed(_ r: NSRange) -> NSRange {
            var a = r.location
            var b = r.upperBound
            while a < b, [9, 10, 13, 32].contains(text.character(at: a)) { a += 1 }
            while b > a, [9, 10, 13, 32].contains(text.character(at: b - 1)) { b -= 1 }
            return .init(location: a, length: b - a)
        }
        block(root)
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
            case "strong_emphasis": item = .init(kind: .strong, range: r, hidden: delimiters("emphasis_delimiter"))
            case "emphasis": item = .init(kind: .emphasis, range: r, hidden: delimiters("emphasis_delimiter"))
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
            case "image":
                guard let d = kids.first(where: { $0.type == "link_destination" })?.range else { break }
                let whole = outer.map { [33, 91].contains(text.character(at: $0.location)) ? $0 : r } ?? r
                let alone = paragraphs.first { trimmed($0) == whole }.map { _ in whole }
                item = .init(
                    kind: .image(
                        text.substring(with: d),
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
            inline(ts_tree_root_node(tree), tables.contains { $0.location <= at && at < $0.upperBound }, nil)
        }
        return out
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
        for n in [MathPictures.changed, LivePictures.changed] {
            observers.append(
                NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { [weak self] _ in
                    self?.arrived()
                })
        }
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    private var doc: Document { editor.document }
    private var view: CodeTextView { editor.textView }
    var isWanted: Bool { doc.isLive && doc.language?.id == "markdown" && editor.excerpts == nil }
    var isOn: Bool { isWanted && doc.tree != nil }
    private var dark: Bool { editor.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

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
        let a = doc.lines.start(doc.lines.line(at: r.location))
        return .init(
            location: a,
            length: doc.lines.content(doc.lines.line(at: max(r.location, r.upperBound - 1)), in: doc.text).upperBound
                - a)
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
        var found = tree.live(in: r, text, doc.lines)
        // Nothing may be cut in two.
        for _ in 0..<3 {
            let all = found.reduce(r) { NSIntersectionRange($1.range, r).length > 0 ? $0.union($1.range) : $0 }
            let wide = NSIntersectionRange(all, .init(location: 0, length: text.length))
            if wide == r { break }
            r = widen(wide)
            found = tree.live(in: r, text, doc.lines)
        }
        let maths = formulas().filter { NSIntersectionRange($0.range, r).length > 0 }
        // What looks like Markdown inside a formula belongs to the formula.
        let items = found.filter { i in
            NSIntersectionRange(i.range, r).length > 0
                && !maths.contains {
                    NSIntersectionRange($0.range, i.range).length > 0
                        && NSIntersectionRange($0.range, i.range) != $0.range
                }
        }
        style(items, maths, r)
        var want: [(range: NSRange, key: String, make: () -> LiveMark)] = []
        var taken = IndexSet()
        func add(_ x: NSRange, _ key: String, _ make: @escaping () -> LiveMark) {
            guard x.length > 0, x.upperBound <= text.length, !taken.intersects(integersIn: Range(x)!) else { return }
            taken.insert(integersIn: Range(x)!)
            want.append((x, key, make))
        }
        var tables: [NSRange] = []
        for i in items {
            guard case .table(let rows, let sides) = i.kind else { continue }
            tables.append(i.range)
            if touches(lines(i.range)) { continue }
            let size = Settings.fontSize
            let words = rows.map { $0.map { text.substring(with: $0).replacingOccurrences(of: "\\|", with: "|") } }
            let all = words.joined().joined(separator: "\n")
            let drawn = all.contains("$") ? words.joined().reduce(0) { $0 + captionVersion($1, size) } : 0
            if all.contains("$"), drawn < words.joined().reduce(0, { $0 + captionMath($1, size).count }) {
                waiting.insert(integersIn: Range(i.range)!)
            }
            let key = "table \(text.substring(with: i.range)) \(dark) \(size) \(drawn)"
            let v = view
            let indent = CGFloat(i.range.location - lines(i.range).location) * size * 0.62
            add(i.range, key) { [unowned self] in
                LiveTable(
                    key,
                    zip(rows, words).enumerated().map { r, row in
                        zip(row.0, row.1).enumerated().map { c, x in
                            let t = inline(x.1, size, bold: r == 0)
                            let p = NSMutableParagraphStyle()
                            p.alignment = sides[c]
                            t.addAttribute(.paragraphStyle, value: p, range: .init(location: 0, length: t.length))
                            return .init(text: t, start: x.0.location - i.range.location)
                        }
                    }, indent: indent, in: v)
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
                && text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
                    == m.range.length
            if touches(alone ? line : m.range) { continue }
            if !m.display && text.substring(with: line).contains("|") && isTable(line, tree) { continue }
            let k = m.display ? 2 : 1
            let tex = text.substring(with: .init(location: m.range.location + k, length: m.range.length - 2 * k))
            let key = MathPictures.Key(tex: tex, display: m.display, size: Settings.fontSize, dark: dark)
            guard let found = MathPictures.shared.picture(key) else {
                waiting.insert(integersIn: Range(m.range)!)
                continue
            }
            guard let p = found else { continue }
            let name = "math \(key.hashValue)"
            let v = view
            if alone {
                add(m.range, name + " block") { LiveBlock(name + " block", p.image, p.size, caption: nil, in: v) }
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
                let v = view
                if i.alone != nil {
                    let c = text.substring(with: alt)
                    if captionVersion(c) < captionMath(c).count { waiting.insert(integersIn: Range(whole)!) }
                }
                if i.alone != nil {
                    let c = text.substring(with: alt)
                    let key = "picture \(ObjectIdentifier(p).hashValue) \(c) \(dark) \(captionVersion(c))"
                    add(whole, key) { [unowned self] in LiveBlock(key, p, p.size, caption: caption(c), in: v) }
                } else {
                    let key = "picture \(ObjectIdentifier(p).hashValue)"
                    add(i.range, key) { LivePicture(key, p, in: v) }
                }
            }
        }
        for i in items where !i.table {
            var reach = i.range
            if case .heading = i.kind { reach = lines(i.range) }
            if !touches(reach) { for h in i.hidden { add(h, "hidden") { LiveMark("hidden") } } }
        }
        apply(want, in: r)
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
                $0.attachment is LiveBlock || $0.attachment is LiveTable
            }
    }
    private func isTable(_ l: NSRange, _ t: Syntax) -> Bool {
        var n = t.node(at: l.location)
        while let x = n {
            if x.type == "pipe_table" { return true }
            n = x.parent
        }
        return false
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
        var flags = size  // 1 bold, 2 italic, 4 struck, 8 underlined, 16 monospaced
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
            case .link:
                if i.hidden.count == 2 {
                    each(.init(location: i.hidden[0].upperBound, length: i.hidden[1].location - i.hidden[0].upperBound))
                    { flags[$0] |= 8 }
                }
            default: break
            }
        }
        for m in maths { each(m.range) { flags[$0] = 16 } }
        changes = []
        var a = 0
        while a < r.length {
            var b = a + 1
            while b < r.length, size[b] == size[a], flags[b] == flags[a] { b += 1 }
            let x = NSRange(location: r.location + a, length: b - a)
            let f = flags[a]
            let s = size[a] == 0 ? Settings.fontSize : (Settings.fontSize * Self.headingScale(Int(size[a]))).rounded()
            set(.font, Self.font(s, bold: f & 1 != 0, italic: f & 2 != 0, mono: f & 16 != 0), x)
            set(.strikethroughStyle, f & 4 != 0 ? 1 : nil, x)
            set(.underlineStyle, f & 8 != 0 ? 1 : nil, x)
            a = b
        }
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
    private func captionMath(_ s: String, _ size: CGFloat = Settings.fontSize - 1) -> [(MathRange, MathPictures.Key)] {
        let t = s as NSString
        return MathScan.ranges(t, latex: false).filter { !$0.display && $0.range.upperBound < t.length }.map {
            ($0, .init(tex: t.substring(with: $0.range), display: false, size: size, dark: dark))
        }
    }
    /// Changes once the formulas in a caption are drawn.
    private func captionVersion(_ s: String, _ size: CGFloat = Settings.fontSize - 1) -> Int {
        captionMath(s, size).count { MathPictures.shared.picture($0.1) != nil }
    }
    private func caption(_ s: String) -> NSAttributedString? {
        guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let out = inline(s, Settings.fontSize - 1)
        let c = NSMutableParagraphStyle()
        c.alignment = .center
        out.addAttributes(
            [.paragraphStyle: c, .foregroundColor: NSColor.secondaryLabelColor],
            range: .init(location: 0, length: out.length))
        return out
    }
    /// Markdown without blocks, as it reads: a caption or a cell of a table.
    private func inline(_ s: String, _ size: CGFloat, bold: Bool = false) -> NSMutableAttributedString {
        let t = s as NSString
        let out = NSMutableAttributedString()
        var at = 0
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
                    all[.link] = l.relativeString
                    all[.foregroundColor] = Theme.link
                    all[.underlineStyle] = 1
                }
                out.append(.init(string: String(a[run.range].characters), attributes: all))
            }
        }
        for (m, k) in captionMath(s, size) {
            words(t.substring(with: .init(location: at, length: m.range.location - 1 - at)))
            at = m.range.upperBound + 1
            if case .some(.some(let p)) = MathPictures.shared.picture(k) {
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
                return (t, a.range.location, .init(x: p.x - q.minX, y: p.y - l.yPos))
            }
        }
        return nil
    }
    /// Where the source of the clicked cell starts.
    func cell(at p: NSPoint) -> Int? {
        table(at: p).flatMap { t in t.mark.cell(at: t.at).map { t.start + t.mark.cells[$0.row][$0.column].start } }
    }
    func tableLink(at p: NSPoint) -> String? { table(at: p).flatMap { $0.mark.link(at: $0.at) } }
    /// The address of the link at a position.
    func link(at o: Int) -> (range: NSRange, to: String)? {
        guard doc.language?.id == "markdown", editor.excerpts == nil, let t = doc.tree else { return nil }
        let l = doc.lines.full(doc.lines.line(at: min(o, doc.storage.length)))
        for i in t.live(in: l, doc.text, doc.lines) {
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
