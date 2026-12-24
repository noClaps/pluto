import AppKit
import CodeEditTextView

/// The code of one tab: gutter, text and what is drawn behind the text.
final class EditorView: NSView, DocumentObserver, TextViewDelegate {
    let document: Document, textView = CodeTextView(), scroll = NSScrollView(), gutter = Gutter()
    /// Set when this shows excerpts of other files.
    let excerpts: Excerpts?
    /// Made when first needed, so that showing a file doesn't wait for its panels.
    private(set) var madeAssist: Assist?
    var assist: Assist {
        if let a = madeAssist { return a }
        let a = Assist(self)
        madeAssist = a
        return a
    }
    private(set) lazy var live = LiveMarkdown(self)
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
    private var base: String?, baseLoaded = false, diffing = false, observers: [Any] = [], colouredVersion = -1,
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
        on(NSView.boundsDidChangeNotification, scroll.contentView) {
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
        document.storage.beginEditing()
        var all: [NSAttributedString.Key: Any] = [.font: font, .askedFont: font, .paragraphStyle: style]
        if document.editors.isEmpty { all[.foregroundColor] = Theme.plain }
        document.storage.addAttributes(all, range: .init(location: 0, length: document.storage.length))
        substituteFonts(for: font)
        document.storage.endEditing()
        textView.lineHeight = (Metrics.lineHeight * Settings.fontSize).rounded() / natural
        textView.layoutManager.resetEstimates()
        if window != nil, document.language?.id == "markdown" { live.refresh() }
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
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            colour()
            if document.language?.id == "markdown" { live.refresh() }
            loadBase()
            if ["markdown", "latex"].contains(document.language?.id) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MathPictures.shared.warmUp() }
            }
        } else {
            madeAssist?.close()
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
        let line = d.lines.full(d.lines.line(at: range.location))
        coloured.remove(integersIn: Range(line.union(.init(location: range.location, length: string.length)))!)
        if source !== self { textView.selectionManager.shift(for: range, replacementLength: string.length) }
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
        if colourTime < 0.0025 || length < 20_000 || Document.patience > 1 {
            let t = CACurrentMediaTime()
            let found = todo.map { document.colours(in: $0) ?? [] }
            colourTime = CACurrentMediaTime() - t
            paint(todo, found)
            return
        }
        guard !colouringLater else { return }
        colouringLater = true
        let version = document.version
        let work = tree.colouring(todo, of: document.text.copy() as! NSString, lines: document.lines)
        DispatchQueue.global(qos: .userInteractive).async {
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
        func set(_ r: NSRange, _ c: NSColor) {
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
            document.storage.removeAttribute(
                .underlineStyle, range: .init(location: 0, length: document.storage.length))
            document.storage.removeAttribute(
                .strikethroughStyle, range: .init(location: 0, length: document.storage.length))
        }
        recolour()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if window != nil, live.isOn { live.refresh() }
    }

    // MARK: Scrolling with a preview
    /// The line at the top, with how far it has gone by as a fraction.
    var topLine: Double {
        get {
            let y = scroll.contentView.bounds.minY + Metrics.textTop
            guard y > 0, let l = textView.layoutManager.textLineForPosition(y) else {
                return y <= 0 ? 0 : Double(document.lines.count)
            }
            return Double(l.index) + Double(max(0, min(1, (y - l.yPos) / max(1, l.height))))
        }
        set {
            guard let l = textView.layoutManager.textLineForIndex(min(document.lines.count - 1, max(0, Int(newValue))))
            else { return }
            let y = newValue <= 0 ? 0 : l.yPos + l.height * CGFloat(newValue - floor(newValue))
            let clip = scroll.contentView
            clip.scroll(
                to: .init(
                    x: clip.bounds.minX, y: min(y, max(0, textView.frame.height - clip.bounds.height)) - Metrics.textTop
                ))
            scroll.reflectScrolledClipView(clip)
        }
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
    func reveal(line: Int, column: Int = 0) {
        reveal(.init(location: document.lines.offset(line: line, column: column, in: document.text), length: 0))
    }

    // MARK: Git
    func loadBase() {
        guard excerpts == nil, let url = document.url, document.storage.length < 2_000_000 else { return }
        DispatchQueue.global(qos: .utility).async {
            let b = Core.gitBase(url)
            DispatchQueue.main.async { [weak self] in
                self?.base = b
                self?.baseLoaded = true
                self?.updateDiff()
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
        guard let base, h.oldCount > 0 else { return "" }
        let t = base as NSString
        let l = LineIndex(t)
        let a = l.start(h.oldStart)
        return t.substring(
            with: .init(location: a, length: l.content(h.oldStart + h.oldCount - 1, in: t).upperBound - a))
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
            let a = l.start(h.start)
            let last = h.start + h.count - 1
            range = .init(location: a, length: l.content(last, in: document.text).upperBound - a)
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
                gutter.needsDisplay = true
            }
            return
        }
        diffing = true
        let text = document.text.copy() as! String
        let version = document.version
        DispatchQueue.global(qos: .userInitiated).async {
            let h = Core.diff(base, text)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                diffing = false
                if h != hunks {
                    hunks = h
                    gutter.needsDisplay = true
                }
                if document.version != version { updateDiff() }
            }
        }
    }
}

/// Git bar, line number, then a fold arrow while the pointer is over it.
final class Gutter: NSView {
    weak var editor: EditorView?
    private var hover = false { didSet { if hover != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(.init(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseExited(with e: NSEvent) { hover = false }
    private var top: CGFloat { (editor?.scroll.contentView.bounds.minY ?? 0) }
    override func mouseDown(with e: NSEvent) {
        guard let editor else { return }
        let p = convert(e.locationInWindow, from: nil)
        let text = editor.textView
        guard let l = text.layoutManager.textLineForPosition(max(0, p.y + top)) else { return }
        let line = editor.document.lines.line(at: l.range.location)
        if let x = editor.excerpts {
            // Above the first lines of a gap, or below the last ones.
            if x.expand(header: line)
                || (p.y + top > l.yPos + l.height / 2 && p.x > bounds.width - 20 && x.expandBelow(line: line))
            {
                text.matches = x.allMatches
                editor.recolour()
                needsDisplay = true
                return
            }
        }
        if editor.madeAssist?.fixes.contains(line) ?? false, p.x >= 14, p.x <= bounds.width - 20 {
            editor.assist.showActions()
            return
        }
        if p.x < 14, let h = editor.hunk(at: line) {
            OldText.show(h, in: editor, at: .init(x: 0, y: l.yPos - top, width: 12, height: l.height), of: self)
            return
        }
        if p.x > bounds.width - 20 {
            text.toggleFold(line: line)
        } else {
            text.selectionManager.setSelectedRange(l.range, pivot: l.range.location)
            window?.makeFirstResponder(text)
        }
    }
    override func draw(_ dirty: NSRect) {
        guard let editor else { return }
        let layout = editor.textView.layoutManager!
        let doc = editor.document
        let w = bounds.width
        let top = self.top
        guard let visible = editor.textView.visibleTextRange else { return }
        let folds =
            hover && editor.excerpts == nil ? editor.document.tree?.folds(in: visible, doc.text, doc.lines) ?? [:] : [:]
        let selections = editor.textView.selectionManager.textSelections
        let currents = Set(selections.map { doc.lines.line(at: min($0.head, doc.lines.length)) })
        let plain = selections.allSatisfy { $0.range.isEmpty }
        let font = NSFont.monospacedDigitSystemFont(ofSize: Settings.fontSize - 2, weight: .regular)
        let normal = layout.estimateLineHeight()
        for l in layout.linesStartingAt(max(0, top), until: top + bounds.height) {
            let line = doc.lines.line(at: l.range.location)
            let y = l.yPos - top
            let h = l.data.lineFragments.first?.height ?? l.height
            let current = currents.contains(line)
            if editor.excerpts?.isHeader(line) ?? false {
                Theme.guide.setFill()
                NSRect(x: 0, y: y, width: w, height: l.height).fill()
                continue
            }
            if current && plain {
                Theme.currentLine.setFill()
                NSRect(x: 0, y: y, width: w, height: l.height).fill()
            }
            // Below the last excerpt there is no line to count.
            guard let number = editor.excerpts.map({ $0.sourceLine(line) }) ?? line else { continue }
            let s = NSAttributedString(
                string: "\(number + 1)",
                attributes: [.font: font, .foregroundColor: current ? NSColor.labelColor : NSColor.tertiaryLabelColor])
            let size = s.size()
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
                var at = y + (h - size.height) / 2
                if let f = l.data.lineFragments.first?.data, f.scaledHeight > normal + 1, f.descent > 0,
                    !editor.live.isBlock(line)
                {
                    at = y + (f.scaledHeight + f.height) / 2 - f.descent - font.ascender
                }
                s.draw(at: .init(x: w - 22 - size.width, y: at))
            }
            let folded = editor.textView.isFolded(line)
            if folded || (folds[line] != nil) {
                let p = NSBezierPath()
                let m = NSPoint(x: w - 12, y: y + h / 2)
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
            for hunk in editor.hunks {
                if hunk.count > 0, line >= hunk.start, line < hunk.start + hunk.count {
                    (hunk.oldCount == 0 ? NSColor.systemGreen : .systemOrange).setFill()
                    NSRect(x: 4, y: y, width: 3, height: l.height).fill()
                } else if hunk.count == 0,
                    line == hunk.start || (line == hunk.start - 1 && hunk.start == doc.lines.count)
                {
                    let e = line == hunk.start ? y : y + l.height
                    let p = NSBezierPath()
                    p.move(to: .init(x: 4, y: e - 4))
                    p.line(to: .init(x: 10, y: e))
                    p.line(to: .init(x: 4, y: e + 4))
                    p.close()
                    NSColor.systemRed.setFill()
                    p.fill()
                }
            }
        }
    }
}
