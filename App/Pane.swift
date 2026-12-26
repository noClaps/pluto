import AppKit
import TreeSitter
import CodeEditTextView

/// One side of a split, holding its own tabs.
final class PaneView: NSView {
    static let tabType = NSPasteboard.PasteboardType("dev.pluto.tab")
    static var dragged: (pane: PaneView, tab: Tab)?
    unowned let window_: ProjectWindow
    private(set) var tabs: [Tab] = []
    private(set) var active = -1
    lazy var strip = TabStrip(
        target: self, newTab: #selector(newTab), back: #selector(goBack), forward: #selector(goForward))
    private let crumbs = FillView(Theme.background), bars = NSStackView(), body = NSView(), hint = NSView(),
        dropMark = FillView(NSColor.controlAccentColor.withAlphaComponent(0.18))
    /// Made when first asked for, so that opening a file doesn't wait for it.
    private var madeFindBar: FindBar?
    private var findBar: FindBar {
        if let b = madeFindBar { return b }
        let b = FindBar(self)
        madeFindBar = b
        b.attach(editor)
        return b
    }
    var tab: Tab? { tabs.indices.contains(active) ? tabs[active] : nil }
    var editor: EditorView? { tab?.editor }
    var preview: PreviewView? { tab?.view as? PreviewView }
    var hex: HexView? { (tab?.view as? OtherFileView)?.hex }

    init(_ w: ProjectWindow) {
        window_ = w
        super.init(frame: .init(x: 0, y: 0, width: 600, height: 500))
        let back = FillView(Theme.background)
        fill(back)
        bars.orientation = .vertical
        bars.spacing = 0
        bars.alignment = .leading
        bars.distribution = .fill
        for v in [strip, crumbs, bars, body] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor),
                v.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: topAnchor), crumbs.topAnchor.constraint(equalTo: strip.bottomAnchor),
            crumbs.heightAnchor.constraint(equalToConstant: Metrics.breadcrumbHeight),
            bars.topAnchor.constraint(equalTo: crumbs.bottomAnchor),
            body.topAnchor.constraint(equalTo: bars.bottomAnchor), body.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // Narrower than this, nothing in a pane is usable.
        for c in [
            widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ] {
            c.priority = .init(740)
            c.isActive = true
        }
        body.setContentHuggingPriority(.init(1), for: .vertical)
        bars.setHuggingPriority(.required, for: .vertical)
        buildHint()
        fill(hint)
        strip.onSelect = { [weak self] in self?.select($0) }
        strip.onClose = { [weak self] in self?.close($0) }
        strip.onKeep = { [weak self] i in
            self?.tabs[i].temporary = false
            self?.refresh()
        }
        strip.onDrag = { [weak self] i in
            guard let self else { return }
            Self.dragged = (self, tabs[i])
        }
        strip.onDragEnd = { Self.dragged = nil }
        dropMark.translatesAutoresizingMaskIntoConstraints = true
        dropMark.isHidden = true
        addSubview(dropMark)
        registerForDraggedTypes([Self.tabType, .fileURL])
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func buildHint() {
        let g = NSGridView(
            views: [("Go to File", "⌘P"), ("Search Project", "⇧⌘F"), ("New Tab", "⌘T"), ("Reopen Closed Tab", "⇧⌘T")]
                .filter { window_.root != nil || $0.1 != "⇧⌘F" }.map {
                    [label($0.0, size: 13), label($0.1, size: 13, color: .tertiaryLabelColor)]
                })
        g.column(at: 0).xPlacement = .trailing
        g.columnSpacing = 14
        g.rowSpacing = 8
        g.translatesAutoresizingMaskIntoConstraints = false
        hint.addSubview(g)
        NSLayoutConstraint.activate([
            g.centerXAnchor.constraint(equalTo: hint.centerXAnchor),
            g.centerYAnchor.constraint(equalTo: hint.centerYAnchor),
        ])
    }
    override func hitTest(_ p: NSPoint) -> NSView? {
        let h = super.hitTest(p)
        return h.map { $0 === hint || $0.isDescendant(of: hint) } ?? false ? self : h
    }
    override func mouseDown(with e: NSEvent) { window_.focus(self) }

    // MARK: Tabs
    func insert(_ t: Tab, at i: Int? = nil, focus: Bool = true) {
        let i = min(i ?? active + 1, tabs.count)
        tabs.insert(t, at: i)
        t.editor?.moved = { [weak self, weak t] in
            if let self, t === tab {
                refreshCrumbs()
                window_.cursorMoved(in: self)
            }
        }
        t.editor?.edited = { [weak self, weak t] in
            guard let self, let t else { return }
            if t.isDirty { t.temporary = false }
            refresh()
            if t === tab { madeFindBar?.textChanged() }
        }
        (t.view as? OtherFileView)?.hex?.moved = { [weak self] in self?.window_.stateChanged() }
        if case .search(let s) = t.kind {
            s.pane = self
            s.changed = { [weak self] in self?.refresh() }
        }
        if case .list(let l) = t.kind { l.changed = { [weak self] in self?.refresh() } }
        if case .preview(let p) = t.kind { p.pane = self }
        if i <= active { active += 1 }
        select(i, focus: focus)
    }
    /// Opens a file here, reusing the temporary tab unless asked to keep it.
    @discardableResult func open(_ url: URL, keep: Bool, focus: Bool = true) -> Tab? {
        if let i = tabs.firstIndex(where: {
            $0.url == url.standardizedFileURL.resolvingSymlinksInPath() || $0.url == url
        }) {
            if keep { tabs[i].temporary = false }
            select(i, focus: focus)
            refresh()
            return tabs[i]
        }
        let t: Tab
        do { t = Tab(try Document.at(url)) } catch {
            guard FileManager.default.fileExists(atPath: url.path) else {
                NSSound.beep()
                return nil
            }
            t = Tab(other: url)
        }
        t.temporary = !keep
        if !keep, let old = tabs.firstIndex(where: { $0.temporary }) {
            insert(t, at: old + 1, focus: focus)
            remove(old)
        } else {
            insert(t, at: tabs.count, focus: focus)
        }
        window_.opened(url)
        return t
    }
    func select(_ i: Int, focus: Bool = true) {
        guard tabs.indices.contains(i) else { return }
        CrashLog.step("tab", tabs[i].url?.path ?? tabs[i].name)
        if i != active || tabs[i].view.superview == nil {
            if let old = tab, old !== tabs[i] { window_.autosave(old) }
            body.subviews.forEach { $0.removeFromSuperview() }
            active = i
            body.fill(tabs[i].view)
            madeFindBar?.attach(tabs[i].editor)
        }
        refresh()
        if focus { window_.focus(self) }
        window_.tabChanged(self)
    }
    /// Views can outlive their window for a moment, so nothing may still call back into it.
    func shutDown() {
        crumbTimer?.cancel()
        madeFindBar?.shutDown()
        for t in tabs {
            (t.view as? OtherFileView)?.hex?.moved = {}
            t.editor?.moved = {}
            t.editor?.edited = {}
            if case .search(let s) = t.kind { s.shutDown() }
            if case .list(let l) = t.kind { l.shutDown() }
            if case .preview(let p) = t.kind { p.shutDown() }
        }
    }
    /// 1 to 8 pick that tab, 9 picks the last.
    func shortcut(_ n: Int) { select(n == 9 ? tabs.count - 1 : n - 1) }
    func close(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        let t = tabs[i]
        CrashLog.step("close tab", t.url?.path ?? t.name)
        let shared =
            t.document.map { d in window_.allPanes.flatMap(\.tabs).filter { $0.document === d }.count > 1 } ?? false
        if t.isDirty, !shared, !window_.settle(t) { return }
        window_.closed(t, at: i, in: self)
        remove(i)
        if tabs.isEmpty { window_.emptied(self) }
    }
    @discardableResult func remove(_ i: Int) -> Tab {
        let t = tabs.remove(at: i)
        if case .preview(let p) = t.kind { p.pane = nil }
        let wasActive = i == active
        if i < active || active == tabs.count { active -= 1 }
        if wasActive {
            t.view.removeFromSuperview()
            let n = active
            active = -1
            if n >= 0 { select(n, focus: window_.activePane === self) } else { madeFindBar?.attach(nil) }
        }
        refresh()
        return t
    }
    func refresh() {
        strip.show(TabItem.items(tabs), active: active)
        hint.isHidden = !tabs.isEmpty
        crumbs.isHidden = tabs.isEmpty
        bars.isHidden = tabs.isEmpty
        refreshCrumbs()
        refreshConflict()
        refreshOffer()
        window_.stateChanged()
    }
    @objc func newTab() {
        window_.focus(self)
        window_.newTab(nil)
    }
    @objc func goBack() {
        window_.focus(self)
        window_.goBack(nil)
    }
    @objc func goForward() {
        window_.focus(self)
        window_.goForward(nil)
    }

    // MARK: Breadcrumbs
    private var symbols: (version: Int, id: ObjectIdentifier, tree: OpaquePointer?, all: [Syntax.Symbol])?,
        shownCrumbs: [String] = [], crumbTimer: DispatchWorkItem?, crumbVersion = -1, listing = false, trail: Trail?
    private var symbolsAreFresh: Bool {
        guard let d = tab?.document, let s = symbols else { return false }
        return s.id == ObjectIdentifier(d) && s.version == d.version && s.tree == d.tree?.tree
    }
    /// The symbols around the cursor. They stay as they are while typing: the list is made anew after a short pause.
    /// Going through a large file takes a while, so that happens in the background.
    private func symbolsAtCursor() -> [Syntax.Symbol] {
        guard let d = tab?.document else { return [] }
        if trail?.document !== d { trail = nil }
        if !symbolsAreFresh {
            let isNew = symbols?.id != ObjectIdentifier(d)
            if !isNew || d.storage.length >= 20_000 {
                // Moving the cursor doesn't put it off again.
                if crumbTimer == nil || crumbVersion != d.version {
                    crumbTimer?.cancel()
                    let w = DispatchWorkItem { [weak self] in
                        self?.crumbTimer = nil
                        self?.listSymbols()
                    }
                    crumbTimer = w
                    crumbVersion = d.version
                    DispatchQueue.main.asyncAfter(deadline: .now() + (isNew ? 0 : 0.2), execute: w)
                }
                return trail?.symbols ?? []
            }
        }
        let at = tab?.editor?.cursor ?? 0
        let found = currentSymbols().filter { $0.range.location <= at && at <= $0.range.upperBound }
        let chain = trail?.kept(at: at, over: found) ?? found
        trail = Trail(d, chain)
        return chain
    }
    private func listSymbols() {
        guard !listing, let d = tab?.document, let tree = d.tree, d.storage.length < 1_000_000 else { return }
        if d.storage.length < 20_000 {
            _ = currentSymbols()
            refreshCrumbs()
            return
        }
        listing = true
        let version = d.version
        let from = tree.tree
        let work = tree.listing(of: d.text.copy() as! NSString)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let all = work()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                listing = false
                if tab?.document === d { symbols = (version, ObjectIdentifier(d), from, all) }
                refreshCrumbs()
            }
        }
    }
    private func currentSymbols() -> [Syntax.Symbol] {
        guard let d = tab?.document, let tree = d.tree, d.storage.length < 1_000_000 else { return [] }
        if symbolsAreFresh { return symbols!.all }
        let all = tree.symbols(in: d.text)
        symbols = (d.version, ObjectIdentifier(d), tree.tree, all)
        return all
    }
    static func icon(_ kind: String) -> NSImageView {
        let c: NSColor =
            [
                "f": .systemBlue, "m": .systemBlue, "s": .systemPurple, "c": .systemPurple, "e": .systemOrange,
                "t": .systemTeal, "i": .systemTeal, "p": .systemTeal, "n": .systemGray, "k": .systemGreen,
                "h": .systemGray,
            ][kind] ?? .systemGray
        return symbol("\(kind).square.fill", size: 11, color: c)
    }
    private func refreshCrumbs() {
        guard let t = tab else {
            shownCrumbs = []
            return
        }
        let url = t.url
        let folders =
            url.map { u in
                window_.root.map {
                    [$0.lastPathComponent] + u.path(relativeTo: $0).split(separator: "/").dropLast().map(String.init)
                } ?? [u.deletingLastPathComponent().lastPathComponent]
            } ?? []
        let chain = symbolsAtCursor()
        let key = folders + [t.name] + chain.map { $0.kind + $0.name }
        guard key != shownCrumbs else { return }
        shownCrumbs = key
        crumbs.subviews.forEach { $0.removeFromSuperview() }
        var parts: [NSView] = folders.flatMap {
            [label($0, size: 11), symbol("chevron.compact.right", size: 9, color: .tertiaryLabelColor)]
        }
        let i = NSImageView(image: t.icon)
        i.contentTintColor = .secondaryLabelColor
        parts += [i, label(t.name, size: 11)]
        for s in chain {
            let n = StatusItem([Self.icon(s.kind), label(s.name, size: 11)], tip: "Symbols in This File") {
                [weak self] in self?.showSymbols(nil)
            }
            parts += [symbol("chevron.compact.right", size: 9, color: .tertiaryLabelColor), n]
        }
        if chain.isEmpty, t.document?.language != nil {
            parts += [
                symbol("chevron.compact.right", size: 9, color: .tertiaryLabelColor),
                StatusItem([label("…", size: 11)], tip: "Symbols in This File") { [weak self] in self?.showSymbols(nil)
                },
            ]
        }
        let s = hstack(parts, spacing: 4)
        crumbs.addSubview(s)
        s.setClippingResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: crumbs.leadingAnchor, constant: 14),
            s.centerYAnchor.constraint(equalTo: crumbs.centerYAnchor),
            s.trailingAnchor.constraint(lessThanOrEqualTo: crumbs.trailingAnchor),
        ])
    }
    @objc func showSymbols(_ sender: Any?) {
        let all = currentSymbols()
        guard !all.isEmpty else {
            NSSound.beep()
            return
        }
        let m = NSMenu()
        for s in all {
            let i = m.addItem(withTitle: s.name, action: #selector(pickSymbol(_:)), keyEquivalent: "")
            i.target = self
            i.indentationLevel = s.depth
            i.image = Self.icon(s.kind).image?.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
            i.representedObject = s.nameRange
        }
        m.popUp(positioning: nil, at: .init(x: 14, y: 0), in: crumbs)
    }
    @objc private func pickSymbol(_ i: NSMenuItem) {
        if let r = i.representedObject as? NSRange { editor?.reveal(.init(location: r.location, length: 0)) }
    }

    // MARK: Bars
    private var conflictBar: NSView?, conflictShown = Document.Conflict.none
    private var offerBar: NSView?, offered: Intelligence.Offer?
    /// Asks once per server before installing anything.
    func refreshOffer() {
        let o = Grammars.offer(tab?.document) ?? window_.intelligence?.offer(tab?.document)
        guard o != offered else { return }
        offered = o
        if let b = offerBar {
            hide(bar: b)
            offerBar = nil
        }
        guard let o else { return }
        let b = FillView(NSColor.controlAccentColor.withAlphaComponent(0.1))
        b.bottomLine = true
        let text: String
        let buttons: [NSButton]
        func button(_ t: String, _ a: Selector) -> NSButton { flatButton(t, nil, target: self, action: a) }
        switch o {
        case .install(let ids) where ids[0].hasPrefix(Grammars.prefix):
            text = Grammars.question(ids)
            buttons = [
                button(Grammars.verb(ids), #selector(installOffer)),
                button("Not Now", #selector(declineOffer)),
            ]
        case .install(let ids):
            let names = ids.count == 1 ? ids[0] : ids.dropLast().joined(separator: ", ") + " and " + ids.last!
            text = "Install \(names) for \(tab?.document?.language?.name ?? "this file")?"
            buttons = [button("Install", #selector(installOffer)), button("Not Now", #selector(declineOffer))]
        case .advice(let s):
            text = s
            buttons = [button("Hide", #selector(declineOffer))]
        case .failed(let ids, let s):
            text =
                (!ids[0].hasPrefix(Grammars.prefix)
                    ? "Installing failed: " : Grammars.isUpdate(ids[0]) ? "Updating failed: " : "Downloading failed: ")
                + s
            buttons = [button("Try Again", #selector(installOffer)), button("Not Now", #selector(declineOffer))]
        }
        // In a narrow pane the text is cut off and not the buttons.
        let words = label(text, size: 12, color: .labelColor)
        words.lineBreakMode = .byTruncatingTail
        words.toolTip = text
        words.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let s = hstack([symbol("shippingbox", size: 12), words] + buttons, spacing: 8)
        b.addSubview(s)
        b.clipsToBounds = true
        let end = s.trailingAnchor.constraint(lessThanOrEqualTo: b.trailingAnchor, constant: -8)
        NSLayoutConstraint.activate([
            b.heightAnchor.constraint(equalToConstant: 30),
            s.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 14),
            s.centerYAnchor.constraint(equalTo: b.centerYAnchor), end,
        ])
        offerBar = b
        show(bar: b)
    }
    /// The languages whose highlighting the bar is about.
    private var offeredGrammars: [String] {
        switch offered {
        case .install(let ids)?, .failed(let ids, _)?:
            ids.filter { $0.hasPrefix(Grammars.prefix) }.map { String($0.dropFirst(Grammars.prefix.count)) }
        default: []
        }
    }
    @objc private func installOffer() {
        if !offeredGrammars.isEmpty {
            Grammars.install(offeredGrammars)
            return
        }
        switch offered {
        case .install(let ids)?: Toolbox.shared.install(ids.compactMap(ServerKind.named))
        case .failed(let ids, _)?:
            let k = ids.filter { Toolbox.shared.failures[$0] != nil && $0 != "bun" }
            let all =
                k.isEmpty
                ? ids.filter {
                    $0 != "bun" && ServerKind.named($0).map { Toolbox.shared.availability($0) == .missing } ?? false
                } : k
            Toolbox.shared.forget(failure: ids)
            Toolbox.shared.install(all.compactMap(ServerKind.named))
        default: break
        }
    }
    @objc private func declineOffer() {
        if !offeredGrammars.isEmpty {
            Grammars.decline(offeredGrammars)
            window_.allPanes.forEach { $0.refreshOffer() }
            return
        }
        switch offered {
        case .install(let ids)?: State.shared.decline(ids)
        case .failed(let ids, _)?:
            State.shared.decline(
                ids.filter {
                    $0 != "bun" && ServerKind.named($0).map { Toolbox.shared.availability($0) == .missing } ?? false
                })
            Toolbox.shared.forget(failure: ids)
        case .advice?:
            if let l = tab?.document?.language {
                State.shared.decline(
                    ServerKind.all(for: l.id).filter {
                        if case .needs = Toolbox.shared.availability($0) { true } else { false }
                    }.map(\.id))
            }
        case nil: break
        }
        window_.allPanes.forEach { $0.refreshOffer() }
    }
    func show(bar: NSView) {
        guard bar.superview == nil else { return }
        bars.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: bars.widthAnchor).isActive = true
    }
    func hide(bar: NSView) {
        bars.removeArrangedSubview(bar)
        bar.removeFromSuperview()
    }
    private func refreshConflict() {
        let c = tab?.document?.conflict ?? .none
        guard c != conflictShown else { return }
        conflictShown = c
        if let b = conflictBar {
            hide(bar: b)
            conflictBar = nil
        }
        guard c == .changed else { return }
        let b = FillView(NSColor.systemYellow.withAlphaComponent(0.15))
        b.bottomLine = true
        let s = hstack(
            [
                symbol("exclamationmark.triangle", size: 12),
                label("This file also changed on disk.", size: 12, color: .labelColor),
                flatButton("Keep My Edits", nil, target: self, action: #selector(keepMine)),
                flatButton("Use the Version on Disk", nil, target: self, action: #selector(takeDisk)),
            ], spacing: 8)
        b.addSubview(s)
        NSLayoutConstraint.activate([
            b.heightAnchor.constraint(equalToConstant: 30),
            s.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 14),
            s.centerYAnchor.constraint(equalTo: b.centerYAnchor),
        ])
        conflictBar = b
        show(bar: b)
    }
    @objc private func keepMine() { tab?.document?.keepMine() }
    @objc private func takeDisk() { tab?.document?.takeDisk() }
    @objc func showFind(_ sender: Any?) {
        if let hex { hex.showFind() } else if editor != nil { findBar.show(replace: false) }
    }
    @objc func showReplace(_ sender: Any?) {
        if case .search(let s)? = tab?.kind {
            s.showReplace(true)
        } else if editor != nil {
            findBar.show(replace: true)
        }
    }
    @objc func findNext(_ sender: Any?) { if let hex { hex.step(1) } else { findBar.step(1) } }
    @objc func findPrevious(_ sender: Any?) { if let hex { hex.step(-1) } else { findBar.step(-1) } }
    override func cancelOperation(_ sender: Any?) { madeFindBar?.hide() }

    // MARK: Dropping
    enum Zone: Equatable {
        case tab(Int)
        case whole
        case edge(CGRectEdge)
    }
    private func zone(_ s: NSDraggingInfo) -> Zone {
        let p = convert(s.draggingLocation, from: nil)
        if strip.frame.contains(p) { return .tab(strip.index(at: strip.convert(p, from: self))) }
        let r = body.frame.union(crumbs.frame)
        let x = (p.x - r.minX) / r.width
        let y = (p.y - r.minY) / r.height
        let near = [(x, CGRectEdge.minXEdge), (1 - x, .maxXEdge), (y, .minYEdge), (1 - y, .maxYEdge)].min {
            $0.0 < $1.0
        }!
        return near.0 < 0.25 ? .edge(near.1) : .whole
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        let z = zone(s)
        let r = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - strip.frame.height)
        dropMark.isHidden = false
        switch z {
        case .tab: dropMark.frame = strip.frame
        case .whole: dropMark.frame = r
        case .edge(let e):
            dropMark.frame =
                r.divided(atDistance: (e == .minXEdge || e == .maxXEdge ? r.width : r.height) / 2, from: e).slice
        }
        return Self.dragged == nil ? .copy : .move
    }
    override func draggingExited(_ s: NSDraggingInfo?) { dropMark.isHidden = true }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        dropMark.isHidden = true
        let z = zone(s)
        if let (from, t) = Self.dragged {
            Self.dragged = nil
            return drop(t, from: from, z)
        }
        let urls =
            (s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL] ?? []).filter { !$0.hasDirectoryPath }
        guard !urls.isEmpty else { return false }
        var pane = self
        if case .edge(let e) = z { pane = window_.split(self, e) }
        urls.forEach { pane.open($0, keep: true) }
        return true
    }
    func drop(_ t: Tab, from: PaneView, _ z: Zone) -> Bool {
        guard let i = from.tabs.firstIndex(where: { $0 === t }) else { return false }
        switch z {
        case .tab(var n):
            if from === self {
                if n > i { n -= 1 }
                if n == i { return true }
            }
            from.remove(i)
            insert(t, at: n)
        case .whole:
            if from === self { return true }
            from.remove(i)
            insert(t, at: tabs.count)
        case .edge(let e):
            if from === self && tabs.count == 1 { return true }
            let p = window_.split(self, e)
            from.remove(i)
            p.insert(t)
        }
        if from.tabs.isEmpty { window_.emptied(from) }
        window_.focus(tab === t ? self : window_.activePane)
        return true
    }
}

/// The symbols that the breadcrumbs show, whose places follow what is typed.
private final class Trail: DocumentObserver {
    private(set) weak var document: Document?
    private(set) var symbols: [Syntax.Symbol]
    init(_ d: Document, _ s: [Syntax.Symbol]) {
        document = d
        symbols = s
        d.observe(self)
    }
    /// These symbols instead of the ones found, if some are only missing because what is being typed isn't finished:
    /// the code around it can't be read, or the cursor is after spaces, which belong to nothing in Python.
    func kept(at: Int, over found: [Syntax.Symbol]) -> [Syntax.Symbol]? {
        guard let d = document else { return nil }
        let here = symbols.filter { $0.range.location <= at && at <= $0.range.upperBound }
        let missing = here.filter { s in
            !found.contains { $0.kind == s.kind && $0.nameRange.location == s.nameRange.location }
        }
        guard let first = missing.first, at <= d.text.length else { return nil }
        let isAfterSpace = at > 0 && [32, 9, 10, 13].contains(d.text.character(at: at - 1))
        let around = d.tree?.node(at: first.range.location, length: first.range.length)
        return isAfterSpace || around.map(ts_node_has_error) ?? false ? here : nil
    }
    func document(_ d: Document, replaced r: NSRange, with s: NSString, from x: AnyObject?) {
        let delta = s.length - r.length
        // What is typed right after a symbol belongs to it, unless something closed it.
        let isClosed = r.location > 0 && r.location <= d.text.length
            && [0x7D, 0x3B].contains(d.text.character(at: r.location - 1))  // } ;
        func moved(_ o: NSRange) -> NSRange? {
            if r.upperBound <= o.location { return .init(location: o.location + delta, length: o.length) }
            if r.location > o.upperBound || (r.location == o.upperBound && isClosed) { return o }
            if r.location <= o.location && r.upperBound >= o.upperBound { return nil }
            let start = min(o.location, r.location)
            return .init(location: start, length: max(o.upperBound, r.upperBound) + delta - start)
        }
        symbols = symbols.compactMap { o in
            moved(o.range).flatMap { range in
                moved(o.nameRange).map {
                    .init(name: o.name, kind: o.kind, range: range, nameRange: $0, depth: o.depth)
                }
            }
        }
    }
    func documentDidFinishEdit(_ d: Document) {}
    func documentStateDidChange(_ d: Document) {}
    func documentMarksDidChange(_ d: Document) {}
}

/// Tight, borderless status bar button.
final class StatusItem: NSView {
    private var hover = false { didSet { needsDisplay = true } }
    private let action: (() -> Void)?
    init(_ views: [NSView], tip: String? = nil, action a: (() -> Void)? = nil) {
        action = a
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = tip
        let s = hstack(views, spacing: 3)
        addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.statusItemPadding),
            s.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.statusItemPadding),
            s.centerYAnchor.constraint(equalTo: centerYAnchor), heightAnchor.constraint(equalToConstant: 20),
        ])
        if a != nil {
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(tip)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityPerformPress() -> Bool {
        action?()
        return action != nil
    }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(.init(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hover = action != nil }
    override func mouseExited(with e: NSEvent) { hover = false }
    override func mouseDown(with e: NSEvent) { action?() }
    override func draw(_ r: NSRect) {
        if hover {
            NSColor.quinaryLabelColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
    }
}
