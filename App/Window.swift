import AppKit
import CodeEditTextView

/// The panes over the terminal. While only one of them shows, there is no line between them.
final class PanelSplit: NSSplitView {
    override var dividerThickness: CGFloat { arrangedSubviews.contains(where: \.isHidden) ? 0 : super.dividerThickness }
}

private final class SplitVC: NSSplitViewController {
    var resized: () -> Void = {}
    override func splitViewDidResizeSubviews(_ n: Notification) {
        super.splitViewDidResizeSubviews(n)
        resized()
    }
}

/// Panes above the status bar.
final class ContentVC: NSViewController {
    let outer = PanelSplit(), panes = NSSplitView(), left = hstack([], spacing: 0), right = hstack([], spacing: 0)
    override func loadView() {
        view = FillView(Theme.background)
        view.translatesAutoresizingMaskIntoConstraints = true
        panes.isVertical = true
        panes.dividerStyle = .thin
        outer.isVertical = false
        outer.dividerStyle = .thin
        outer.addArrangedSubview(panes)
        outer.setHoldingPriority(.init(249), forSubviewAt: 0)
        let status = FillView(Theme.background)
        status.topLine = true
        for v in [outer, status] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        status.addSubview(left)
        status.addSubview(right)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: view.topAnchor),
            outer.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            outer.trailingAnchor.constraint(equalTo: g.trailingAnchor),
            outer.bottomAnchor.constraint(equalTo: status.topAnchor),
            status.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: g.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            status.heightAnchor.constraint(equalToConstant: Metrics.statusBarHeight),
            left.leadingAnchor.constraint(equalTo: status.leadingAnchor, constant: 5),
            left.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: status.trailingAnchor, constant: -5),
            right.centerYAnchor.constraint(equalTo: status.centerYAnchor),
        ])
    }
}

/// Holds the one sidebar button, which rides the sidebar's edge and rests beside the window buttons.
private final class RootVC: NSViewController {
    let split: SplitVC, content: ContentVC, hasSidebar: Bool
    var clearance: (CGFloat) -> Void = { _ in }, hidden = false
    lazy var button = glassButton("sidebar.left", "Toggle Sidebar", target: self, action: #selector(toggle))
    private lazy var x = button.leadingAnchor.constraint(equalTo: view.leadingAnchor)
    init(_ s: SplitVC, _ c: ContentVC, sidebar: Bool) {
        split = s
        content = c
        hasSidebar = sidebar
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        view = NSView()
        addChild(split)
        view.fill(split.view)
        if hasSidebar {
            button.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(button)
            NSLayoutConstraint.activate([
                x, button.centerYAnchor.constraint(equalTo: view.topAnchor, constant: Metrics.topRowHeight / 2),
            ])
        }
        split.resized = { [weak self] in self?.follow() }
    }
    override func viewDidLayout() {
        super.viewDidLayout()
        follow()
    }
    func follow() {
        let edge = content.view.convert(NSPoint.zero, to: view).x
        guard hasSidebar else {
            clearance(Metrics.trafficLightWidth)
            return
        }
        x.constant = max(Metrics.trafficLightWidth, edge - Metrics.glassButtonSize - 8)
        clearance(x.constant + Metrics.glassButtonSize + 6 - edge)
    }
    @objc func toggle() {
        guard hasSidebar else { return }
        hidden.toggle()
        NSAnimationContext.runAnimationGroup { c in
            c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Metrics.sidebarSlide
            c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            // macOS puts off animations in windows that cannot be seen.
            let item = split.splitViewItems[0]
            if view.window?.occlusionState.contains(.visible) == true {
                item.animator().isCollapsed = hidden
            } else {
                item.isCollapsed = hidden
            }
        }
        State.shared.changed()
    }
}

/// One window, showing one project or a few loose files.
final class ProjectWindow: NSObject, NSWindowDelegate, NSMenuItemValidation {
    let root: URL?
    private(set) var window: NSWindow?
    private let content = ContentVC(), split = SplitVC()
    private var top: RootVC!
    private(set) var sidebar: SidebarVC?, activePane: PaneView!
    private(set) var files: Core.Files?, recentPaths: [String] = []
    private(set) var branch: String?
    private var settingsObserver: Any?, watcher: Watcher?, gitWatcher: (folders: Set<String>, watcher: Watcher)?,
        clearance: CGFloat = 0, ready = false
    private lazy var finder = FileFinder(self)
    lazy var terminal = TerminalPanel(self)
    private(set) var intelligence: Intelligence?
    var webServers: [WebServer] = []

    init(root r: URL?, state: State.WindowState? = nil) {
        root = r?.standardizedFileURL.resolvingSymlinksInPath()
        super.init()
        CrashLog.step("window", root?.path ?? "without a folder")
        recentPaths = state?.recent ?? []
        intelligence = root.map { Intelligence(self, root: $0) }
        top = RootVC(split, content, sidebar: root != nil)
        if let root {
            let bar = SidebarVC(self, root: root)
            sidebar = bar
            let s = NSSplitViewItem(sidebarWithViewController: bar)
            s.minimumThickness = 180
            s.maximumThickness = 420
            split.addSplitViewItem(s)
        }
        split.addSplitViewItem(NSSplitViewItem(viewController: content))
        top.clearance = { [weak self] in
            self?.clearance = $0
            self?.updateRows()
        }
        let w = EditorWindow(
            contentRect: .init(x: 0, y: 0, width: 1200, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        window = w
        w.contentViewController = top
        w.setContentSize(.init(width: 1200, height: 780))
        w.minSize = .init(width: 560, height: 320)
        w.title = root?.lastPathComponent ?? "Pluto"
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        // The empty toolbar makes macOS centre the window buttons in a full-height row.
        w.titlebarAppearsTransparent = true
        w.titlebarSeparatorStyle = .none
        w.toolbar = NSToolbar(identifier: "spacer")
        w.toolbarStyle = .unified
        w.delegate = self
        w.center()
        if let f = state?.frame { w.setFrame(NSRectFromString(f), display: false) }
        if let p = state?.panes { restore(p, into: content.panes) }
        if allPanes.isEmpty { content.panes.addArrangedSubview(PaneView(self)) }
        activePane = activePane ?? allPanes[0]
        if let s = state, s.sidebarHidden, root != nil {
            top.hidden = true
            split.splitViewItems[0].isCollapsed = true
        }
        w.layoutIfNeeded()
        if root != nil { split.splitView.setPosition(state?.sidebarWidth ?? Metrics.sidebarWidth, ofDividerAt: 0) }
        if let p = state?.panes { resize(p, content.panes) }
        if let h = state?.terminalHeight { terminalHeight = h }
        sidebar?.expand(state?.expanded ?? [])
        ready = true
        updateRows()
        refreshStatus()
        w.makeKeyAndOrderFront(nil)
        if state?.terminalShown ?? false { showTerminal() }
        focus(activePane)
        settingsObserver = NotificationCenter.default.addObserver(forName: Settings.changed, object: nil, queue: .main)
        { [weak self] _ in self?.refreshStatus() }
        guard let root else { return }
        State.shared.opened(root)
        rescan()
        refreshGit()
        watcher = Watcher(root) { [weak self] in self?.diskChanged($0) }
        intelligence?.update()
        if intelligence?.trusted == nil { DispatchQueue.main.async { [weak self] in self?.askTrust() } }
    }

    // MARK: Trust and servers
    private func askTrust() {
        guard let root, let window, intelligence?.trusted == nil else { return }
        let a = NSAlert()
        a.messageText = "Do you trust “\(root.lastPathComponent)”?"
        a.informativeText =
            "Language servers can run code from a project, such as its build scripts. Without trust, Pluto still edits, searches and highlights, but there is no completion, errors or formatting."
        a.addButton(withTitle: "Trust")
        a.addButton(withTitle: "Open Without Trusting")
        a.beginSheetModal(for: window) { [weak self] r in
            guard let self, ready else { return }
            intelligence?.trust(r == .alertFirstButtonReturn)
            if let p = activePane { focus(p) }
        }
    }
    @objc func toggleTrust(_ s: Any?) { if let i = intelligence { i.trust(i.trusted != true) } }
    @objc func restartServers(_ s: Any?) { intelligence?.restart() }
    func serversChanged() {
        guard ready else { return }
        refreshStatus()
        allPanes.flatMap(\.tabs).forEach { ($0.view as? PreviewView)?.serversChanged() }
        allPanes.forEach { $0.refreshOffer() }
    }
    func problemsChanged() {
        guard ready else { return }
        refreshStatus()
        sidebar?.update(
            errors: Set(
                (intelligence?.problems ?? [:]).filter { $0.value.contains { $0.severity == 1 } }.keys.map {
                    $0.path(relativeTo: root!)
                }))
        for t in allPanes.flatMap(\.tabs) {
            if case .list(let l) = t.kind { l.refresh() }
            if case .preview(let p) = t.kind { p.showProblems() }
        }
    }
    func show(_ l: Location) {
        guard let e = activePane.open(l.url, keep: false)?.editor else { return }
        e.reveal(.init(location: e.document.offset(l.start), length: 0))
    }
    func show(list: ListView) {
        let e = list.editor
        activePane.insert(Tab(list))
        if let m = list.excerpts.allMatches.first { e.reveal(.init(location: m.location, length: 0)) }
    }
    /// Opens the preview of the active Typst file, or goes to it when it is already open.
    @objc func showPreview(_ s: Any?) { openPreview(aside: false) }
    @objc func showPreviewAside(_ s: Any?) { openPreview(aside: true) }
    private func openPreview(aside: Bool) {
        guard let e = activePane.editor, e.excerpts == nil, PreviewView.can(e.document) else {
            NSSound.beep()
            return
        }
        let from = activePane!
        let d = e.document
        for p in aside ? allPanes : [from] {
            if let i = p.tabs.firstIndex(where: { ($0.view as? PreviewView)?.document === d }) {
                p.select(i, focus: !aside)
                return
            }
        }
        let v = PreviewView(d, in: self)
        if aside {
            split(from, .maxXEdge).insert(Tab(v), focus: false)
            focus(from)
        } else {
            from.insert(Tab(v))
        }
    }
    @objc func showProblems(_ s: Any?) {
        guard intelligence != nil else {
            NSSound.beep()
            return
        }
        for p in allPanes {
            if let i = p.tabs.firstIndex(where: { if case .list(let l) = $0.kind { l.isProblems } else { false } }) {
                p.select(i)
                return
            }
        }
        show(list: ListView(self, title: "Problems"))
    }
    @objc func toggleLive(_ s: Any?) {
        if let d = activePane.editor?.document {
            d.isLive.toggle()
            stateChanged()
        }
    }
    @objc func toggleHints(_ s: Any?) { Settings.inlayHints.toggle() }
    /// The next problem after the cursor, starting again at the top. With none here, the first one elsewhere.
    @objc func nextProblem(_ s: Any?) { stepProblem(1) }
    @objc func previousProblem(_ s: Any?) { stepProblem(-1) }
    private func stepProblem(_ d: Int) {
        guard let e = activePane.editor else {
            NSSound.beep()
            return
        }
        let at = e.cursor
        let all = e.problems().filter { $0.value.severity <= 3 }.map(\.range.location).sorted()
        if let o = d > 0 ? all.first(where: { $0 > at }) ?? all.first : all.last(where: { $0 < at }) ?? all.last {
            e.reveal(.init(location: o, length: 0))
            e.assist.showProblem(at: o)
            return
        }
        guard let (u, p) = intelligence?.problems.min(by: { $0.key.path < $1.key.path }), let first = p.first else {
            NSSound.beep()
            return
        }
        show(.init(url: u, start: first.start, end: first.end))
        if let e = activePane.editor { e.assist.showProblem(at: e.cursor) }
    }

    // MARK: Panes
    var allPanes: [PaneView] {
        func walk(_ v: NSView) -> [PaneView] {
            (v as? PaneView).map { [$0] } ?? (v as? NSSplitView)?.arrangedSubviews.flatMap(walk) ?? []
        }
        return walk(content.panes)
    }
    private func updateRows() {
        for p in allPanes {
            var top = true
            var left = true
            var v: NSView = p
            while v !== content.panes, let s = v.superview as? NSSplitView {
                if s.arrangedSubviews.first !== v { if s.isVertical { left = false } else { top = false } }
                v = s
            }
            p.strip.tall = top
            p.strip.startInset.constant = top && left ? max(6, clearance) : 6
        }
        if content.panes.isHidden {
            terminal.strip.tall = true
            terminal.strip.startInset.constant = max(6, clearance)
        } else if hasTerminal {
            terminal.strip.tall = false
            terminal.strip.startInset.constant = 6
        }
        if hasTerminal { terminal.isExpanded = content.panes.isHidden }
    }
    func split(_ pane: PaneView, _ edge: CGRectEdge) -> PaneView {
        let new = PaneView(self)
        let sideways = edge == .minXEdge || edge == .maxXEdge
        let before = edge == .minXEdge || edge == .maxYEdge
        var parent = pane.superview as! NSSplitView
        let size = sideways ? pane.bounds.width : pane.bounds.height
        if parent.arrangedSubviews.count == 1 {
            parent.isVertical = sideways
        } else if parent.isVertical != sideways {
            let inner = NSSplitView()
            inner.isVertical = sideways
            inner.dividerStyle = .thin
            swap(pane, for: inner)
            inner.addArrangedSubview(pane)
            parent = inner
        }
        let i = parent.arrangedSubviews.firstIndex(of: pane)!
        parent.insertArrangedSubview(new, at: before ? i : i + 1)
        window?.layoutIfNeeded()
        let first = parent.arrangedSubviews[i]
        let start = parent.isVertical ? first.frame.minX : first.frame.minY
        parent.setPosition(start + size / 2, ofDividerAt: i)
        updateRows()
        return new
    }
    /// Puts `new` where `old` is, keeping its size.
    private func swap(_ old: NSView, for new: NSView) {
        let s = old.superview as! NSSplitView
        let i = s.arrangedSubviews.firstIndex(of: old)!
        let sizes = s.arrangedSubviews.map { s.isVertical ? $0.frame.width : $0.frame.height }
        new.frame = old.frame
        s.removeArrangedSubview(old)
        old.removeFromSuperview()
        s.insertArrangedSubview(new, at: i)
        apply(sizes, to: s)
    }
    private func apply(_ sizes: [CGFloat], to s: NSSplitView) {
        s.layoutSubtreeIfNeeded()
        var at: CGFloat = 0
        for (i, x) in sizes.dropLast().enumerated() {
            at += x
            s.setPosition(at, ofDividerAt: i)
            at += s.dividerThickness
        }
    }
    func emptied(_ pane: PaneView) {
        guard allPanes.count > 1, let s = pane.superview as? NSSplitView else {
            focus(pane)
            return
        }
        let i = s.arrangedSubviews.firstIndex(of: pane)!
        s.removeArrangedSubview(pane)
        pane.removeFromSuperview()
        let next = s.arrangedSubviews[min(i, s.arrangedSubviews.count - 1)]
        if s.arrangedSubviews.count == 1, s !== content.panes {
            s.removeArrangedSubview(next)
            next.removeFromSuperview()
            swap(s, for: next)
        }
        updateRows()
        if activePane === pane {
            focus((next as? PaneView) ?? allPanes.first { $0.isDescendant(of: next) } ?? allPanes[0])
        }
        stateChanged()
    }
    func focus(_ p: PaneView) {
        if activePane !== p, let t = activePane?.tab { autosave(t) }
        activePane = p
        if let s = p.tab?.view as? SearchView, s.field.stringValue.isEmpty {
            window?.makeFirstResponder(s.field)
        } else {
            window?.makeFirstResponder(p.editor?.textView ?? p.hex?.textView ?? p.preview?.pdf ?? p)
        }
        tabChanged(p)
    }
    func tabChanged(_ p: PaneView) {
        guard ready, p === activePane else { return }
        sidebar?.select(p.tab?.url)
        window?.representedURL = nil
        window?.title = [p.tab?.name, root?.lastPathComponent].compactMap { $0 }.joined(separator: " – ")
        intelligence?.update()
        refreshStatus()
        record()
        stateChanged()
    }
    func cursorMoved(in p: PaneView) {
        // Clicking into another pane's text makes it the active one.
        if p !== activePane, let v = p.editor?.textView, window?.firstResponder === v { focus(p) }
        guard p === activePane else { return }
        refreshStatus()
        record()
    }
    func stateChanged() {
        if ready {
            State.shared.changed()
            refreshStatus()
        }
    }

    // MARK: Terminal
    private var hasTerminal = false, terminalHeight = Double(Metrics.terminalHeight)
    var terminalShown: Bool { hasTerminal && !terminal.isHidden }
    /// Commands belong to the project. Without one, to the file's folder.
    var terminalFolder: URL { root ?? activePane.tab?.url?.deletingLastPathComponent() ?? .homeDirectory }
    private func showTerminal() {
        if !hasTerminal {
            hasTerminal = true
            content.outer.addArrangedSubview(terminal)
            content.outer.setHoldingPriority(.init(251), forSubviewAt: 1)
        } else {
            terminal.isHidden = false
        }
        content.outer.adjustSubviews()
        window?.layoutIfNeeded()
        let h = content.outer.bounds.height
        content.outer.setPosition(max(140, h - max(90, terminalHeight)), ofDividerAt: 0)
        if terminal.all.isEmpty { terminal.add() } else { terminal.select(terminal.active) }
        updateRows()
        stateChanged()
    }
    private func hideTerminal() {
        guard terminalShown else { return }
        if content.panes.isHidden { content.panes.isHidden = false } else { terminalHeight = terminal.frame.height }
        terminal.isHidden = true
        content.outer.adjustSubviews()
        updateRows()
        focus(activePane)
        stateChanged()
    }
    @objc func toggleTerminal(_ s: Any?) { if terminalShown { hideTerminal() } else { showTerminal() } }
    /// Gives the terminal everything but the status bar, or gives it back.
    @objc func expandTerminal(_ s: Any?) {
        if !terminalShown { showTerminal() }
        let out = !content.panes.isHidden
        if out { terminalHeight = terminal.frame.height }
        content.panes.isHidden = out
        content.outer.adjustSubviews()
        window?.layoutIfNeeded()
        if !out { content.outer.setPosition(content.outer.bounds.height - terminalHeight, ofDividerAt: 0) }
        updateRows()
        if let t = terminal.current { window?.makeFirstResponder(t) }
    }
    func terminalsEnded() { hideTerminal() }
    /// Leaving the code for the terminal saves it, so that commands see the newest version.
    func terminalFocused() { if let t = activePane?.tab { autosave(t) } }
    func openLink(_ u: URL, at p: (Int, Int)?) {
        if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false {
            NSWorkspace.shared.open(u)
            return
        }
        if content.panes.isHidden { expandTerminal(nil) }
        guard let t = activePane.open(u, keep: true) else { return }
        focus(activePane)
        if let p { t.editor?.reveal(line: p.0, column: p.1) }
    }

    // MARK: Status bar
    private var shownStatus: [String] = []
    private weak var placeLabel: NSTextField?
    func refreshStatus() {
        guard ready else { return }
        let e = activePane.editor
        let d = e?.document
        let p = e?.position ?? (line: 0, column: 0)
        let n = e?.textView.selectionManager.textSelections.count ?? 0
        let chosen = e?.textView.selectionManager.textSelections.reduce(0) { $0 + $1.range.length } ?? 0
        let place =
            n > 1 ? "\(n) cursors" : "\(p.line + 1):\(p.column + 1)" + (chosen > 0 ? " (\(chosen) selected)" : "")
        let isFile = e != nil && e?.excerpts == nil
        let indent =
            d.map { $0.indentation.tabs ? "Tabs: \($0.indentation.width)" : "Spaces: \($0.indentation.width)" } ?? ""
        let hexPlace = activePane.hex?.place
        let count = intelligence?.counts ?? (errors: 0, warnings: 0)
        let running = !(intelligence?.servers.isEmpty ?? true)
        let busy = serverStatus()
        let wrong = Settings.mistake
        let key = [
            branch ?? "", "\(running) \(count)", busy ?? "", hexPlace ?? place, indent,
            d?.language?.name ?? "Plain Text", "\(isFile)", "\(e != nil)", wrong ?? "",
            servingStatus ?? "",
        ]
        guard key != shownStatus else { return }
        var same = shownStatus
        if same.count == key.count { same[3] = key[3] }
        let moved = same == key
        shownStatus = key
        // Every key press and arrow key comes here, mostly with only another place.
        if moved, hexPlace == nil, let placeLabel, placeLabel.window != nil {
            placeLabel.stringValue = place
            return
        }
        for s in [content.left, content.right] { s.arrangedSubviews.forEach { $0.removeFromSuperview() } }
        if let branch {
            content.left.addArrangedSubview(
                StatusItem([symbol("arrow.triangle.branch", size: 10), label(branch, size: 11)], tip: "Branch") {
                    [weak self] in self?.pickBranch()
                })
        }
        if running {
            let e = count.errors > 0
            let w = count.warnings > 0
            content.left.addArrangedSubview(
                StatusItem(
                    [
                        symbol(
                            "xmark.circle\(e ? ".fill" : "")", size: 10, color: e ? .systemRed : .secondaryLabelColor),
                        label("\(count.errors)", size: 11),
                        symbol(
                            "exclamationmark.triangle\(w ? ".fill" : "")", size: 10,
                            color: w ? .systemYellow : .secondaryLabelColor), label("\(count.warnings)", size: 11),
                    ], tip: "Problems"
                ) { [weak self] in self?.showProblems(nil) })
        }
        if let servingStatus {
            content.left.addArrangedSubview(
                StatusItem([symbol("globe", size: 10), label(servingStatus, size: 11)], tip: "Served Folders") {
                    [weak self] in self.map { $0.pop($0.servingMenu()) }
                })
        }
        if let busy {
            let l = label(busy, size: 11, color: .tertiaryLabelColor)
            l.setContentCompressionResistancePriority(.init(200), for: .horizontal)
            content.left.addArrangedSubview(StatusItem([l], tip: busy))
        }
        if let wrong {
            content.left.addArrangedSubview(
                StatusItem(
                    [
                        symbol("exclamationmark.triangle.fill", size: 10, color: .systemYellow),
                        label("settings.json has a mistake", size: 11),
                    ], tip: wrong
                ) { AppDelegate.shared.open([Settings.url]) })
        }
        if let hexPlace {
            content.right.addArrangedSubview(StatusItem([label(hexPlace, size: 11)], tip: "Selected Bytes"))
        }
        defer {
            content.right.addArrangedSubview(
                StatusItem([symbol("terminal", size: 11)], tip: "Terminal") { [weak self] in self?.toggleTerminal(nil) }
            )
        }
        guard e != nil else { return }
        let l = label(place, size: 11)
        placeLabel = l
        content.right.addArrangedSubview(StatusItem([l], tip: "Go to Line") { [weak self] in self?.goToLine(nil) })
        guard isFile else { return }
        content.right.addArrangedSubview(
            StatusItem([label(indent, size: 11)], tip: "Indentation") { [weak self] in self?.pickIndentation() })
        content.right.addArrangedSubview(
            StatusItem([label(d?.language?.name ?? "Plain Text", size: 11)], tip: "Language") { [weak self] in
                self?.pickLanguage()
            })
    }
    /// What the servers are busy with, in a few words.
    private func serverStatus() -> String? {
        if let (id, p) = Toolbox.shared.installing.min(by: { $0.key < $1.key }) {
            return "Installing \(Grammars.name(id) ?? id)" + (p > 0.01 ? " \(Int(p * 100))%" : "…")
        }
        guard let i = intelligence else { return nil }
        if let id = i.broken.first { return "\(id) keeps stopping" }
        if let s = i.servers.values.sorted(by: { $0.kind.id < $1.kind.id }).first(where: {
            !$0.progress.isEmpty || $0.phase == .starting
        }) {
            guard let p = s.progress.last else { return "Starting \(s.kind.id)…" }
            return "\(s.kind.id): \(p.title)" + (p.percent.map { " \($0)%" } ?? "")
        }
        return nil
    }
    func pop(_ m: NSMenu, at p: NSPoint? = nil) {
        if let p = p ?? NSApp.currentEvent?.locationInWindow, let v = window?.contentView {
            m.popUp(positioning: nil, at: v.convert(p, from: nil), in: v)
        }
    }
    private func pickIndentation() {
        guard let d = activePane.tab?.document else { return }
        let m = NSMenu()
        for tabs in [false, true] {
            for w in [2, 4, 8] {
                let i = m.addItem(
                    withTitle: "\(tabs ? "Tabs" : "Spaces"): \(w)", action: #selector(setIndentation(_:)),
                    keyEquivalent: "")
                i.target = self
                i.tag = tabs ? -w : w
                i.state = d.indentation.tabs == tabs && d.indentation.width == w ? .on : .off
            }
            if !tabs { m.addItem(.separator()) }
        }
        pop(m)
    }
    @objc private func setIndentation(_ i: NSMenuItem) {
        guard let d = activePane.tab?.document else { return }
        d.indentation.tabs = i.tag < 0
        d.indentation.width = abs(i.tag)
        d.editors.forEach { $0.applyFont() }
        refreshStatus()
    }
    private func pickLanguage() {
        guard let d = activePane.tab?.document else { return }
        let m = NSMenu()
        for (n, id) in [("Plain Text", "")] + Language.all.map({ ($0.name, $0.id) }).sorted(by: { $0.0 < $1.0 }) {
            let i = m.addItem(withTitle: n, action: #selector(setLanguage(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = id
            i.state = (d.language?.id ?? "") == id ? .on : .off
        }
        pop(m)
    }
    @objc private func setLanguage(_ i: NSMenuItem) {
        activePane.tab?.document?.choose((i.representedObject as? String).flatMap { Language.named($0) })
        refreshStatus()
    }

    // MARK: Following the disk
    private var scanning = false, scanAgain = false, gitBusy = false, gitAgain = false
    private func rescan() {
        guard let root else { return }
        if scanning {
            scanAgain = true
            return
        }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let start = Date()
            let f = Core.Files(root: root)
            let paths = f.find("", limit: f.count).map(\.path)
            let all = Set(paths + f.folders), kinds = WarmUp.kinds(of: paths)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                files = f
                WarmUp.prepare(kinds)
                sidebar?.update(notIgnored: all, at: start)
                // Builds write constantly, so there is a pause between scans.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self else { return }
                    scanning = false
                    if scanAgain {
                        scanAgain = false
                        rescan()
                    }
                }
            }
        }
    }
    func refreshGit() {
        guard let root else { return }
        if gitBusy {
            gitAgain = true
            return
        }
        gitBusy = true
        let git = Git(trusted: intelligence?.trusted == true)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let s = git?.status(root)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                branch = s?.branch
                watchGit(s?.folders ?? [])
                sidebar?.update(git: s)
                refreshStatus()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self else { return }
                    gitBusy = false
                    if gitAgain {
                        gitAgain = false
                        refreshGit()
                    }
                }
            }
        }
    }
    /// A worktree, or a folder inside a repository, has its commits recorded outside the project.
    private func watchGit(_ all: [String]) {
        let out = Set(all.filter { !$0.hasPrefix(root!.path + "/") })
        guard out != gitWatcher?.folders ?? [] else { return }
        gitWatcher?.watcher.stop()
        gitWatcher =
            out.isEmpty
            ? nil
            : (
                out,
                Watcher(Array(out)) { [weak self] in
                    if $0.contains(where: { !$0.hasSuffix(".lock") }) {
                        self?.committed()
                        self?.refreshGit()
                    }
                }
            )
    }
    private func committed() { allPanes.flatMap(\.tabs).forEach { $0.editor?.loadBase() } }
    private func diskChanged(_ raw: [String]) {
        guard let root else { return }
        // macOS reports /private/tmp for what everything else calls /tmp.
        let paths = raw.map { $0.hasPrefix("/private" + root.path) ? String($0.dropFirst(8)) : $0 }
        let git = root.path + "/.git"
        let outside = paths.filter { $0 != git && !$0.hasPrefix(git + "/") }
        if outside.count < paths.count, paths.contains(where: { $0.hasPrefix(git) && !$0.hasSuffix(".lock") }) {
            committed()
        }
        refreshGit()
        guard !outside.isEmpty else { return }
        intelligence?.servers.values.forEach { $0.filesChanged(Array(Set(outside))) }
        for p in Set(outside) { Document.loaded(URL(filePath: p))?.checkDisk() }
        checkOthers()
        sidebar?.foldersChanged(Set(outside.map { ($0 as NSString).deletingLastPathComponent }))
        rescan()
    }

    /// Pictures, PDFs and bytes follow the disk too.
    private func checkOthers() {
        for p in allPanes { for t in p.tabs { if case .other(let o) = t.kind, o.checkDisk() { p.refresh() } } }
    }
    /// Tabs of files that are not text, and folders that are served, go along when something is moved.
    func moved(_ a: String, to b: String) {
        for s in webServers where s.folder.path == a || s.folder.path.hasPrefix(a + "/") {
            s.folder = URL(filePath: b + s.folder.path.dropFirst(a.count))
        }
        for p in allPanes {
            for t in p.tabs {
                if case .other(let o) = t.kind, o.url.path == a || o.url.path.hasPrefix(a + "/") {
                    o.url = URL(filePath: b + o.url.path.dropFirst(a.count))
                    p.refresh()
                }
            }
        }
    }

    // MARK: Saving
    func report(_ e: Error) {
        if let window { NSAlert(error: e).beginSheetModal(for: window) } else { NSAlert(error: e).runModal() }
    }
    func autosave(_ t: Tab) {
        guard ready else { return }
        do {
            switch t.kind {
            case .file(let d): try autosave(d)
            case .search(let s): try s.excerpts.sources.forEach(autosave)
            case .list(let l): try l.excerpts.sources.forEach(autosave)
            case .other, .preview: break
            }
        } catch { report(error) }
    }
    /// Formats on the way, then saves if nothing else has happened to the file.
    private func autosave(_ d: Document) throws {
        guard d.url != nil, d.isDirty else { return }
        d.checkDisk()
        guard d.isDirty, d.conflict == .none else { return }
        guard let i = intelligence else {
            try d.autosave()
            return
        }
        i.format(d) { [weak self] _ in do { try d.autosave() } catch { self?.report(error) } }
    }
    func autosaveAll() { allPanes.flatMap(\.tabs).forEach(autosave) }
    /// Makes sure nothing unsaved is lost when `t` closes. False means stay open.
    func settle(_ t: Tab) -> Bool {
        switch t.kind {
        case .file(let d): settle(d)
        case .search(let s): settle(s.excerpts)
        case .list(let l): settle(l.excerpts)
        case .other, .preview: true
        }
    }
    private func settle(_ x: Excerpts) -> Bool {
        x.sources.allSatisfy { d in !d.isDirty || Document.isShown(d, besides: x) || settle(d) }
    }
    func settle(_ d: Document) -> Bool {
        d.checkDisk()
        if d.url != nil, d.isDirty, d.conflict == .none { intelligence?.formatNow(d) }
        do { try d.autosave() } catch {
            report(error)
            return false
        }
        guard d.isDirty else { return true }
        let a = NSAlert()
        func ask(_ title: String, _ info: String, _ buttons: [String]) -> Int {
            a.messageText = title
            a.informativeText = info
            buttons.forEach { a.addButton(withTitle: $0) }
            return a.runModal().rawValue - 1000
        }
        do {
            if d.conflict == .changed {
                switch ask(
                    "“\(d.name)” also changed on disk.", "Your edits have not been saved.",
                    ["Keep My Edits", "Cancel", "Use the Version on Disk"])
                {
                case 0:
                    d.keepMine()
                    try d.save()
                    return true
                case 2:
                    d.takeDisk()
                    return true
                default: return false
                }
            }
            switch ask(
                d.url == nil ? "Save “\(d.name)”?" : "“\(d.name)” was deleted from disk.",
                "Your changes will be lost if you don’t save them.", ["Save", "Cancel", "Don’t Save"])
            {
            case 0:
                if d.url == nil { return saveAs(d) }
                try d.save()
                return true
            case 2: return true
            default: return false
            }
        } catch {
            report(error)
            return false
        }
    }
    @discardableResult private func saveAs(_ d: Document) -> Bool {
        let p = NSSavePanel()
        p.nameFieldStringValue = d.url?.lastPathComponent ?? d.name
        p.directoryURL = d.url?.deletingLastPathComponent() ?? root
        p.isExtensionHidden = false
        guard p.runModal() == .OK, let u = p.url else { return false }
        do {
            try d.save(as: u)
            return true
        } catch {
            report(error)
            return false
        }
    }
    @objc func save(_ s: Any?) { save(formatting: true) }
    private func save(formatting: Bool) {
        guard let t = activePane.tab else { return }
        guard let d = t.document else {
            if formatting {
                autosave(t)
            } else if let x = t.editor?.excerpts {
                do { try x.save() } catch { report(error) }
            }
            return
        }
        if d.url == nil {
            saveAs(d)
            return
        }
        d.checkDisk()
        if d.conflict == .changed {
            _ = settle(d)
            return
        }
        func write() { do { try d.save() } catch { report(error) } }
        if formatting, let i = intelligence { i.format(d) { _ in write() } } else { write() }
    }
    @objc func saveWithoutFormatting(_ s: Any?) { save(formatting: false) }
    @objc func saveAsPanel(_ s: Any?) { if let d = activePane.tab?.document { saveAs(d) } }

    // MARK: Tabs
    private var closedTabs: [(State.TabState, Int)] = []
    func closed(_ t: Tab, at i: Int, in p: PaneView) {
        if let s = Self.state(of: t) {
            closedTabs.append((s, i))
            closedTabs = closedTabs.suffix(50)
        }
    }
    @objc func newTab(_ s: Any?) {
        if inTerminal {
            terminal.add()
            return
        }
        activePane.insert(Tab(Document()), at: activePane.tabs.count)
        if root != nil { finder.show() }
    }
    private var inTerminal: Bool { hasTerminal && terminal.hasFocus }
    @objc func closeTab(_ s: Any?) {
        if inTerminal {
            terminal.close(terminal.active)
            return
        }
        if activePane.tab == nil { NSSound.beep() } else { activePane.close(activePane.active) }
    }
    @objc func reopenTab(_ s: Any?) {
        guard let (t, i) = closedTabs.popLast(), let tab = make(t) else {
            NSSound.beep()
            return
        }
        tab.temporary = false
        activePane.insert(tab, at: i)
        tab.editor?.reveal(.init(location: t.cursor, length: 0))
    }
    @objc func pickTab(_ i: NSMenuItem) {
        if inTerminal {
            terminal.shortcut(i.tag)
            return
        }
        activePane.shortcut(i.tag)
    }
    @objc func nextTab(_ s: Any?) {
        if inTerminal {
            terminal.step(1)
            return
        }
        let n = activePane.tabs.count
        if n > 0 { activePane.select((activePane.active + 1) % n) }
    }
    @objc func previousTab(_ s: Any?) {
        if inTerminal {
            terminal.step(-1)
            return
        }
        let n = activePane.tabs.count
        if n > 0 { activePane.select((activePane.active + n - 1) % n) }
    }
    func opened(_ u: URL) {
        guard let root else { return }
        let p = u.standardizedFileURL.resolvingSymlinksInPath().path(relativeTo: root)
        guard !p.hasPrefix("/") else { return }
        recentPaths.removeAll { $0 == p }
        recentPaths.insert(p, at: 0)
        recentPaths = Array(recentPaths.prefix(100))
    }
    func openFound(_ u: URL, at p: (Int, Int)?, split s: Bool) {
        // ⌘T's empty tab gives way to the file picked over it.
        let pane = activePane!
        let blank = pane.tab.flatMap { t in
            t.document.map { $0.url == nil && $0.storage.length == 0 } ?? false ? t : nil
        }
        let target = s ? split(pane, .maxXEdge) : pane
        guard let t = target.open(u, keep: true) else {
            if s { emptied(target) }
            return
        }
        if let blank, let i = pane.tabs.firstIndex(where: { $0 === blank }) {
            pane.remove(i)
            if pane.tabs.isEmpty { emptied(pane) }
        }
        focus(target)
        if let p { t.editor?.reveal(line: p.0, column: p.1) }
    }
    @objc func goToFile(_ s: Any?) { if root != nil { finder.show() } else { NSSound.beep() } }
    @objc func goToLine(_ s: Any?) { if activePane.editor != nil { finder.show(":") } }
    @objc func searchProject(_ s: Any?) {
        guard let root else {
            NSSound.beep()
            return
        }
        var q = ""
        if let e = activePane.editor, let r = e.textView.selectionManager.textSelections.last?.range, r.length > 0,
            r.length < 200
        {
            let s = e.document.text.substring(with: r)
            if !s.contains("\n") { q = s }
        }
        let v = SearchView(root: root, query: q)
        activePane.insert(Tab(v))
        window?.makeFirstResponder(v.field)
        v.field.selectText(nil)
    }
    /// From an excerpt to the file it shows.
    @objc func openExcerpt(_ s: Any?) {
        if let e = activePane.editor, let (d, at) = e.excerpts?.source(of: e.cursor), let u = d.url {
            activePane.open(u, keep: true)?.editor?.reveal(.init(location: at, length: 0))
        } else {
            NSSound.beep()
        }
    }
    @objc func toggleSidebar(_ s: Any?) { top.toggle() }
    // These reach the active pane even while the file tree has the focus.
    @objc func showFind(_ s: Any?) { activePane.showFind(s) }
    @objc func showReplace(_ s: Any?) { activePane.showReplace(s) }
    @objc func findNext(_ s: Any?) { activePane.findNext(s) }
    @objc func findPrevious(_ s: Any?) { activePane.findPrevious(s) }
    @objc func showSymbols(_ s: Any?) { activePane.showSymbols(s) }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(goBack(_:)): at > 0
        case #selector(goForward(_:)): at < history.count - 1
        case #selector(reopenTab(_:)): !closedTabs.isEmpty
        case #selector(goToFile(_:)), #selector(searchProject(_:)), #selector(toggleSidebar(_:)): root != nil
        case #selector(save(_:)), #selector(saveWithoutFormatting(_:)), #selector(saveAsPanel(_:)):
            activePane.tab != nil
        case #selector(openExcerpt(_:)): activePane.editor?.excerpts != nil
        case #selector(toggleTrust(_:)):
            {
                i.title = intelligence?.trusted == true ? "Stop Trusting This Project" : "Trust This Project"
                return root != nil
            }()
        case #selector(serveProject(_:)):
            {
                i.title = root.flatMap(server(for:)) == nil ? "Serve Project in Browser" : "Stop Serving Project"
                return root != nil
            }()
        case #selector(toggleTerminal(_:)):
            {
                i.title = terminalShown ? "Hide Terminal" : "Show Terminal"
                return true
            }()
        case #selector(expandTerminal(_:)):
            {
                i.title = content.panes.isHidden ? "Shrink Terminal" : "Expand Terminal"
                return terminalShown
            }()
        case #selector(toggleLive(_:)):
            {
                let d = activePane.editor?.document
                let md = d?.language?.id == "markdown" && activePane.editor?.excerpts == nil
                i.state = md && d!.isLive ? .on : .off
                return md
            }()
        case #selector(toggleHints(_:)):
            {
                i.state = Settings.inlayHints ? .on : .off
                return true
            }()
        case #selector(restartServers(_:)): intelligence?.trusted == true
        case #selector(showPreview(_:)), #selector(showPreviewAside(_:)):
            activePane.editor.map { $0.excerpts == nil && PreviewView.can($0.document) } ?? false
        case #selector(format(_:)): activePane.tab?.document.map { intelligence?.canFormat($0) ?? false } ?? false
        case #selector(exportTypst(_:)): typstTarget != nil
        case #selector(showProblems(_:)): root != nil
        case #selector(goToDefinition(_:)), #selector(goToType(_:)), #selector(goToImplementation(_:)),
            #selector(findReferences(_:)), #selector(rename(_:)), #selector(codeActions(_:)):
            activePane.editor != nil
        default: true
        }
    }

    // MARK: Code intelligence
    private func ask(_ method: String, _ ability: String, _ title: String, always: Bool = false) {
        if let e = activePane.editor, let i = intelligence {
            i.go(method, ability, from: e, title: title, always: always)
        } else {
            NSSound.beep()
        }
    }
    @objc func goToDefinition(_ s: Any?) { ask("definition", "definitionProvider", "Definitions of") }
    @objc func goToType(_ s: Any?) { ask("typeDefinition", "typeDefinitionProvider", "Types of") }
    @objc func goToImplementation(_ s: Any?) { ask("implementation", "implementationProvider", "Implementations of") }
    @objc func findReferences(_ s: Any?) { ask("references", "referencesProvider", "References to", always: true) }
    @objc func rename(_ s: Any?) { activePane.editor?.assist.rename() }
    @objc func codeActions(_ s: Any?) { activePane.editor?.assist.showActions() }
    /// Formats without saving, even when the language is set not to format on save.
    @objc func format(_ s: Any?) {
        if let d = activePane.tab?.document, let i = intelligence, i.canFormat(d) {
            i.format(d, asked: true) { if !$0 { NSSound.beep() } }
        } else {
            NSSound.beep()
        }
    }
    @objc func complete(_ s: Any?) { activePane.editor?.assist.complete(asked: true) }

    // MARK: History
    private var history: [(url: URL, offset: Int, line: Int)] = [], at = -1, travelling = false
    private func record() {
        guard !travelling, let e = activePane.editor, let u = activePane.tab?.document?.url else { return }
        let l = e.position.line
        // Small moves update the current place; far ones, and other files, are new places.
        if history.indices.contains(at), history[at].url == u, abs(history[at].line - l) < 10 {
            history[at] = (u, e.cursor, l)
        } else {
            history = Array(history.prefix(at + 1).suffix(99)) + [(u, e.cursor, l)]
            at = history.count - 1
        }
        updateArrows()
    }
    private func travel(_ d: Int) {
        guard history.indices.contains(at + d) else {
            NSSound.beep()
            return
        }
        at += d
        let h = history[at]
        travelling = true
        activePane.open(h.url, keep: true)?.editor?.reveal(.init(location: h.offset, length: 0))
        travelling = false
        updateArrows()
    }
    private func updateArrows() {
        for p in allPanes {
            p.strip.canGoBack = at > 0
            p.strip.canGoForward = at < history.count - 1
        }
    }
    @objc func goBack(_ s: Any?) { travel(-1) }
    @objc func goForward(_ s: Any?) { travel(1) }

    // MARK: State
    private static func state(of t: Tab) -> State.TabState? {
        let c = t.editor?.cursor ?? 0
        switch t.kind {
        case .file(let d):
            return d.url == nil && d.storage.length == 0
                ? nil
                : .init(
                    path: d.url?.path, text: d.url == nil ? d.text as String : nil, name: d.url == nil ? d.name : nil,
                    source: d.isLive ? nil : true,
                    language: d.url == nil && d.languageChosen ? d.language?.id ?? "" : nil, temporary: t.temporary,
                    cursor: c)
        case .list: return nil
        case .preview(let p): return p.document.url.map { .init(path: $0.path, preview: true) }
        case .search(let s): return .init(query: s.field.stringValue, mode: s.controls.chosen?.rawValue)
        case .other(let o): return .init(path: o.url.path, temporary: t.temporary)
        }
    }
    private func make(_ s: State.TabState) -> Tab? {
        let t: Tab
        if s.preview ?? false {
            guard let p = s.path, let d = try? Document.at(URL(filePath: p)), PreviewView.can(d) else { return nil }
            t = Tab(PreviewView(d, in: self))
        } else if let p = s.path {
            let u = URL(filePath: p)
            guard FileManager.default.fileExists(atPath: p) else { return nil }
            t = (try? Document.at(u)).map { Tab($0) } ?? Tab(other: u)
        } else if let q = s.query {
            guard let root else { return nil }
            t = Tab(SearchView(root: root, query: q, mode: s.mode.flatMap(SearchMode.init)))
        } else {
            let d = Document(untitled: s.text ?? "", name: s.name)
            if let l = s.language { d.choose(Language.named(l)) }
            t = Tab(d)
        }
        if s.source ?? false { t.document?.isLive = false }
        t.temporary = s.temporary
        return t
    }
    private func state(of v: NSView) -> State.PaneState {
        if let s = v as? NSSplitView {
            return .init(
                vertical: s.isVertical,
                sizes: s.arrangedSubviews.map { s.isVertical ? $0.frame.width : $0.frame.height },
                children: s.arrangedSubviews.map(state))
        }
        let p = v as! PaneView
        let kept = p.tabs.compactMap { t in Self.state(of: t).map { (t, $0) } }
        return .init(tabs: kept.map(\.1), active: kept.firstIndex { $0.0 === p.tab }, focused: p === activePane)
    }
    var state: State.WindowState {
        .init(
            root: root?.path, frame: NSStringFromRect(window?.frame ?? .zero), sidebarHidden: top.hidden,
            sidebarWidth: sidebar.flatMap { top.hidden ? nil : $0.view.frame.width } ?? Metrics.sidebarWidth,
            panes: state(of: content.panes), recent: recentPaths, expanded: sidebar?.expanded() ?? [],
            terminalShown: terminalShown,
            terminalHeight: terminalShown && !content.panes.isHidden ? terminal.frame.height : terminalHeight)
    }
    private func restore(_ s: State.PaneState, into v: NSSplitView) {
        v.isVertical = s.vertical ?? true
        for c in s.children ?? [] {
            if c.children != nil {
                let n = NSSplitView()
                n.dividerStyle = .thin
                v.addArrangedSubview(n)
                restore(c, into: n)
                continue
            }
            let p = PaneView(self)
            v.addArrangedSubview(p)
            if c.focused ?? false || activePane == nil { activePane = p }
            for t in c.tabs ?? [] {
                if let tab = make(t) {
                    p.insert(tab, at: p.tabs.count, focus: false)
                    let at = min(t.cursor, tab.document?.storage.length ?? 0)
                    if at > 0 { restored.append((tab, at)) }
                }
            }
            if let a = c.active { p.select(min(a, p.tabs.count - 1), focus: false) }
        }
    }
    private var restored: [(Tab, Int)] = []
    private func resize(_ s: State.PaneState, _ v: NSSplitView) {
        if let z = s.sizes, z.count == v.arrangedSubviews.count { apply(z.map { CGFloat($0) }, to: v) }
        for (c, w) in zip(s.children ?? [], v.arrangedSubviews) { if let w = w as? NSSplitView { resize(c, w) } }
        if v === content.panes {
            for (t, at) in restored { t.editor?.reveal(.init(location: at, length: 0), focus: false) }
            restored = []
        }
    }

    // MARK: Window
    func windowDidResignKey(_ n: Notification) { autosaveAll() }
    func windowDidBecomeKey(_ n: Notification) {
        Document.all.forEach { $0.checkDisk() }
        checkOthers()
    }
    func windowDidResize(_ n: Notification) { stateChanged() }
    func windowDidMove(_ n: Notification) { stateChanged() }
    func windowShouldClose(_ w: NSWindow) -> Bool {
        // Closing the last window quits, which keeps its tabs for next time.
        if AppDelegate.shared.windows.count == 1 {
            NSApp.terminate(nil)
            return false
        }
        let busy = busyTerminals
        if !busy.isEmpty, !TerminalPanel.confirm(busy, "Close") { return false }
        return allPanes.flatMap(\.tabs).allSatisfy { !$0.isDirty || settle($0) }
    }
    var busyTerminals: [TerminalView] { hasTerminal ? terminal.all.filter(\.isBusy) : [] }
    func windowWillClose(_ n: Notification) {
        ready = false
        CrashLog.step("close window", root?.path)
        if hasTerminal { terminal.shutDown() }
        settingsObserver.map(NotificationCenter.default.removeObserver)
        intelligence?.stop()
        webServers.forEach { $0.stop() }
        watcher?.stop()
        gitWatcher?.watcher.stop()
        finder.hide()
        allPanes.forEach { $0.shutDown() }
        AppDelegate.shared.closed(self)
    }
}
extension Document {
    static func isShown(_ d: Document, besides x: Excerpts) -> Bool { !d.editors.filter { $0.excerpts !== x }.isEmpty }
}

/// Lets the menus have ⇧Esc. macOS asks them only about keys with ⌘, ⌃ or ⌥ and about function keys.
final class EditorWindow: NSWindow {
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, e.keyCode == 53,
            e.modifierFlags.intersection([.command, .control, .option, .shift]) == .shift,
            // Holding the keys down does it once.
            e.isARepeat || NSApp.mainMenu?.performKeyEquivalent(with: e) == true
        {
            return
        }
        super.sendEvent(e)
    }
}
