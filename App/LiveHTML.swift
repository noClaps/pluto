import AppKit

/// One tag of HTML, with its attributes.
struct HTMLTag {
    let name: String, isClosing: Bool, attributes: [String: String]
    static let pattern = try! NSRegularExpression(
        pattern:
            #"<!--.*?-->|<(/?)([A-Za-z][\w-]*)((?:\s+[^\s"'>/=]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*)\s*/?>"#,
        options: .dotMatchesLineSeparators)
    private static let attribute = try! NSRegularExpression(
        pattern: #"([^\s"'>/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?"#)
    /// Nil for a comment.
    init?(_ m: NSTextCheckingResult, in t: NSString) {
        guard m.range(at: 2).location != NSNotFound else { return nil }
        name = t.substring(with: m.range(at: 2)).lowercased()
        isClosing = m.range(at: 1).length > 0
        var all: [String: String] = [:]
        for a in Self.attribute.matches(in: t as String, range: m.range(at: 3)) {
            let value = (2...4).map { a.range(at: $0) }.first { $0.location != NSNotFound }
            all[t.substring(with: a.range(at: 1)).lowercased()] =
                value.map { HTMLTag.unescaped(t.substring(with: $0)) } ?? ""
        }
        attributes = all
    }
    init?(_ s: String) {
        let t = s as NSString
        guard let m = Self.pattern.firstMatch(in: s, range: .init(location: 0, length: t.length)),
            m.range.length == t.length
        else { return nil }
        self.init(m, in: t)
    }
    private static let entities = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "copy": "©", "reg": "®",
        "trade": "™", "mdash": "—", "ndash": "–", "hellip": "…", "bull": "•", "middot": "·", "times": "×", "rarr": "→",
        "larr": "←", "uarr": "↑", "darr": "↓", "laquo": "«", "raquo": "»", "ldquo": "“", "rdquo": "”", "lsquo": "‘",
        "rsquo": "’", "ensp": "\u{2002}", "emsp": "\u{2003}", "check": "✓", "hearts": "♥", "deg": "°", "euro": "€",
        "pound": "£",
    ]
    static func unescaped(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s.replacing(#/&(#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7}|[A-Za-z]+);/#) { m in
            let e = String(m.1)
            guard e.hasPrefix("#") else { return entities[e] ?? String(m.0) }
            let hex = e.dropFirst().first.map { "xX".contains($0) } ?? false
            return UInt32(e.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10).flatMap(Unicode.Scalar.init).map(String.init)
                ?? String(m.0)
        }
    }
}

/// How the tags around some text make it look.
struct HTMLStyle {
    enum Look {
        case bold, italic, struck, underlined, code, key, raised, lowered
        case link(String)
        case plain
    }
    private var open: [(name: String, look: Look)] = []
    var isEmpty: Bool { open.isEmpty }
    static func look(_ t: HTMLTag) -> Look? {
        switch t.name {
        case "b", "strong": .bold
        case "i", "em": .italic
        case "s", "del", "strike": .struck
        case "u", "ins": .underlined
        case "code", "samp": .code
        case "kbd": .key
        case "sup": .raised
        case "sub": .lowered
        case "a": t.attributes["href"].map { .link($0) } ?? .plain
        default: nil
        }
    }
    /// False when the tag isn't one that changes how text looks.
    mutating func take(_ t: HTMLTag) -> Bool {
        guard let l = Self.look(t) else { return false }
        if t.isClosing {
            if let i = open.lastIndex(where: { $0.name == t.name }) { open.remove(at: i) }
        } else {
            open.append((t.name, l))
        }
        return true
    }
    func attributes(_ size: CGFloat, bold: Bool = false, italic: Bool = false, mono: Bool = false)
        -> [NSAttributedString.Key: Any]
    {
        var (bold, italic, mono) = (bold, italic, mono)
        var size = size
        var out: [NSAttributedString.Key: Any] = [.foregroundColor: Theme.plain]
        for (_, l) in open {
            switch l {
            case .bold: bold = true
            case .italic: italic = true
            case .struck: out[.strikethroughStyle] = 1
            case .underlined: out[.underlineStyle] = 1
            case .code: mono = true
            case .key:
                mono = true
                out[.backgroundColor] = Theme.soft
            case .raised, .lowered:
                if case .raised = l { out[.baselineOffset] = size * 0.35 } else { out[.baselineOffset] = -size * 0.15 }
                size = (size * 0.75).rounded()
            case .link(let to):
                out[.liveLink] = to
                out[.foregroundColor] = Theme.link
                out[.underlineStyle] = 1
            case .plain: break
            }
        }
        out[.font] = LiveMarkdown.font(mono ? size - 1 : size, bold: bold, italic: italic, mono: mono)
        return out
    }
}

/// An open tag that says which side its contents are on.
struct HTMLSide: Hashable { var name: String, side: NSTextAlignment }

/// The part of HTML that Pluto draws in Markdown: headings, paragraphs, pictures, tables and foldable details. Other tags stay as they are written.
struct HTMLPage {
    struct Picture: Hashable { var source: String, alt: String, width: String?, height: String? }
    enum Piece {
        case text(String, HTMLStyle)
        case picture(Picture, HTMLStyle)
        case lineBreak
        /// Something that Pluto doesn't draw, as it is written.
        case source(String)
        /// Markdown in a cell of a table, by where it starts.
        case markdown(Int)
    }
    struct Cell {
        var isHead: Bool, side: NSTextAlignment, pieces: [Piece] = []
        /// How many columns and rows it takes up. No rows means all that are left.
        var across = 1, down = 1
    }
    enum Kind {
        case text(level: Int)
        case rule
        case table([[Cell]])
        /// The line that folds what follows, with where its tag starts.
        case summary(Int)
    }
    struct Block {
        var kind: Kind, side: NSTextAlignment = .natural, pieces: [Piece] = []
        /// The details that it belongs to, by where their tags start.
        var inside: [Int] = []
    }
    private(set) var blocks: [Block] = []
    /// Details that go on after this HTML, and how many it ends that began before.
    private(set) var open: [Int] = [], ends = 0
    /// The tags that still decide the side of what follows.
    private(set) var sides: [HTMLSide]
    private(set) var isComment = false

    private struct Key: Hashable { var text: String, masked: String?, sides: [HTMLSide] }
    private static var known: [Key: HTMLPage?] = [:]
    /// Nil when there is nothing in it that Pluto draws. `sides` are the tags around it that began earlier.
    /// `masked` is the same without the Markdown in it.
    static func read(_ s: String, masked: String? = nil, in sides: [HTMLSide] = []) -> HTMLPage? {
        let k = Key(text: s, masked: masked, sides: sides)
        if let p = known[k] { return p }
        if known.count > 500 { known = [:] }
        let p = HTMLPage(s, masked ?? s, sides)
        known[k] = .some(p)
        return p
    }
    /// What is inside these isn't text to read, so they stay whole.
    private static let whole: Set = [
        "pre", "script", "style", "svg", "math", "textarea", "select", "template", "object", "noscript",
    ]
    private init?(_ written: String, _ s: String, _ around: [HTMLSide]) {
        let t = s as NSString
        let matches = HTMLTag.pattern.matches(in: s, range: .init(location: 0, length: t.length))
        var style = HTMLStyle()
        sides = around
        var level = 0
        var pieces: [Piece] = []
        var rows: [[Cell]]?
        /// What stands in a table but in none of its cells. As in a browser, it comes before the table.
        var loose: [Piece] = []
        var cell: Cell?
        var summary: Int?
        var comments = 0
        var isDrawn = false
        func side(_ g: HTMLTag) -> NSTextAlignment? {
            let s =
                g.attributes["align"]?.lowercased()
                ?? g.attributes["style"]?.firstMatch(of: #/text-align:\s*(\w+)/#).map { String($0.1) }
            return ["left": .left, "center": .center, "right": .right][s ?? ""]
        }
        func trimmed(_ p: [Piece]) -> [Piece] {
            var p = p
            func blank(_ x: Piece?) -> Bool {
                switch x {
                case .text(let s, _): s.allSatisfy { $0 == " " }
                case .lineBreak: true
                default: false
                }
            }
            while !p.isEmpty, blank(p.first) { p.removeFirst() }
            while !p.isEmpty, blank(p.last) { p.removeLast() }
            if case .text(let s, let k)? = p.first { p[0] = .text(String(s.drop { $0 == " " }), k) }
            return p
        }
        func add(_ p: [Piece], _ kind: Kind, inside: [Int]) {
            let p = trimmed(p)
            guard !p.isEmpty else { return }
            // Source alone reads as code, from the left.
            let isSource = p.allSatisfy {
                switch $0 {
                case .source, .lineBreak: true
                default: false
                }
            }
            blocks.append(
                .init(kind: kind, side: isSource ? .natural : sides.last?.side ?? .natural, pieces: p, inside: inside))
        }
        func flush() {
            add(
                pieces, summary.map { .summary($0) } ?? .text(level: level),
                inside: summary == nil ? open : open.dropLast())
            pieces = []
        }
        func text(_ r: NSRange) {
            var at = r.location
            for i in r.location..<r.upperBound where t.character(at: i) == SplitTable.sign {
                words(t.substring(with: .init(location: at, length: i - at)))
                pieces.append(.markdown(i))
                at = i + 1
            }
            words(t.substring(with: .init(location: at, length: r.upperBound - at)))
        }
        func words(_ s: String) {
            var s = HTMLTag.unescaped(s.replacing(#/[ \t\r\n]+/#, with: " "))
            // Spaces at a break or after another space are not seen.
            switch pieces.last {
            case nil, .lineBreak, .markdown: s = String(s.drop { $0 == " " })
            case .text(let was, _) where was.hasSuffix(" "): s = String(s.drop { $0 == " " })
            default: break
            }
            if !s.isEmpty { pieces.append(.text(s, style)) }
        }
        /// Keeps a part as it is written, on a line of its own if it has one.
        func keep(_ r: NSRange) {
            var a = r.location
            while a > 0, [9, 32].contains(t.character(at: a - 1)) { a -= 1 }
            var b = r.upperBound
            while b < t.length, [9, 13, 32].contains(t.character(at: b)) { b += 1 }
            let isFirst = a == 0 || t.character(at: a - 1) == 10
            if isFirst {
                if case .text(let s, let k)? = pieces.last {
                    let s = String(s.reversed().drop { $0 == " " }.reversed())
                    pieces.removeLast()
                    if !s.isEmpty { pieces.append(.text(s, k)) }
                }
                switch pieces.last {
                case nil, .lineBreak: break
                default: pieces.append(.lineBreak)
                }
            }
            let from = isFirst ? a : r.location
            pieces.append(
                .source((written as NSString).substring(with: .init(location: from, length: r.upperBound - from))))
            if b < t.length, t.character(at: b) == 10 { pieces.append(.lineBreak) }
        }
        func endCell() {
            guard var c = cell else {
                loose += pieces
                pieces = []
                return
            }
            if rows!.isEmpty { rows!.append([]) }
            c.pieces = trimmed(pieces)
            rows![rows!.count - 1].append(c)
            pieces = []
            cell = nil
        }
        func span(_ g: HTMLTag, _ name: String, _ most: Int) -> Int {
            g.attributes[name].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }.map { max(0, min(most, $0)) }
                ?? 1
        }
        /// Where the element ends that a tag begins.
        func end(_ i: Int, _ name: String) -> Int {
            var depth = 0
            for m in matches[i...] {
                guard let g = HTMLTag(m, in: t), g.name == name else { continue }
                depth += g.isClosing ? -1 : 1
                if depth <= 0 { return m.range.upperBound }
            }
            return matches[i].range.upperBound
        }
        var at = 0
        for (i, m) in matches.enumerated() where m.range.location >= at {
            text(.init(location: at, length: m.range.location - at))
            at = m.range.upperBound
            guard let g = HTMLTag(m, in: t) else {
                comments += 1
                continue
            }
            if style.take(g) {
                isDrawn = true
                continue
            }
            let was = isDrawn
            isDrawn = true
            switch g.name {
            case "br": pieces.append(.lineBreak)
            case "img" where g.attributes["src"] != nil:
                pieces.append(
                    .picture(
                        .init(
                            source: g.attributes["src"]!, alt: g.attributes["alt"] ?? "", width: g.attributes["width"],
                            height: g.attributes["height"]), style))
            case "hr" where rows == nil:
                flush()
                blocks.append(.init(kind: .rule, inside: open))
            case "p", "div", "center", "h1", "h2", "h3", "h4", "h5", "h6":
                // A cell holds one run of text.
                if rows != nil {
                    if !pieces.isEmpty { pieces.append(.lineBreak) }
                    continue
                }
                flush()
                if g.isClosing {
                    if let i = sides.lastIndex(where: { $0.name == g.name }) { sides.removeSubrange(i...) }
                    level = 0
                } else {
                    // A paragraph ends the one before it.
                    if g.name == "p", sides.last?.name == "p" { sides.removeLast() }
                    sides.append(
                        .init(
                            name: g.name,
                            side: side(g) ?? (g.name == "center" ? .center : sides.last?.side ?? .natural)))
                    if g.name.hasPrefix("h") { level = Int(g.name.dropFirst())! }
                }
            case "details" where rows == nil:
                flush()
                if !g.isClosing {
                    open.append(m.range.location)
                } else if open.isEmpty {
                    ends += 1
                } else {
                    open.removeLast()
                }
            case "summary" where rows == nil:
                flush()
                summary = g.isClosing ? nil : open.last
            case "table" where rows == nil && !g.isClosing:
                flush()
                rows = []
                sides.append(.init(name: "table", side: side(g) ?? sides.last?.side ?? .natural))
            case "table" where rows != nil && g.isClosing:
                endCell()
                let all = rows!
                rows = nil
                let here = sides.last?.side ?? .natural
                if let i = sides.lastIndex(where: { $0.name == "table" }) { sides.removeSubrange(i...) }
                add(loose, .text(level: 0), inside: open)
                loose = []
                if all.contains(where: { !$0.isEmpty }) {
                    blocks.append(.init(kind: .table(all), side: here, inside: open))
                }
            case "thead" where rows != nil, "tbody" where rows != nil, "tfoot" where rows != nil: endCell()
            case "tr" where rows != nil:
                endCell()
                if !g.isClosing { rows!.append([]) }
            case "td" where rows != nil, "th" where rows != nil:
                endCell()
                if !g.isClosing {
                    cell = .init(
                        isHead: g.name == "th", side: side(g) ?? .natural, across: max(1, span(g, "colspan", 1000)),
                        down: span(g, "rowspan", 65534))
                }
            default:
                isDrawn = was
                // A table inside a cell stays whole as well.
                if !g.isClosing, Self.whole.contains(g.name) || g.name == "table" { at = end(i, g.name) }
                keep(.init(location: m.range.location, length: at - m.range.location))
            }
        }
        // A table that goes on after a blank line can't be drawn in one piece.
        guard rows == nil else { return nil }
        if t.substring(from: at).contains("<!--") { return nil }
        text(.init(location: at, length: t.length - at))
        flush()
        // Markdown's own paragraphs end an open one.
        sides.removeAll { $0.name == "p" }
        isComment = comments > 0 && blocks.isEmpty && open.isEmpty && ends == 0 && !isDrawn
        if !isDrawn && !isComment { return nil }
    }

    /// The cells of a table by row and column. Those that another one covers name it.
    static func grid<T>(_ rows: [[Cell]], _ make: (Cell) -> T) -> [[(
        cell: T?, row: Int, column: Int, across: Int, down: Int
    )]] {
        var at: [[(cell: T?, row: Int, column: Int, across: Int, down: Int)?]] = rows.map { _ in [] }
        // A cell can say it is wider than the table.
        var starts = 0
        for (r, row) in rows.enumerated() {
            var c = 0
            for x in row {
                while c < at[r].count, at[r][c] != nil { c += 1 }
                starts = max(starts, c + 1)
                let down = x.down == 0 ? rows.count - r : min(x.down, rows.count - r)
                let made = make(x)
                for i in r..<(r + down) {
                    for k in c..<(c + x.across) {
                        while at[i].count <= k { at[i].append(nil) }
                        if at[i][k] == nil { at[i][k] = (i == r && k == c ? made : nil, r, c, x.across, down) }
                    }
                }
                c += x.across
            }
        }
        var out: [[(cell: T?, row: Int, column: Int, across: Int, down: Int)]] = []
        var number: [Int: Int] = [:]
        // Rows in which no cell begins show nothing.
        let real = rows.indices.filter { r in at[r].contains { $0?.cell != nil } }
        for (n, r) in real.enumerated() { number[r] = n }
        for r in real {
            out.append(
                (0..<starts).map { c in
                    guard c < at[r].count, let x = at[r][c], let row = number[x.row] else {
                        return (nil, number[r]!, c, 1, 1)
                    }
                    return (
                        x.cell, row, x.column, min(x.across, starts - x.column),
                        real.count { $0 >= x.row && $0 < x.row + x.down }
                    )
                })
        }
        return out
    }
}
