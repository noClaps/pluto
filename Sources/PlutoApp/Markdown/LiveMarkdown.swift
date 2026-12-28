import AppKit
import CodeEditTextView

extension NSAttributedString.Key {
    /// The font that was asked for. AppKit replaces `.font` where it has no letters for the text, as in Hebrew or emoji.
    static let askedFont = Self("PlutoAskedFont")
}
/// Shows Markdown the way it reads: styled, and with its own characters hidden wherever the cursor is not.
final class LiveMarkdown {
    unowned let editor: EditorView
    var observers: [Any] = [], cursors: [NSRange] = [], waiting = IndexSet(), later = false, updating = false
    /// Whether to scroll to the cursor once the mouse is up.
    var reveals = false
    static let limit = 200_000, longLine = 8000
    /// The details that were folded, by where their tags start.
    var closed: Set<Int> = []
    var bodies: (version: Int, closed: Set<Int>, all: [(head: NSRange, body: NSRange)]) = (-1, [], [])
    var tables: (version: Int, all: [SplitTable]) = (-1, [])
    var turns: (version: Int, all: [(at: Int, sides: [HTMLSide])]) = (-1, [])
    init(_ e: EditorView) {
        editor = e
        observers.append(
            NotificationCenter.default.addObserver(forName: LivePictures.changed, object: nil, queue: nil) {
                [weak self] _ in self?.arrived()
            })
    }
    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        DispatchQueue.main.async { LivePictures.shared.editorClosed() }
    }
    var doc: Document { editor.document }
    var view: CodeTextView { editor.textView }
    var isWanted: Bool { doc.isLive && editor.isMarkdown }
    var isOn: Bool { isWanted && doc.tree != nil }
    var dark: Bool { editor.effectiveAppearance.isDark }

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
                if reveals {
                    reveals = false
                    view.scrollSelectionToVisible()
                }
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
    var math: (version: Int, ranges: [MathRange]) = (-1, [])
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
    var fresh: (version: Int, ranges: IndexSet) = (-1, [])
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
                guard let p = LivePictures.shared.picture(u, for: self) else {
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
                guard let image = LivePictures.shared.picture(u, for: self) else {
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
    func apply(_ want: [(range: NSRange, key: String, make: () -> LiveMark)], in r: NSRange) {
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
        if widths.count > 2000 { widths = [:] }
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
}
extension MathPictures.Picture {
    /// Display math between words has no baseline of its own, so it is centred on theirs.
    fileprivate func display(_ on: Bool) -> Self {
        var p = self
        if on || baseline == 0 { p.baseline = size.height / 2 + 4 }
        return p
    }
}
