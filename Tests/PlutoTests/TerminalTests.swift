import AppKit
import Testing

@testable import PlutoApp

extension AppTests {
    /// A shell without the user's set-up, so that nothing reaches their history.
    func startTerminal() throws -> TerminalView {
        let z = dir.appending(path: ".zdot")
        try FileManager.default.createDirectory(at: z, withIntermediateDirectories: true)
        try "PS1='%1~ $ '\nunset HISTFILE\n".write(to: z.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        setenv("ZDOTDIR", z.path, 1)
        w.toggleTerminal(nil)
        let t = try #require(w.terminal.current)
        #expect(Ghostty.shared.complaints == [])
        #expect(spin(10) { t.read().contains("$") }, "no prompt: \(t.read())")
        #expect(spin(5) { !t.isBusy })
        return t
    }
    func run(_ t: TerminalView, _ s: String) {
        t.send(s)
        key(t, "\r", 36)
    }
    @Test func testTerminal() throws {
        let e = open("src/main.rs")
        type(e.textView, "// new\n")
        let t = try startTerminal()
        #expect(disk("src/main.rs").hasPrefix("// new"), "saved on the way")
        #expect(w.window!.firstResponder === t)
        run(t, "pwd; echo $TERM; echo é✓; stty size; locale | head -1")
        #expect(
            spin {
                t.read().contains(self.dir.lastPathComponent) && t.read().contains("xterm-ghostty")
                    && t.read().contains("é✓")
            }, "\(t.read())")
        #expect(spin { t.name == "zsh" }, "\(t.name)")  // the last of them may still be running
        for c in "echo typed" { key(t, String(c), 0) }
        key(t, "\r", 36)
        #expect(spin { t.read().components(separatedBy: "typed").count > 2 }, "\(t.read())")
        run(t, "sleep 30")
        #expect(spin { t.isBusy && t.name.hasPrefix("sleep") }, "\(t.name)")
        #expect(w.busyTerminals.count == 1)
        key(t, "\u{3}", 8, .control)
        #expect(spin { !t.isBusy && t.name == "zsh" }, "\(t.name)")
        run(t, "cd src")
        #expect(spin { t.folder.lastPathComponent == "src" })
        let f = t.file("other.rs:2:5: error")
        #expect(f?.0.lastPathComponent == "other.rs")
        #expect(f?.1?.0 == 1)
        #expect(f?.1?.1 == 4)
        #expect(t.file("nothing.rs:2") == nil)
        #expect(t.file("other.rs and more")?.0.lastPathComponent == "other.rs")
        t.open(link: "other.rs:2:5")
        #expect(w.activePane.tab?.name == "other.rs")
        #expect(w.activePane.editor?.position.line == 1)
        #expect(!w.terminal.hasFocus)
        #expect(TerminalView.quote("/a b/it's") == #"'/a b/it'\''s'"#)
        #expect(TerminalView.quote("/a/b.rs") == "/a/b.rs")
        // Shortcuts act on whichever has the focus.
        w.window!.makeFirstResponder(t)
        w.newTab(nil)
        #expect(w.terminal.all.count == 2)
        #expect(w.activePane.tabs.count == 2)
        let i = NSMenuItem()
        i.tag = 1
        w.pickTab(i)
        #expect(w.terminal.current === t)
        w.nextTab(nil)
        #expect(
            spin(30) { self.w.terminal.current?.isBusy == false },
            "closing a shell that is still starting would ask first")
        w.closeTab(nil)
        #expect(w.terminal.all.count == 1)
        let h = w.terminal.frame.height
        w.expandTerminal(nil)
        #expect(w.allPanes[0].isHiddenOrHasHiddenAncestor)
        #expect(w.terminal.frame.height > h + 200)
        w.expandTerminal(nil)
        #expect(abs(w.terminal.frame.height - h) <= 2)
        w.toggleTerminal(nil)
        #expect(!w.terminalShown)
        #expect(w.window!.firstResponder === w.activePane.editor!.textView)
        w.toggleTerminal(nil)
        #expect(w.terminal.current === t, "hiding keeps it running")
        _ = spin(0.5) { false }  // Ghostty takes a shell that ends within 250 ms for one that did not start
        run(t, "exit")
        #expect(spin { !self.w.terminalShown }, "\(w.terminal.all.count)")
    }
    @Test func testExpandingTheTerminal() throws {
        let old = (NSApp.mainMenu, NSApp.helpMenu, NSApp.windowsMenu)
        AppDelegate.shared.buildMenus()
        defer { (NSApp.mainMenu, NSApp.helpMenu, NSApp.windowsMenu) = old }
        // The window is not in front here, so the menu has to be told whom to ask.
        let item = NSApp.mainMenu!.items.flatMap { $0.submenu!.items }.first { $0.title == "Expand Terminal" }!
        item.target = w
        func press(again: Bool = false) {
            w.window!.sendEvent(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .shift,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.window!.windowNumber,
                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: again,
                    keyCode: 53)!)
        }
        var isExpanded: Bool { w.terminalShown && w.allPanes[0].isHiddenOrHasHiddenAncestor }
        let e = open("src/main.rs")
        press()
        #expect(!w.terminalShown, "nothing to expand yet")
        _ = try startTerminal()
        let b = w.terminal.expandButton
        #expect(b.toolTip == "Expand Terminal")
        let icon = b.image?.tiffRepresentation
        #expect(icon != nil)
        press()
        #expect(isExpanded)
        #expect(b.toolTip == "Shrink Terminal")
        #expect(b.image?.accessibilityDescription == "Shrink Terminal")
        #expect(b.image?.tiffRepresentation != icon)
        press(again: true)
        #expect(isExpanded, "held down")
        press()
        #expect(!isExpanded)
        #expect(b.toolTip == "Expand Terminal")
        #expect(b.image?.tiffRepresentation == icon)
        // From the code as well, and hiding an expanded terminal starts over.
        w.window!.makeFirstResponder(e.textView)
        press()
        #expect(isExpanded)
        w.toggleTerminal(nil)
        #expect(b.toolTip == "Expand Terminal")
        w.toggleTerminal(nil)
        #expect(!isExpanded)
    }
    @Test func testTerminalHistory() throws {
        let t = try startTerminal()
        run(t, "jot 12000")
        #expect(spin(20) { t.read().contains("\n12000\n") })
        let n = t.read(history: true).split(separator: "\n").compactMap { Int($0) }.count
        #expect(n >= 10_000)
        print("DBG kept", n)
        run(t, "clear; printf '\\e]52;c;aGk=\\a'; echo done")
        #expect(spin { t.read().contains("done") })
    }
    @Test func testTerminalPictures() throws {
        guard Self.shots != nil else { try Test.cancel("no folder given") }
        NSApp.activate()
        open("src/main.rs")
        let t = try startTerminal()
        run(
            t,
            "clear; ls -la --color; for i in 0 1 2 3 4 5 6 7; do printf \"\\e[3${i}mcolour $i \\e[9${i}mbright\\e[0m  \"; done; echo; echo 'error: src/main.rs:2:9 0O1lI => != {}'; print -P '%Bbold%b %Uunder%u'"
        )
        _ = spin(1.5) { false }
        both("t-panel")
        NSApp.appearance = NSAppearance(named: .aqua)
        w.newTab(nil)
        _ = spin(1) { false }
        w.expandTerminal(nil)
        w.toggleSidebar(nil)
        shoot(w.window, "t-expanded")
        NSApp.appearance = nil
    }
}
