import AppKit
import CodeEditTextView

/// The code of one tab: gutter, text and what is drawn behind the text.
final class EditorView: NSView, DocumentObserver, TextViewDelegate {
    let document: Document, textView = CodeTextView(), scroll = NSScrollView(), gutter = Gutter()
    /// Set when this shows excerpts of other files.
    let excerpts: Excerpts?
    /// Whether this shows a Markdown file, and not parts of some.
    var isMarkdown: Bool { document.language?.id == "markdown" && excerpts == nil }
    /// Made when first needed, so that showing a file doesn't wait for its panels.
    private(set) var madeAssist: Assist?
    var assist: Assist {
        if let a = madeAssist { return a }
        let a = Assist(self)
        madeAssist = a
        return a
    }
    private(set) lazy var live = LiveMarkdown(self)
    private(set) lazy var changes = Changes(self)
    /// What servers found wrong, in this view's positions.
    func problems(in r: NSRange? = nil) -> [(range: NSRange, value: Problem)] {
        let r = r ?? .init(location: 0, length: document.storage.length)
        if let excerpts { return excerpts.problems(in: r) }
        return document.problems.list().filter {
            $0.range.location <= r.upperBound && $0.range.upperBound >= r.location
        }
    }
    func problems(near o: Int) -> [NSRange] {
        problems(in: .init(location: o, length: 0)).map(\.range).filter { $0.length > 0 }
    }
    var moved: () -> Void = {}, edited: () -> Void = {}
    private(set) var hunks: [Core.Hunk] = []
    /// The last commit's text.
    private(set) var base: String?
    private var baseLoaded = false, diffing = false, observers: [Any] = [], colouredVersion = -1,
        coloured = IndexSet()
    private var gutterWidth: NSLayoutConstraint!
    override var isFlipped: Bool { true }

    init(_ d: Document, excerpts x: Excerpts? = nil) {
        document = d
        excerpts = x
        super.init(frame: .init(x: 0, y: 0, width: 600, height: 400))
        textView.editor = self
        gutter.editor = self
        textView.layoutManager.isWaiting = true
        textView.setTextStorage(d.storage)
        textView.setUndoManager(d.undo)
        textView.delegate = self
        textView.selectionManager.insertionPointColor = .controlAccentColor
        textView.selectionManager.selectedLineBackgroundColor = Theme.currentLine
        textView.wrapLines = d.language?.prose ?? false
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = .init(top: Metrics.textTop, left: 0, bottom: 0, right: 0)
        scroll.contentView.postsBoundsChangedNotifications = true
        for v in [scroll, gutter] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        gutterWidth = gutter.widthAnchor.constraint(equalToConstant: Metrics.gutterWidth)
        NSLayoutConstraint.activate([
            gutterWidth, gutter.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        applyFont()
        textView.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        d.editors.forEach { $0.recolour() }  // attaching to the text reset its colours
        d.observe(self)
        func on(_ n: Notification.Name, _ o: Any?, _ f: @escaping (EditorView) -> Void) {
            observers.append(
                NotificationCenter.default.addObserver(forName: n, object: o, queue: nil) { [weak self] _ in
                    if let self { f(self) }
                })
        }
        textView.layoutManager.didContinueLayout = { [weak self] in
            guard let self else { return }
            colour()
            gutter.needsDisplay = true
            textView.needsDisplay = true
        }
        textView.layoutManager.didLayOutLines = { [weak self] in
            self?.changes.place()
            self?.madeAssist?.follow()
        }
        on(NSView.boundsDidChangeNotification, scroll.contentView) {
            $0.madeAssist?.follow()
            $0.colour()
            $0.gutter.needsDisplay = true
        }
        on(TextSelectionManager.selectionChangedNotification, textView.selectionManager) { $0.selectionMoved() }
        on(TextView.textDidChangeNotification, textView) { $0.textChanged() }
        on(Settings.fontChanged, nil) { $0.applyFont() }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func applyFont() {
        let mono = NSFont.monospacedSystemFont(ofSize: Settings.fontSize, weight: .regular)
        let font = live.isWanted ? LiveMarkdown.font(Settings.fontSize) : mono
        let natural = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let style = NSMutableParagraphStyle()
        style.tabStops = []
        style.defaultTabInterval =
            (" " as NSString).size(withAttributes: [.font: mono]).width * CGFloat(document.indentation.width)
        textView.typingAttributes = [
            .font: font, .askedFont: font, .foregroundColor: Theme.plain, .paragraphStyle: style,
        ]
        textView.layoutManager.isWaiting = true
        let margin = live.isWanted ? Metrics.liveMargin : 0
        if textView.textInsets.right != margin { textView.textInsets = .init(left: 0, right: margin) }
        document.storage.beginEditing()
        var all: [NSAttributedString.Key: Any] = [.font: font, .askedFont: font, .paragraphStyle: style]
        if document.editors.isEmpty { all[.foregroundColor] = Theme.plain }
        document.storage.addAttributes(all, range: .init(location: 0, length: document.storage.length))
        substituteFonts(for: font)
        document.storage.endEditing()
        textView.lineHeight = (Metrics.lineHeight * Settings.fontSize).rounded() / natural
        textView.layoutManager.resetEstimates()
        if window != nil, document.language?.id == "markdown" { live.refresh() }
        changes.renew()
        textView.updateFrameIfNeeded()
        gutter.needsDisplay = true
    }
    /// Hebrew and Arabic words get their font here in very long lines, which are laid out whole. macOS finds the same one, but looks for it again for every word.
    private func substituteFonts(for font: NSFont) {
        let s = document.storage
        let text = document.text
        guard s.length < 1_000_000 else { return }
        func script(_ c: unichar) -> Int? {
            (0x05D0...0x05EA).contains(c) ? 0 : (0x0620...0x064A).contains(c) ? 1 : nil
        }
        let found = ["\u{5D0}", "\u{627}"].map { c -> NSFont in
            let a = NSMutableAttributedString(string: c, attributes: [.font: font])
            a.fixFontAttribute(in: .init(location: 0, length: 1))
            return a.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        }
        for l in 0..<document.lines.count {
            let r = document.lines.content(l, in: text)
            guard r.length > 4096 else { continue }
            var c = [unichar](repeating: 0, count: r.length)
            var at = 0
            text.getCharacters(&c, range: r)
            while at < c.count {
                guard let k = script(c[at]) else {
                    at += 1
                    continue
                }
                let a = at
                while at < c.count, script(c[at]) == k { at += 1 }
                s.addAttribute(.font, value: found[k], range: .init(location: r.location + a, length: at - a))
            }
        }
    }
    override func layout() {
        super.layout()
        scroll.layoutSubtreeIfNeeded()
        textView.updateFrameIfNeeded()
        colour()
        gutter.needsDisplay = true
        comeBack()
        madeAssist?.follow()
    }
    override func viewDidHide() {
        super.viewDidHide()
        madeAssist?.leave()
    }
    /// What was in view when another tab was shown: the cursor or else the first line, and how far below the top it was.
    private var place: (offset: Int?, below: CGFloat, x: CGFloat)?, isBack = false
    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        // Search results and lists scroll by themselves. A place that wasn't returned to yet still counts.
        guard new == nil, window != nil, excerpts == nil, place == nil else { return }
        isBack = false
        let view = scroll.contentView.bounds
        if let r = textView.layoutManager.rectForOffset(cursor), r.maxY > view.minY, r.minY < view.maxY {
            place = (nil, r.minY - view.minY, view.minX)
        } else if let l = textView.layoutManager.textLineForPosition(max(0, view.minY)) {
            place = (l.range.location, l.yPos - view.minY, view.minX)
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            colour()
            if document.language?.id == "markdown" { live.refresh() }
            loadBase()
            isBack = true
            needsLayout = true
        } else {
            madeAssist?.close()
        }
    }
    private func comeBack() {
        guard isBack, let p = place, window != nil, bounds.height > 0 else { return }
        place = nil
        // The text may have been formatted, and was measured before the view had its size. Laying out lines moves others,
        // so repeat until it stays.
        let clip = scroll.contentView
        for _ in 0..<5 {
            textView.updateFrameIfNeeded()
            let offset = min(p.offset ?? cursor, document.storage.length)
            guard let r = textView.layoutManager.rectForOffset(offset) else { return }
            // In a smaller window the cursor stays in view.
            let below = p.offset == nil ? min(p.below, max(0, clip.bounds.height - r.height)) : p.below
            let to = clip.constrainBoundsRect(
                .init(origin: .init(x: p.x, y: r.minY - below), size: clip.bounds.size)
            ).origin
            if abs(to.y - clip.bounds.minY) < 0.5, abs(to.x - clip.bounds.minX) < 0.5 { break }
            clip.scroll(to: to)
            scroll.reflectScrolledClipView(clip)
            textView.layoutManager.layoutLines()
        }
    }

    // MARK: Following the document
    func textView(_ v: TextView, shouldReplaceContentsIn r: NSRange, with s: String) -> Bool {
        excerpts?.mayEdit(r) ?? true
    }
    func textView(_ v: TextView, didReplaceContentsIn r: NSRange, with s: String) {
        document.replaced(r, with: s, from: self)
        excerpts?.bufferReplaced(r, with: s as NSString)
    }
    private func textChanged() {
        document.finish()
        excerpts?.finishSources()
        assist.textChanged()
    }
    func document(_ d: Document, replaced range: NSRange, with string: NSString, from source: AnyObject?) {
        coloured.shift(startingAt: range.upperBound, by: string.length - range.length)
        assist.edited(range, string.length)
        live.edited(range, string.length)
        // Find searches again a moment later, but the text may be drawn before that.
        if !textView.matches.isEmpty { textView.matches.follow(range, by: string.length - range.length) }
        let line = d.lines.full(d.lines.line(at: range.location))
        coloured.remove(integersIn: Range(line.union(.init(location: range.location, length: string.length)))!)
        if source !== self { textView.selectionManager.shift(for: range, replacementLength: string.length) }
        if let at = place?.offset, at > range.location {
            place?.offset = at >= range.upperBound ? at + string.length - range.length : range.location
        }
    }
    func documentDidFinishEdit(_ d: Document) {
        coloured = []
        colour()
        gutter.needsDisplay = true
        textView.needsDisplay = true
        updateDiff()
        edited()
    }
    func documentStateDidChange(_ d: Document) { edited() }
    private var marksSeen = 0
    func documentMarksDidChange(_ d: Document) {
        textView.needsDisplay = true
        if d.marksVersion != marksSeen {
            marksSeen = d.marksVersion
            recolour()
        }
    }

    /// Embedded code was parsed in the background.
    func embeddedCodeArrived() {
        live.reread()
        recolour()
    }
    func recolour() {
        coloured = []
        colour()
    }

    private var colourTime = 0.0, colouringLater = false
    /// Colours what is visible and a screenful either side, once per version of the text. In a large file where that is slow
    /// it happens in the background, and what was coloured keeps its colours meanwhile.
    func colour() {
        guard window != nil else { return }
        textView.layOutLongLines()
        let visible = textView.visibleTextRanges
        let length = document.storage.length
        let margin = visible.count > 1 ? 500 : 2000
        var wanted = IndexSet()
        var near = wanted
        for r in visible {
            let a = max(0, r.location - margin)
            let b = min(length, r.upperBound + margin)
            if a < b {
                wanted.insert(integersIn: a..<b)
                near.insert(integersIn: max(a, r.location - margin / 2)..<min(b, r.upperBound + margin / 2))
            }
        }
        // Typing and scrolling move a little at a time, so it is done once for many small steps.
        guard !near.rangeView.allSatisfy({ coloured.contains(integersIn: $0) }) else { return }
        let todo = wanted.rangeView.filter { !coloured.contains(integersIn: $0) }.map { NSRange($0) }
        guard !todo.isEmpty else { return }
        if let excerpts {
            paint(todo, todo.map(excerpts.colours))
            return
        }
        if document.language == nil {
            paint(todo, todo.map { _ in [] })
            return
        }
        guard let tree = document.tree else { return }
        if colourTime < 0.0025 || length < 20_000 && colourTime < TimeLimit.atOnce || Document.patience > 1 {
            let t = CACurrentMediaTime()
            let found = todo.map { document.colours(in: $0) ?? [] }
            colourTime = CACurrentMediaTime() - t
            if !tree.ranOut {
                paint(todo, found)
                return
            }
        }
        guard !colouringLater else { return }
        colouringLater = true
        let version = document.version
        let work = tree.colouring(todo, of: document.text.copy() as! NSString, lines: document.lines)
        inDepth { [weak self] in
            let t = CACurrentMediaTime()
            let found = work()
            let took = CACurrentMediaTime() - t
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                colourTime = took
                paint(todo, found, from: 0, version)
            }
        }
    }
    /// Shows colours found in the background, as many as fit in a frame at a time, since the lines they are in are laid out again.
    private func paint(_ ranges: [NSRange], _ found: [[(NSRange, NSColor)]], from first: Int, _ version: Int) {
        var i = first
        let end = CACurrentMediaTime() + 0.006
        while i < ranges.count, document.version == version, i == first || CACurrentMediaTime() < end {
            paint([ranges[i]], [document.addServers(to: found[i], in: ranges[i])])
            textView.layOutLongLines()
            i += 1
        }
        if i < ranges.count, document.version == version {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { [weak self] in
                self?.paint(ranges, found, from: i, version)
            }
            return
        }
        colouringLater = false
        colour()  // the text or the view may have moved on
    }
    private func paint(_ ranges: [NSRange], _ found: [[(NSRange, NSColor)]]) {
        let storage = document.storage
        // Only touch what differs, because every change lays its line out again. Everything is read before anything is
        // written, because AppKit checks all attributes again on every read that follows a write.
        var changes: [(NSRange, NSColor)] = []
        let hasTones = live.isOn
        func set(_ r: NSRange, _ c: NSColor) {
            guard hasTones else { return put(r, c) }
            // Quotes and what is dimmed have colours of their own.
            storage.enumerateAttribute(.liveTone, in: r) { t, r, _ in
                guard let t = t as? LiveTone, t.isForAll || c === Theme.plain else { return put(r, c) }
                put(r, t.colour)
            }
        }
        func put(_ r: NSRange, _ c: NSColor) {
            var at = r.location
            while at < r.upperBound {
                var run = NSRange()
                let old =
                    storage.attribute(
                        .foregroundColor, at: at, longestEffectiveRange: &run,
                        in: .init(location: at, length: r.upperBound - at)) as? NSColor
                if old !== c { changes.append((run, c)) }
                at = max(at + 1, run.upperBound)
            }
        }
        // One edit for each range, since everything between the first and last change of an edit is laid out again.
        for (range, runs) in zip(ranges, found) {
            changes = []
            var at = range.location
            for (r, c) in runs {
                if r.location > at { set(.init(location: at, length: r.location - at), Theme.plain) }
                set(r, c)
                at = r.upperBound
            }
            if at < range.upperBound { set(.init(location: at, length: range.upperBound - at), Theme.plain) }
            guard !changes.isEmpty else { continue }
            storage.beginEditing()
            for (r, c) in changes { storage.addAttribute(.foregroundColor, value: c, range: r) }
            storage.endEditing()
        }
        for r in ranges {
            coloured.insert(integersIn: Range(r)!)
            if live.isOn { live.painted(r) }
        }
    }
    func liveChanged() {
        applyFont()
        if !live.isWanted {
            live.refresh()
            live.clear()
        }
        recolour()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if window != nil, live.isOn { live.refresh() }
    }

    // MARK: Cursor
    var cursor: Int { textView.selectionManager.textSelections.last?.head ?? 0 }
    var position: (line: Int, column: Int) {
        let l = document.lines.line(at: min(cursor, document.lines.length))
        return (l, cursor - document.lines.start(l))
    }
    private func selectionMoved() {
        textView.updateMarks()
        gutter.needsDisplay = true
        textView.needsDisplay = true
        assist.moved()
        live.moved()
        moved()
    }
    func reveal(_ range: NSRange, focus: Bool = true) {
        let r = NSRange(
            location: min(range.location, document.storage.length),
            length: min(range.length, max(0, document.storage.length - range.location)))
        layoutSubtreeIfNeeded()
        textView.unfold(containing: r.location)
        textView.selectionManager.setSelectedRange(r, pivot: r.location)
        textView.scrollToRange(r)
        if focus { window?.makeFirstResponder(textView) }
    }
    /// Goes to a place in this file that going back returns from, however near it is.
    func jump(to o: Int, _ m: History.Move = .jump) { step(to: .init(location: o, length: 0), m, focus: true) }
    func step(to r: NSRange, _ m: History.Move = .step, focus: Bool = false) {
        guard let w = window?.delegate as? ProjectWindow else { return reveal(r, focus: focus) }
        w.jump(m) { reveal(r, focus: focus) }
    }
    func reveal(line: Int, column: Int = 0) {
        reveal(.init(location: document.lines.offset(line: line, column: column, in: document.text), length: 0))
    }

    // MARK: Excerpts
    /// Opens the file that is shown here. From its name, that is at its first result.
    func openSource(at offset: Int) {
        guard let x = excerpts, let w = window?.delegate as? ProjectWindow else { return }
        let i = x.parts.firstIndex { $0.header.location == offset && $0.name > 0 }
        guard let (d, at) = x.source(of: i.flatMap { x.parts[$0].matches.first?.location } ?? offset) else { return }
        w.open(d, at: at)
    }
    /// Shows more of the file around this line. The cursor and what is on screen stay.
    func showMore(_ line: Int) {
        guard let x = excerpts else { return }
        let at = x.source(of: cursor), origin = scroll.contentView.bounds.origin
        guard x.expand(line) else { return }
        textView.matches = x.allMatches
        if let (d, o) = at, let r = x.cursor(for: d, o) {
            textView.selectionManager.setSelectedRange(r)
        }
        layoutSubtreeIfNeeded()
        textView.scroll(origin)
        recolour()
        gutter.needsDisplay = true
    }

    // MARK: Git
    func loadBase() {
        guard excerpts == nil, let url = document.url, document.storage.length < 2_000_000 else { return }
        // Reading what was committed runs nothing that would need trust.
        let git = Git(trusted: false)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let b = git?.base(url)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if b != base {
                    base = b
                    hunks = []
                    gutter.needsDisplay = true
                    changes.baseChanged()
                }
                baseLoaded = true
                updateDiff()
            }
        }
    }
    /// The change a gutter mark on this line stands for.
    func hunk(at line: Int) -> Core.Hunk? {
        hunks.first {
            $0.count > 0
                ? line >= $0.start && line < $0.start + $0.count
                : line == $0.start || (line == $0.start - 1 && $0.start == document.lines.count)
        }
    }
    /// The last commit's text for a change, without its final line break.
    func oldText(_ h: Core.Hunk) -> String {
        guard let old = changes.old, h.oldCount > 0 else { return "" }
        return old.text.substring(with: changes.oldRange(h))
    }
    /// Puts the last commit's text back, as one undoable step.
    func revert(_ h: Core.Hunk) {
        guard hunks.contains(h) else { return }  // the text changed meanwhile
        let l = document.lines
        let n = document.storage.length
        let nl = textView.layoutManager.detectedLineEnding.rawValue
        let old = oldText(h)
        var range: NSRange
        var string = old
        if h.count > 0 {
            let last = h.start + h.count - 1
            range = l.content(h.start...last, in: document.text)
            if h.oldCount == 0 {  // added lines go, together with one line break
                range = l.full(h.start).union(l.full(last))
                if last == l.count - 1, h.start > 0 {
                    let p = l.content(h.start - 1, in: document.text).upperBound
                    range = .init(location: p, length: n - p)
                }
            }
        } else if h.start < l.count {
            range = .init(location: l.start(h.start), length: 0)
            string += nl
        } else {
            range = .init(location: n, length: 0)
            string = nl + string
        }
        textView.apply([(range, string)], selections: [(.init(location: range.location, length: 0), nil)])
        textView.scrollSelectionToVisible()
        window?.makeFirstResponder(textView)
    }
    private func updateDiff() {
        guard baseLoaded, let base, !diffing else {
            if base == nil && !hunks.isEmpty {
                hunks = []
                changes.update()
                gutter.needsDisplay = true
            }
            return
        }
        diffing = true
        let text = document.text.copy() as! String
        let version = document.version
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let h = Core.diff(base, text)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                diffing = false
                let isCurrent = document.version == version
                // What is shown in the text has to fit it exactly.
                if isCurrent || changes.open.isEmpty {
                    if h != hunks {
                        hunks = h
                        gutter.needsDisplay = true
                    }
                    changes.update()
                }
                if !isCurrent { updateDiff() }
            }
        }
    }
}

/// Draws line numbers from the shapes of the ten digits, which are all equally wide. Laying each number out as text
/// took a sixth of the time that scrolling takes, for the same pixels.
struct Digits {
    let height: CGFloat, width: CGFloat, ascender: CGFloat
    private let font: CTFont, baseline: CGFloat
    private var glyphs = [CGGlyph](repeating: 0, count: 10)
    init(size: CGFloat) {
        let f = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        ascender = f.ascender
        height = NSAttributedString(string: "0", attributes: [.font: f]).size().height
        baseline = NSLayoutManager().defaultBaselineOffset(for: f)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "0123456789", attributes: [.font: f]))
        let run = (CTLineGetGlyphRuns(line) as! [CTRun])[0]
        CTRunGetGlyphs(run, .init(location: 0, length: 10), &glyphs)
        width = CTRunGetAdvancesPtr(run)?.pointee.width ?? CTLineGetTypographicBounds(line, nil, nil, nil) / 10
        // The font that has them, which differs from the one asked for by its features.
        font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
    }
    /// Draws a number that ends at `x` and has its top at `y`.
    func draw(_ number: Int, endingAt x: CGFloat, y: CGFloat, in context: CGContext) {
        var n = number
        var shapes: [CGGlyph] = [], places: [CGPoint] = []
        repeat {
            shapes.append(glyphs[n % 10])
            n /= 10
        } while n > 0
        let start = x - width * CGFloat(shapes.count)
        for i in shapes.indices {
            places.append(.init(x: start + CGFloat(shapes.count - 1 - i) * width, y: -(y + baseline)))
        }
        CTFontDrawGlyphs(font, shapes, places, shapes.count, context)
    }
}

/// Git bar, line number, then a fold arrow while the pointer is over it. Beside excerpts, the arrow is always there, the
/// numbers open the file, and small arrows show more of it.
final class Gutter: NSView {
    weak var editor: EditorView?
    private var hover = false { didSet { if hover != oldValue { needsDisplay = true } } }
    private enum Target: Equatable { case fold(Int), more(Int), number(Int) }
    /// What a click would do beside excerpts.
    private var pointed: Target? {
        didSet {
            guard pointed != oldValue else { return }
            needsDisplay = true
            (pointed == nil ? NSCursor.arrow : .pointingHand).set()
            toolTip =
                switch pointed {
                case .fold(let l):
                    (editor?.excerpts?.isCollapsed(l) ?? false ? "Show" : "Hide") + " Results (⌥ for All Files)"
                case .more: "Show More Lines"
                case .number: "Open File at This Line"
                case nil: nil
                }
        }
    }
    private func target(at p: NSPoint) -> Target? {
        guard let editor, let x = editor.excerpts, bounds.contains(p), p.y + top >= 0,
            let l = editor.textView.layoutManager.textLineForPosition(p.y + top)
        else { return nil }
        let line = editor.document.lines.line(at: l.range.location)
        if x.name(on: line) != nil { return .fold(line) }
        let more = x.more(line)
        if more.up || more.down, x.isHeader(line) || p.x > bounds.width - 20 { return .more(line) }
        return x.sourceLine(line) == nil || p.x > bounds.width - 20 ? nil : .number(line)
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        // The number of a line that is partly scrolled away would show in the bars above.
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(.init(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseMoved(with e: NSEvent) { pointed = target(at: convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) {
        hover = false
        pointed = nil
    }
    private var top: CGFloat { (editor?.scroll.contentView.bounds.minY ?? 0) }
    override func mouseDown(with e: NSEvent) {
        guard let editor else { return }
        let p = convert(e.locationInWindow, from: nil)
        let text = editor.textView
        guard let l = text.layoutManager.textLineForPosition(max(0, p.y + top)) else { return }
        let line = editor.document.lines.line(at: l.range.location)
        if editor.madeAssist?.fixes.contains(line) ?? false, p.x >= 14, p.x <= bounds.width - 20 {
            editor.assist.showActions()
            return
        }
        if let x = editor.excerpts {
            let target = target(at: p)
            pointed = nil
            window?.makeFirstResponder(text)
            switch target {
            case .fold(let l):
                x.collapse(
                    !x.isCollapsed(l), at: e.modifierFlags.contains(.option) ? nil : editor.document.lines.start(l))
            case .more(let l): editor.showMore(l)
            case .number(let l): editor.openSource(at: editor.document.lines.start(l))
            case nil: break
            }
            return
        }
        if p.x < 14, let h = editor.hunk(at: line) {
            editor.changes.toggle([h])
            return
        }
        // Old lines have no number and nothing to fold.
        if p.y + top < l.textY || p.y + top >= l.textY + l.textHeight, l.data.spaceAbove + l.data.spaceBelow > 0 { return }
        if p.x > bounds.width - 20 {
            text.toggleFold(line: line)
        } else {
            text.selectionManager.setSelectedRange(l.range, pivot: l.range.location)
            window?.makeFirstResponder(text)
        }
    }
    private var digits = (size: CGFloat(0), made: Digits(size: 11))
    override func draw(_ dirty: NSRect) {
        guard let editor, let context = NSGraphicsContext.current?.cgContext else { return }
        let layout = editor.textView.layoutManager!
        if digits.size != Settings.fontSize { digits = (Settings.fontSize, Digits(size: Settings.fontSize - 2)) }
        let digits = digits.made
        let grey = NSColor.tertiaryLabelColor.cgColor, strong = NSColor.labelColor.cgColor
        let doc = editor.document
        let w = bounds.width
        let top = self.top
        guard let visible = editor.textView.visibleTextRange else { return }
        let folds =
            hover && editor.excerpts == nil ? editor.document.tree?.folds(in: visible, doc.text, doc.lines) ?? [:] : [:]
        let selections = editor.textView.selectionManager.textSelections
        let currents = Set(selections.map { doc.lines.line(at: min($0.head, doc.lines.length)) })
        let plain = selections.allSatisfy { $0.range.isEmpty }
        let normal = layout.estimateLineHeight()
        func arrow(_ y: CGFloat, folded: Bool) {
            let p = NSBezierPath()
            let m = NSPoint(x: w - 12, y: y)
            if folded {
                p.move(to: .init(x: m.x - 1.5, y: m.y - 3.5))
                p.line(to: .init(x: m.x + 2, y: m.y))
                p.line(to: .init(x: m.x - 1.5, y: m.y + 3.5))
            } else {
                p.move(to: .init(x: m.x - 3.5, y: m.y - 2))
                p.line(to: .init(x: m.x, y: m.y + 1.5))
                p.line(to: .init(x: m.x + 3.5, y: m.y - 2))
            }
            NSColor.secondaryLabelColor.setStroke()
            p.lineWidth = 1.3
            p.stroke()
        }
        for l in layout.linesStartingAt(max(0, top), until: top + bounds.height) {
            let line = doc.lines.line(at: l.range.location)
            let y = l.textY - top
            let height = l.textHeight
            layout.restore(l)
            let h = l.data.lineFragments.first?.height ?? height
            let current = currents.contains(line)
            let isHeader = editor.excerpts?.isHeader(line) ?? false
            if isHeader || current && plain {
                (isHeader ? Theme.guide : Theme.currentLine).setFill()
                NSRect(x: 0, y: y, width: w, height: height).fill()
            }
            if let x = editor.excerpts {
                let more = x.more(line)
                if x.name(on: line) != nil {
                    arrow(y + h / 2, folded: x.isCollapsed(line))
                } else if more.up || more.down {
                    let i = image(
                        more.up && more.down ? "arrow.up.and.down" : more.up ? "arrow.up" : "arrow.down",
                        "Show More Lines"
                    ).withSymbolConfiguration(
                        .init(pointSize: 9, weight: .medium).applying(
                            .init(paletteColors: [pointed == .more(line) ? .labelColor : .secondaryLabelColor])))!
                    let s = i.size
                    i.draw(
                        in: .init(x: w - 12 - s.width / 2, y: y + (h - s.height) / 2, width: s.width, height: s.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
                if isHeader { continue }
            }
            // Below the last excerpt there is no line to count.
            guard let number = editor.excerpts.map({ $0.sourceLine(line) }) ?? line else { continue }
            // A line with a fix shows a lightbulb instead of its number, which the status bar has too.
            if editor.madeAssist?.fixes.contains(line) ?? false,
                let bulb = image("lightbulb.fill", "Code Actions").withSymbolConfiguration(
                    .init(pointSize: Settings.fontSize - 2, weight: .regular).applying(
                        .init(paletteColors: [.systemYellow])))
            {
                let b = bulb.size
                bulb.draw(
                    in: .init(x: w - 22 - b.width, y: y + (h - b.height) / 2, width: b.width, height: b.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                // On a line that is taller than usual, the number stands where the text does.
                var at = y + (h - digits.height) / 2
                if let f = l.data.lineFragments.first?.data, f.scaledHeight > normal + 1, f.descent > 0,
                    !editor.live.isBlock(line)
                {
                    at = y + (f.scaledHeight + f.height) / 2 - f.descent - digits.ascender
                }
                context.saveGState()
                context.setFillColor(current || pointed == .number(line) ? strong : grey)
                context.textMatrix = .init(scaleX: 1, y: -1)
                digits.draw(number + 1, endingAt: w - 22, y: at, in: context)
                context.restoreGState()
            }
            let folded = editor.textView.isFolded(line)
            if folded || folds[line] != nil { arrow(y + h / 2, folded: folded) }
            for hunk in editor.hunks {
                let isOpen = editor.changes.isOpen(hunk)
                let isAdded = hunk.count > 0 && line >= hunk.start && line < hunk.start + hunk.count
                let isBelow = hunk.start == doc.lines.count && line == hunk.start - 1
                let colour: NSColor =
                    hunk.oldCount == 0 ? .systemGreen : hunk.count == 0 ? .systemRed : .systemOrange
                if isAdded {
                    if isOpen {
                        // The current line's colour does not go past the bar.
                        Theme.background.setFill()
                        NSRect(x: 0, y: y, width: ChangeBlock.left, height: height).fill()
                        Theme.added.setFill()
                        NSRect(x: ChangeBlock.left, y: y, width: w - ChangeBlock.left, height: height)
                            .fill(using: .sourceOver)
                    }
                    colour.setFill()
                    NSRect(x: ChangeBlock.left, y: y, width: 3, height: height).fill()
                }
                guard hunk.oldCount > 0, line == hunk.start || isBelow else { continue }
                if isOpen {
                    let space =
                        isBelow
                        ? NSRect(x: 0, y: y + height, width: w, height: l.data.spaceBelow)
                        : NSRect(x: 0, y: y - l.data.spaceAbove, width: w, height: l.data.spaceAbove)
                    let block = NSRect(
                        x: ChangeBlock.left, y: space.minY, width: w - ChangeBlock.left, height: space.height)
                    Theme.deleted.setFill()
                    block.fill(using: .sourceOver)
                    colour.setFill()
                    NSRect(x: block.minX, y: block.minY, width: 3, height: block.height).fill()
                } else if hunk.count == 0 {
                    let e = isBelow ? y + height : y
                    let p = NSBezierPath()
                    p.move(to: .init(x: 4, y: e - 4))
                    p.line(to: .init(x: 10, y: e))
                    p.line(to: .init(x: 4, y: e + 4))
                    p.close()
                    colour.setFill()
                    p.fill()
                }
            }
        }
    }
}
