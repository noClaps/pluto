import AppKit
import CodeEditTextView

/// One line, or all old lines, of the coloured block behind a change. The block starts at the bar in the gutter and ends
/// a little before the edge of the view, with round corners there.
struct ChangeBlock {
    /// Where the bar is in the gutter, and the space after the block.
    static let left: CGFloat = 4, right: CGFloat = 6
    /// All of the view's width.
    let rect: NSRect
    let isTop: Bool, isBottom: Bool
    /// With `covering`, the background hides what is drawn outside the block, such as the current line's colour.
    func fill(_ colour: NSColor, covering: Bool = false) {
        let r: CGFloat = 5
        var block = rect
        block.size.width -= Self.right
        // Corners that should be square are out of sight.
        let shape = NSBezierPath(
            roundedRect: .init(
                x: block.minX - 2 * r, y: block.minY - (isTop ? 0 : 2 * r), width: block.width + 2 * r,
                height: block.height + (isTop ? 0 : 2 * r) + (isBottom ? 0 : 2 * r)), xRadius: r, yRadius: r)
        NSGraphicsContext.saveGraphicsState()
        rect.clip()
        if covering {
            let outside = NSBezierPath(rect: rect.insetBy(dx: -3 * r, dy: -3 * r))
            outside.append(shape)
            outside.windingRule = .evenOdd
            Theme.background.setFill()
            outside.fill()
        }
        colour.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Changes since the last commit that are shown in the text: the old lines in red, above the new ones in green.
final class Changes {
    unowned let editor: EditorView
    private(set) var open: [Core.Hunk] = []
    /// The last commit's text.
    private(set) var old: (text: NSString, lines: LineIndex)?
    /// Parsed whole when first needed, since what a line means can depend on those before it.
    private var parsed: Syntax?
    private var foundMaths: [MathRange]?
    private var oldMaths: [MathRange] {
        if foundMaths == nil { foundMaths = old.map { LiveMarkdown.formulas(in: $0.text) } }
        return foundMaths ?? []
    }
    private var oldSyntax: Syntax? {
        guard let language = editor.document.language, let old, old.text.length < 300_000 else { return nil }
        if let parsed, parsed.language.id == language.id { return parsed }
        parsed = Syntax(language)
        parsed?.parse(old.text, within: TimeLimit.once)
        return parsed
    }
    private struct Shown {
        let hunk: Core.Hunk, view: OldLines
        /// The line it is above, or below if there is none after it.
        var line: TextLine?, isBelow = false
    }
    private var shown: [Shown] = []
    /// What is different in the new lines, from the start of the first one.
    private var words: [Int: [NSRange]] = [:]
    private var madeButtons: ChangeButtons?
    private var wrapped: CGFloat?, lastLeft: CGFloat = 0, lastWidth: CGFloat = 0
    private var text: CodeTextView { editor.textView }
    private var layout: TextLayoutManager { text.layoutManager }
    init(_ e: EditorView) { editor = e }

    var views: [NSView] { [madeButtons].compactMap { $0 } + shown.map(\.view) }
    func isOpen(_ h: Core.Hunk) -> Bool { open.contains(h) }
    func oldRange(_ h: Core.Hunk) -> NSRange {
        guard let old, h.oldCount > 0 else { return .init(location: 0, length: 0) }
        return old.lines.content(h.oldStart...h.oldStart + h.oldCount - 1, in: old.text)
    }

    // MARK: Opening and closing
    /// Opens these, or closes them if any is open.
    func toggle(_ h: [Core.Hunk]) {
        if h.contains(where: isOpen) { set(open.filter { !h.contains($0) }) } else { open(h) }
    }
    func open(_ h: [Core.Hunk]) {
        guard !h.isEmpty else { return }
        let lines = editor.document.lines
        for h in h { text.unfold(containing: lines.start(min(h.start, lines.count - 1))) }
        set(editor.hunks.filter { isOpen($0) || h.contains($0) })
    }
    @discardableResult func closeAll() -> Bool {
        guard !open.isEmpty else { return false }
        set([])
        return true
    }
    /// What is at the top of the view stays there.
    private func set(_ h: [Core.Hunk]) {
        let view = text.visibleRect
        let top = layout.linesStartingAt(max(0, view.minY), until: view.maxY).first { $0.yPos >= view.minY }
        open = h
        renew()
        guard let top, let now = layout.textLineForIndex(top.index), now.yPos != top.yPos else { return }
        text.updateFrameIfNeeded()
        let clip = editor.scroll.contentView
        clip.scroll(to: .init(x: clip.bounds.minX, y: clip.bounds.minY + now.yPos - top.yPos))
        editor.scroll.reflectScrolledClipView(clip)
    }
    /// The text was compared again. A change that grew, shrank or met another one stays open.
    func update() {
        guard !open.isEmpty else { return }
        let new = editor.hunks.filter { h in
            open.contains { $0.oldStart <= h.oldStart + h.oldCount && h.oldStart <= $0.oldStart + $0.oldCount }
        }
        // Old lines that are still the same need no new view.
        guard new.count == open.count,
            zip(new, open).allSatisfy({ $0.oldStart == $1.oldStart && $0.oldCount == $1.oldCount })
        else {
            open = new
            renew()
            return
        }
        open = new
        shown = zip(new.filter { $0.oldCount > 0 }, shown).map { .init(hunk: $0, view: $1.view) }
        for s in shown { s.view.isWhole = s.hunk.count == 0 }
        arrange()
    }
    func baseChanged() {
        old = editor.base.map { ($0 as NSString, LineIndex($0 as NSString)) }
        parsed = nil
        foundMaths = nil
        open = []
        renew()
    }

    /// Makes the views of old lines again.
    func renew() {
        guard !open.isEmpty || !shown.isEmpty else { return }
        shown.forEach { $0.view.removeFromSuperview() }
        shown = open.filter { $0.oldCount > 0 }.map { .init(hunk: $0, view: makeView($0)) }
        arrange()
    }
    private func makeView(_ h: Core.Hunk) -> OldLines {
        let range = oldRange(h)
        let s = NSMutableAttributedString(string: old!.text.substring(with: range), attributes: text.typingAttributes)
        s.addAttribute(.foregroundColor, value: Theme.plain, range: .init(location: 0, length: s.length))
        if let syntax = oldSyntax {
            for (r, c) in syntax.colours(in: range, of: old!.text, lines: old!.lines, within: TimeLimit.once) {
                guard let r = r.intersection(range) else { continue }
                s.addAttribute(
                    .foregroundColor, value: c, range: .init(location: r.location - range.location, length: r.length))
            }
        }
        if editor.live.isWanted {
            for r in oldCode(in: range) {
                s.addAttribute(
                    .font, value: LiveMarkdown.font(Settings.fontSize, mono: true),
                    range: .init(location: r.location - range.location, length: r.length))
            }
        }
        wrapped = text.wrapLines ? layout.wrapLinesWidth : nil
        let v = OldLines(
            s, count: h.oldCount, line: layout.estimateLineHeight(), left: layout.edgeInsets.left, wrap: wrapped)
        v.isWhole = h.count == 0
        return v
    }
    /// What live Markdown shows in a fixed-width font: code, tables and formulas.
    private func oldCode(in range: NSRange) -> [NSRange] {
        guard let old, let syntax = oldSyntax else { return [] }
        let items = syntax.live(in: range, old.text, old.lines).items.filter {
            switch $0.kind {
            case .code, .source, .key: true
            default: false
            }
        }
        return (items.map(\.range) + oldMaths.map(\.range)).compactMap {
            $0.intersection(range)
        }
    }
    /// Leaves room for the old lines, and compares words.
    private func arrange() {
        let lines = editor.document.lines
        let count = lines.count
        words = [:]
        for h in open where h.count == h.oldCount && h.count <= 5 && h.start + h.count <= count {
            let new = lines.content(h.start...h.start + h.count - 1, in: editor.document.text)
            guard new.length < 5000, oldRange(h).length < 5000 else { continue }
            let d = Self.differences(editor.oldText(h), editor.document.text.substring(with: new))
            words[h.start] = d.new
            shown.first { $0.hunk == h }?.view.words = d.old
        }
        layout.setSpaces(
            shown.map {
                $0.hunk.start < count
                    ? .init(line: $0.hunk.start, above: $0.view.height)
                    : .init(line: count - 1, above: 0, below: $0.view.height)
            })
        for i in shown.indices {
            shown[i].isBelow = shown[i].hunk.start >= count
            let line = min(shown[i].hunk.start, count - 1)
            shown[i].line = layout.textLineForIndex(line).flatMap { $0.index == line ? $0.data : nil }
        }
        layout.minimumWidth = shown.map(\.view.wanted).max() ?? 0
        text.updateFrameIfNeeded()
        text.needsLayout = true
        text.needsDisplay = true
        editor.gutter.needsDisplay = true
        place()
    }
    /// Text that differs, word by word.
    static func differences(_ old: String, _ new: String) -> (old: [NSRange], new: [NSRange]) {
        func split(_ s: String) -> [(text: Substring, range: NSRange)] {
            var out: [(Substring, NSRange)] = []
            var at = s.startIndex
            func kind(_ c: Character) -> Int { c.isLetter || c.isNumber || c == "_" ? 0 : c.isWhitespace ? 1 : 2 }
            while at < s.endIndex {
                let k = kind(s[at])
                var to = s.index(after: at)
                while k < 2, to < s.endIndex, kind(s[to]) == k { to = s.index(after: to) }
                out.append((s[at..<to], NSRange(at..<to, in: s)))
                at = to
            }
            return out
        }
        let (a, b) = (split(old), split(new))
        var out: (old: [NSRange], new: [NSRange]) = ([], [])
        func add(_ r: NSRange, _ to: inout [NSRange]) {
            if let l = to.last, l.upperBound == r.location { to[to.count - 1] = l.union(r) } else { to.append(r) }
        }
        let d = b.map(\.text).difference(from: a.map(\.text))
        for case .remove(let i, _, _) in d.removals { add(a[i].range, &out.old) }
        for case .insert(let i, _, _) in d.insertions { add(b[i].range, &out.new) }
        return out
    }

    // MARK: Showing
    /// Old lines move with the line they belong to.
    func place() {
        guard !open.isEmpty else {
            madeButtons?.isHidden = true
            return
        }
        if let wrapped, abs(wrapped - layout.wrapLinesWidth) > 0.5 {
            self.wrapped = layout.wrapLinesWidth
            DispatchQueue.main.async { [weak self] in self?.renew() }
        }
        let view = text.visibleRect
        // The end of the blocks stays at the edge of the view.
        if view.minX != lastLeft || view.width != lastWidth {
            (lastLeft, lastWidth) = (view.minX, view.width)
            text.needsDisplay = true
            shown.forEach { $0.view.needsDisplay = true }
        }
        var seen: Set<ObjectIdentifier> = []
        for l in layout.linesStartingAt(max(0, view.minY), until: view.maxY)
        where l.data.spaceAbove > 0 || l.data.spaceBelow > 0 {
            for s in shown where s.line === l.data {
                let v = s.view
                let y = s.isBelow ? l.textY + l.textHeight : l.yPos
                let f = NSRect(x: 0, y: y, width: max(text.frame.width, view.width), height: v.height)
                if v.frame != f { v.frame = f }
                if v.superview !== text { text.addSubview(v) }
                seen.insert(ObjectIdentifier(v))
            }
        }
        for s in shown { s.view.isHidden = !seen.contains(ObjectIdentifier(s.view)) }
        placeButtons()
    }
    /// From the first old line to the last new one.
    private func extent(_ h: Core.Hunk) -> NSRect? {
        let count = editor.document.lines.count
        guard let a = layout.textLineForIndex(min(h.start, count - 1)) else { return nil }
        var top = h.oldCount > 0 ? a.yPos : a.textY
        var bottom = a.textY
        if h.start >= count {
            top = a.textY + a.textHeight
            bottom = a.yPos + a.height
        } else if h.count > 0, let b = layout.textLineForIndex(min(h.start + h.count, count) - 1) {
            bottom = b.textY + b.textHeight
        }
        return .init(x: 0, y: top, width: text.frame.width, height: bottom - top)
    }
    /// Where the pointer is over the text.
    var pointer: NSPoint? { didSet { if !open.isEmpty { placeButtons() } } }
    /// The buttons are on the change under the pointer, or else the one with the cursor.
    func placeButtons() {
        let view = text.visibleRect
        let line = editor.document.lines.line(at: min(editor.cursor, editor.document.lines.length))
        let found =
            pointer.flatMap { p in open.first { extent($0).map { $0.minY <= p.y && p.y < $0.maxY } ?? false } }
            ?? editor.hunk(at: line).flatMap { isOpen($0) ? $0 : nil }
        guard let h = found, let e = extent(h), e.maxY > view.minY, e.minY < view.maxY else {
            madeButtons?.isHidden = true
            return
        }
        let b = madeButtons ?? ChangeButtons(self)
        madeButtons = b
        b.hunk = h
        if b.superview !== text || text.subviews.last !== b { text.addSubview(b) }
        let z = b.fittingSize
        b.frame = .init(
            x: view.maxX - z.width - 12, y: max(e.minY, min(max(e.minY, view.minY), e.maxY - z.height)), width: z.width,
            height: z.height)
        b.isHidden = false
    }
    /// The new lines in green. The old ones have their own views.
    func draw() {
        guard !open.isEmpty else { return }
        let lines = editor.document.lines
        let view = text.visibleRect
        for l in layout.linesStartingAt(max(0, view.minY), until: view.maxY) {
            let line = lines.line(at: l.range.location)
            guard let h = open.first(where: { line >= $0.start && line < $0.start + $0.count }) else { continue }
            ChangeBlock(
                rect: .init(x: view.minX, y: l.textY, width: view.width, height: l.textHeight),
                isTop: h.oldCount == 0 && line == h.start, isBottom: line == h.start + h.count - 1
            ).fill(Theme.added, covering: true)
        }
        Theme.addedWord.setFill()
        for (line, ranges) in words where line < lines.count {
            let a = lines.start(line)
            for r in ranges where a + r.upperBound <= lines.length {
                let range = NSRange(location: a + r.location, length: r.length)
                for q in layout.rectsFor(range: range) where q.intersects(view) {
                    q.insetBy(dx: 0, dy: 1).fill(round: 3)
                }
            }
        }
    }

    // MARK: Going from one to the next
    /// Puts the cursor on the next or previous change, around the ends of the file.
    func go(_ d: Int, from h: Core.Hunk? = nil) {
        let all = editor.hunks
        guard !all.isEmpty else {
            NSSound.beep()
            return
        }
        let lines = editor.document.lines
        let line = h?.start ?? lines.line(at: min(editor.cursor, lines.length))
        let to = d > 0 ? all.first { $0.start > line } ?? all[0] : all.last { $0.start < line } ?? all[all.count - 1]
        if h != nil { open([to]) }
        editor.jump(to: lines.start(min(to.start, lines.count - 1)), .step)
    }
}

/// Lines of the last commit in the text. They can be selected and copied, but not changed.
private final class OldLines: NSTextView {
    let height: CGFloat, wanted: CGFloat
    private let line: CGFloat
    var words: [NSRange] = [] { didSet { if words != oldValue { needsDisplay = true } } }
    /// Whether no new lines follow.
    var isWhole = false { didSet { if isWhole != oldValue { needsDisplay = true } } }
    init(_ s: NSMutableAttributedString, count: Int, line: CGFloat, left: CGFloat, wrap: CGFloat?) {
        self.line = line
        let all = NSRange(location: 0, length: s.length)
        let first = s.length > 0 ? s.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil
        let font = first ?? .systemFont(ofSize: 12)
        let natural = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        if s.length > 0 {
            let p = (s.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle ?? .default)
                .mutableCopy() as! NSMutableParagraphStyle
            p.minimumLineHeight = line
            p.maximumLineHeight = line
            // Extra height goes above the text, but half of it belongs below.
            s.addAttributes([.paragraphStyle: p, .baselineOffset: (line - natural) / 2], range: all)
        }
        let storage = NSTextStorage(attributedString: s)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let far = CGFloat.greatestFiniteMagnitude
        let box = NSTextContainer(size: .init(width: wrap ?? far, height: far))
        box.lineFragmentPadding = 0
        layout.addTextContainer(box)
        layout.ensureLayout(for: box)
        let used = layout.usedRect(for: box)
        // An empty last line has no height of its own here.
        height = wrap == nil ? CGFloat(count) * line : max(CGFloat(count) * line, (used.height / line).rounded() * line)
        wanted = wrap == nil ? used.width : 0
        super.init(frame: .init(x: 0, y: 0, width: 100, height: height), textContainer: box)
        self.storage = storage
        isEditable = false
        isRichText = false
        drawsBackground = false
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainerInset = .init(width: left, height: 0)
        setAccessibilityLabel("Before")
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Only this keeps it, unlike what a text view makes itself.
    private var storage: NSTextStorage?
    override func draw(_ dirty: NSRect) {
        // Not `visibleRect`, which ends where the view is scrolled out of sight.
        let seen = superview.map { convert($0.visibleRect, from: $0) } ?? bounds
        ChangeBlock(
            rect: .init(x: seen.minX, y: 0, width: seen.width, height: bounds.height), isTop: true, isBottom: isWhole
        ).fill(Theme.deleted)
        Theme.deletedWord.setFill()
        if let layoutManager, let textContainer {
            for w in words {
                let g = layoutManager.glyphRange(forCharacterRange: w, actualCharacterRange: nil)
                layoutManager.enumerateEnclosingRects(
                    forGlyphRange: g, withinSelectedGlyphRange: .init(location: NSNotFound, length: 0), in: textContainer
                ) { r, _ in
                    r.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y).insetBy(dx: 0, dy: 1)
                        .fill(round: 3)
                }
            }
        }
        super.draw(dirty)
    }
    /// Typing is for the text around it, which the cursor goes back to.
    override func keyDown(with e: NSEvent) {
        guard let text = superview as? CodeTextView else { return }
        window?.makeFirstResponder(text)
        text.keyDown(with: e)
    }
    override func menu(for e: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        return m
    }
}

/// Revert, and arrows to the next and previous change.
private final class ChangeButtons: NSView {
    private unowned let changes: Changes
    var hunk: Core.Hunk?
    init(_ c: Changes) {
        changes = c
        super.init(frame: .zero)
        wantsLayer = true
        func button(_ title: String, _ sym: String?, _ tip: String, _ a: Selector) -> NSButton {
            flatButton(title, sym, tip: tip, target: self, action: a)
        }
        let s = hstack(
            [
                button("Revert", nil, "Put the last commit’s text back", #selector(revert)),
                button("", "arrow.down", "Next Change (⌘F8)", #selector(next)),
                button("", "arrow.up", "Previous Change (⇧⌘F8)", #selector(previous)),
            ], spacing: 1)
        addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: topAnchor), s.bottomAnchor.constraint(equalTo: bottomAnchor),
            s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            s.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        Theme.background.setFill()
        p.fill()
        NSColor.separatorColor.setStroke()
        p.stroke()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with e: NSEvent) {}
    @objc private func revert() { if let hunk { changes.editor.revert(hunk) } }
    @objc private func next() { changes.go(1, from: hunk) }
    @objc private func previous() { changes.go(-1, from: hunk) }
}
