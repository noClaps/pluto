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
        #expect(spin(10) { t.read().contains("$") }, "no prompt: \(t.read())")
        #expect(spin(5) { !t.isBusy })
        return t
    }
    func run(_ t: TerminalView, _ s: String) {
        t.send(s)
        _ = spin(0.02) { false }  // what is pasted goes out a moment later, and a key would overtake it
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
                t.read().contains(self.dir.lastPathComponent) && t.read().contains("xterm-256color")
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
    @Test func testTerminalKeys() throws {
        let t = try startTerminal()
        for i in 1...3 {
            run(t, "echo part\(i); jot 40")
            #expect(
                spin { t.read(history: true).contains("part\(i)\n1\n") && t.read().contains("\n40\n") && !t.isBusy })
        }
        func top() -> String { String(t.read().split(separator: "\n").first ?? "") }
        key(t, "\u{F700}", 126, .command)
        #expect(top().hasSuffix("jot 40") && top().contains("part3"), "\(top())")
        key(t, "\u{F700}", 126, .command)
        #expect(top().contains("part2"), "\(top())")
        key(t, "\u{F701}", 125, .command)
        #expect(top().contains("part3"), "\(top())")
        key(t, "\u{F729}", 115, .command)
        #expect(!top().contains("part3"))
        key(t, "\u{F72B}", 119, .command)
        #expect(t.read().contains("\n40\n"))
        key(t, "k", 40, .command)
        #expect(spin { !t.read(history: true).contains("40") && t.read().contains("$") }, "\(t.read(history: true))")
        // What programs get.
        run(t, "clear; cat -v")
        #expect(spin { t.isBusy })
        for (c, code, f) in [
            ("\u{F72C}", 116, []), ("\u{F702}", 123, .option), ("\u{F703}", 124, .option), ("\u{F700}", 126, []),
            ("a", 0, .control), ("\u{F702}", 123, .command), ("é", 0, []),
        ] as [(String, UInt16, NSEvent.ModifierFlags)] { key(t, f == .control ? "\u{1}" : c, code, f) }
        #expect(spin { t.read().contains("^[[5~^[b^[f^[[A^A^A") }, "\(t.read())")
        key(t, "\r", 36)
        #expect(spin { t.read().components(separatedBy: "^Aé").count > 2 }, "\(t.read())")
        run(t, "marker")
        #expect(spin { t.read().contains("marker\nmarker\n") })
        key(t, "k", 40, .command)
        #expect(spin { !t.read(history: true).contains("marker") }, "\(t.read(history: true))")
        // Letters put together from several keys, as with accents or Japanese.
        let none = NSRange(location: NSNotFound, length: 0)
        t.setMarkedText("に", selectedRange: .init(location: 1, length: 0), replacementRange: none)
        #expect(t.hasMarkedText())
        t.insertText("日本", replacementRange: none)
        #expect(!t.hasMarkedText())
        #expect(spin { t.read().contains("日本") && !t.read().contains("に") }, "\(t.read())")
        key(t, "\u{3}", 8, .control)
        #expect(spin { !t.isBusy })
        // Clicks go to the programs that ask for them.
        run(t, "clear; printf '\\e[?1000h\\e[?1006h'; cat -v")
        #expect(spin { t.isBusy && t.currentMouseMode != .off })
        for k in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = NSEvent.mouseEvent(
                with: k, location: t.convert(.init(x: 30, y: t.bounds.height - 25), to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: t.window!.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)!
            if k == .leftMouseDown { t.mouseDown(with: e) } else { t.mouseUp(with: e) }
        }
        #expect(spin { t.read().contains("^[[<0;4;2M^[[<0;4;2m") }, "\(t.read())")
        key(t, "\u{3}", 8, .control)
        #expect(spin { !t.isBusy })
    }
    @Test func testTerminalFollowsTheTheme() throws {
        let t = try startTerminal()
        defer { NSApp.appearance = nil }
        for a in [NSAppearance.Name.darkAqua, .aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: a)
            var wanted: NSColor!
            NSApp.appearance!.performAsCurrentDrawingAppearance {
                wanted = NSColor(cgColor: Theme.background.cgColor)!.usingColorSpace(.sRGB)
            }
            func matches() -> Bool {
                guard let c = t.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB) else {
                    return false
                }
                return abs(c.redComponent - wanted.redComponent) < 0.01
                    && abs(c.blueComponent - wanted.blueComponent) < 0.01
            }
            #expect(spin { matches() }, "\(a.rawValue)")
        }
        #expect(Settings.fontSize > 0 && t.font.pointSize == CGFloat(Settings.fontSize))
    }
    /// Programs may put text on the clipboard, but not look at what is there.
    @Test func testTerminalClipboard() throws {
        let t = try startTerminal(), p = Self.clipboard
        let old = p.string(forType: .string)
        defer { p.put(old ?? "") }
        p.put("secret")
        run(t, "clear; printf '\\e]52;c;?\\a'; read -s -t 1 -k 40 x; echo \"got ${(V)x}.\"")
        // With the dot, because the command itself can be seen too. What is typed before it ends would be read by it.
        #expect(spin { t.read().contains("got .") && !t.isBusy }, "\(t.read())")
        #expect(!t.read().contains("c2VjcmV0"), "\(t.read())")
        t.copy(self)
        #expect(p.string(forType: .string) == "secret", "nothing is selected")
        run(t, "clear; printf '\\e]52;c;aGk=\\a'")
        #expect(spin { p.string(forType: .string) == "hi" })
        p.put("echo pasted")
        t.paste(self)
        #expect(spin { t.read().contains("$ echo pasted") })
    }
    @Test func testClosingATerminalEndsWhatRuns() throws {
        let t = try startTerminal()
        run(t, "clear; (trap '' TERM; sleep 987) & sleep 986")
        #expect(spin { t.isBusy && t.name.hasPrefix("clear") || t.name.hasPrefix("sleep") })
        let shell = t.process.shellPid
        #expect(shell > 0)
        t.close()
        w.terminal.shutDown()
        #expect(spin(5) { kill(shell, 0) != 0 }, "the shell is still there")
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
