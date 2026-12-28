import AppKit
import CodeEditTextView

extension ProjectWindow {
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
    var inTerminal: Bool { hasTerminal && terminal.hasFocus }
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
        jump {
            activePane.insert(tab, at: i)
            tab.editor?.reveal(.init(location: t.cursor, length: 0))
        }
    }
    @objc func pickTab(_ i: NSMenuItem) {
        inTerminal ? terminal.shortcut(i.tag) : activePane.shortcut(i.tag)
    }
    @objc func nextTab(_ s: Any?) { inTerminal ? terminal.step(1) : activePane.step(1) }
    @objc func previousTab(_ s: Any?) { inTerminal ? terminal.step(-1) : activePane.step(-1) }
    func opened(_ u: URL) {
        guard let root else { return }
        let p = u.real.path(relativeTo: root)
        guard !p.hasPrefix("/") else { return }
        recentPaths.removeAll { $0 == p }
        recentPaths.insert(p, at: 0)
        recentPaths = Array(recentPaths.prefix(100))
    }
    func openFound(_ u: URL, at p: (Int, Int)?, split s: Bool) {
        jump { show(found: u, at: p, split: s) }
    }
    private func show(found u: URL, at p: (Int, Int)?, split s: Bool) {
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
        if let e = activePane.editor, let (d, at) = e.excerpts?.source(of: e.cursor) {
            open(d, at: at)
        } else {
            NSSound.beep()
        }
    }
    func open(_ d: Document, at offset: Int) {
        guard let u = d.url else { return }
        jump { activePane.open(u, keep: true)?.editor?.reveal(.init(location: offset, length: 0)) }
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
        case #selector(goBack(_:)): history.canGoBack
        case #selector(goForward(_:)): history.canGoForward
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
                let md = activePane.editor?.isMarkdown ?? false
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
}
