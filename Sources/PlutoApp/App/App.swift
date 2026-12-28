import AppKit

public func run() {
    if CommandLine.arguments.dropFirst().first == "--cli" {
        exit(Command.run(Array(CommandLine.arguments.dropFirst(2))))
    }
    CrashLog.start()
    let app = PlutoApplication.shared
    app.setActivationPolicy(.regular)
    app.delegate = AppDelegate.shared
    AppDelegate.shared.buildMenus()
    app.run()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let shared = AppDelegate()
    @objc func showSettings(_ s: Any?) { SettingsWindow.shared.show() }
    private(set) var windows: [ProjectWindow] = []
    private var welcome: Welcome?

    func applicationDidFinishLaunching(_ n: Notification) {
        Settings.start()
        WarmUp.start()
        Grammars.start()
        NSWindow.allowsAutomaticWindowTabbing = false
        if windows.isEmpty {
            for s in State.shared.windows where s.root.map({ FileManager.default.fileExists(atPath: $0) }) ?? true {
                windows.append(ProjectWindow(root: s.root.map { URL(filePath: $0) }, state: s))
            }
        }
        // `Pluto folder file…` from a terminal.
        let paths = CommandLine.arguments.dropFirst().filter {
            !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0)
        }
        if !paths.isEmpty { open(paths.map { URL(filePath: $0) }) }
        if windows.isEmpty { showWelcome() }
        CommandServer.shared.start()
        NSApp.activate()
    }
    func application(_ a: NSApplication, open urls: [URL]) { open(urls) }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        // Untitled files come back by themselves. Only files that cannot be saved need an answer.
        let busy = windows.flatMap(\.busyTerminals)
        if !busy.isEmpty, !TerminalPanel.confirm(busy, "Quit") { return .terminateCancel }
        for w in windows {
            for t in w.allPanes.flatMap(\.tabs) where t.isDirty && (t.document == nil || t.document?.url != nil) {
                if !w.settle(t) { return .terminateCancel }
            }
        }
        Grammars.settled()
        State.shared.capture()
        CommandServer.shared.stop()
        return .terminateNow
    }
    /// A linked settings file changes without its folder noticing.
    func applicationDidBecomeActive(_ n: Notification) { Settings.load() }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }

    /// Files open at line and column `p`, counted from 0.
    func open(_ urls: [URL], at p: (Int, Int)? = nil) {
        for u in urls.map({ $0.real }) {
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &folder) else { continue }
            if folder.boolValue {
                open(folder: u)
                continue
            }
            let home =
                windows.first { w in w.root.map { u.path.hasPrefix($0.path + "/") } ?? false } ?? windows.first {
                    $0.root == nil
                } ?? add(ProjectWindow(root: nil))
            home.window?.makeKeyAndOrderFront(nil)
            home.jump {
                let t = home.activePane.open(u, keep: true)
                if let p { t?.editor?.reveal(line: p.0, column: p.1) }
            }
        }
    }
    @discardableResult private func add(_ w: ProjectWindow) -> ProjectWindow {
        windows.append(w)
        welcome?.close()
        welcome = nil
        State.shared.changed()
        return w
    }
    /// Brings an open project forward, otherwise opens it in a new window.
    func open(folder u: URL) {
        let u = u.real
        if let w = windows.first(where: { $0.root?.path == u.path }) {
            w.window?.makeKeyAndOrderFront(nil)
            return
        }
        add(ProjectWindow(root: u))
    }
    func closed(_ w: ProjectWindow) {
        windows.removeAll { $0 === w }
        State.shared.changed()
    }
    @objc func openFolder(_ s: Any?) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        if p.runModal() == .OK { open(p.urls) }
    }
    private func showWelcome() {
        let w = Welcome()
        welcome = w
        w.makeKeyAndOrderFront(nil)
    }
    @objc func fontBigger(_ s: Any?) { Settings.fontSize += 1 }
    @objc func fontSmaller(_ s: Any?) { Settings.fontSize -= 1 }
    @objc func fontReset(_ s: Any?) { Settings.fontSize = Settings.Values().fontSize }

    // MARK: Menus
    func buildMenus() {
        let main = NSMenu()
        NSApp.mainMenu = main
        typealias Item = (String, Selector, String, NSEvent.ModifierFlags)
        let line: Item = ("", Selector(("line")), "", [])
        @discardableResult func menu(_ t: String, _ items: [Item]) -> NSMenu {
            let i = NSMenuItem()
            let m = NSMenu(title: t)
            i.submenu = m
            main.addItem(i)
            for (t, a, k, f) in items {
                if t.isEmpty {
                    m.addItem(.separator())
                } else {
                    m.addItem(withTitle: t, action: a, keyEquivalent: k).keyEquivalentModifierMask = f
                }
            }
            return m
        }
        let c: NSEvent.ModifierFlags = .command
        let cs: NSEvent.ModifierFlags = [.command, .shift]
        let co: NSEvent.ModifierFlags = [.command, .option]
        let o: NSEvent.ModifierFlags = .option
        let os: NSEvent.ModifierFlags = [.option, .shift]
        func key(_ k: Int) -> String { String(UnicodeScalar(k)!) }
        let up = key(NSUpArrowFunctionKey)
        let down = key(NSDownArrowFunctionKey)
        let left = key(NSLeftArrowFunctionKey)
        let right = key(NSRightArrowFunctionKey)
        let n: NSEvent.ModifierFlags = [.control, .command]
        typealias W = ProjectWindow
        typealias T = CodeTextView
        menu(
            "Pluto",
            [
                ("About Pluto", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", []), line,
                ("Settings…", #selector(showSettings(_:)), ",", c),
                ("Install “pluto” Command…", #selector(installCommand(_:)), "", []), line,
                ("Trust This Project", #selector(W.toggleTrust(_:)), "", []),
                ("Restart Language Servers", #selector(W.restartServers(_:)), "", []), line,
                ("Hide Pluto", #selector(NSApplication.hide(_:)), "h", c),
                ("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", co),
                ("Show All", #selector(NSApplication.unhideAllApplications(_:)), "", []), line,
                ("Quit Pluto", #selector(NSApplication.terminate(_:)), "q", c),
            ])
        menu(
            "File",
            [
                ("New Tab", #selector(W.newTab(_:)), "t", c), ("Open…", #selector(openFolder(_:)), "o", c), line,
                ("Save", #selector(W.save(_:)), "s", c),
                ("Save Without Formatting", #selector(W.saveWithoutFormatting(_:)), "s", co),
                ("Save As…", #selector(W.saveAsPanel(_:)), "s", cs),
                ("Export Typst…", #selector(W.exportTypst(_:)), "e", cs), line,
                ("Serve Project in Browser", #selector(W.serveProject(_:)), "", []), line,
                ("Close Tab", #selector(W.closeTab(_:)), "w", c),
                ("Reopen Closed Tab", #selector(W.reopenTab(_:)), "t", cs),
                ("Close Window", #selector(NSWindow.performClose(_:)), "w", cs),
            ])
        menu(
            "Edit",
            [
                ("Undo", Selector(("undo:")), "z", c), ("Redo", Selector(("redo:")), "z", cs), line,
                ("Cut", #selector(NSText.cut(_:)), "x", c), ("Copy", #selector(NSText.copy(_:)), "c", c),
                ("Paste", #selector(NSText.paste(_:)), "v", c), line,
                ("Find…", #selector(W.showFind(_:)), "f", c),
                ("Find and Replace…", #selector(W.showReplace(_:)), "f", co),
                ("Find Next", #selector(W.findNext(_:)), "g", c),
                ("Find Previous", #selector(W.findPrevious(_:)), "g", cs),
                ("Search Project…", #selector(W.searchProject(_:)), "f", cs), line,
                ("Toggle Comment", #selector(T.toggleComment(_:)), "/", c),
                ("Indent", #selector(T.indentLines(_:)), "]", c), ("Outdent", #selector(T.outdentLines(_:)), "[", c),
                ("Move Line Up", #selector(T.moveLinesUp(_:)), up, o),
                ("Move Line Down", #selector(T.moveLinesDown(_:)), down, o),
                ("Duplicate Line", #selector(T.duplicateLines(_:)), down, os),
                ("Delete Line", #selector(T.deleteLines(_:)), "k", cs),
                ("Join Lines", #selector(T.joinLines(_:)), "j", .control),
                ("Rename Symbol…", #selector(W.rename(_:)), key(NSF2FunctionKey), []),
                ("Code Actions…", #selector(W.codeActions(_:)), ".", c),
                ("Format File", #selector(W.format(_:)), "i", cs),
                ("Show Completions", #selector(W.complete(_:)), " ", .control),
                ("New Line Below", #selector(T.newlineBelow(_:)), "\r", c),
                ("New Line Above", #selector(T.newlineAbove(_:)), "\r", cs),
            ])
        let selection = menu(
            "Selection",
            [
                ("Select All", #selector(NSText.selectAll(_:)), "a", c),
                ("Select Line", #selector(T.selectLines(_:)), "l", c),
                ("Expand Selection", #selector(T.expandSelection(_:)), right, n),
                ("Shrink Selection", #selector(T.shrinkSelection(_:)), left, n),
                ("Select Next Sibling", #selector(T.selectNextSibling(_:)), down, n),
                ("Select Previous Sibling", #selector(T.selectPreviousSibling(_:)), up, n), line,
                ("Add Next Occurrence", #selector(T.selectNextOccurrence(_:)), "d", c),
                ("Select All Occurrences", #selector(T.selectAllOccurrences(_:)), "l", cs),
                ("Add Cursor Above", #selector(T.addCursorAbove(_:)), up, co),
                ("Add Cursor Below", #selector(T.addCursorBelow(_:)), down, co),
            ])
        // Zed has these keys for them too.
        for (t, a, k) in [
            ("Expand Selection", #selector(T.expandSelection(_:)), right),
            ("Shrink Selection", #selector(T.shrinkSelection(_:)), left),
        ] {
            let i = selection.addItem(withTitle: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = [.control, .shift]
            i.isHidden = true
            i.allowsKeyEquivalentWhenHidden = true
        }
        // macOS only has one for deleting to the start of the line.
        let toEnd = selection.addItem(
            withTitle: "Delete to End of Line", action: #selector(NSResponder.deleteToEndOfLine(_:)),
            keyEquivalent: key(NSDeleteFunctionKey))
        toEnd.isHidden = true
        toEnd.allowsKeyEquivalentWhenHidden = true
        menu(
            "View",
            [
                ("Toggle Sidebar", #selector(W.toggleSidebar(_:)), "b", c),
                ("Wrap Lines", #selector(T.toggleWrap(_:)), "z", o),
                ("Inlay Hints", #selector(W.toggleHints(_:)), "", []),
                ("Live Markdown", #selector(W.toggleLive(_:)), "", []),
                ("Problems", #selector(W.showProblems(_:)), "m", cs),
                ("Toggle Change", #selector(T.toggleChange(_:)), "'", c),
                ("Show All Changes", #selector(T.showAllChanges(_:)), "'", cs), line,
                ("Preview", #selector(W.showPreview(_:)), "v", cs),
                ("Preview to the Side", #selector(W.showPreviewAside(_:)), "v", co), line,
                ("Show Terminal", #selector(W.toggleTerminal(_:)), "`", .control),
                ("Expand Terminal", #selector(W.expandTerminal(_:)), "\u{1b}", .shift), line,
                ("Bigger Text", #selector(fontBigger(_:)), "+", c),
                ("Smaller Text", #selector(fontSmaller(_:)), "-", c),
                ("Default Text Size", #selector(fontReset(_:)), "0", c), line,
                ("Fold", #selector(T.foldHere(_:)), "[", co), ("Unfold", #selector(T.unfoldHere(_:)), "]", co),
                ("Fold All", #selector(T.foldAll(_:)), "", []), ("Unfold All", #selector(T.unfoldAll(_:)), "", []),
            ])
        let go = menu(
            "Go",
            [
                ("Back", #selector(W.goBack(_:)), "-", .control),
                ("Forward", #selector(W.goForward(_:)), "-", [.control, .shift]), line,
                ("Go to File…", #selector(W.goToFile(_:)), "p", c),
                ("Go to Line…", #selector(W.goToLine(_:)), "g", .control),
                ("Go to Symbol…", #selector(W.showSymbols(_:)), "", []),
                ("Go to Definition", #selector(W.goToDefinition(_:)), key(NSF12FunctionKey), []),
                ("Go to Type", #selector(W.goToType(_:)), key(NSF12FunctionKey), c),
                ("Go to Implementation", #selector(W.goToImplementation(_:)), key(NSF12FunctionKey), .shift),
                ("Find References", #selector(W.findReferences(_:)), key(NSF12FunctionKey), os),
                ("Next Problem", #selector(W.nextProblem(_:)), key(NSF8FunctionKey), []),
                ("Previous Problem", #selector(W.previousProblem(_:)), key(NSF8FunctionKey), .shift),
                ("Next Change", #selector(T.nextChange(_:)), key(NSF8FunctionKey), c),
                ("Previous Change", #selector(T.previousChange(_:)), key(NSF8FunctionKey), cs), line,
                ("Open Excerpt’s File", #selector(W.openExcerpt(_:)), "\r", o), line,
                ("Next Tab", #selector(W.nextTab(_:)), "]", cs),
                ("Previous Tab", #selector(W.previousTab(_:)), "[", cs),
            ])
        for n in 1...9 {
            let i = go.addItem(
                withTitle: n == 9 ? "Last Tab" : "Tab \(n)", action: #selector(W.pickTab(_:)), keyEquivalent: "\(n)")
            i.tag = n
        }
        NSApp.windowsMenu = menu(
            "Window",
            [
                ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", c),
                ("Zoom", #selector(NSWindow.performZoom(_:)), "", []),
            ])
        NSApp.helpMenu = menu("Help", [])  // macOS puts its search of all menus in it
    }
}

/// Recent projects, shown when there is nothing to restore.
private final class Welcome: NSWindow {
    init() {
        super.init(
            contentRect: .init(x: 0, y: 0, width: 460, height: 420),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        title = "Pluto"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.widthAnchor.constraint(equalToConstant: 72).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 72).isActive = true
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 2
        for u in State.shared.recents.prefix(7) {
            let row = StatusItem(
                [
                    symbol("folder.fill", size: 13, color: .controlAccentColor),
                    label(u.lastPathComponent, size: 13, color: .labelColor),
                    label((u.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath, size: 11),
                ], tip: u.path
            ) { AppDelegate.shared.open(folder: u) }
            list.addArrangedSubview(row)
        }
        let b = NSButton(
            title: "Open Folder…", target: AppDelegate.shared, action: #selector(AppDelegate.openFolder(_:)))
        b.controlSize = .large
        b.keyEquivalent = "\r"
        let s = NSStackView(views: [icon, label("Pluto", size: 22, color: .labelColor, weight: .semibold), list, b])
        s.orientation = .vertical
        s.spacing = 14
        s.translatesAutoresizingMaskIntoConstraints = false
        let v = NSView()
        v.addSubview(s)
        contentView = v
        NSLayoutConstraint.activate([
            s.centerXAnchor.constraint(equalTo: v.centerXAnchor), s.centerYAnchor.constraint(equalTo: v.centerYAnchor),
        ])
        center()
    }
}
