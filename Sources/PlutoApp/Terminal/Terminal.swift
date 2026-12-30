import AppKit
import SwiftTerm

/// The user's shell, and what it is started with.
enum Shell {
    static let program = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    static let name = (program as NSString).lastPathComponent
    /// Its scripts mark the prompts, and report the folder and the running command.
    private static let scripts = Resources.root.appending(path: "terminal/ghostty/shell-integration").path
    /// macOS's own bash does not read the file that ENV names.
    private static let isNewBash = name == "bash" && program != "/bin/bash"
    static let arguments = isNewBash ? ["--posix"] : []
    static var environment: [String] {
        var e = ProcessInfo.processInfo.environment
        e["TERM"] = "xterm-256color"
        e["COLORTERM"] = "truecolor"
        e["TERM_PROGRAM"] = "Pluto"
        e["TERM_PROGRAM_VERSION"] = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        // Apps have no language set, only shells do.
        if e["LANG"] == nil {
            let l = Locale.current
            let n = "\(l.language.languageCode?.identifier ?? "")_\(l.region?.identifier ?? "").UTF-8"
            e["LANG"] = URL(filePath: "/usr/share/locale/\(n)").exists ? n : "en_US.UTF-8"
        }
        e["GHOSTTY_SHELL_FEATURES"] = "title"
        if name == "zsh" {
            e["GHOSTTY_ZSH_ZDOTDIR"] = e["ZDOTDIR"]
            e["ZDOTDIR"] = scripts + "/zsh"
        } else if isNewBash {
            e["GHOSTTY_BASH_INJECT"] = "1"
            e["GHOSTTY_BASH_ENV"] = e["ENV"]
            e["ENV"] = scripts + "/bash/ghostty.bash"
            if e["HISTFILE"] == nil {
                e["HISTFILE"] = NSHomeDirectory() + "/.bash_history"
                e["GHOSTTY_BASH_UNEXPORT_HISTFILE"] = "1"
            }
        }
        return e.map { "\($0)=\($1)" }
    }
}

/// What SwiftTerm asks and reports. Its own answers would let programs read the clipboard.
private final class Host: TerminalViewDelegate {
    weak var view: TerminalView?
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
        view?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) { view?.send(source: source, data: data) }
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) { view?.titled(title) }
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) { view?.moved(directory) }
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
    /// Not at once: opening a file takes the focus away, which the click is still in the middle of.
    func requestOpenLink(source: SwiftTerm.TerminalView, request: TerminalLinkRequest) {
        DispatchQueue.main.async { [view] in view?.open(link: request.link) }
    }
    func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) {}
    func bell(source: SwiftTerm.TerminalView) {}
    func iTermContent(source: SwiftTerm.TerminalView, content: ArraySlice<UInt8>) {}
    func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
        if let s = String(data: content, encoding: .utf8) { NSPasteboard.general.put(s) }
    }
    func clipboardRead(source: SwiftTerm.TerminalView) -> Data? { nil }
}

/// One terminal.
final class TerminalView: LocalProcessTerminalView {
    /// Where its shell is, for links to files.
    private(set) var folder: URL
    /// What it is called: the running command, or the shell.
    private(set) var name = Shell.name
    var onChange: () -> Void = {}, onEnd: () -> Void = {}, onFocus: () -> Void = {},
        onLink: (URL, (Int, Int)?) -> Void = { _, _ in }
    /// `settled` once the first prompt was there.
    private var title = "", settled = false, atPrompt = false, isOpen = true
    private let host = Host(), observers = Observers()
    private var marks: TerminalOscObservation?

    init(in f: URL) {
        folder = f
        super.init(
            frame: .init(x: 0, y: 0, width: 800, height: 300), font: Self.font,
            options: .init(
                cursorStyle: .blinkBar, scrollback: Metrics.terminalHistory, ansi256PaletteStrategy: .xterm,
                enableRectangularAreaChecksum: false))
        host.view = self
        terminalDelegate = host
        bellStyle = .none
        fontSmoothing = false
        linkHighlightMode = .hoverWithModifier
        colour()
        pickOption()
        observers.on(Settings.fontChanged, queue: .main) { [weak self] _ in self?.font = Self.font }
        observers.on(NSTextInputContext.keyboardSelectionDidChangeNotification, queue: .main) { [weak self] _ in
            self?.pickOption()
        }
        marks = observeOscEvents(codes: [133]) { [weak self] e in
            let c = e.payload.first.map { Character(Unicode.Scalar($0)) }
            DispatchQueue.main.async { self?.marked(c) }
        }
        registerForDraggedTypes([.fileURL, .string])
        setAccessibilityLabel("Terminal")
        startProcess(
            executable: Shell.program, args: Shell.arguments, environment: Shell.environment,
            execName: "-" + Shell.name, currentDirectory: f.path)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Ends the shell and whatever runs in it.
    func close() {
        guard isOpen else { return }
        isOpen = false
        // What a terminal sends when it goes. Shells ignore the politer signal that SwiftTerm sends.
        for p in [-tcgetpgrp(process.childfd), process.shellPid] where p < -1 || p > 1 { kill(p, SIGHUP) }
        marks = nil
        observers.clear()
        updateUiClosed()
        terminate()
    }
    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        if isOpen { onEnd() }
    }

    // MARK: Looks
    private static var font: NSFont { .monospacedSystemFont(ofSize: CGFloat(Settings.fontSize), weight: .regular) }
    private func colour() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            func fixed(_ c: NSColor) -> NSColor { c.usingColorSpace(.sRGB)! }
            installColors(
                Theme.terminal.map {
                    let c = fixed($0)
                    func part(_ v: CGFloat) -> UInt16 { UInt16((v * 65535).rounded()) }
                    return .init(red: part(c.redComponent), green: part(c.greenComponent), blue: part(c.blueComponent))
                })
            nativeBackgroundColor = fixed(Theme.background)
            nativeForegroundColor = fixed(Theme.plain)
            caretColor = fixed(.controlAccentColor)
            caretTextColor = fixed(Theme.background)
            selectedTextBackgroundColor = fixed(.selectedTextBackgroundColor)
            selectedTextForegroundColor = fixed(.selectedTextColor)
        }
        updateColorScheme(effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if isOpen { colour() }
    }

    // MARK: What is running
    /// The process that has the terminal's attention.
    private var front: String? {
        let pid = tcgetpgrp(process.childfd)
        guard pid > 0 else { return nil }
        var b = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &b, 256) > 0 ? String(cString: b).trimmingCharacters(in: .init(charactersIn: "-")) : nil
    }
    /// Whether closing would interrupt a command. zsh marks its prompts, which also tells its own scripts apart.
    var isBusy: Bool {
        guard isOpen, process.running, let f = front else { return false }
        return f != Shell.name || settled && Shell.name == "zsh" && !atPrompt
    }
    private func marked(_ c: Character?) {
        if c == "A" || c == "B" { (atPrompt, settled) = (true, true) }
        if c == "C" { atPrompt = false }
        changed()
    }
    fileprivate func titled(_ s: String) {
        title = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.changed() }
    }
    /// A folder on another computer, which ssh may report, is not one to look for files in.
    fileprivate func moved(_ s: String?) {
        guard let u = s.flatMap(URL.init(string:)), u.isFileURL else { return }
        var here = [CChar](repeating: 0, count: 256)
        gethostname(&here, 255)
        if ["", "localhost", String(cString: here)].contains(u.host() ?? "") { folder = URL(filePath: u.path) }
    }
    /// Works out the name again.
    func changed() {
        guard isOpen else { return }
        let n =
            isBusy
            ? (title.isEmpty || title.hasPrefix("/") || title.hasPrefix("~") || title.hasPrefix("…")
                ? front ?? Shell.name : title) : Shell.name
        if n != name {
            name = n
            setAccessibilityLabel("Terminal, \(n)")
            onChange()
        }
    }
    override var hasFocus: Bool {
        get { super.hasFocus }
        set {
            let had = super.hasFocus
            super.hasFocus = newValue
            if newValue, !had { onFocus() }
        }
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
    override func validateUserInterfaceItem(_ i: NSValidatedUserInterfaceItem) -> Bool {
        i.action == #selector(clear(_:)) || super.validateUserInterfaceItem(i)
    }

    // MARK: Links
    /// A web address goes to the browser. Anything that names a file opens in Pluto.
    func open(link s: String) {
        if let u = URL(string: s), ["http", "https", "mailto"].contains(u.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.hand(u)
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
            let (name, numbers) = Command.split(s)
            for (n, at) in [
                (s, nil),
                (
                    name,
                    numbers.first.map { (max(0, $0 - 1), max(0, (numbers.count > 1 ? numbers[1] : 1) - 1)) }
                ),
            ] as [(String, (Int, Int)?)] where !n.isEmpty {
                let u =
                    n.hasPrefix("/") || n.hasPrefix("~")
                    ? URL(filePath: (n as NSString).expandingTildeInPath) : folder.appending(path: n)
                if u.exists { return (u.standardizedFileURL, at) }
            }
            guard let space = s.lastIndex(of: " ") else { return nil }
            s = String(s[..<space])
        }
        return nil
    }
    override func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool { true }

    // MARK: Clipboard
    override func copy(_ s: Any) { if selectionActive { super.copy(s) } }
    override func paste(_ s: Any) { Self.pasteText(.general).map { send($0) } }
    /// Text, or the quoted paths of files.
    static func pasteText(_ p: NSPasteboard) -> String? {
        let u = p.files
        if !u.isEmpty { return u.map { quote($0.path) }.joined(separator: " ") }
        return p.string(forType: .string).flatMap { $0.isEmpty ? nil : $0 }
    }
    static func quote(_ s: String) -> String {
        s.range(of: #"[^\w@%+=:,./-]"#, options: .regularExpression) == nil
            ? s : "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
    /// As if pasted.
    func send(_ s: String) { pasteText(s) }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard let t = Self.pasteText(s.draggingPasteboard) else { return false }
        send(t)
        window?.makeFirstResponder(self)
        return true
    }
    /// The text on the screen, or all of it with its history.
    func read(history: Bool = false) -> String {
        if history { return String(decoding: getBufferAsData(kind: .active), as: UTF8.self) }
        return terminalStateSnapshot().visibleRows.reduce("") { all, r in
            let t = r.text.replacingOccurrences(of: "[ \0]+$", with: "", options: .regularExpression)
            return r.row == 0 ? t : all + (r.isWrapped ? "" : "\n") + t
        }
    }
    /// Empties the screen and the history, but for the prompt.
    @objc func clear(_ s: Any?) {
        guard scrollThumbsize > 0 else { return }  // a full-screen program has the screen
        clearScrollback()
        if isBusy {
            // The line that the command is on stays, at the top.
            let c = terminalStateSnapshot().cursor
            if c.row > 0 { feed(text: "\u{1b}[H\u{1b}[\(c.row)M\u{1b}[1;\(c.col + 1)H") }
        } else {
            send([12])  // the shell draws its prompt again
        }
    }

    // MARK: Keys
    /// On U.S. keyboards Option stands for Alt. On others it is needed to type symbols.
    private func pickOption() {
        let k = inputContext?.selectedKeyboardInputSource ?? ""
        optionAsMetaKey = ["US", "USInternational", "USInternational-PC"].contains { k == "com.apple.keylayout." + $0 }
        optionAsMetaKeyForFunctionalKeys = true
    }
    /// Everything without ⌘ belongs to the terminal, even where a menu has the same key. Only the key that shows the
    /// panel passes. The panel asks this first, since SwiftTerm's view lets nothing in before its own handling.
    func takes(_ e: NSEvent) -> Bool {
        guard e.type == .keyDown, window?.firstResponder === self, isOpen else { return false }
        let f = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let c = e.charactersIgnoringModifiers ?? ""
        if f == .command {
            switch e.keyCode {
            case 40: clear(nil)
            case 126: previousSemanticPromptRow().map { scrollTo(row: $0) }
            case 125: if let r = nextSemanticPromptRow() { scrollTo(row: r) } else { scroll(toPosition: 1) }
            case 115: scroll(toPosition: 0)
            case 119: scroll(toPosition: 1)
            case 116: pageUp()
            case 121: pageDown()
            case 123: send([1])
            case 124: send([5])
            case 51: send([21])
            default: return false
            }
            return true
        }
        if f.contains(.command) || f == .control && c == "`" { return false }
        guard !f.isDisjoint(with: [.control, .option]) || 0xF700...0xF8FF ~= c.unicodeScalars.first?.value ?? 0 else {
            return false
        }
        // SwiftTerm would scroll with these.
        if f.isEmpty, e.keyCode == 116 || e.keyCode == 121, keyboardModes.kittyFlags.isEmpty {
            send(Array("\u{1b}[\(e.keyCode == 116 ? 5 : 6)~".utf8))
        } else {
            keyDown(with: e)
        }
        return true
    }
}

/// Where the terminal is, with some room around it. Clicks into that room are the terminal's too.
private final class TerminalFrame: NSView {
    override func hitTest(_ p: NSPoint) -> NSView? {
        let v = super.hitTest(p)
        return v === self ? subviews.first ?? v : v
    }
}

/// The terminals under a window's panes.
final class TerminalPanel: FillView {
    private(set) var all: [TerminalView] = []
    private(set) var active = -1
    private unowned let owner: ProjectWindow
    private let body = TerminalFrame()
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
        addWide([strip, body])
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
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        current?.takes(e) == true || super.performKeyEquivalent(with: e)
    }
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
            body.removeSubviews()
            active = i
            body.fill(all[i], insets: .init(top: 6, left: 14, bottom: 6, right: 0))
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
    private func refresh() { strip.show(all.map { .init(name: $0.name, icon: Tab.icon("terminal")) }, active: active) }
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
