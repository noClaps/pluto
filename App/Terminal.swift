import AppKit
import libghostty

/// Ghostty's engine, shared by every terminal. Used from the main thread.
final class Ghostty {
    static let shared = Ghostty()
    private(set) var app: ghostty_app_t!
    private var config: ghostty_config_t!, written = "", observer: Any?
    fileprivate let all = NSHashTable<TerminalView>.weakObjects()
    private static let arguments: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> = {
        let a = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: 1)
        a.initialize(to: nil)
        return a
    }()
    /// The shell that terminals run.
    private static let program =
        ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    static let shell = (program as NSString).lastPathComponent

    /// What a surface's callbacks get. These are never freed, because Ghostty's threads may still hold one after its terminal has closed.
    fileprivate final class Link { weak var view: TerminalView? }
    private static func view(_ p: UnsafeMutableRawPointer?) -> TerminalView? {
        p.flatMap { Unmanaged<Link>.fromOpaque($0).takeUnretainedValue().view }
    }
    private static let lock = NSLock()
    private static var ticking = false

    private init() {
        setenv("GHOSTTY_RESOURCES_DIR", Resources.root.appending(path: "terminal/ghostty").path, 1)
        // The system's fixed-width font has no name to ask for, but Terminal brings the same one.
        CTFontManagerRegisterFontURLs(
            ["Regular", "Bold", "RegularItalic", "BoldItalic"].map {
                URL(filePath: "/System/Applications/Utilities/Terminal.app/Contents/Resources/Fonts/SF-Mono-\($0).otf")
            } as CFArray, .process, true, nil)
        ghostty_init(0, Self.arguments)
        config = load()
        var r = ghostty_runtime_config_s(
            userdata: nil, supports_selection_clipboard: false,
            wakeup_cb: { _ in
                guard
                    Ghostty.lock.withLock({
                        if Ghostty.ticking { return false }
                        Ghostty.ticking = true
                        return true
                    })
                else { return }
                DispatchQueue.main.async {
                    Ghostty.lock.withLock { Ghostty.ticking = false }
                    ghostty_app_tick(Ghostty.shared.app)
                }
            },
            action_cb: { _, target, action in
                guard target.tag == GHOSTTY_TARGET_SURFACE, let s = target.target.surface,
                    let p = ghostty_surface_userdata(s), let work = Ghostty.read(action)
                else { return false }
                if Thread.isMainThread {
                    guard let v = Ghostty.view(p) else { return false }
                    work(v)
                } else {
                    // Only the main thread may hold the view, or another could be the last to let go of it.
                    let l = Unmanaged<Link>.fromOpaque(p).takeUnretainedValue()
                    DispatchQueue.main.async { l.view.map(work) }
                }
                return true
            },
            read_clipboard_cb: { p, _, request, _, _, _ in
                guard let s = Ghostty.view(p)?.surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
                guard let text = TerminalView.pasteText(.general) else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
                text.withCString { t in
                    "text/plain".withCString { m in
                        var c = ghostty_clipboard_content_s(mime: m, data: t, len: strlen(t))
                        withUnsafePointer(to: &c) { c in
                            var done = ghostty_clipboard_complete_s(
                                contents: c, contents_len: 1, available: nil, available_len: 0, confirmed: true,
                                remember: false)
                            ghostty_surface_complete_clipboard_request(s, &done, request)
                        }
                    }
                }
                return GHOSTTY_CLIPBOARD_READ_STARTED
            },
            confirm_read_clipboard_cb: {  // nothing that would need a confirmation is turned on
                p, _, request, _ in
                if let s = Ghostty.view(p)?.surface { ghostty_surface_deny_clipboard_request(s, request) }
            },
            write_clipboard_cb: { _, board, contents, n, _ in
                guard board == GHOSTTY_CLIPBOARD_STANDARD,
                    let c = UnsafeBufferPointer(start: contents, count: n).first(where: {
                        String(cString: $0.mime).hasPrefix("text/plain")
                    })
                else { return }
                let s = String(decoding: UnsafeRawBufferPointer(start: c.data, count: c.len), as: UTF8.self)
                DispatchQueue.main.async {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(s, forType: .string)
                }
            },
            close_surface_cb: { p, _ in
                let l = p.map { Unmanaged<Link>.fromOpaque($0).takeUnretainedValue() }
                DispatchQueue.main.async { l?.view?.ended() }
            })
        app = ghostty_app_new(&r, config)
        ghostty_app_set_focus(app, true)
        observer = NotificationCenter.default.addObserver(forName: Settings.fontChanged, object: nil, queue: .main) {
            [weak self] _ in self?.refresh()
        }
    }

    /// Copies what an action carries before its memory goes. Nil when Pluto does not use it.
    private static func read(_ a: ghostty_action_s) -> ((TerminalView) -> Void)? {
        switch a.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            let s = String(cString: a.action.set_title.title)
            return { $0.titled(s) }
        case GHOSTTY_ACTION_PWD:
            let s = String(cString: a.action.pwd.pwd)
            return { $0.folder = URL(filePath: s) }
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            let s = a.action.mouse_shape
            return { $0.shape = s }
        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            let v = a.action.mouse_visibility
            return { _ in NSCursor.setHiddenUntilMouseMoves(v == GHOSTTY_MOUSE_HIDDEN) }
        case GHOSTTY_ACTION_OPEN_URL:
            let o = a.action.open_url
            let s = String(decoding: UnsafeRawBufferPointer(start: o.url, count: Int(o.len)), as: UTF8.self)
            return { $0.open(link: s) }
        case GHOSTTY_ACTION_SCROLLBAR:
            let s = a.action.scrollbar
            return { $0.scrolled(total: Int(s.total), offset: Int(s.offset), shown: Int(s.len)) }
        case GHOSTTY_ACTION_COMMAND_FINISHED: return { $0.changed() }
        case GHOSTTY_ACTION_RING_BELL: return { _ in }
        default: return nil
        }
    }

    // MARK: Configuration
    /// Applies a new font size or new colours to every terminal.
    func refresh() {
        guard text() != written else { return }
        let old = config
        config = load()
        ghostty_app_update_config(app, config)
        all.allObjects.forEach { if let s = $0.surface { ghostty_surface_update_config(s, config) } }
        old.map(ghostty_config_free)
    }
    private(set) var complaints: [String] = []
    /// Ghostty reads settings from files only. The user's own Ghostty settings are never read.
    private func load() -> ghostty_config_t {
        let c = ghostty_config_new()!
        let f = State.folder.appending(path: "terminal.conf")
        written = text()
        try? FileManager.default.createDirectory(at: State.folder, withIntermediateDirectories: true)
        try? Data(written.utf8).write(to: f)
        ghostty_config_load_file(c, f.path)
        ghostty_config_finalize(c)
        complaints = (0..<ghostty_config_diagnostics_count(c)).map {
            String(cString: ghostty_config_get_diagnostic(c, $0).message)
        }
        return c
    }
    private func text() -> String {
        var out = ""
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            func hex(_ c: NSColor) -> String {
                let c = c.usingColorSpace(.sRGB)!
                return String(
                    format: "#%02x%02x%02x", Int(c.redComponent * 255 + 0.5), Int(c.greenComponent * 255 + 0.5),
                    Int(c.blueComponent * 255 + 0.5))
            }
            let palette = Theme.terminal.enumerated().map { "palette = \($0)=\(hex($1))" }
            out =
                (palette + [
                    "background = \(hex(Theme.background))", "foreground = \(hex(Theme.plain))",
                    "cursor-color = \(hex(.controlAccentColor))", "cursor-text = \(hex(Theme.background))",
                    "selection-background = \(hex(.selectedTextBackgroundColor))",
                    "selection-foreground = \(hex(.selectedTextColor))",
                    // Without this Ghostty would run the account's shell, which may be another than SHELL names.
                    "command = \(Self.program)", "font-family = SF Mono", "font-size = \(Double(Settings.fontSize))",
                    "window-padding-x = 14", "window-padding-y = 6",
                    // The shell integration would otherwise change the cursor, and put this app's folder on the PATH.
                    "cursor-style = bar", "adjust-cursor-thickness = 1",
                    "shell-integration-features = no-cursor,no-path,ssh-env",
                    "scrollback-limit = \(Metrics.terminalHistory)",
                    "bell-features = no-audio,no-system,no-attention,no-title,no-border", "copy-on-select = false",
                    "clipboard-read = deny", "clipboard-write = allow", "clipboard-paste-protection = false",
                    "link-url = true", "confirm-close-surface = true",
                    // Pluto's menus have the shortcuts. These are only for moving around in the terminal.
                    "keybind = clear", "keybind = super+k=clear_screen", "keybind = super+up=jump_to_prompt:-1",
                    "keybind = super+down=jump_to_prompt:1", "keybind = super+home=scroll_to_top",
                    "keybind = super+end=scroll_to_bottom",
                    "keybind = super+page_up=scroll_page_up", "keybind = super+page_down=scroll_page_down",
                    "keybind = super+left=text:\\x01", "keybind = super+right=text:\\x05",
                    "keybind = super+backspace=text:\\x15", "keybind = alt+left=esc:b", "keybind = alt+right=esc:f",
                ]).joined(separator: "\n") + "\n"
        }
        return out
    }
}

/// One terminal.
final class TerminalView: NSView, NSTextInputClient {
    private(set) var surface: ghostty_surface_t?
    /// Where its shell is, for links to files.
    var folder: URL
    /// What it is called: the running command, or the shell.
    private(set) var name = Ghostty.shell
    var onChange: () -> Void = {}, onEnd: () -> Void = {}, onFocus: () -> Void = {},
        onLink: (URL, (Int, Int)?) -> Void = { _, _ in }
    private var title = "", marked = "", typed: [String]?, observers: [Any] = [], settled = false
    private let bar = NSScroller(frame: .init(x: 0, y: 0, width: 16, height: 100))
    private var barTimer: Timer?, rows = (total: 0, offset: 0, shown: 0)
    var shape = GHOSTTY_MOUSE_SHAPE_TEXT {
        didSet { if shape != oldValue { window?.invalidateCursorRects(for: self) } }
    }

    init(in f: URL) {
        folder = f
        super.init(frame: .init(x: 0, y: 0, width: 800, height: 300))
        wantsLayer = true
        let link = Ghostty.Link()
        link.view = self
        let ghostty = Ghostty.shared
        ghostty.refresh()
        var c = ghostty_surface_config_new()
        c.platform_tag = GHOSTTY_PLATFORM_MACOS
        c.platform.macos.nsview = Unmanaged.passUnretained(self).toOpaque()
        c.userdata = Unmanaged.passRetained(link).toOpaque()
        c.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
        c.context = GHOSTTY_SURFACE_CONTEXT_TAB
        surface = f.path.withCString {
            c.working_directory = $0
            return ghostty_surface_new(ghostty.app, &c)
        }
        ghostty.all.add(self)
        bar.scrollerStyle = .overlay
        bar.knobStyle = .default
        bar.alphaValue = 0
        bar.target = self
        bar.action = #selector(dragBar)
        addSubview(bar)
        registerForDraggedTypes([.fileURL, .string])
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Terminal")
        addTrackingArea(
            .init(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeInKeyWindow],
                owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        close()
        observers.forEach(NotificationCenter.default.removeObserver)
    }
    /// Ends the shell and whatever runs in it.
    func close() {
        barTimer?.invalidate()
        if let s = surface {
            surface = nil
            ghostty_surface_free(s)
        }
    }
    fileprivate func ended() { if surface != nil { onEnd() } }

    // MARK: What is running
    /// The process that has the terminal's attention.
    private var front: String? {
        guard let s = surface else { return nil }
        let pid = pid_t(truncatingIfNeeded: ghostty_surface_foreground_pid(s))
        guard pid > 0 else { return nil }
        var b = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &b, 256) > 0 ? String(cString: b).trimmingCharacters(in: .init(charactersIn: "-")) : nil
    }
    /// Whether closing would interrupt a command. zsh marks its prompts, which also tells its own scripts apart.
    var isBusy: Bool {
        guard let s = surface, !ghostty_surface_process_exited(s), let f = front else { return false }
        if f != Ghostty.shell && f != "login" { return true }
        return settled && Ghostty.shell == "zsh" && ghostty_surface_needs_confirm_quit(s)
    }
    fileprivate func titled(_ s: String) {
        title = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.changed() }
    }
    /// Works out the name again.
    func changed() {
        guard let s = surface else { return }
        if !settled, !ghostty_surface_needs_confirm_quit(s) { settled = true }
        let n =
            isBusy
            ? (title.isEmpty || title.hasPrefix("/") || title.hasPrefix("~") || title.hasPrefix("…")
                ? front ?? Ghostty.shell : title) : Ghostty.shell
        if n != name {
            name = n
            setAccessibilityLabel("Terminal, \(n)")
            onChange()
        }
    }

    // MARK: Size and focus
    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        resize()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resize()
    }
    private func resize() {
        bar.frame = .init(x: bounds.width - 16, y: 0, width: 16, height: bounds.height)
        guard let surface, bounds.width > 1, bounds.height > 1 else { return }
        let k = Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = CGFloat(k)
        CATransaction.commit()
        ghostty_surface_set_content_scale(surface, k, k)
        ghostty_surface_set_size(surface, UInt32(Double(bounds.width) * k), UInt32(Double(bounds.height) * k))
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        see()
        guard let window else { return }
        resize()
        showScreen()
        for (n, f) in [
            (NSWindow.didBecomeKeyNotification, { $0.focusChanged() }),
            (NSWindow.didResignKeyNotification, { $0.focusChanged() }),
            (NSWindow.didChangeOcclusionStateNotification, { $0.see() }),
            (
                NSWindow.didChangeScreenNotification,
                {
                    $0.showScreen()
                    $0.resize()
                }
            ),
        ] as [(Notification.Name, (TerminalView) -> Void)] {
            observers.append(
                NotificationCenter.default.addObserver(forName: n, object: window, queue: nil) { [weak self] _ in
                    self.map(f)
                })
        }
    }
    private func showScreen() {
        if let surface, let n = window?.screen?.deviceDescription[.init("NSScreenNumber")] as? NSNumber {
            ghostty_surface_set_display_id(surface, n.uint32Value)
        }
    }
    /// Hidden terminals run on but are not drawn.
    private func see() {
        if let surface {
            ghostty_surface_set_occlusion(
                surface, window != nil && (window!.occlusionState.contains(.visible) || !window!.isVisible))
        }
    }
    private func focusChanged() {
        if let surface {
            ghostty_surface_set_focus(surface, window?.isKeyWindow ?? false && window?.firstResponder === self)
        }
    }
    override func becomeFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, true) }
        onFocus()
        return true
    }
    override func resignFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, false) }
        return true
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        DispatchQueue.main.async { Ghostty.shared.refresh() }
    }

    // MARK: Scrolling
    fileprivate func scrolled(total: Int, offset: Int, shown: Int) {
        let moved = rows.offset != offset && rows.total == total
        rows = (total, offset, shown)
        guard total > shown else {
            bar.alphaValue = 0
            return
        }
        bar.isEnabled = true
        bar.knobProportion = CGFloat(shown) / CGFloat(total)
        bar.doubleValue = Double(offset) / Double(total - shown)
        if moved { flashBar() }
    }
    private func flashBar() {
        bar.alphaValue = 1
        barTimer?.invalidate()
        barTimer = .scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.25
                self?.bar.animator().alphaValue = 0
            }
        }
    }
    @objc private func dragBar() {
        run("scroll_to_row:\(Int(bar.doubleValue * Double(rows.total - rows.shown)))")
        flashBar()
    }
    override func scrollWheel(with e: NSEvent) {
        guard let surface else { return }
        let precise = e.hasPreciseScrollingDeltas
        let k = precise ? Double(window?.backingScaleFactor ?? 2) : 1
        let momentum = Int32(
            ([.began, .stationary, .changed, .ended, .cancelled, .mayBegin] as [NSEvent.Phase]).firstIndex(
                of: e.momentumPhase
            ).map { $0 + 1 } ?? 0)
        ghostty_surface_mouse_scroll(
            surface, e.scrollingDeltaX * k, e.scrollingDeltaY * k, (precise ? 1 : 0) | momentum << 1)
    }

    // MARK: Pointer
    private func move(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let surface { ghostty_surface_mouse_pos(surface, p.x, bounds.height - p.y, Self.mods(e.modifierFlags)) }
    }
    @discardableResult private func press(_ b: ghostty_input_mouse_button_e, _ down: Bool, _ e: NSEvent) -> Bool {
        move(e)
        guard let surface else { return false }
        return ghostty_surface_mouse_button(
            surface, down ? GHOSTTY_MOUSE_PRESS : GHOSTTY_MOUSE_RELEASE, b, Self.mods(e.modifierFlags))
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        press(GHOSTTY_MOUSE_LEFT, true, e)
    }
    override func mouseUp(with e: NSEvent) { press(GHOSTTY_MOUSE_LEFT, false, e) }
    override func rightMouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        if !press(GHOSTTY_MOUSE_RIGHT, true, e) { super.rightMouseDown(with: e) }
    }
    override func rightMouseUp(with e: NSEvent) { press(GHOSTTY_MOUSE_RIGHT, false, e) }
    override func otherMouseDown(with e: NSEvent) { press(GHOSTTY_MOUSE_MIDDLE, true, e) }
    override func otherMouseUp(with e: NSEvent) { press(GHOSTTY_MOUSE_MIDDLE, false, e) }
    override func mouseMoved(with e: NSEvent) { move(e) }
    override func mouseDragged(with e: NSEvent) { move(e) }
    override func rightMouseDragged(with e: NSEvent) { move(e) }
    override func otherMouseDragged(with e: NSEvent) { move(e) }
    override func mouseExited(with e: NSEvent) {
        if let surface, NSEvent.pressedMouseButtons == 0 {
            ghostty_surface_mouse_pos(surface, -1, -1, Self.mods(e.modifierFlags))
        }
    }
    override func resetCursorRects() {
        addCursorRect(
            bounds,
            cursor: shape == GHOSTTY_MOUSE_SHAPE_POINTER
                ? .pointingHand
                : shape == GHOSTTY_MOUSE_SHAPE_DEFAULT
                    ? .arrow : shape == GHOSTTY_MOUSE_SHAPE_CROSSHAIR ? .crosshair : .iBeam)
    }
    override func menu(for e: NSEvent) -> NSMenu? {
        let m = NSMenu()
        for (t, a) in [
            ("Copy", #selector(copy(_:))), ("Paste", #selector(paste(_:))), ("", nil), ("Clear", #selector(clear(_:))),
        ] as [(String, Selector?)] {
            m.addItem(t.isEmpty ? .separator() : .init(title: t, action: a, keyEquivalent: ""))
        }
        return m
    }

    // MARK: Links
    /// A web address goes to the browser. Anything that names a file opens in Pluto.
    func open(link s: String) {
        if let u = URL(string: s), ["http", "https", "mailto"].contains(u.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(u)
            return
        }
        guard let (u, at) = file(s) else {
            NSSound.beep()
            return
        }
        onLink(u, at)
    }
    /// The file that a text like `src/lexer.rs:22:5` names, and the line and column counted from 0.
    func file(_ s: String) -> (URL, (Int, Int)?)? {
        var s = s.hasPrefix("file:") ? URL(string: s)?.path ?? s : s
        while !s.isEmpty {  // the text may run on after the name
            let parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            var name = parts
            var numbers: [Int] = []
            while name.count > 1, numbers.count < 2, let last = name.last, last.isEmpty || Int(last) != nil {
                if let n = Int(last) { numbers.insert(n, at: 0) }
                name.removeLast()
            }
            for (n, at) in [
                (s, nil),
                (
                    name.joined(separator: ":"),
                    numbers.first.map { (max(0, $0 - 1), max(0, (numbers.count > 1 ? numbers[1] : 1) - 1)) }
                ),
            ] as [(String, (Int, Int)?)] where !n.isEmpty {
                let u =
                    n.hasPrefix("/") || n.hasPrefix("~")
                    ? URL(filePath: (n as NSString).expandingTildeInPath) : folder.appending(path: n)
                if FileManager.default.fileExists(atPath: u.path) { return (u.standardizedFileURL, at) }
            }
            guard let space = s.lastIndex(of: " ") else { return nil }
            s = String(s[..<space])
        }
        return nil
    }

    // MARK: Clipboard
    @discardableResult private func run(_ action: String) -> Bool {
        surface.map { ghostty_surface_binding_action($0, action, UInt(action.utf8.count)) } ?? false
    }
    @objc func copy(_ s: Any?) { run("copy_to_clipboard") }
    @objc func paste(_ s: Any?) { run("paste_from_clipboard") }
    @objc func clear(_ s: Any?) { run("clear_screen") }
    override func selectAll(_ s: Any?) { run("select_all") }
    /// Text, or the quoted paths of files.
    static func pasteText(_ p: NSPasteboard) -> String? {
        if let u = p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !u.isEmpty
        {
            return u.map { quote($0.path) }.joined(separator: " ")
        }
        return p.string(forType: .string).flatMap { $0.isEmpty ? nil : $0 }
    }
    static func quote(_ s: String) -> String {
        s.range(of: #"[^\w@%+=:,./-]"#, options: .regularExpression) == nil
            ? s : "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
    func send(_ s: String) { if let surface { ghostty_surface_paste_text(surface, s, UInt(s.utf8.count)) } }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard let t = Self.pasteText(s.draggingPasteboard) else { return false }
        send(t)
        window?.makeFirstResponder(self)
        return true
    }
    /// The text on the screen, or all of it with its history.
    func read(history: Bool = false) -> String {
        guard let surface else { return "" }
        let tag = history ? GHOSTTY_POINT_SCREEN : GHOSTTY_POINT_VIEWPORT
        var t = ghostty_text_s()
        guard
            ghostty_surface_read_text(
                surface,
                .init(
                    top_left: .init(tag: tag, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
                    bottom_right: .init(tag: tag, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0), rectangle: false
                ), &t)
        else { return "" }
        defer { ghostty_surface_free_text(surface, &t) }
        return String(decoding: UnsafeRawBufferPointer(start: t.text, count: Int(t.text_len)), as: UTF8.self)
    }

    // MARK: Keys
    static func mods(_ f: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var m = GHOSTTY_MODS_NONE.rawValue
        for (a, b) in [
            (.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL), (.option, GHOSTTY_MODS_ALT),
            (.command, GHOSTTY_MODS_SUPER), (.capsLock, GHOSTTY_MODS_CAPS),
        ] as [(NSEvent.ModifierFlags, ghostty_input_mods_e)] where f.contains(a) { m |= b.rawValue }
        // Right-hand keys count too, for programs that care.
        for (bit, b) in [
            (NX_DEVICERSHIFTKEYMASK, GHOSTTY_MODS_SHIFT_RIGHT), (NX_DEVICERCTLKEYMASK, GHOSTTY_MODS_CTRL_RIGHT),
            (NX_DEVICERALTKEYMASK, GHOSTTY_MODS_ALT_RIGHT), (NX_DEVICERCMDKEYMASK, GHOSTTY_MODS_SUPER_RIGHT),
        ] where f.rawValue & UInt(bit) != 0 { m |= b.rawValue }
        return .init(m)
    }
    private func key(_ e: NSEvent, _ a: ghostty_input_action_e, used: NSEvent.ModifierFlags? = nil)
        -> ghostty_input_key_s
    {
        var k = ghostty_input_key_s()
        k.action = a
        k.keycode = UInt32(e.keyCode)
        k.mods = Self.mods(e.modifierFlags)
        k.consumed_mods = Self.mods((used ?? e.modifierFlags).subtracting([.control, .command]))
        if e.type == .keyDown || e.type == .keyUp {
            k.unshifted_codepoint = e.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        }
        return k
    }
    private func send(_ k: ghostty_input_key_s, _ text: String? = nil) {
        guard let surface else { return }
        var k = k
        // Control characters are Ghostty's to encode.
        if let text, let c = text.unicodeScalars.first?.value, c >= 0x20, c != 0x7F, !(0xF700...0xF8FF ~= c) {
            text.withCString {
                k.text = $0
                _ = ghostty_surface_key(surface, k)
            }
        } else {
            _ = ghostty_surface_key(surface, k)
        }
    }
    private func isBinding(_ e: NSEvent) -> Bool {
        guard let surface else { return false }
        return (e.characters ?? "").withCString {
            var k = key(e, GHOSTTY_ACTION_PRESS)
            k.text = $0
            return ghostty_surface_key_is_binding(surface, k, nil)
        }
    }
    /// Everything without ⌘ belongs to the terminal, even where a menu has the same key. Only the panel's own two keys pass.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard e.type == .keyDown, window?.firstResponder === self, surface != nil else { return false }
        let f = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let c = e.charactersIgnoringModifiers ?? ""
        if f.contains(.command) {
            if isBinding(e) {
                keyDown(with: e)
                return true
            }
            return false
        }
        if f == .control && c == "`" || f == .shift && c == "\u{1b}" { return false }
        guard !f.isDisjoint(with: [.control, .option]) || 0xF700...0xF8FF ~= c.unicodeScalars.first?.value ?? 0 else {
            return false
        }
        keyDown(with: e)
        return true
    }
    override func keyDown(with e: NSEvent) {
        guard let surface else { return }
        let action = e.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        // Option may stand for a symbol or for Alt, which Ghostty decides.
        let wanted = ghostty_surface_key_translation_mods(surface, Self.mods(e.modifierFlags)).rawValue
        var f = e.modifierFlags
        for (a, b) in [
            (.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL), (.option, GHOSTTY_MODS_ALT),
            (.command, GHOSTTY_MODS_SUPER),
        ] as [(NSEvent.ModifierFlags, ghostty_input_mods_e)] {
            if wanted & b.rawValue != 0 { f.insert(a) } else { f.remove(a) }
        }
        let t =
            f == e.modifierFlags
            ? e
            : NSEvent.keyEvent(
                with: e.type, location: e.locationInWindow, modifierFlags: f, timestamp: e.timestamp,
                windowNumber: e.windowNumber, context: nil, characters: e.characters(byApplyingModifiers: f) ?? "",
                charactersIgnoringModifiers: e.charactersIgnoringModifiers ?? "", isARepeat: e.isARepeat,
                keyCode: e.keyCode) ?? e
        let composing = !marked.isEmpty
        typed = []
        interpretKeyEvents([t])
        let text = typed ?? []
        typed = nil
        if composing || !marked.isEmpty { preedit() }
        if !text.isEmpty {
            for s in text { send(key(e, action, used: t.modifierFlags), s) }
            return
        }
        var k = key(e, action, used: t.modifierFlags)
        k.composing = composing || !marked.isEmpty
        var s = t.characters
        if let c = s?.unicodeScalars.first, s!.unicodeScalars.count == 1, c.value < 0x20 {
            s = t.characters(byApplyingModifiers: t.modifierFlags.subtracting(.control))
        }
        send(k, k.composing || e.modifierFlags.contains(.command) ? nil : s)
    }
    override func keyUp(with e: NSEvent) { send(key(e, GHOSTTY_ACTION_RELEASE)) }
    override func flagsChanged(with e: NSEvent) {
        guard marked.isEmpty,
            let f = [
                0x39: .capsLock, 0x38: .shift, 0x3C: .shift, 0x3B: .control, 0x3E: .control, 0x3A: .option,
                0x3D: .option, 0x37: .command, 0x36: .command,
            ][Int(e.keyCode)] as NSEvent.ModifierFlags?
        else { return }
        send(key(e, e.modifierFlags.contains(f) ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE))
    }
    override func doCommand(by s: Selector) {}  // the key itself is sent instead

    // MARK: Composing text
    private func plain(_ s: Any) -> String { (s as? NSAttributedString)?.string ?? s as? String ?? "" }
    private func preedit() { if let surface { ghostty_surface_preedit(surface, marked, UInt(marked.utf8.count)) } }
    func insertText(_ s: Any, replacementRange r: NSRange) {
        let had = !marked.isEmpty
        marked = ""
        if typed != nil {
            typed!.append(plain(s))
        } else {
            if had { preedit() }
            send(plain(s))
        }
    }
    func setMarkedText(_ s: Any, selectedRange: NSRange, replacementRange r: NSRange) {
        marked = plain(s)
        if typed == nil { preedit() }
    }
    func unmarkText() {
        if !marked.isEmpty {
            marked = ""
            preedit()
        }
    }
    func selectedRange() -> NSRange { .init(location: 0, length: 0) }
    func markedRange() -> NSRange {
        marked.isEmpty ? .init(location: NSNotFound, length: 0) : .init(location: 0, length: marked.utf16.count)
    }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func attributedSubstring(forProposedRange r: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for p: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange r: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface, let window else { return .zero }
        var x = 0.0
        var y = 0.0
        var w = 0.0
        var h = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &w, &h)
        return window.convertToScreen(convert(.init(x: x, y: bounds.height - y, width: w, height: h), to: nil))
    }
}

/// The terminals under a window's panes.
final class TerminalPanel: FillView {
    private(set) var all: [TerminalView] = []
    private(set) var active = -1
    private unowned let owner: ProjectWindow
    private let body = NSView()
    private var timer: Timer?
    private(set) lazy var expandButton = flatButton(
        "", nil, target: owner, action: #selector(ProjectWindow.expandTerminal(_:)))
    /// Whether it has the panes' place too, which the button undoes then.
    var isExpanded = false { didSet { if isExpanded != oldValue { showExpanded() } } }
    private func showExpanded() {
        let name = isExpanded ? "Shrink Terminal" : "Expand Terminal"
        expandButton.image = image(
            isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", name)
        expandButton.toolTip = name
    }
    lazy var strip = TabStrip(
        target: self, newTab: #selector(add), tip: "New Terminal",
        buttons: [
            expandButton,
            flatButton(
                "", "xmark", tip: "Hide Terminal", target: owner, action: #selector(ProjectWindow.toggleTerminal(_:))),
        ])
    var current: TerminalView? { all.indices.contains(active) ? all[active] : nil }
    var hasFocus: Bool { !isHidden && all.contains { window?.firstResponder === $0 } }
    init(_ w: ProjectWindow) {
        owner = w
        super.init(Theme.background)
        clipsToBounds = true
        expandButton.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        expandButton.imagePosition = .imageOnly
        showExpanded()
        for v in [strip, body] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor),
                v.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        let low = body.bottomAnchor.constraint(equalTo: bottomAnchor)
        low.priority = .init(700)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: topAnchor), body.topAnchor.constraint(equalTo: strip.bottomAnchor), low,
            body.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
        ])
        strip.onSelect = { [weak self] in self?.select($0) }
        strip.onClose = { [weak self] in self?.close($0) }
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func add() {
        let t = TerminalView(in: owner.terminalFolder)
        t.onChange = { [weak self] in self?.refresh() }
        t.onEnd = { [weak self, weak t] in if let self, let i = all.firstIndex(where: { $0 === t }) { remove(i) } }
        t.onFocus = { [weak self] in self?.owner.terminalFocused() }
        t.onLink = { [weak self] in self?.owner.openLink($0, at: $1) }
        all.append(t)
        select(all.count - 1)
    }
    func select(_ i: Int) {
        guard all.indices.contains(i) else { return }
        if i != active || all[i].superview == nil {
            body.subviews.forEach { $0.removeFromSuperview() }
            active = i
            body.fill(all[i])
        }
        refresh()
        if !isHidden { window?.makeFirstResponder(all[i]) }
    }
    func shortcut(_ n: Int) { select(n == 9 ? all.count - 1 : n - 1) }
    func step(_ d: Int) { if !all.isEmpty { select((active + d + all.count) % all.count) } }
    /// Asks first when a command is running.
    func close(_ i: Int) {
        guard all.indices.contains(i), !all[i].isBusy || Self.confirm([all[i]], "Close") else { return }
        remove(i)
    }
    private func remove(_ i: Int) {
        let t = all.remove(at: i)
        let focused = window?.firstResponder === t
        t.removeFromSuperview()
        t.close()
        if i < active || active == all.count { active -= 1 }
        if all.isEmpty {
            active = -1
            refresh()
            owner.terminalsEnded()
        } else {
            let n = active
            active = -1
            if focused || isHidden {
                select(n)
            } else {
                let f = window?.firstResponder
                select(n)
                window?.makeFirstResponder(f)
            }
        }
    }
    static func confirm(_ busy: [TerminalView], _ verb: String) -> Bool {
        let a = NSAlert()
        a.messageText =
            busy.count == 1 ? "“\(busy[0].name)” is still running." : "\(busy.count) commands are still running."
        a.informativeText =
            "\(verb == "Quit" ? "Quitting" : "Closing") ends \(busy.count == 1 ? "it" : "them: " + busy.map(\.name).joined(separator: ", "))."
        a.addButton(withTitle: verb)
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
    private func refresh() { strip.show(all.map { .init(name: $0.name, icon: Self.icon) }, active: active) }
    private static let icon = image("terminal").withSymbolConfiguration(.init(pointSize: 11, weight: .regular))!
    override func viewDidHide() {
        super.viewDidHide()
        timer?.invalidate()
        timer = nil
    }
    /// Not every program sets a title, so the names are checked while they can be seen.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watch()
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        watch()
    }
    private func watch() {
        timer?.invalidate()
        timer =
            window == nil || isHidden
            ? nil
            : .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.all.forEach { $0.changed() }
            }
    }
    func shutDown() {
        timer?.invalidate()
        timer = nil
        let a = all
        all = []
        active = -1
        a.forEach {
            $0.onEnd = {}
            $0.onFocus = {}
            $0.removeFromSuperview()
            $0.close()
        }
    }
}
