import AppKit
import CodeEditTextView

extension CodeTextView {
    static func hintText(_ s: String) -> NSAttributedString {
        .init(
            string: s,
            attributes: [
                .font: NSFont.systemFont(ofSize: Settings.fontSize - 2), .foregroundColor: NSColor.tertiaryLabelColor,
            ])
    }
    /// Names of parameters belong to what follows, so the cursor goes after them. Types belong to what comes before.
    static func leads(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).hasSuffix(":") }
    private func drawHints(_ v: NSRange) {
        guard Settings.inlayHints else { return }
        textStorage.enumerateAttribute(.hint, in: v) { s, r, _ in
            guard let s = s as? String, let q = layoutManager.rectForOffset(r.location) else { return }
            let t = Self.hintText(s)
            let z = t.size()
            t.draw(at: .init(x: Self.leads(s) ? q.maxX - z.width - 2 : q.maxX + 2, y: q.midY - z.height / 2))
        }
    }
    /// The bars of quotes, the background of code, and keys.
    private func drawDecor(_ v: NSRange, behind: Bool) {
        guard editor?.live.isOn ?? false else { return }
        let left = layoutManager.edgeInsets.left
        let right = max(left + 120, (enclosingScrollView?.contentSize.width ?? frame.width) - Metrics.liveMargin)
        var y = visibleRect.minY
        while y < visibleRect.maxY, let l = layoutManager.textLineForPosition(y), l.height > 0 {
            if l.range.length > 0, l.range.location < ns.length,
                let d = textStorage.attribute(.liveDecor, at: l.range.location, effectiveRange: nil) as? LiveDecor
            {
                // On whole pixels, so that no seam shows between lines.
                let a = (l.textY * 2).rounded() / 2
                let r = NSRect(x: left, y: a, width: right - left, height: ((l.textY + l.textHeight) * 2).rounded() / 2 - a)
                if behind { d.drawCode(r) } else { d.drawBars(r) }
            }
            // Below the text the last line is found again.
            let next = l.yPos + l.height + 0.01
            guard next > y else { break }
            y = next
        }
        textStorage.enumerateAttribute(.liveKey, in: v) { k, r, _ in
            guard k != nil else { return }
            for q in layoutManager.rectsFor(range: r) {
                let t =
                    layoutManager.textOffsetAtPoint(.init(x: q.minX + 1, y: q.midY)).flatMap(
                        layoutManager.textRectForOffset) ?? q
                let b = NSBezierPath(
                    roundedRect: .init(x: q.minX - 2.5, y: t.minY + 0.5, width: q.width + 5, height: t.height - 1),
                    xRadius: 4, yRadius: 4)
                if behind {
                    Theme.soft.setFill()
                    b.fill()
                } else {
                    Theme.quoteBar.setStroke()
                    b.stroke()
                }
            }
        }
    }
    /// Core Text leaves this out.
    private func drawStruck(_ v: NSRange) {
        guard doc.language?.id == "markdown" else { return }
        textStorage.enumerateAttribute(.strikethroughStyle, in: v) { s, r, _ in
            guard s != nil else { return }
            NSColor.secondaryLabelColor.setFill()
            for q in layoutManager.rectsFor(range: r) {
                let mid =
                    layoutManager.textOffsetAtPoint(.init(x: q.minX + 1, y: q.midY)).flatMap(
                        layoutManager.textRectForOffset)?.midY ?? q.midY
                NSRect(x: q.minX, y: mid.rounded(), width: q.width, height: 1).fill()
            }
        }
    }
    private func drawProblems(_ v: NSRange) {
        guard let all = editor?.problems(in: v) else { return }
        let tall = Settings.fontSize / 13
        // Errors last, so they stay on top.
        for (r, p) in all.sorted(by: { $0.value.severity > $1.value.severity }) where p.severity <= 3 {
            // An empty range still needs something to look at.
            var r = r
            if r.length == 0 {
                r =
                    r.location < ns.length && ns.character(at: r.location) != 10
                    ? .init(location: r.location, length: 1)
                    : r.location > 0 ? .init(location: r.location - 1, length: 1) : r
            }
            guard r.length > 0, let part = r.intersection(v), part.length > 0 else { continue }
            p.colour.setStroke()
            for q in layoutManager.rectsFor(range: part) where q.maxY > visibleRect.minY && q.minY < visibleRect.maxY {
                let b = NSBezierPath()
                let y = q.maxY - 2.5 * tall
                var x = q.minX
                var up = true
                b.move(to: .init(x: x, y: y))
                let end = max(q.maxX, q.minX + 4)
                while x < end {
                    let n = min(x + 2.5 * tall, end)
                    b.curve(
                        to: .init(x: n, y: y),
                        controlPoint1: .init(x: x + (n - x) / 3, y: y + (up ? -1.7 : 1.7) * tall),
                        controlPoint2: .init(x: x + 2 * (n - x) / 3, y: y + (up ? -1.7 : 1.7) * tall))
                    x = n
                    up.toggle()
                }
                b.lineWidth = 1.1 * tall
                b.stroke()
            }
        }
    }
    func updateMarks() {
        bracket = []
        if ranges.count > 1 { return }
        newest = nil
        guard let r = ranges.first, r.isEmpty, let tree = doc.tree else { return }
        for at in [r.location, r.location - 1] where at >= 0 && at < ns.length && "()[]{}".contains(character(at)) {
            if let p = tree.partner(of: at) {
                bracket = [.init(location: at, length: 1), .init(location: p, length: 1)]
                return
            }
        }
    }
    /// Other uses of the word under the cursor, or of the selection.
    private func occurrences(in visible: NSRange) -> [NSRange] {
        guard ranges.count == 1, let s = ranges.first, editor?.excerpts == nil,
            let w = s.isEmpty ? wordRange(at: s.location) : s, w.length > 1, w.length < 200
        else { return [] }
        let word = ns.substring(with: w)
        guard !word.contains("\n"), !word.allSatisfy(\.isWhitespace),
            s.isEmpty ? !(word.first?.isNumber ?? true) : wordRange(at: w.location) == w
        else { return [] }
        if s.isEmpty {
            let c = textStorage.attribute(.foregroundColor, at: w.location, effectiveRange: nil) as? NSColor
            if c === Theme.keyword || c === Theme.preprocessor || doc.tree?.isText(at: w.location + 1) ?? true {
                return []
            }
        }
        let out = ns.ranges(of: word, in: visible).filter { wordRange(at: $0.location) == $0 && $0 != s }
        return out.count > 1 || !s.isEmpty ? out : []
    }
    override func draw(_ dirty: NSRect) {
        guard editor != nil, let visible = visibleTextRange else {
            super.draw(dirty)
            return
        }
        drawDecor(visible, behind: true)
        super.draw(dirty)
        drawDecor(visible, behind: false)
        editor?.excerpts?.drawHeaders(in: self)
        editor?.changes.draw()
        drawGuides()
        func fill(_ r: NSRange, _ c: NSColor) {
            c.setFill()
            for q in layoutManager.rectsFor(range: r) {
                NSBezierPath(roundedRect: q.insetBy(dx: 0, dy: 1), xRadius: 3, yRadius: 3).fill()
            }
        }
        // A server knows which uses are really the same name. Until it answers, nothing is claimed.
        for r in editor?.assist.uses
            ?? (ranges.first?.isEmpty ?? false && editor?.assist.hasUses ?? false ? [] : occurrences(in: visible))
        where r.intersection(visible) != nil { fill(r, Theme.occurrence) }
        if !matches.isEmpty {
            var i = matches.firstSorted { $0.upperBound > visible.location }
            let selected = Set(ranges)
            while i < matches.count, matches[i].location < visible.upperBound {
                if !selected.contains(matches[i]) { fill(matches[i], Theme.match) }
                i += 1
            }
        }
        for r in bracket where r.upperBound <= ns.length {
            fill(r, Theme.occurrence.blended(withFraction: 0.4, of: .systemGray) ?? Theme.occurrence)
        }
        drawSpaces(visible)
        drawHints(visible)
        drawProblems(visible)
        drawStruck(visible)
        if let link, link.upperBound <= ns.length {
            NSColor.linkColor.setFill()
            for q in layoutManager.rectsFor(range: link) {
                NSRect(x: q.minX, y: q.maxY - 3, width: q.width, height: 1).fill()
            }
        }
    }
    private var charWidth: CGFloat { (" " as NSString).size(withAttributes: [.font: font]).width }
    private func drawGuides() {
        guard !(doc.language?.prose ?? true), editor?.excerpts == nil else { return }
        let w = doc.indentation.width
        let cw = charWidth
        let count = doc.lines.count
        /// Columns of leading space, or nil for a blank line.
        func depth(_ l: Int) -> Int? {
            let r = doc.lines.content(l, in: ns)
            var n = 0
            for i in r.location..<r.upperBound {
                switch ns.character(at: i) {
                case 32: n += 1
                case 9: n += w - n % w
                default: return n
                }
            }
            return nil
        }
        Theme.guide.setFill()
        for line in layoutManager.linesStartingAt(visibleRect.minY, until: visibleRect.maxY) {
            let l = doc.lines.line(at: line.range.location)
            var d = depth(l) ?? -1
            if d < 0 {  // blank lines continue the guides around them
                var a = l - 1
                var b = l + 1
                while a >= max(0, l - 60), depth(a) == nil { a -= 1 }
                while b < min(count, l + 60), depth(b) == nil { b += 1 }
                d = min(a >= 0 ? depth(a) ?? 0 : 0, b < count ? depth(b) ?? 0 : 0)
            }
            var x = 0
            while x < d {
                NSRect(x: CGFloat(x) * cw, y: line.textY, width: 1, height: line.textHeight).fill()
                x += w
            }
        }
    }
    /// Spaces and tabs show only while selected.
    private func drawSpaces(_ visible: NSRange) {
        NSColor.tertiaryLabelColor.set()
        for s in ranges where !s.isEmpty {
            guard let r = s.intersection(visible), r.length < 20000 else { continue }
            for i in r.location..<r.upperBound {
                let c = ns.character(at: i)
                guard c == 32 || c == 9, let q = layoutManager.textRectForOffset(i) else { continue }
                if c == 32 {
                    NSBezierPath(ovalIn: .init(x: q.midX - 1, y: q.midY - 1, width: 2, height: 2)).fill()
                } else {
                    let p = NSBezierPath()
                    p.move(to: .init(x: q.minX + 3, y: q.midY))
                    p.line(to: .init(x: q.maxX - 3, y: q.midY))
                    p.line(to: .init(x: q.maxX - 6, y: q.midY - 2.5))
                    p.move(to: .init(x: q.maxX - 3, y: q.midY))
                    p.line(to: .init(x: q.maxX - 6, y: q.midY + 2.5))
                    p.lineWidth = 1
                    p.stroke()
                }
            }
        }
    }
}
