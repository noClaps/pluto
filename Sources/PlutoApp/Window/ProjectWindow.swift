import AppKit
import CodeEditTextView

/// One window, showing one project or a few loose files.
final class ProjectWindow: NSObject, NSWindowDelegate, NSMenuItemValidation {
    let root: URL?
    private(set) var window: NSWindow?
    let content = ContentVC(), split = SplitVC()
    var top: RootVC!
    var sidebar: SidebarVC?, activePane: PaneView!
    var files: Core.Files?, recentPaths: [String] = []
    var branch: String?
    var settingsObserver: Any?, watcher: Watcher?, gitWatcher: (folders: Set<String>, watcher: Watcher)?,
        clearance: CGFloat = 0, ready = false
    lazy var finder = FileFinder(self)
    lazy var terminal = TerminalPanel(self)
    private(set) var intelligence: Intelligence?
    var webServers: [WebServer] = []
    var shownStatus: [String] = []
    weak var placeLabel: NSTextField?
    var scanning = false, scanAgain = false, gitBusy = false, gitAgain = false
    var closedTabs: [(State.TabState, Int)] = []
    private(set) lazy var history = History(self)
    var restored: [(Tab, Int)] = []

    init(root r: URL?, state: State.WindowState? = nil) {
        root = r?.real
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
        jump {
            guard let e = activePane.open(l.url, keep: false)?.editor else { return }
            e.reveal(.init(location: e.document.offset(l.start), length: 0))
        }
    }
    func show(list: ListView) {
        let e = list.editor
        activePane.insert(Tab(list))
        if let m = list.excerpts.allMatches.first { e.reveal(.init(location: m.location, length: 0)) }
    }
    /// Opens the preview of the active Typst or SVG file, or goes to it when it is already open.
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
        let v = PreviewView.make(d, in: self)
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
            jump(.step) { e.reveal(.init(location: o, length: 0)) }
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
        if hasTerminal {
            let expanded = content.panes.isHidden
            terminal.strip.tall = expanded
            terminal.strip.startInset.constant = expanded ? max(6, clearance) : 6
            terminal.isExpanded = expanded
        }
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
    func apply(_ sizes: [CGFloat], to s: NSSplitView) {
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
            window?.makeFirstResponder(p.editor?.textView ?? p.hex?.textView ?? p.preview?.focus ?? p)
        }
        tabChanged(p)
    }
    func tabChanged(_ p: PaneView) {
        guard ready, p === activePane else { return }
        sidebar?.select(p.tab?.url)
        window?.representedURL = nil
        window?.title = [p.tab?.name, root?.lastPathComponent].compactMap { $0 }.joined(separator: " – ")
        intelligence?.update()
        history.record()
        stateChanged()
    }
    func cursorMoved(in p: PaneView) {
        // Clicking into another pane's text makes it the active one.
        if p !== activePane, let v = p.editor?.textView, window?.firstResponder === v { focus(p) }
        guard p === activePane else { return }
        refreshStatus()
        history.record()
    }
    func stateChanged() {
        if ready {
            State.shared.changed()
            refreshStatus()
        }
    }

    // MARK: Terminal
    var hasTerminal = false, terminalHeight = Double(Metrics.terminalHeight)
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
            NSWorkspace.shared.hand(u)
            return
        }
        if content.panes.isHidden { expandTerminal(nil) }
        jump {
            guard let t = activePane.open(u, keep: true) else { return }
            focus(activePane)
            if let p { t.editor?.reveal(line: p.0, column: p.1) }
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

    // MARK: Window
    func windowDidResignKey(_ n: Notification) {
        autosaveAll()
        // The pointer can show help and links in text that hasn't got the keyboard.
        for e in allPanes.compactMap(\.editor) {
            e.madeAssist?.leave()
            e.textView.link = nil
        }
    }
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
