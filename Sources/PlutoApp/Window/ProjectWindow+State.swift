import AppKit
import CodeEditTextView

extension ProjectWindow {
    // MARK: History
    func record() {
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
    static func state(of t: Tab) -> State.TabState? {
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
    func make(_ s: State.TabState) -> Tab? {
        let t: Tab
        if s.preview ?? false {
            guard let p = s.path, let d = try? Document.at(URL(filePath: p)), PreviewView.can(d) else { return nil }
            t = Tab(PreviewView.make(d, in: self))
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
    func restore(_ s: State.PaneState, into v: NSSplitView) {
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
    func resize(_ s: State.PaneState, _ v: NSSplitView) {
        if let z = s.sizes, z.count == v.arrangedSubviews.count { apply(z.map { CGFloat($0) }, to: v) }
        for (c, w) in zip(s.children ?? [], v.arrangedSubviews) { if let w = w as? NSSplitView { resize(c, w) } }
        if v === content.panes {
            for (t, at) in restored { t.editor?.reveal(.init(location: at, length: 0), focus: false) }
            restored = []
        }
    }
}
