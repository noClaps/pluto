import AppKit

final class ContentVC: NSViewController {
    let split = NSSplitView(), panes = NSSplitView(), terminal = FillView(Theme.background)
    let pane = PaneView([.init(name: "main.rs"), .init(name: "lexer.rs", dirty: true), .init(name: "expr.rs", temporary: true)], active: 1)
    var terminalFocused = false
    lazy var terminals = TabStrip([.init(name: "zsh", symbol: "terminal"), .init(name: "cargo", symbol: "terminal")], active: 1, newName: "zsh", newSymbol: "terminal", buttons: [
        flatButton("", "arrow.up.left.and.arrow.down.right", target: self, action: #selector(expandTerminal)), flatButton("", "xmark", target: self, action: #selector(toggleTerminal)),
    ])
    var focused: TabStrip { terminalFocused && !terminal.isHidden ? terminals : pane.strip }
    let preview = PaneView([.init(name: "notes.md")], preview: true)
    override func loadView() {
        view = FillView(Theme.background); view.translatesAutoresizingMaskIntoConstraints = true
        pane.strip.focus = { [weak self] in self?.terminalFocused = false }; terminals.focus = { [weak self] in self?.terminalFocused = true }
        split.isVertical = false; split.dividerStyle = .thin; panes.isVertical = true; panes.dividerStyle = .thin
        panes.addArrangedSubview(pane); split.addArrangedSubview(panes); split.addArrangedSubview(terminal)
        split.setHoldingPriority(.init(200), forSubviewAt: 0); split.setHoldingPriority(.init(260), forSubviewAt: 1)
        buildTerminal()
        let status = FillView(Theme.background); status.topLine = true
        func text(_ t: String) -> StatusItem { StatusItem([label(t, size: 11)]) }
        let left = hstack([
            StatusItem([symbol("arrow.triangle.branch", size: 10), label("main", size: 11)]),
            StatusItem([symbol("xmark.octagon", size: 10), label("1", size: 11), symbol("exclamationmark.triangle", size: 10), label("3", size: 11)]),
            StatusItem([label("rust-analyzer: indexing 42%", size: 11, color: .tertiaryLabelColor)]),
        ], spacing: 0)
        let right = hstack([text("22:67"), text("Spaces: 4"), text("Rust"), StatusItem([symbol("terminal", size: 11)], action: { [weak self] in self?.toggleTerminal() })], spacing: 0)
        for v in [split, status] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        status.addSubview(left); status.addSubview(right)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: view.topAnchor), split.leadingAnchor.constraint(equalTo: g.leadingAnchor), split.trailingAnchor.constraint(equalTo: g.trailingAnchor), split.bottomAnchor.constraint(equalTo: status.topAnchor),
            status.leadingAnchor.constraint(equalTo: g.leadingAnchor), status.trailingAnchor.constraint(equalTo: g.trailingAnchor), status.bottomAnchor.constraint(equalTo: view.bottomAnchor), status.heightAnchor.constraint(equalToConstant: Metrics.statusBarHeight),
            left.leadingAnchor.constraint(equalTo: status.leadingAnchor, constant: 5), left.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: status.trailingAnchor, constant: -5), right.centerYAnchor.constraint(equalTo: status.centerYAnchor),
        ])
    }
    func buildTerminal() {
        let a = NSMutableAttributedString(), f = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        for (s, c) in [("~/Programming/ncc ", NSColor.systemBlue), ("main ", .systemPurple), ("❯ ", .systemGreen), ("cargo test\n", Theme.plain),
                       ("   Compiling ", .systemGreen), ("ncc v0.1.0\n", Theme.plain), ("error[E0425]", .systemRed), (": cannot find value `othr` in this scope\n  --> src/lexer.rs:22:63\n\n", Theme.plain),
                       ("~/Programming/ncc ", .systemBlue), ("main ", .systemPurple), ("❯ ", .systemGreen), ("▋", Theme.plain)] {
            a.append(.init(string: s, attributes: [.font: f, .foregroundColor: c]))
        }
        let t = NSTextField(labelWithAttributedString: a); t.maximumNumberOfLines = 0
        for v in [t, terminals] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; terminal.addSubview(v) }
        terminal.clipsToBounds = true
        NSLayoutConstraint.activate([
            terminals.topAnchor.constraint(equalTo: terminal.topAnchor), terminals.leadingAnchor.constraint(equalTo: terminal.leadingAnchor), terminals.trailingAnchor.constraint(equalTo: terminal.trailingAnchor),
            t.topAnchor.constraint(equalTo: terminals.bottomAnchor, constant: 6), t.leadingAnchor.constraint(equalTo: terminal.leadingAnchor, constant: 14),
        ])
    }
    override func mouseDown(with e: NSEvent) { terminalFocused = terminal.frame.contains(split.convert(e.locationInWindow, from: nil)) }
    @objc func newTab() { focused.add() }
    @objc func closeTab() { focused.close(focused.active) }
    @objc func pickTab(_ i: NSMenuItem) { focused.shortcut(i.tag) }
    @objc func tabStyle(_ i: NSMenuItem) { TabStyle.current = TabStyle(rawValue: i.tag)!; for s in [pane.strip, preview.strip, terminals] { s.reload() } }
    var sidebarHidden = false
    /// Extra room at the window's top left while the sidebar button overlaps this side.
    var clearance: CGFloat = 0 { didSet { updateTopRow() } }
    func updateTopRow() {
        terminals.rowHeight.constant = panes.isHidden ? Metrics.topRowHeight : Metrics.tabBarHeight
        pane.strip.startInset.constant = max(6, clearance); terminals.startInset.constant = panes.isHidden ? max(6, clearance) : 6
    }
    func place() { split.setPosition(split.bounds.height - Metrics.terminalHeight, ofDividerAt: 0) }
    @objc func toggleTerminal() {
        if panes.isHidden { panes.isHidden = false; updateTopRow() }
        terminal.isHidden.toggle(); terminalFocused = !terminal.isHidden; split.adjustSubviews(); if !terminal.isHidden { place() }
    }
    @objc func expandTerminal() {
        if terminal.isHidden { toggleTerminal() }
        panes.isHidden.toggle(); split.adjustSubviews(); if !panes.isHidden { place() }; updateTopRow()
    }
    @objc func toggleSplit() {
        if preview.superview == nil { panes.addArrangedSubview(preview); view.layoutSubtreeIfNeeded(); panes.setPosition(panes.bounds.width * 0.58, ofDividerAt: 0) }
        else { panes.removeArrangedSubview(preview); preview.removeFromSuperview() }
    }
}

/// Owns the one sidebar button, which rides the sidebar's edge and comes to rest beside the window buttons.
final class RootVC: NSViewController {
    let split: SplitVC, content: ContentVC
    lazy var button = glassButton("sidebar.left", "Toggle Sidebar", target: self, action: #selector(toggle))
    lazy var x = button.leadingAnchor.constraint(equalTo: view.leadingAnchor)
    init(_ s: SplitVC, _ c: ContentVC) { split = s; content = c; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        view = NSView(); addChild(split); view.addSubview(split.view); view.addSubview(button)
        split.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            split.view.topAnchor.constraint(equalTo: view.topAnchor), split.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            split.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), split.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            x, button.centerYAnchor.constraint(equalTo: view.topAnchor, constant: Metrics.topRowHeight / 2),
        ])
        split.resized = { [weak self] in self?.follow() }
    }
    var item: NSSplitViewItem { split.splitViewItems[0] }
    /// Everything follows the sidebar's real edge, so the button and arrows can never collide or drift apart.
    func follow() {
        let edge = content.view.convert(NSPoint.zero, to: view).x
        x.constant = max(Metrics.trafficLightWidth, edge - Metrics.glassButtonSize - 8)
        content.clearance = x.constant + Metrics.glassButtonSize + 6 - edge
    }
    @objc func toggle() {
        let hide = !content.sidebarHidden; content.sidebarHidden = hide
        NSAnimationContext.runAnimationGroup { c in
            c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Metrics.sidebarSlide
            c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            item.animator().isCollapsed = hide
        }
    }
}

final class SplitVC: NSSplitViewController {
    var resized: () -> Void = {}
    override func splitViewDidResizeSubviews(_ n: Notification) { super.splitViewDidResizeSubviews(n); resized() }
}

final class App: NSObject, NSApplicationDelegate {
    lazy var top = RootVC(root, content)
    var window: NSWindow!
    let content = ContentVC(), sidebar = SidebarVC(), root = SplitVC()
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_: Notification) {
        let s = NSSplitViewItem(sidebarWithViewController: sidebar); s.minimumThickness = 180; s.maximumThickness = 420
        root.addSplitViewItem(s); root.addSplitViewItem(NSSplitViewItem(viewController: content))
        window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1200, height: 780), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentViewController = top; window.setContentSize(.init(width: 1200, height: 780))
        window.title = "ncc"; window.titleVisibility = .hidden; window.isReleasedWhenClosed = false
        // Empty toolbar: only there so macOS centres the window buttons in a full-height row.
        window.titlebarAppearsTransparent = true; window.titlebarSeparatorStyle = .none
        window.toolbar = NSToolbar(identifier: "spacer"); window.toolbarStyle = .unified
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate()
        sidebar.onOpen = { [weak self] in self?.content.pane.open($0, keep: $1) }
        menus()
        DispatchQueue.main.async { self.root.splitView.setPosition(Metrics.sidebarWidth, ofDividerAt: 0); self.content.place() }
        if let dir = ProcessInfo.processInfo.environment["MOCKUP_SHOTS"] { shoot(dir) }
    }
    func menus() {
        let main = NSMenu(); NSApp.mainMenu = main
        func menu(_ t: String) -> NSMenu { let i = NSMenuItem(), m = NSMenu(title: t); i.submenu = m; main.addItem(i); return m }
        menu("Pluto").addItem(withTitle: "Quit", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        let f = menu("File")
        for (t, a, k) in [("New Tab", #selector(ContentVC.newTab), "t"), ("Close Tab", #selector(ContentVC.closeTab), "w")] { f.addItem(withTitle: t, action: a, keyEquivalent: k).target = content }
        let tabs = menu("Tabs")
        for n in 1...9 { let i = tabs.addItem(withTitle: n == 9 ? "Last Tab" : "Tab \(n)", action: #selector(ContentVC.pickTab), keyEquivalent: "\(n)"); i.tag = n; i.target = content }
        let v = menu("View")
        for s in TabStyle.allCases { let i = v.addItem(withTitle: s.title, action: #selector(ContentVC.tabStyle), keyEquivalent: "\(s.rawValue + 1)"); i.keyEquivalentModifierMask = [.command, .option]; i.tag = s.rawValue; i.target = content }
        v.addItem(.separator())
        v.addItem(withTitle: "Toggle Sidebar", action: #selector(RootVC.toggle), keyEquivalent: "b").target = top
        func add(_ t: String, _ a: Selector, _ k: String, _ mod: NSEvent.ModifierFlags, _ target: AnyObject) {
            let i = v.addItem(withTitle: t, action: a, keyEquivalent: k); i.keyEquivalentModifierMask = mod; i.target = target
        }
        add("Toggle Terminal", #selector(ContentVC.toggleTerminal), "`", .control, content)
        add("Expand Terminal", #selector(ContentVC.expandTerminal), "\u{1b}", .shift, content)
        add("Toggle Split Preview", #selector(ContentVC.toggleSplit), "\\", .command, content)
        add("Switch Light/Dark", #selector(flip), "d", [.command, .shift], self)
    }
    @objc func flip() { NSApp.appearance = NSAppearance(named: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .aqua : .darkAqua) }

    func shoot(_ dir: String) {
        func snap(_ n: String) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", "\(dir)/\(n).png"]
            try? p.run(); p.waitUntilExit(); print("shot", n, p.terminationStatus)
        }
        func snapSidebar() {
            let o = sidebar.outline
            print("rows", o.numberOfRows, "frame", o.frame, "in window", o.convert(o.bounds, to: nil), "visible", o.visibleRect, "hidden", o.isHiddenOrHasHiddenAncestor)
            let r = o.bitmapImageRepForCachingDisplay(in: o.bounds)!; o.cacheDisplay(in: o.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/sidebar.png"))
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        func press(_ k: String, _ m: NSEvent.ModifierFlags = .command) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: k, charactersIgnoringModifiers: k, isARepeat: false, keyCode: 0)!
            let handled = NSApp.mainMenu!.performKeyEquivalent(with: e)
            print("key", k == "\u{1b}" ? "esc" : k, "handled", handled, "| pane", content.pane.strip.tabs.count, "@", content.pane.strip.active, "| terminals", content.terminals.tabs.count, "@", content.terminals.active, "| terminal hidden", content.terminal.isHidden, "panes hidden", content.panes.isHidden, "sidebar hidden", content.sidebarHidden)
        }
        /// Records the button, sidebar edge and arrows on every frame of a slide.
        func sampleSlide() {
            var rows: [(Double, CGFloat, CGFloat, CGFloat)] = []; let t0 = CACurrentMediaTime()
            top.toggle()
            Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { t in
                let e = self.content.view.convert(NSPoint.zero, to: nil).x, h = self.content.pane.strip.history
                rows.append((CACurrentMediaTime() - t0, self.top.button.frame.minX, e, h.convert(NSPoint.zero, to: nil).x))
                if rows.last!.0 > 0.5 {
                    t.invalidate()
                    for r in rows.enumerated().filter({ $0.offset % 6 == 0 }).map(\.element) { print(String(format: "slide %3.0fms button %.1f edge %.1f arrows %.1f", r.0 * 1000, r.1, r.2, r.3)) }
                    let b = rows.map(\.1)
                    print("slide biggest step", zip(b, b.dropFirst()).map { abs($1 - $0) }.max()!, "smallest gap to arrows", rows.map { $0.3 - $0.1 - Metrics.glassButtonSize }.min()!)
                }
            }
        }
        func testKeys() {
            let frame = window.contentView!.superview!
            func hit(_ name: String, _ v: NSView) {
                let p = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil), h = frame.hitTest(frame.convert(p, from: nil))
                print("hit", name, "midFromTop", window.frame.height - p.y, h.map { $0 === v || $0.isDescendant(of: v) } ?? false ? "ok" : "BLOCKED by \(h.map { String(describing: type(of: $0)) } ?? "nothing")")
            }
            hit("close button", window.standardWindowButton(.closeButton)!); hit("sidebar button", top.button); hit("history", content.pane.strip.history)
            func find(_ v: NSView) { if let t = v as? DrawnTab { hit("tab " + t.item.name, t) }; v.subviews.forEach(find) }
            find(content.pane.strip); find(content.preview.strip)
            let st = content.pane.strip; print("key keep: before", st.tabs[2].temporary); st.keep(2); print("key keep: after", st.tabs[2].temporary)
            let c = content.pane.codeView; c.testMotion()
            press("1"); press("9"); press("t"); press("w")
            content.terminals.select(0); press("2"); press("t"); press("w"); press("1")
            press("`", .control); press("2"); press("`", .control)
            press("\u{1b}", .shift); press("\u{1b}", .shift)
        }
        content.pane.codeView.select(from: (11, 15), to: (16, 20))
        func style(_ n: Int) { let i = NSMenuItem(); i.tag = n; content.tabStyle(i) }
        let steps: [(Double, () -> Void)] = [
            (1.2, { snap("safari"); self.flip(); self.content.toggleSplit(); sampleSlide() }), (3.1, { sampleSlide() }), (3.7, { self.top.toggle() }),
            (4.4, { self.content.pane.codeView.gutterHover = true; snap("safari-dark"); testKeys(); NSApp.terminate(nil) }),
        ]
        for (t, f) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
    }
}

let app = NSApplication.shared
let delegate = App()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
