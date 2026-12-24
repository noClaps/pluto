import AppKit
import PDFKit
import UniformTypeIdentifiers

/// An open item inside a pane.
final class Tab {
    enum Kind {
        case file(Document)
        case search(SearchView)
        case list(ListView)
        case other(OtherFileView)
        case preview(PreviewView)
    }
    let kind: Kind, view: NSView
    var temporary = false
    init(_ d: Document) {
        kind = .file(d)
        view = EditorView(d)
    }
    init(_ s: SearchView) {
        kind = .search(s)
        view = s
    }
    init(_ l: ListView) {
        kind = .list(l)
        view = l
    }
    init(_ p: PreviewView) {
        kind = .preview(p)
        view = p
    }
    init(other u: URL) {
        let v = OtherFileView(u.standardizedFileURL.resolvingSymlinksInPath())
        kind = .other(v)
        view = v
    }
    var document: Document? { if case .file(let d) = kind { d } else { nil } }
    var editor: EditorView? { (view as? EditorView) ?? (view as? SearchView)?.editor ?? (view as? ListView)?.editor }
    var url: URL? {
        switch kind {
        case .file(let d): d.url
        case .other(let o): o.url
        case .search, .list, .preview: nil
        }
    }
    var name: String {
        switch kind {
        case .file(let d): d.name
        case .search(let s): s.title
        case .list(let l): l.title
        case .other(let o): o.url.lastPathComponent
        case .preview(let p): p.title
        }
    }
    var isDirty: Bool {
        switch kind {
        case .file(let d): d.isDirty
        case .search(let s): s.excerpts.isDirty
        case .list(let l): l.excerpts.isDirty
        case .other, .preview: false
        }
    }
    var isDeleted: Bool { if case .other(let o) = kind { o.isDeleted } else { document?.conflict == .deleted } }
    var icon: NSImage {
        if case .search = kind {
            image("magnifyingglass").withSymbolConfiguration(.init(pointSize: 11, weight: .regular))!
        } else if case .list(let l) = kind {
            image(l.isProblems ? "exclamationmark.triangle" : "list.bullet").withSymbolConfiguration(
                .init(pointSize: 11, weight: .regular))!
        } else if case .preview = kind {
            image("eye").withSymbolConfiguration(.init(pointSize: 11, weight: .regular))!
        } else {
            FileIcon.image(name, side: 14)
        }
    }
}

/// What a tab strip shows for one tab.
struct TabItem: Equatable {
    var name: String, folder = "", temporary = false, dirty = false, deleted = false, icon: NSImage
    /// Tabs with the same name also show their folder.
    static func items(_ tabs: [Tab]) -> [TabItem] {
        let counts = Dictionary(grouping: tabs, by: \.name).mapValues { Set($0.map { $0.url?.path ?? "" }).count }
        return tabs.map { t in
            .init(
                name: t.name,
                folder: counts[t.name]! > 1 ? t.url?.deletingLastPathComponent().lastPathComponent ?? "" : "",
                temporary: t.temporary, dirty: t.isDirty, deleted: t.isDeleted, icon: t.icon)
        }
    }
}

private final class TabButton: NSView {
    private(set) var item: TabItem, selected: Bool
    var index = 0
    unowned let strip: TabStrip
    var hover = false { didSet { refresh() } }
    let x = NSButton(), dot = symbol("circle.fill", size: 7)
    private let title = NSTextField(labelWithString: ""), icon = NSImageView()
    override var mouseDownCanMoveWindow: Bool { false }
    init(_ i: TabItem, index n: Int, selected s: Bool, strip p: TabStrip) {
        item = i
        index = n
        selected = s
        strip = p
        super.init(frame: .init(x: 0, y: 0, width: Metrics.tabMinWidth, height: Metrics.tabHeight))
        title.maximumNumberOfLines = 1
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        x.image = image("xmark", "Close Tab")
        x.symbolConfiguration = .init(pointSize: 8, weight: .semibold)
        x.isBordered = false
        x.contentTintColor = .secondaryLabelColor
        x.target = self
        x.action = #selector(close)
        x.refusesFirstResponder = true
        let end = NSView()
        end.translatesAutoresizingMaskIntoConstraints = false
        for v in [x, dot] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            end.addSubview(v)
            NSLayoutConstraint.activate([
                v.centerXAnchor.constraint(equalTo: end.centerXAnchor),
                v.centerYAnchor.constraint(equalTo: end.centerYAnchor),
            ])
        }
        icon.contentTintColor = .secondaryLabelColor
        let mid = hstack([icon, title], spacing: 5)
        addSubview(mid)
        addSubview(end)
        NSLayoutConstraint.activate([
            end.widthAnchor.constraint(equalToConstant: 14), end.heightAnchor.constraint(equalToConstant: 14),
            end.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            end.centerYAnchor.constraint(equalTo: centerYAnchor),
            mid.centerYAnchor.constraint(equalTo: centerYAnchor),
            mid.leadingAnchor.constraint(greaterThanOrEqualTo: end.trailingAnchor, constant: 3),
            mid.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
        let centre = mid.centerXAnchor.constraint(equalTo: centerXAnchor)
        centre.priority = .defaultHigh
        centre.isActive = true
        setAccessibilityRole(.radioButton)
        setAccessibilityElement(true)
        label()
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Shows another state of the tab, changing only what is different.
    func update(_ i: TabItem, index n: Int, selected s: Bool) {
        let old = item
        let was = selected
        item = i
        index = n
        selected = s
        if (old.name, old.folder, old.temporary, old.deleted) != (i.name, i.folder, i.temporary, i.deleted) || s != was
            || old.icon !== i.icon
        {
            label()
        }
        if old.dirty != i.dirty || s != was { refresh() }
    }
    private func label() {
        let i = item
        let colour: NSColor = selected ? .labelColor : .secondaryLabelColor
        var font = NSFont.systemFont(ofSize: Metrics.uiSize)
        if i.temporary { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        let a = NSMutableAttributedString(
            string: i.folder.isEmpty ? "" : i.folder + "/",
            attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor])
        a.append(
            .init(
                string: i.name,
                attributes: [
                    .font: font, .foregroundColor: colour,
                    .strikethroughStyle: i.deleted ? NSUnderlineStyle.single.rawValue : 0,
                ]))
        let one = NSMutableParagraphStyle()
        one.lineBreakMode = .byTruncatingMiddle
        a.addAttribute(.paragraphStyle, value: one, range: .init(location: 0, length: a.length))
        title.attributedStringValue = a
        icon.image = i.icon
        toolTip = i.folder.isEmpty ? i.name : "\(i.folder)/\(i.name)"
        setAccessibilityLabel(i.name)
        setAccessibilityValue(selected ? 1 : 0)
    }
    func refresh() {
        x.isHidden = !hover
        dot.isHidden = !item.dirty || hover
        needsDisplay = true
    }
    @objc func close() { strip.onClose(index) }
    override func accessibilityPerformPress() -> Bool {
        strip.onSelect(index)
        return true
    }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(.init(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseExited(with e: NSEvent) { hover = false }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { strip.onKeep(index) } else { strip.press(index, e) }
    }
    override func otherMouseDown(with e: NSEvent) { close() }
    override func draw(_ r: NSRect) {
        guard selected || hover else { return }
        // In light mode a tab at the end of the bar would be white on white, so the bar's grey shows around it.
        let r = bounds.insetBy(dx: 2, dy: 2)
        (selected ? dyn(0xFFFFFF, 0x4A4A50) : .quinaryLabelColor).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
    }
}

private final class Capsule: NSView {
    let scroll = NSScrollView(), row = NSView()
    var active = 0
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.documentView = row
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        scroll.wantsLayer = true
        scroll.layer?.masksToBounds = true
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        scroll.frame = bounds
        scroll.layer?.cornerRadius = bounds.height / 2
        let n = CGFloat(max(1, row.subviews.count))
        let w = max(Metrics.tabMinWidth, bounds.width / n)
        row.frame = .init(x: 0, y: 0, width: max(bounds.width, w * n), height: bounds.height)
        for (i, v) in row.subviews.enumerated() {
            v.frame = .init(x: CGFloat(i) * w, y: 0, width: w, height: bounds.height)
        }
        if row.subviews.indices.contains(active) { row.scrollToVisible(row.subviews[active].frame) }
    }
    override func draw(_ r: NSRect) {
        dyn(0xE4E4E7, 0x2E2E33).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}

/// The row at the top of a pane.
final class TabStrip: FillView, NSDraggingSource {
    private(set) var items: [TabItem] = []
    private(set) var active = 0
    var onSelect: (Int) -> Void = { _ in }, onClose: (Int) -> Void = { _ in }, onKeep: (Int) -> Void = { _ in },
        onDrag: (Int) -> Void = { _ in }, onDragEnd: () -> Void = {}
    /// Panes at the top of the window use the toolbar-sized row.
    var tall = true { didSet { if tall != oldValue { build() } } }
    private let arrows = NSSegmentedControl()
    private var backAction: Selector?, forwardAction: Selector?
    var canGoBack = false { didSet { arrows.setEnabled(canGoBack, forSegment: 0) } }
    var canGoForward = false { didSet { arrows.setEnabled(canGoForward, forSegment: 1) } }
    @objc private func travel() {
        if let a = arrows.selectedSegment == 0 ? backAction : forwardAction {
            NSApp.sendAction(a, to: target, from: self)
        }
    }
    private let capsule = Capsule(), start = NSLayoutGuide(), newTab: Selector, target: AnyObject, newTip: String,
        buttons: [NSButton]
    lazy var startInset = start.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6)
    private lazy var height = heightAnchor.constraint(equalToConstant: Metrics.topRowHeight)
    private var extras: [NSView] = []
    init(
        target t: AnyObject, newTab n: Selector, tip: String = "New Tab", back b: Selector? = nil,
        forward f: Selector? = nil, buttons: [NSButton] = []
    ) {
        newTab = n
        newTip = tip
        self.buttons = buttons
        target = t
        super.init(Theme.background)
        addLayoutGuide(start)
        startInset.isActive = true
        start.widthAnchor.constraint(equalToConstant: 0).isActive = true
        height.isActive = true
        // Back and forward, joined as in Safari.
        arrows.segmentCount = 2
        arrows.trackingMode = .momentary
        arrows.borderShape = .capsule
        arrows.controlSize = .regular
        arrows.refusesFirstResponder = true
        for (i, (s, l)) in [("chevron.left", "Back"), ("chevron.right", "Forward")].enumerated() {
            arrows.setImage(image(s, l), forSegment: i)
            arrows.setToolTip(l, forSegment: i)
        }
        backAction = b
        forwardAction = f
        arrows.target = self
        arrows.action = #selector(travel)
        arrows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(capsule)
        build()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func build() {
        extras.forEach { $0.removeFromSuperview() }
        extras = []
        capsule.removeFromSuperview()
        capsule.removeConstraints(capsule.constraints)
        height.constant = tall ? Metrics.topRowHeight : Metrics.tabBarHeight
        var lead = start.leadingAnchor
        var gap: CGFloat = 0
        if tall, backAction != nil {
            addSubview(arrows)
            extras.append(arrows)
            NSLayoutConstraint.activate([
                arrows.leadingAnchor.constraint(equalTo: start.leadingAnchor),
                arrows.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            lead = arrows.trailingAnchor
            gap = 6
        }
        let plus = flatButton("", "plus", tip: newTip, target: target, action: newTab)
        let end = hstack([plus] + buttons, spacing: 2)
        addSubview(end)
        extras.append(end)
        addSubview(capsule)
        NSLayoutConstraint.activate([
            end.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            end.centerYAnchor.constraint(equalTo: centerYAnchor),
            capsule.leadingAnchor.constraint(equalTo: lead, constant: gap),
            capsule.trailingAnchor.constraint(equalTo: end.leadingAnchor, constant: -4),
            capsule.centerYAnchor.constraint(equalTo: centerYAnchor),
            capsule.heightAnchor.constraint(equalToConstant: Metrics.tabHeight),
        ])
        rebuild()
    }
    func show(_ new: [TabItem], active a: Int) {
        guard new != items || a != active else { return }
        items = new
        active = a
        rebuild()
    }
    /// Tabs that stay are kept: making one takes far longer than typing a letter, and the first letter marks its tab as edited.
    private func rebuild() {
        capsule.isHidden = items.isEmpty
        let row = capsule.row
        let moved = capsule.active != active || row.subviews.count != items.count
        capsule.active = active
        func isSame(_ v: NSView, _ i: Int) -> Bool {
            let a = (v as! TabButton).item
            let b = items[i]
            return (a.name, a.folder) == (b.name, b.folder)
        }
        if row.subviews.count != items.count {
            var a = 0
            while a < min(row.subviews.count, items.count), isSame(row.subviews[a], a) { a += 1 }
            var z = 0
            while z < min(row.subviews.count, items.count) - a,
                isSame(row.subviews[row.subviews.count - 1 - z], items.count - 1 - z)
            { z += 1 }
            let after = z > 0 ? row.subviews[row.subviews.count - z] : nil
            row.subviews[a..<(row.subviews.count - z)].forEach { $0.removeFromSuperview() }
            for i in a..<(items.count - z) {
                let t = TabButton(items[i], index: i, selected: i == active, strip: self)
                if let after { row.addSubview(t, positioned: .below, relativeTo: after) } else { row.addSubview(t) }
            }
            for case let t as TabButton in row.subviews where t.hover { t.hover = false }
        }
        for (i, t) in row.subviews.enumerated() { (t as! TabButton).update(items[i], index: i, selected: i == active) }
        if moved { capsule.needsLayout = true }
    }
    /// Selects at once, then starts a drag if the pointer moves before the button is released.
    fileprivate func press(_ i: Int, _ e: NSEvent) {
        let picture = capsule.row.subviews[i]
        let frame = picture.convert(picture.bounds, to: self)
        let r = picture.bitmapImageRepForCachingDisplay(in: picture.bounds)
        if let r { picture.cacheDisplay(in: picture.bounds, to: r) }
        onSelect(i)
        guard backAction != nil else { return }
        while let n = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if n.type == .leftMouseUp { return }
            if hypot(n.locationInWindow.x - e.locationInWindow.x, n.locationInWindow.y - e.locationInWindow.y) > 5 {
                onDrag(i)
                let p = NSPasteboardItem()
                p.setString("\(i)", forType: PaneView.tabType)
                let d = NSDraggingItem(pasteboardWriter: p)
                let im = NSImage(size: frame.size)
                if let r { im.addRepresentation(r) }
                d.setDraggingFrame(frame, contents: im)
                beginDraggingSession(with: [d], event: e, source: self)
                return
            }
        }
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        c == .withinApplication ? .move : []
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation o: NSDragOperation) { onDragEnd() }
    /// Where a tab dropped at `p` would go.
    func index(at p: NSPoint) -> Int {
        let q = capsule.row.convert(p, from: self)
        return capsule.row.subviews.filter { $0.frame.midX < q.x }.count
    }
}

/// What Pluto cannot edit: a picture, a PDF, or the bytes of any other file. It follows the file on disk.
final class OtherFileView: FillView {
    var url: URL { didSet { hex?.url = url } }
    private(set) var hex: HexView?, picture: NSImageView?, pdf: PDFView?
    private(set) var isDeleted = false
    private var seen: Date?
    init(_ u: URL) {
        url = u
        super.init(Theme.background)
        translatesAutoresizingMaskIntoConstraints = true
        seen = changed()
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .pdf) ?? false, let d = PDFDocument(url: url), d.pageCount > 0 {
            let v = PDFView()
            v.autoScales = true
            v.displayMode = .singlePageContinuous
            v.backgroundColor = Theme.background
            v.document = d
            pdf = v
            fill(v)
        } else if type?.conforms(to: .image) ?? false, let i = NSImage(contentsOf: url), !i.representations.isEmpty {
            let v = NSImageView(image: i)
            v.imageScaling = .scaleProportionallyDown
            v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            v.setContentCompressionResistancePriority(.init(1), for: .vertical)
            picture = v
            fill(v, insets: .init(top: 24, left: 24, bottom: 24, right: 24))
        } else {
            let h = HexView(url)
            hex = h
            fill(h)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func changed() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
    /// Shows the file as it is now. True when its tab looks different.
    func checkDisk() -> Bool {
        let now = changed()
        let was = isDeleted
        isDeleted = now == nil
        guard let now, now != seen else { return was != isDeleted }
        seen = now
        hex?.reload()
        // A file that is still being written keeps its last good look until the next change.
        if let picture, let i = NSImage(contentsOf: url), !i.representations.isEmpty { picture.image = i }
        if let pdf, let d = PDFDocument(url: url), d.pageCount > 0 {
            let page = pdf.currentPage.flatMap { pdf.document?.index(for: $0) } ?? 0
            let fits = pdf.autoScales
            let scale = pdf.scaleFactor
            pdf.document = d
            if fits { pdf.autoScales = true } else { pdf.scaleFactor = scale }
            if let p = d.page(at: min(page, d.pageCount - 1)) { pdf.go(to: p) }
        }
        return was != isDeleted
    }
}
