import AppKit
import CodeEditTextView
import TreeSitter

extension LiveMarkdown {
    /// What is folded: the HTML that starts it, and everything from there to the end of the details.
    func folded(_ text: NSString) -> [(head: NSRange, body: NSRange)] {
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
    /// The HTML tables with blank lines that can be drawn.
    func splits(_ text: NSString) -> [SplitTable] {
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
    func read(_ r: NSRange, _ text: NSString, in sides: [HTMLSide] = []) -> HTMLPage? {
        HTMLPage.read(text.substring(with: r), masked: splits(text).first { $0.range == r }?.masked, in: sides)
    }
    /// Code without what its block's quote or list puts before each line.
    func code(_ r: NSRange, in text: NSString) -> String {
        text.substring(with: r).split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.replacing(#/^\s*(?:>\s?)+/#, with: "")
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func sized(_ p: HTMLPage.Picture, _ i: NSImage) -> NSSize {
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
            x.parse(t, within: TimeLimit.once)
            let all = NSRange(location: 0, length: t.length)
            for (r, c) in x.colours(in: all, of: t, lines: LineIndex(t), within: TimeLimit.once) {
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
    /// The tags around a place that began in HTML above it and decide which side it is on.
    func sides(at o: Int, _ text: NSString) -> [HTMLSide] {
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
    func cellPicture(_ p: HTMLPage.Picture, _ r: NSRange, _ key: inout String) -> NSTextAttachment? {
        guard let u = address(p.source) else { return nil }
        guard let i = LivePictures.shared.picture(u, for: self) else {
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
    func linked(_ s: String) -> String {
        guard s.contains("["), let all = doc.tree?.notes(doc.text).addresses, !all.isEmpty else { return s }
        return s.replacing(#/\[([^\[\]]+)\](?:\[([^\[\]]*)\])?(?![\(\[:])/#) { m in
            let name = m.2.flatMap { $0.isEmpty ? nil : $0 } ?? m.1
            return all[LiveNotes.label(String(name))].map { "[\(m.1)](<\($0)>)" } ?? String(m.0)
        }
    }
    func html(_ page: HTMLPage, at r: NSRange) -> (all: [LiveHTML.Part], key: String) {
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
}
