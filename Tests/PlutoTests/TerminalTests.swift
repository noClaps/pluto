import AppKit
import XCTest

@testable import PlutoApp

extension AppTests {
    /// A shell without the user's set-up, so that nothing reaches their history.
    func startTerminal() throws -> TerminalView {
        let z = dir.appending(path: ".zdot")
        try FileManager.default.createDirectory(at: z, withIntermediateDirectories: true)
        try "PS1='%1~ $ '\nunset HISTFILE\n".write(to: z.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        setenv("ZDOTDIR", z.path, 1)
        w.toggleTerminal(nil)
        let t = try XCTUnwrap(w.terminal.current)
        XCTAssertEqual(Ghostty.shared.complaints, [])
        XCTAssertTrue(spin(10) { t.read().contains("$") }, "no prompt: \(t.read())")
        XCTAssertTrue(spin(5) { !t.isBusy })
        return t
    }
    func run(_ t: TerminalView, _ s: String) {
        t.send(s)
        key(t, "\r", 36)
    }
    func testTerminal() throws {
        let e = open("src/main.rs")
        type(e.textView, "// new\n")
        let t = try startTerminal()
        XCTAssertTrue(disk("src/main.rs").hasPrefix("// new"), "saved on the way")
        XCTAssertTrue(w.window!.firstResponder === t)
        run(t, "pwd; echo $TERM; echo é✓; stty size; locale | head -1")
        XCTAssertTrue(
            spin {
                t.read().contains(self.dir.lastPathComponent) && t.read().contains("xterm-ghostty")
                    && t.read().contains("é✓")
            }, t.read())
        XCTAssertTrue(spin { t.name == "zsh" }, t.name)  // the last of them may still be running
        for c in "echo typed" { key(t, String(c), 0) }
        key(t, "\r", 36)
        XCTAssertTrue(spin { t.read().components(separatedBy: "typed").count > 2 }, t.read())
        run(t, "sleep 30")
        XCTAssertTrue(spin { t.isBusy && t.name.hasPrefix("sleep") }, t.name)
        XCTAssertEqual(w.busyTerminals.count, 1)
        key(t, "\u{3}", 8, .control)
        XCTAssertTrue(spin { !t.isBusy && t.name == "zsh" }, t.name)
        run(t, "cd src")
        XCTAssertTrue(spin { t.folder.lastPathComponent == "src" })
        let f = t.file("other.rs:2:5: error")
        XCTAssertEqual(f?.0.lastPathComponent, "other.rs")
        XCTAssertEqual(f?.1?.0, 1)
        XCTAssertEqual(f?.1?.1, 4)
        XCTAssertNil(t.file("nothing.rs:2"))
        XCTAssertEqual(t.file("other.rs and more")?.0.lastPathComponent, "other.rs")
        t.open(link: "other.rs:2:5")
        XCTAssertEqual(w.activePane.tab?.name, "other.rs")
        XCTAssertEqual(w.activePane.editor?.position.line, 1)
        XCTAssertFalse(w.terminal.hasFocus)
        XCTAssertEqual(TerminalView.quote("/a b/it's"), #"'/a b/it'\''s'"#)
        XCTAssertEqual(TerminalView.quote("/a/b.rs"), "/a/b.rs")
        // Shortcuts act on whichever has the focus.
        w.window!.makeFirstResponder(t)
        w.newTab(nil)
        XCTAssertEqual(w.terminal.all.count, 2)
        XCTAssertEqual(w.activePane.tabs.count, 2)
        let i = NSMenuItem()
        i.tag = 1
        w.pickTab(i)
        XCTAssertTrue(w.terminal.current === t)
        w.nextTab(nil)
        XCTAssertTrue(
            spin(30) { self.w.terminal.current?.isBusy == false },
            "closing a shell that is still starting would ask first")
        w.closeTab(nil)
        XCTAssertEqual(w.terminal.all.count, 1)
        let h = w.terminal.frame.height
        w.expandTerminal(nil)
        XCTAssertTrue(w.allPanes[0].isHiddenOrHasHiddenAncestor)
        XCTAssertGreaterThan(w.terminal.frame.height, h + 200)
        w.expandTerminal(nil)
        XCTAssertEqual(w.terminal.frame.height, h, accuracy: 2)
        w.toggleTerminal(nil)
        XCTAssertFalse(w.terminalShown)
        XCTAssertTrue(w.window!.firstResponder === w.activePane.editor!.textView)
        w.toggleTerminal(nil)
        XCTAssertTrue(w.terminal.current === t, "hiding keeps it running")
        _ = spin(0.5) { false }  // Ghostty takes a shell that ends within 250 ms for one that did not start
        run(t, "exit")
        XCTAssertTrue(spin { !self.w.terminalShown }, "\(w.terminal.all.count)")
    }
    func testExpandingTheTerminal() throws {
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
        XCTAssertFalse(w.terminalShown, "nothing to expand yet")
        _ = try startTerminal()
        let b = w.terminal.expandButton
        XCTAssertEqual(b.toolTip, "Expand Terminal")
        let icon = b.image?.tiffRepresentation
        XCTAssertNotNil(icon)
        press()
        XCTAssertTrue(isExpanded)
        XCTAssertEqual(b.toolTip, "Shrink Terminal")
        XCTAssertEqual(b.image?.accessibilityDescription, "Shrink Terminal")
        XCTAssertNotEqual(b.image?.tiffRepresentation, icon)
        press(again: true)
        XCTAssertTrue(isExpanded, "held down")
        press()
        XCTAssertFalse(isExpanded)
        XCTAssertEqual(b.toolTip, "Expand Terminal")
        XCTAssertEqual(b.image?.tiffRepresentation, icon)
        // From the code as well, and hiding an expanded terminal starts over.
        w.window!.makeFirstResponder(e.textView)
        press()
        XCTAssertTrue(isExpanded)
        w.toggleTerminal(nil)
        XCTAssertEqual(b.toolTip, "Expand Terminal")
        w.toggleTerminal(nil)
        XCTAssertFalse(isExpanded)
    }
    func testTerminalHistory() throws {
        let t = try startTerminal()
        run(t, "jot 12000")
        XCTAssertTrue(spin(20) { t.read().contains("\n12000\n") })
        let n = t.read(history: true).split(separator: "\n").compactMap { Int($0) }.count
        XCTAssertGreaterThanOrEqual(n, 10_000)
        print("DBG kept", n)
        run(t, "clear; printf '\\e]52;c;aGk=\\a'; echo done")
        XCTAssertTrue(spin { t.read().contains("done") })
    }
    func testTerminalPictures() throws {
        guard Self.shots != nil else { throw XCTSkip("no folder given") }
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
