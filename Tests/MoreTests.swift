import AppKit
import CodeEditTextView
import SwiftUI
import WebKit
import XCTest
import libghostty

@testable import PlutoApp

/// Settings, terminal, previews and live Markdown.
extension AppTests {
    /// A folder for pictures, when someone asked for them.
    static let shots = ProcessInfo.processInfo.environment["PLUTO_SHOTS"]
    func shoot(_ win: NSWindow?, _ n: String, wait: Double = 0.7) {
        guard let out = Self.shots, let win else { return }
        _ = spin(wait) { false }
        let p = Process()
        p.executableURL = URL(filePath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(win.windowNumber)", "\(out)/\(n).png"]
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 || CGDisplayIsAsleep(CGMainDisplayID()) != 0 { draw(win, "\(out)/\(n).png") }
    }
    /// With the display asleep there is nothing to capture, so the window draws itself. Terminals and web pages are laid on top.
    func draw(_ win: NSWindow, _ path: String) {
        guard let v = win.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else {
            return
        }
        v.cacheDisplay(in: v.bounds, to: r)
        func walk(_ x: NSView) {
            if x.isHiddenOrHasHiddenAncestor { return }
            let f = v.convert(x.convert(x.bounds, to: nil), from: nil)
            if let t = x as? TerminalView, let g = t.surface {
                ghostty_surface_set_occlusion(g, true)
                for _ in 0..<3 {
                    ghostty_surface_refresh(g)
                    ghostty_surface_draw(g)
                    _ = spin(0.15) { false }
                }
            }
            if x is TerminalView, let c = x.layer?.contents ?? x.layer?.sublayers?.first?.contents,
                CFGetTypeID(c as CFTypeRef) == IOSurfaceGetTypeID()
            {
                let i = NSCIImageRep(ciImage: CIImage(ioSurface: c as! IOSurfaceRef))
                i.draw(in: f)
            }
            if let web = x as? WKWebView {
                var done = false
                web.takeSnapshot(with: nil) { i, _ in
                    i?.draw(in: f)
                    done = true
                }
                NSGraphicsContext.saveGraphicsState()
                _ = spin(5) { done }
                NSGraphicsContext.restoreGraphicsState()
            }
            x.subviews.forEach(walk)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
        walk(v)
        NSGraphicsContext.restoreGraphicsState()
        try? r.representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
    }
    func both(_ n: String, _ win: NSWindow? = nil) {
        for (a, s) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            NSApp.appearance = NSAppearance(named: a)
            shoot(win ?? w.window, "\(n)-\(s)")
        }
        NSApp.appearance = nil
    }

    func testSettingsFile() throws {
        let u = Settings.url
        XCTAssertFalse(u.path.contains(".config"))
        defer {
            try? FileManager.default.removeItem(at: u)
            Settings.load()
            XCTAssertEqual(Settings.values, .init())
        }
        func put(_ s: String) throws {
            try FileManager.default.createDirectory(
                at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(s.utf8).write(to: u)
            Settings.load()
        }
        Settings.start()
        let e = open("src/main.rs")
        let before = e.textView.layoutManager.estimatedHeight()
        try Data(#"{"fontSize": 20, "theme": "dark"}"#.utf8).write(to: u)
        XCTAssertTrue(spin { Settings.fontSize == 20 }, "edited by hand")
        XCTAssertEqual(NSApp.appearance?.name, .darkAqua)
        XCTAssertGreaterThan(e.textView.layoutManager.estimatedHeight(), before)
        for (bad, says) in [
            (#"{"fontSize": 14,"#, "line 1"), (#"{"fontSize": "big"}"#, "fontSize"),
            (#"{"fontsize": 14}"#, "fontsize is not a setting"), (#"{"theme": "blue"}"#, "theme"),
            (#"{"languages": {"cobol": {}}}"#, "cobol"),
            (#"{"servers": {"gopls": {"enabled": 1}}}"#, "servers.gopls.enabled"), ("[]", "object"),
        ] {
            try put(bad)
            XCTAssertTrue(Settings.mistake?.contains(says) ?? false, "\(bad): \(Settings.mistake ?? "nothing")")
            XCTAssertEqual(Settings.fontSize, 20)
        }
        Settings.fontSize = 15
        XCTAssertEqual(try String(contentsOf: u, encoding: .utf8), "[]", "a broken file is left alone")
        try put(
            #"{"languages": {"python": {"extensions": [".PYX", "py"], "formatOnSave": false}, "c": {"extensions": ["c"]}}, "servers": {"gopls": {"options": {"staticcheck": true}, "path": "~/x"}, "rust-analyzer": {"options": {"check": {"command": "clippy"}}}}}"#
        )
        XCTAssertNil(Settings.mistake)
        XCTAssertEqual(Language.of(URL(filePath: "/a.pyx"))?.id, "python")
        XCTAssertNil(Language.of(URL(filePath: "/a.h")))
        XCTAssertNil(Language.of(URL(filePath: "/a.pyi")))
        XCTAssertEqual(Language.of(URL(filePath: "/Cargo.lock"))?.id, "toml")
        let g = ServerKind.named("gopls")!.used.settings["gopls"] as! [String: Any]
        XCTAssertEqual(g["staticcheck"] as? Bool, true)
        XCTAssertEqual(g["semanticTokens"] as? Bool, true)
        XCTAssertNotNil((ServerKind.named("rust-analyzer")!.used.settings["rust-analyzer"] as! [String: Any])["check"])
        XCTAssertNotNil(ServerKind.named("rust-analyzer")!.used.options["check"])
        XCTAssertEqual(try Settings.read(Settings.write(Settings.values)), Settings.values)
        Settings.change { $0.servers["gopls", default: .init()].enabled = false }
        XCTAssertFalse(ServerKind.all(for: "go").contains { $0.id == "gopls" })
        XCTAssertTrue(try String(contentsOf: u, encoding: .utf8).contains("\"enabled\" : false"))
    }
    func testExtensionsChange() throws {
        defer {
            try? FileManager.default.removeItem(at: Settings.url)
            Settings.load()
        }
        try write("a.foo", "fn main() {}\n")
        let e = open("a.foo")
        XCTAssertNil(e.document.language)
        Settings.change { $0.languages["rust", default: .init()].extensions = ["rs", "foo"] }
        XCTAssertEqual(e.document.language?.id, "rust")
        e.colour()
        XCTAssertTrue(
            e.document.storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor === Theme.keyword)
        Settings.change { $0.languages["rust"] = nil }
        XCTAssertNil(e.document.language)
        e.colour()
        XCTAssertTrue(
            e.document.storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor === Theme.plain)
    }
    func testSettingsWindow() throws {
        defer {
            try? FileManager.default.removeItem(at: Settings.url)
            Settings.load()
            SettingsWindow.shared.close()
        }
        let s = SettingsWindow.shared
        s.show()
        _ = spin(0.5) { false }
        both("s-general", s)
        s.tabs.selectedTabViewItemIndex = 1
        _ = spin(1) { false }
        XCTAssertEqual(s.title, "Languages")
        XCTAssertGreaterThan(s.frame.width, 600)
        both("s-languages", s)
        s.tabs.selectedTabViewItemIndex = 2
        _ = spin(1) { false }
        XCTAssertEqual(s.title, "Snippets")
        both("s-snippets", s)
        try FileManager.default.createDirectory(
            at: Settings.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"fontSize": 14,}x"#.utf8).write(to: Settings.url)
        Settings.load()
        both("s-mistake", s)
        shoot(w.window, "s-mistake-bar")
    }

    // MARK: Terminal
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
    func key(_ v: NSView, _ c: String, _ code: UInt16, _ f: NSEvent.ModifierFlags = []) {
        for k in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(
                with: k, location: .zero, modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: v.window!.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c,
                isARepeat: false, keyCode: code)!
            if k == .keyUp { v.keyUp(with: e) } else if !v.performKeyEquivalent(with: e) { v.keyDown(with: e) }
        }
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

    // MARK: The command
    func testCommand() throws {
        let server = CommandServer.shared
        let exe = Bundle(for: AppTests.self).bundleURL.deletingLastPathComponent().appending(path: "Pluto")
        server.windows = { [self.w!] }
        var asked: [Command.Item] = []
        server.open = {
            asked = $0
            for i in $0 { self.w.activePane.open(URL(filePath: i.path), keep: true) }
        }
        server.start()
        defer {
            server.stop()
            server.windows = { AppDelegate.shared.windows }
        }
        func pluto(_ a: String...) throws -> (Process, Pipe) {
            let p = Process()
            let e = Pipe()
            p.executableURL = exe
            p.arguments = ["--cli"] + a
            p.currentDirectoryURL = dir
            p.standardError = e
            p.standardOutput = e
            try p.run()
            return (p, e)
        }
        func text(_ p: Pipe) -> String { String(decoding: p.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
        let (a, _) = try pluto("src/main.rs:2:5", ".")
        XCTAssertTrue(spin { !a.isRunning })
        XCTAssertEqual(a.terminationStatus, 0)
        XCTAssertEqual(asked.first?.line, 2)
        XCTAssertEqual(asked.first?.column, 5)
        XCTAssertTrue(asked.first?.path.hasSuffix("src/main.rs") ?? false)
        XCTAssertEqual(asked.count, 2)
        let (b, _) = try pluto("--wait", "notes.md")
        XCTAssertTrue(spin { self.w.activePane.tab?.name == "notes.md" })
        XCTAssertFalse(spin(0.6) { !b.isRunning })
        type(w.activePane.editor!.textView, "x")
        w.closeTab(nil)
        XCTAssertTrue(spin { !b.isRunning })
        XCTAssertEqual(b.terminationStatus, 0)
        XCTAssertTrue(disk("notes.md").hasPrefix("x"))
        let (c, e) = try pluto("missing.rs")
        XCTAssertTrue(spin { !c.isRunning })
        XCTAssertEqual(c.terminationStatus, 1)
        XCTAssertTrue(text(e).contains("does not exist"))
        let (d, h) = try pluto("--help")
        XCTAssertTrue(spin { !d.isRunning })
        XCTAssertTrue(text(h).contains("--wait"))
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: Command.socket)[.posixPermissions] as? Int, 0o600)
        try write("odd:3", "x")
        XCTAssertNil(Command.item("odd:3", in: dir.path)?.line)
    }
    func testInstallingTheCommand() throws {
        let script = dir.appending(path: "P.app/Contents/Resources/pluto")
        let bin = dir.appending(path: ".local/bin/pluto").path
        XCTAssertEqual(try CommandInstaller.install(script, home: dir), .done)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: bin), script.path)
        XCTAssertEqual(try CommandInstaller.install(script, home: dir), .done, "again")
        try FileManager.default.removeItem(atPath: bin)
        try write(".local/bin/pluto", "mine")
        XCTAssertEqual(try CommandInstaller.install(script, home: dir), .taken(bin))
        XCTAssertEqual(disk(".local/bin/pluto"), "mine")
        XCTAssertTrue(CommandInstaller.isOnPath("/usr/bin:\(dir.path)/.local/bin/", home: dir))
        XCTAssertFalse(CommandInstaller.isOnPath("/usr/bin", home: dir))
        XCTAssertEqual(CommandInstaller.setup("zsh", home: dir).file.lastPathComponent, ".zshrc")
    }

    // MARK: Typst
    /// Stands in for tinymist: its PDF has the text of the file it is asked for, and calls every `#bad` an error.
    static let fakeTinymist = #"""
        #!/usr/bin/python3
        import sys, json, base64
        if sys.argv[1:] == ["--version"]: print("tinymist\nTypst Version: 0.15.0"); sys.exit()
        log = open(sys.argv[0] + ".log", "a", buffering=1); texts = {}
        def send(m): b = json.dumps({"jsonrpc": "2.0", **m}).encode(); sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); sys.stdout.buffer.flush()
        def check(u, t): texts[u] = t; send({"method": "textDocument/publishDiagnostics", "params": {"uri": u, "diagnostics": [{"range": {"start": {"line": n, "character": 0}, "end": {"line": n, "character": 4}}, "severity": 1, "message": "unknown variable: bad"} for n, l in enumerate(t.split("\n")) if "#bad" in l]}})
        def pdf(t):
            pages = t.split("#pagebreak()"); n = len(pages); o = ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[%s]/Count %d>>" % (" ".join("%d 0 R" % (4 + 2 * i) for i in range(n)), n), "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"]
            for i, p in enumerate(pages):
                s = "BT /F 20 Tf 40 780 Td (%s) Tj ET" % " ".join(p.split()); o += ["<</Type/Page/Parent 2 0 R/MediaBox[0 0 595 842]/Resources<</Font<</F 3 0 R>>>>/Contents %d 0 R>>" % (5 + 2 * i), "<</Length %d>>stream\n%s\nendstream" % (len(s), s)]
            b = "%PDF-1.4\n"; at = []
            for i, x in enumerate(o): at.append(len(b)); b += "%d 0 obj%s endobj\n" % (i + 1, x)
            x = len(b); b += "xref\n0 %d\n0000000000 65535 f \n" % (len(o) + 1) + "".join("%010d 00000 n \n" % a for a in at) + "trailer<</Size %d/Root 1 0 R>>\nstartxref\n%d\n%%%%EOF" % (len(o) + 1, x)
            return base64.b64encode(b.encode()).decode()
        def export(i, f):
            t = next((t for u, t in texts.items() if u.endswith("/" + f.split("/")[-1])), None) or open(f).read()
            send({"id": i, "error": {"code": -32603, "message": "not available"}} if "#bad" in t else {"id": i, "result": {"data": pdf(t)}})
        while True:
            n = 0
            while (l := sys.stdin.buffer.readline().strip()):
                if l.lower().startswith(b"content-length"): n = int(l.split(b":")[1])
            if not n: break
            m = json.loads(sys.stdin.buffer.read(n)); k = m.get("method"); p = m.get("params", {})
            if k == "initialize": send({"id": m["id"], "result": {"capabilities": {"textDocumentSync": 1}}})
            elif k == "workspace/executeCommand":
                log.write(json.dumps([p["command"], p["arguments"]]) + "\n")
                if "exportPdf" in p["command"]: export(m["id"], p["arguments"][0])
                else: send({"id": m["id"], "result": None})
            elif k == "textDocument/didOpen": check(p["textDocument"]["uri"], p["textDocument"]["text"])
            elif k == "textDocument/didChange": check(p["textDocument"]["uri"], p["contentChanges"][-1]["text"])
            elif "id" in m and k: send({"id": m["id"], "result": None})
        """#
    func program(_ name: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: dir.appending(path: "bin"), withIntermediateDirectories: true)
        try write("bin/" + name, text)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: dir.appending(path: "bin/" + name).path)
    }
    /// Stands in for rust-analyzer. It answers the first rename for text that changed meanwhile and gives up on the second.
    static let slowRenamer = #"""
        #!/usr/bin/python3
        import sys, json
        texts = {}; renames = 0; late = None
        def send(m): b = json.dumps({"jsonrpc": "2.0", **m}).encode(); sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); sys.stdout.buffer.flush()
        def answer(i, u, name):
            t = texts[u].split("\n"); e = [{"range": {"start": {"line": n, "character": l.index("double")}, "end": {"line": n, "character": l.index("double") + 6}}, "newText": name} for n, l in enumerate(t) if "double" in l]
            return {"id": i, "result": {"changes": {u: e}}}
        while True:
            n = 0
            while (l := sys.stdin.buffer.readline().strip()):
                if l.lower().startswith(b"content-length"): n = int(l.split(b":")[1])
            if not n: break
            m = json.loads(sys.stdin.buffer.read(n)); k = m.get("method"); p = m.get("params", {})
            if k == "initialize": send({"id": m["id"], "result": {"capabilities": {"textDocumentSync": 1, "renameProvider": True}}})
            elif k == "textDocument/didOpen": texts[p["textDocument"]["uri"]] = p["textDocument"]["text"]
            elif k == "textDocument/didChange":
                texts[p["textDocument"]["uri"]] = p["contentChanges"][-1]["text"]
                if late: send(late); late = None
            elif k == "textDocument/rename":
                renames += 1; u = p["textDocument"]["uri"]; at = p["position"]
                if not texts[u].split("\n")[at["line"]][at["character"]:].startswith("ouble"): send({"id": m["id"], "result": None})
                elif renames == 1: late = answer(m["id"], u, p["newName"])
                elif renames == 2: send({"id": m["id"], "error": {"code": -32801, "message": "content modified"}})
                else: send(answer(m["id"], u, p["newName"]))
            elif "id" in m and k: send({"id": m["id"], "result": None})
        """#
    func testSpots() throws {
        try write("a.txt", "one two(one)\n")
        let d = open("a.txt").document
        func after(_ r: NSRange, _ s: String) -> Int? {
            d.apply([(.init(location: 0, length: d.text.length), "one two(one)\n")])
            let x = Spot(d, 5, in: .init(location: 4, length: 3))
            d.apply([(r, s)])
            return x.offset
        }
        XCTAssertEqual(after(.init(location: 4, length: 0), "  "), 7, "right before it")
        XCTAssertEqual(after(.init(location: 0, length: 4), ""), 1)
        XCTAssertEqual(after(.init(location: 7, length: 1), " ("), 5, "right after it")
        XCTAssertEqual(after(.init(location: 0, length: 12), " one  two( one )"), 7, "the whole line")
        XCTAssertNil(after(.init(location: 0, length: 12), "two two"), "either could be it")
        XCTAssertNil(after(.init(location: 5, length: 1), "x"), "it changed itself")
    }
    func testRenamingWhileTheTextChanges() throws {
        try program("rust-analyzer", Self.slowRenamer)
        try write("a.rs", "fn double() {}\nfn main() {\ndouble();\n}\n")
        Toolbox.shared.usePath(dir.appending(path: "bin").path + ":/usr/bin:/bin")
        let e = open("a.rs")
        w.intelligence!.trust(true)
        defer { State.shared.trust(dir, false) }
        XCTAssertTrue(spin(10) { self.w.intelligence!.servers["rust-analyzer"]?.phase == .ready })
        put(e, "double();", 1)
        w.rename(nil)
        XCTAssertTrue(spin(5) { e.textView.subviews.contains { $0 is NSTextField } })
        // Formatting that arrives while the name is typed, and again while the server works.
        e.document.apply([(e.document.text.range(of: "double();"), "  double();")])
        e.assist.commitRename("twice")
        e.document.apply([(e.document.text.range(of: "  double();"), "    double();")])
        XCTAssertTrue(spin(10) { e.document.text.contains("twice") }, e.textView.string)
        XCTAssertEqual(e.textView.string, "fn twice() {}\nfn main() {\n    twice();\n}\n")
        XCTAssertEqual(disk("a.rs"), e.textView.string)
    }
    func testTypstPreview() throws {
        try program("tinymist", Self.fakeTinymist)
        try write("paper.typ", "= Paper\n")
        try write("one.typ", "= One\n")
        Toolbox.shared.usePath(dir.appending(path: "bin").path + ":/usr/bin:/bin")
        let e = open("one.typ")
        w.showPreviewAside(nil)
        let p = try XCTUnwrap(w.allPanes.last?.preview)
        XCTAssertTrue(w.activePane.editor === e, "the code keeps the focus")
        XCTAssertEqual(p.message, "Trust this project to preview Typst.")
        w.intelligence!.trust(true)
        defer { State.shared.trust(dir, false) }
        func text() -> String { p.pdf.document?.string ?? "" }
        XCTAssertTrue(spin(10) { text().contains("One") }, text())
        XCTAssertNil(p.message)
        XCTAssertNil(p.error)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix("pdf") }, [])
        // It follows the typing without saving, and stays where it is.
        put(e, "= One", 5)
        type(e.textView, " more" + String(repeating: "\n#pagebreak()\npage", count: 8))
        XCTAssertTrue(spin { p.pdf.document?.pageCount == 9 })
        _ = spin(0.2) { false }
        XCTAssertEqual(p.pdf.scaleFactor, p.pdf.scaleFactorForSizeToFit, accuracy: 0.01, "fits the width")
        p.pdf.place = .init(x: 0, y: 1500)
        let was = p.pdf.place.y
        XCTAssertEqual(was, 1500, accuracy: 2)
        type(e.textView, " typed")
        XCTAssertTrue(spin { text().contains("typed") })
        XCTAssertEqual(p.pdf.place.y, was, accuracy: 2)
        // The text size shortcuts change only the pages.
        let size = Settings.fontSize
        let fit = p.pdf.scaleFactor
        p.fontBigger(nil)
        p.fontBigger(nil)
        XCTAssertEqual(p.pdf.scaleFactor, fit * 1.21, accuracy: 0.01)
        p.pdf.tryToPerform(#selector(AppDelegate.fontSmaller(_:)), with: nil)
        XCTAssertEqual(p.pdf.scaleFactor, fit * 1.1, accuracy: 0.01)
        type(e.textView, " zoomed")
        XCTAssertTrue(spin { text().contains("zoomed") })
        XCTAssertEqual(p.pdf.scaleFactor, fit * 1.1, accuracy: 0.01)
        p.fontReset(nil)
        XCTAssertEqual(p.pdf.scaleFactor, fit, accuracy: 0.01)
        XCTAssertEqual(Settings.fontSize, size)
        // The last good pages stay below an error.
        put(e, "= One")
        type(e.textView, "#bad\n")
        XCTAssertTrue(spin { p.error == "one.typ:1: unknown variable: bad" }, p.error ?? "none")
        _ = spin(0.3) { false }
        XCTAssertTrue(text().contains("zoomed"))
        XCTAssertFalse(p.pdf.isHidden)
        while text().isEmpty || e.document.text.contains("#bad") { e.textView.undoManager?.undo() }
        XCTAssertTrue(spin { p.error == nil })
        w.setTypstMain(dir.appending(path: "paper.typ"))
        XCTAssertTrue(
            spin {
                self.disk("bin/tinymist.log").contains("tinymist.pinMain")
                    && self.disk("bin/tinymist.log").contains("paper.typ")
            }, disk("bin/tinymist.log"))
        XCTAssertEqual(w.typstTarget?.lastPathComponent, "paper.typ")
        XCTAssertTrue(spin { text().contains("Paper") })
        w.setTypstMain(nil)
        XCTAssertEqual(w.typstTarget?.lastPathComponent, "one.typ")
    }
    /// Both previews are for Typst alone: live Markdown shows everything itself.
    func testPreviewIsForTypst() throws {
        try write("one.typ", "= One\n")
        func can(_ s: Selector) -> Bool { w.validateMenuItem(.init(title: "", action: s, keyEquivalent: "")) }
        for n in ["notes.md", "src/main.rs"] {
            open(n)
            XCTAssertFalse(can(#selector(ProjectWindow.showPreview(_:))), n)
            XCTAssertFalse(can(#selector(ProjectWindow.showPreviewAside(_:))), n)
        }
        open("one.typ")
        XCTAssertTrue(can(#selector(ProjectWindow.showPreview(_:))))
        XCTAssertTrue(can(#selector(ProjectWindow.showPreviewAside(_:))))
        let n = w.activePane.tabs.count
        w.showPreview(nil)
        XCTAssertEqual(w.activePane.tabs.count, n + 1)
        XCTAssertEqual(w.activePane.tab?.name, "Preview one.typ")
        XCTAssertNotNil(w.activePane.preview)
        let i = w.activePane.tabs.firstIndex { $0.name == "one.typ" }!
        w.activePane.select(i)
        w.showPreview(nil)
        XCTAssertEqual(w.activePane.tabs.count, n + 1)
        w.closeTab(nil)
        XCTAssertEqual(w.activePane.tabs.count, n)
        w.reopenTab(nil)
        XCTAssertNotNil(w.activePane.preview)
    }
    /// Links stay inside the project.
    func testDocumentLinks() throws {
        let d = open("notes.md").document
        XCTAssertEqual(w.file("src/main.rs", from: d)?.lastPathComponent, "main.rs")
        XCTAssertEqual(w.file("/src/main.rs#L2", from: d)?.lastPathComponent, "main.rs")
        XCTAssertNil(w.file("../../../../etc/hosts", from: d))
        XCTAssertNil(w.file("/etc/hosts", from: d))
        XCTAssertNil(w.file("nothing.md", from: d))
    }
    func testTypstExport() throws {
        typealias X = TypstExport
        XCTAssertEqual(X.pages(" 1-3, 5,9- "), "1-3,5,9-")
        for bad in ["a", "3-1", "0", "1,,2", "-", "1-2-3"] { XCTAssertNil(X.pages(bad), bad) }
        XCTAssertEqual(X.pages(""), "")
        let m = dir.appending(path: "paper.typ")
        let pdf = dir.appending(path: "out.pdf")
        let png = dir.appending(path: "out.png")
        XCTAssertEqual(
            X.arguments(m, to: pdf, root: dir, .init(pages: "1-2", standard: "a-2b")),
            [
                "compile", "--root", dir.path, "--format", "pdf", "--pages", "1-2", "--pdf-standard", "a-2b", m.path,
                pdf.path,
            ])
        XCTAssertEqual(
            X.arguments(m, to: png, root: dir, .init(format: .png, scale: 3, standard: "a-2b")),
            ["compile", "--root", dir.path, "--format", "png", "--ppi", "216", m.path, dir.path + "/out-{p}.png"])
        let made = dir.appending(path: "made")
        let fm = FileManager.default
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        var asked: [String] = []
        func pages(_ n: [Int], _ yes: Bool = true) throws {
            for i in n { try write("made/out-\(i).png", "new \(i)") }
            try X.place(X.made(made), at: png) {
                asked = $0
                return yes
            }
        }
        try write("out.png", "old")
        try pages([1])
        XCTAssertEqual(disk("out.png"), "new 1", "one page gets the chosen name")
        XCTAssertEqual(asked, [])
        XCTAssertEqual(disk("out-1.png"), "<missing>")
        try write("out-2.png", "old")
        try pages([1, 2, 10], false)
        XCTAssertEqual(asked, ["out-2.png"])
        XCTAssertEqual(disk("out-2.png"), "old")
        XCTAssertEqual(disk("out-1.png"), "<missing>", "all or nothing")
        XCTAssertEqual(X.made(made).map(\.lastPathComponent), ["out-1.png", "out-2.png", "out-10.png"])
        try pages([])
        XCTAssertEqual(["out-1.png", "out-2.png", "out-10.png"].map(disk), ["new 1", "new 2", "new 10"])
        XCTAssertEqual(
            X.values(
                " <STD>\n    One or more\n\n    Possible values:\n    - 1.7:  PDF 1.7\n    - a-2b: PDF/A-2b\n    - ua-1: PDF/UA-1\n\n    --no-pdf-tags\n      x [possible values: 9]"
            ), ["1.7", "a-2b", "ua-1"])
        XCTAssertEqual(
            X.values(" <STD>  Standards [possible values: 1.7, 2.0, a-4f]\n  -h, --help"), ["1.7", "2.0", "a-4f"])
        XCTAssertEqual(X.version(in: "typst 0.14.2 (abc)"), "0.14.2")
        XCTAssertEqual(X.title("a-2b"), "PDF/A-2b")
        XCTAssertEqual(X.title("ua-1"), "PDF/UA-1")
        try program("typst", "#!/bin/sh\necho \"$@\"; echo oops >&2; exit 3\n")
        var got: (Int32, String)?
        X.run(dir.path + "/bin/typst", ["a b"], in: dir) { got = ($0, $1) }
        XCTAssertTrue(spin { got != nil })
        XCTAssertEqual(got?.0, 3)
        XCTAssertEqual(got?.1, "a b\noops\n")
    }
    func testTypstExportDialog() throws {
        guard Self.shots != nil else { throw XCTSkip("no folder given") }
        try program("tinymist", Self.fakeTinymist)
        try program("typst", "#!/bin/sh\necho 'typst 0.14.2 (abc)'\n")
        try write("paper.typ", "= Paper\n")
        Toolbox.shared.usePath(dir.appending(path: "bin").path)
        open("paper.typ")
        w.exportTypst(nil)
        XCTAssertTrue(spin { self.w.window!.attachedSheet != nil })
        _ = spin(2) { false }
        shoot(w.window!.attachedSheet, "p-export")
        w.window!.endSheet(w.window!.attachedSheet!, returnCode: .cancel)
    }
}
