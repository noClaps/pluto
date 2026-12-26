import AppKit
import CodeEditTextView
import TreeSitter

extension NSAttributedString.Key {
    /// What is drawn behind a line of live Markdown, and which colour its plain text has instead.
    static let liveDecor = Self("PlutoLiveDecor"), liveTone = Self("PlutoLiveTone")
    /// Where a link in drawn text goes. Text with macOS's own attribute would get another colour.
    static let liveLink = Self("PlutoLiveLink")
    /// Text that looks like a key of the keyboard.
    static let liveKey = Self("PlutoLiveKey")
}
/// Bars beside quotes, and the background of code.
final class LiveDecor: NSObject {
    struct Bar: Equatable { var x: CGFloat, colour: NSColor }
    let bars: [Bar], code: CGFloat?, isTop: Bool, isBottom: Bool
    init(bars b: [Bar], code c: CGFloat?, isTop t: Bool, isBottom e: Bool) {
        bars = b
        code = c
        isTop = t
        isBottom = e
    }
    override func isEqual(_ o: Any?) -> Bool {
        guard let o = o as? LiveDecor else { return false }
        return o.bars == bars && o.code == code && o.isTop == isTop && o.isBottom == isBottom
    }
    override var hash: Int { bars.count }
    func drawCode(_ r: NSRect) {
        if let code {
            let b = NSRect(x: r.minX + code, y: r.minY, width: max(0, r.width - code), height: r.height)
            NSGraphicsContext.saveGraphicsState()
            b.clip()
            var p = b
            if !isTop {
                p.origin.y -= 8
                p.size.height += 8
            }
            if !isBottom { p.size.height += 8 }
            Theme.soft.setFill()
            NSBezierPath(roundedRect: p, xRadius: 8, yRadius: 8).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
    func drawBars(_ r: NSRect) {
        for b in bars {
            b.colour.setFill()
            NSRect(x: r.minX + b.x, y: r.minY, width: 3, height: r.height).fill()
        }
    }
}
/// A colour in place of the plain one, or of all of them.
final class LiveTone: NSObject {
    let colour: NSColor, isForAll: Bool
    fileprivate init(_ c: NSColor, all: Bool) {
        colour = c
        isForAll = all
    }
    static let quote = LiveTone(Theme.quote, all: false), dim = LiveTone(Theme.symbol, all: true)
}
/// How a callout looks: GitHub's five kinds of alert, and a grey one.
enum LiveAlert: CaseIterable {
    case note, tip, important, warning, caution, quote
    /// By any of Obsidian's names. Others look like a note, as they do there.
    init(_ name: String) {
        self =
            switch name {
            case "tip", "hint", "success", "check", "done": .tip
            case "important", "example": .important
            case "warning", "attention", "question", "help", "faq": .warning
            case "caution", "danger", "error", "failure", "fail", "missing", "bug": .caution
            case "quote", "cite": .quote
            default: .note
            }
    }
    var colour: NSColor {
        switch self {
        case .note: Theme.note
        case .tip: Theme.tip
        case .important: Theme.important
        case .warning: Theme.warning
        case .caution: Theme.caution
        case .quote: Theme.quote
        }
    }
    private static let tones = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, LiveTone($0.colour, all: false)) })
    var tone: LiveTone { Self.tones[self]! }
}
/// The first line of a quote that is a callout: `[!note]`, or `[!note] Its own title`.
struct LiveCallout {
    /// The brackets, with the space before the title.
    let mark: NSRange, name: String, title: NSRange?
    var look: LiveAlert { .init(name) }
    /// A sign that folds it in Obsidian and what stands behind `|` there are read over.
    private static let start = try! NSRegularExpression(pattern: #"\[!([^\[\]|]+)(?:\|[^\[\]]*)?\][+-]?(?:[ \t]+|$)"#)
    init?(_ text: NSString, _ line: NSRange) {
        guard line.length > 3, text.character(at: line.location) == 91, text.character(at: line.location + 1) == 33,
            let m = Self.start.firstMatch(in: text as String, options: .anchored, range: line)
        else { return nil }
        mark = m.range
        name = text.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces).lowercased()
        title =
            mark.upperBound < line.upperBound
            ? .init(location: mark.upperBound, length: line.upperBound - mark.upperBound) : nil
    }
}

/// Words in the place of others, on the line's own baseline.
final class LiveText: LiveMark {
    private let text: NSAttributedString, raise: CGFloat, room: CGFloat?, font: NSFont
    /// With `room`, the text ends that much before the end of it.
    init(_ k: String, _ s: String, _ f: NSFont, _ c: NSColor, raise r: CGFloat = 0, room w: CGFloat? = nil) {
        text = .init(string: s, attributes: [.font: f, .foregroundColor: c])
        raise = r
        room = w
        font = f
        super.init(k)
    }
    override var width: CGFloat { room ?? ceil(text.size().width) + (raise > 0 ? 1 : 0) }
    override var height: CGFloat? { font.ascender + raise }
    override var descent: CGFloat? { 0 }
    override func draw(in c: CGContext, rect r: NSRect) {
        flipped(c) {
            let x = room.map { r.minX + $0 - text.size().width - 4 } ?? r.minX
            text.draw(
                with: .init(x: x, y: r.maxY - raise, width: 0, height: 0), options: [])
            tint(.init(x: r.minX, y: r.minY, width: width, height: r.height))
        }
    }
}
/// The dot of a list, or the box of a task.
final class LiveBullet: LiveMark {
    enum Shape: Equatable {
        case bullet(Int)
        case box(Bool)
    }
    let shape: Shape
    private let size: CGFloat, room: CGFloat, colour: NSColor
    init(_ k: String, _ s: Shape, size z: CGFloat, room w: CGFloat, _ c: NSColor) {
        shape = s
        colour = c
        size = z
        room = w
        super.init(k)
    }
    override var width: CGFloat { room }
    override var height: CGFloat? { size }
    override var descent: CGFloat? { 0 }
    private func box(_ r: NSRect) -> NSRect {
        let s = size.rounded()
        // Centred on the capital letters beside it.
        let mid = r.maxY - NSFont.systemFont(ofSize: size).capHeight / 2
        return .init(x: r.minX + room - s - size * 0.45, y: (mid - s / 2).rounded(), width: s, height: s)
    }
    /// The area to click, from the start of the line it is on.
    func isBox(at p: NSPoint) -> Bool { p.x >= -2 && p.x <= room - size * 0.2 }
    override func draw(in c: CGContext, rect r: NSRect) {
        flipped(c) {
            switch shape {
            case .bullet(let depth):
                let f = NSFont.systemFont(ofSize: size)
                let d = (size * (depth == 1 ? 0.4 : 0.36) * 2).rounded() / 2
                let b = NSRect(
                    x: r.minX + room - size * 0.6 - d, y: r.maxY - f.xHeight / 2 - d / 2 - 0.5, width: d, height: d)
                colour.set()
                switch depth {
                case 0: NSBezierPath(ovalIn: b).fill()
                case 1:
                    let p = NSBezierPath(ovalIn: b.insetBy(dx: 0.5, dy: 0.5))
                    p.lineWidth = 1
                    p.stroke()
                default: b.fill()
                }
            case .box(let on):
                let b = box(r)
                let p = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
                if on {
                    NSColor.controlAccentColor.setFill()
                    p.fill()
                    let t = NSBezierPath()
                    t.move(to: .init(x: b.minX + b.width * 0.25, y: b.minY + b.height * 0.53))
                    t.line(to: .init(x: b.minX + b.width * 0.43, y: b.minY + b.height * 0.71))
                    t.line(to: .init(x: b.minX + b.width * 0.75, y: b.minY + b.height * 0.29))
                    t.lineWidth = size * 0.12
                    t.lineCapStyle = .round
                    t.lineJoinStyle = .round
                    NSColor.white.setStroke()
                    t.stroke()
                } else {
                    NSColor.tertiaryLabelColor.setStroke()
                    p.lineWidth = 1
                    p.stroke()
                }
            }
            tint(.init(x: r.minX, y: r.minY, width: room, height: r.height))
        }
    }
}
/// A line across the text.
final class LiveRule: LiveMark {
    unowned let view: NSView
    init(_ k: String, in v: NSView) {
        view = v
        super.init(k)
    }
    override var width: CGFloat { Self.room(view, inset) }
    override func draw(in c: CGContext, rect r: NSRect) {
        flipped(c) {
            NSColor.separatorColor.setFill()
            NSRect(x: r.minX, y: r.midY.rounded(), width: width, height: 1).fill(using: .sourceOver)
            tint(r)
        }
    }
}
/// The space beside a key.
final class LiveGap: LiveMark { override var width: CGFloat { 4 } }
/// Starts a new line inside a paragraph.
final class LiveBreak: LiveMark { override var endsLine: Bool { true } }

/// HTML as it reads, in the place of its source.
final class LiveHTML: LiveMark {
    enum Part {
        case text(NSAttributedString, isCentred: Bool)
        case rule
        case table(LiveTable, NSTextAlignment)
        /// The line that folds what follows, which starts at a place in the source.
        case summary(NSAttributedString, Int, isOpen: Bool)
    }
    unowned let view: NSView
    let parts: [Part]
    private let size: CGFloat
    private var made: (room: CGFloat, boxes: [NSRect])?
    init(_ k: String, _ p: [Part], size z: CGFloat, in v: NSView) {
        parts = p
        size = z
        view = v
        super.init(k)
    }
    private static let indent: CGFloat = 16
    private var boxes: [NSRect] {
        let room = width
        if let made, made.room == room { return made.boxes }
        var y = LiveBlock.gap
        var out: [NSRect] = []
        for p in parts {
            if !out.isEmpty { y += (size * 0.6).rounded() }
            let w = min(room, LiveBlock.widest)
            func tall(_ t: NSAttributedString, _ w: CGFloat) -> CGFloat {
                ceil(
                    t.boundingRect(with: .init(width: w, height: 1e6), options: [.usesLineFragmentOrigin]).height)
            }
            var b = NSRect(x: 0, y: y, width: room, height: 0)
            switch p {
            case .text(let t, let isCentred):
                if isCentred { b.size.width = w }
                b.size.height = tall(t, b.width)
            case .summary(let t, _, _):
                b.origin.x = Self.indent
                b.size.width -= Self.indent
                b.size.height = tall(t, b.width)
            case .rule: b.size.height = 9
            case .table(let t, let side):
                b.size = .init(width: t.width, height: t.height ?? 0)
                b.origin.x = side == .center ? max(0, (w - b.width) / 2) : side == .right ? max(0, w - b.width) : 0
            }
            out.append(b)
            y = b.maxY
        }
        made = (room, out)
        return out
    }
    override var width: CGFloat { Self.room(view, inset) }
    override var height: CGFloat? { (boxes.last?.maxY ?? 0) + LiveBlock.gap }
    /// The details whose summary is at a point.
    func summary(at p: NSPoint) -> Int? {
        for (part, b) in zip(parts, boxes) {
            if case .summary(let t, let at, _) = part, p.y >= b.minY, p.y <= b.maxY, p.x >= 0,
                p.x <= b.minX + t.size().width + 4
            {
                return at
            }
        }
        return nil
    }
    func link(at p: NSPoint) -> String? {
        for (part, b) in zip(parts, boxes) where b.contains(p) {
            switch part {
            case .text(let t, _), .summary(let t, _, _):
                return LiveMark.link(in: t, width: b.width, at: .init(x: p.x - b.minX, y: p.y - b.minY))
            case .table(let t, _): return t.link(at: .init(x: p.x - b.minX, y: p.y - b.minY))
            case .rule: return nil
            }
        }
        return nil
    }
    override func draw(in c: CGContext, rect r: NSRect) {
        for (part, b) in zip(parts, boxes) {
            let b = b.offsetBy(dx: r.minX, dy: r.minY)
            if case .table(let t, _) = part {
                t.draw(in: c, rect: b)
                continue
            }
            flipped(c) {
                switch part {
                case .text(let t, _): t.draw(with: b, options: [.usesLineFragmentOrigin])
                case .summary(let t, _, let isOpen):
                    t.draw(with: b, options: [.usesLineFragmentOrigin])
                    let f = NSFont.systemFont(ofSize: size)
                    let m = NSPoint(x: r.minX + 5, y: b.minY + f.ascender - f.capHeight / 2 + 0.5)
                    let s = size * 0.3
                    let p = NSBezierPath()
                    if isOpen {
                        p.move(to: .init(x: m.x - s, y: m.y - s * 0.7))
                        p.line(to: .init(x: m.x + s, y: m.y - s * 0.7))
                        p.line(to: .init(x: m.x, y: m.y + s * 0.9))
                    } else {
                        p.move(to: .init(x: m.x - s * 0.7, y: m.y - s))
                        p.line(to: .init(x: m.x + s * 0.9, y: m.y))
                        p.line(to: .init(x: m.x - s * 0.7, y: m.y + s))
                    }
                    p.close()
                    Theme.plain.setFill()
                    p.fill()
                case .rule:
                    NSColor.separatorColor.setFill()
                    NSRect(x: b.minX, y: b.midY.rounded(), width: b.width, height: 1).fill(using: .sourceOver)
                case .table: break
                }
            }
        }
        flipped(c) { tint(r) }
    }
}
extension LiveMark {
    /// How wide something drawn across the text can be.
    static func room(_ v: NSView, _ inset: CGFloat) -> CGFloat {
        max(120, (v.enclosingScrollView?.contentSize.width ?? 600) - Metrics.liveMargin - inset)
    }
    /// The address of the link at a point of some drawn text.
    static func link(in text: NSAttributedString, width: CGFloat, at q: NSPoint) -> String? {
        guard text.length > 0 else { return nil }
        let s = NSTextStorage(attributedString: text)
        let m = NSLayoutManager()
        let t = NSTextContainer(size: .init(width: width, height: 1e6))
        t.lineFragmentPadding = 0
        m.addTextContainer(t)
        s.addLayoutManager(m)
        let g = m.glyphIndex(for: q, in: t)
        guard m.boundingRect(forGlyphRange: .init(location: g, length: 1), in: t).contains(q) else { return nil }
        return s.attribute(.liveLink, at: m.characterIndexForGlyph(at: g), effectiveRange: nil) as? String
    }
}

/// The footnotes and link addresses of a whole document.
struct LiveNotes {
    /// Numbers by label, in the order the notes are first mentioned.
    private(set) var numbers: [String: Int] = [:]
    /// Where each note is first mentioned, and where its own text starts.
    private(set) var mentions: [String: Int] = [:], texts: [String: Int] = [:]
    private(set) var addresses: [String: String] = [:]
    func looksLike(_ o: LiveNotes) -> Bool { numbers == o.numbers && addresses == o.addresses }
    private static let link = try! NSRegularExpression(
        pattern: #"^[ >\t]*\[([^\]\n^][^\]\n]*)\]:[ \t]*\n?[ \t]*(?:<([^>\n]*)>|(\S+))"#)
    static func label(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
    /// Looks only at the few places where one can be, since this runs for every letter that is typed.
    init(_ t: NSString, _ root: TSNode?) {
        func each(_ s: String, _ f: (Int) -> Void) {
            t.ranges(of: s).forEach { f($0.location) }
        }
        func isCode(_ i: Int) -> Bool {
            guard let root else { return false }
            return ts_node_descendant_for_byte_range(root, UInt32(i * 2), UInt32((i + 1) * 2)).isInside([
                "fenced_code_block", "indented_code_block", "html_block",
            ])
        }
        func blank(_ c: unichar) -> Bool { c == 32 || c == 9 }
        each("]:") { i in
            let line = t.lineRange(for: .init(location: i, length: 0))
            // The address can be on the next line.
            let next = line.upperBound < t.length ? t.lineRange(for: .init(location: line.upperBound, length: 0)) : line
            guard next.upperBound - line.location < 5000,
                let m = Self.link.firstMatch(in: t as String, range: line.union(next)),
                m.range(at: 1).upperBound == i, !isCode(i)
            else { return }
            let to = m.range(at: 2).location == NSNotFound ? m.range(at: 3) : m.range(at: 2)
            let l = Self.label(t.substring(with: m.range(at: 1)))
            if addresses[l] == nil { addresses[l] = t.substring(with: to) }
        }
        var order: [String] = []
        each("[^") { i in
            var end = i + 2
            while end < t.length, end - i < 200, ![93, 91, 32, 9, 10, 13].contains(t.character(at: end)) { end += 1 }
            guard end > i + 2, end < t.length, t.character(at: end) == 93, !isCode(i) else { return }
            let l = t.substring(with: .init(location: i + 2, length: end - i - 2)).lowercased()
            var before = i - 1
            while before >= 0, blank(t.character(at: before)) { before -= 1 }
            let isFirst = before < 0 || [10, 13].contains(t.character(at: before))
            if isFirst, end + 1 < t.length, t.character(at: end + 1) == 58 {
                var start = end + 2
                while start < t.length, blank(t.character(at: start)) { start += 1 }
                if texts[l] == nil { texts[l] = start }
            } else if mentions[l] == nil {
                // Between backticks it is code: an odd number of them stands before it in the line.
                var ticks = 0
                var k = i - 1
                while k >= 0, i - k < 1000, ![10, 13].contains(t.character(at: k)) {
                    if t.character(at: k) == 96, k == 0 || t.character(at: k - 1) != 96 { ticks += 1 }
                    k -= 1
                }
                if ticks % 2 == 1 { return }
                mentions[l] = i
                order.append(l)
            }
        }
        for l in order where texts[l] != nil { numbers[l] = numbers.count + 1 }
    }
}
