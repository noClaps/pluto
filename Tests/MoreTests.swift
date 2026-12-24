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
        print("DBG", t.read())
        XCTAssertEqual(t.name, "zsh")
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

    // MARK: Previews
    func js(_ p: PreviewView, _ s: String) -> Any? {
        var r: Any?
        var done = false
        p.web.callAsyncJavaScript(s, arguments: [:], in: nil, in: .page) {
            if case .success(let v) = $0 { r = v } else { r = "FAILED \($0)" }
            done = true
        }
        _ = spin(10) { done }
        return r
    }
    /// The page's own picture, which also works while the window is covered.
    func snap(_ p: PreviewView, _ n: String) {
        var done = false
        p.web.takeSnapshot(with: nil) { i, _ in
            if let i, let o = Self.shots {
                try? NSBitmapImageRep(data: i.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "\(o)/\(n).png"))
            }
            done = true
        }
        _ = spin { done }
    }
    static let sample = """
        ---
        title: Hidden
        ---
        # Notes on *Pluto*

        A paragraph with **bold**, `code`, ~~gone~~, a [link](src/main.rs) and [the web](https://example.com). Inline math $e^{i\\pi} + 1 = 0$, but $5 and $6 are money.[^1]

        - [x] done
        - [ ] to do
          - nested

        | Left | Right |
        |:-----|------:|
        | a    | 1     |

        > [!WARNING]
        > Careful with **this**.

        $$\\int_0^1 x^2\\,dx = \\frac13$$

        ```rust
        fn main() { println!("hi"); }
        ```

        ```mermaid
        graph LR; A[Start] --> B{Choice}; B --> C[End]
        ```

        ![A *small* picture of $x$](pic.png)

        ![](pic.png)

        ![Remote](https://example.com/a.png)

        <details><summary>More</summary>inside</details>
        <script>document.title = "bad"</script><img src=x onerror="document.title='bad'"><iframe src="https://example.com"></iframe><a href="javascript:document.title='bad'">js</a>

        [^1]: A footnote.
        """
    func testMarkdownPreview() throws {
        let i = NSImage(size: .init(width: 160, height: 60), flipped: false) {
            NSColor.systemTeal.setFill()
            $0.fill()
            return true
        }
        try NSBitmapImageRep(data: i.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(
            to: dir.appending(path: "pic.png"))
        try write("notes.md", Self.sample + String(repeating: "\n\nMore text.", count: 60) + "\n")
        let e = open("notes.md")
        w.showPreviewAside(nil)
        let p = try XCTUnwrap(w.allPanes.last?.preview)
        XCTAssertTrue(w.activePane.editor === e, "the code keeps the focus")
        XCTAssertTrue(spin(15) { p.updates > 0 })
        func n(_ s: String) -> Int { js(p, "return document.querySelectorAll(`\(s)`).length") as? Int ?? -1 }
        XCTAssertEqual(n("h1#notes-on-pluto"), 1)
        XCTAssertEqual(n("input[type=checkbox]"), 2)
        XCTAssertEqual(n("table td"), 2)
        XCTAssertEqual(n(".markdown-alert-warning"), 1)
        XCTAssertEqual(n(".math.display"), 1)
        XCTAssertEqual(
            js(p, "await document.fonts.ready; return [...document.fonts].some(f => f.status == 'loaded')") as? Bool,
            true, "KaTeX's own letters")
        XCTAssertEqual(n("pre code span[style*=color]") > 2, true)
        XCTAssertEqual(n("pre code.language-mermaid"), 1, "diagrams stay code")
        XCTAssertEqual(n("details summary"), 1)
        XCTAssertEqual(n(".footnotes li"), 1)
        XCTAssertEqual(n(".caption"), 2, "one with a picture, one for the picture that is not loaded")
        XCTAssertEqual(n(".caption em"), 1)
        XCTAssertEqual(n(".caption .math svg"), 1)
        XCTAssertEqual(js(p, "return [...document.images].filter(i => i.naturalWidth > 0).length") as? Int, 2)
        XCTAssertEqual(n(".blocked"), 1)
        XCTAssertEqual(n("main script, iframe, [onerror]"), 0)
        XCTAssertEqual(js(p, "return document.title") as? String, "")
        XCTAssertFalse((js(p, "return document.body.innerText") as? String ?? "").contains("Hidden"))
        XCTAssertTrue((js(p, "try { eval('1'); return 'ran' } catch { return 'stopped' }") as? String) == "stopped")
        XCTAssertEqual(
            js(p, "return await fetch('https://example.com').then(() => 'sent', () => 'stopped')") as? String, "stopped"
        )
        // Blocks that did not change stay the same elements.
        _ = js(
            p, "document.querySelector('.markdown-alert').mark = 1; document.querySelector('.math.display').mark = 1")
        let u = p.updates
        type(e.textView, "New first line\n\n")
        XCTAssertTrue(spin { p.updates > u })
        XCTAssertEqual(
            js(
                p,
                "return document.querySelector('.markdown-alert').mark + document.querySelector('.math.display').mark")
                as? Int, 2)
        XCTAssertEqual(
            js(p, "return [...document.querySelectorAll('pre')].map(e => e.line)[0]") as? Int, 22, "lines moved along")
        // Links
        XCTAssertEqual(p.file("src/main.rs")?.lastPathComponent, "main.rs")
        XCTAssertEqual(p.file("/src/main.rs#L2")?.lastPathComponent, "main.rs")
        XCTAssertNil(p.file("../../../../etc/hosts"))
        XCTAssertNil(p.file("/etc/hosts"))
        XCTAssertNil(p.file("nothing.md"))
        // Scrolling, both ways
        e.topLine = 40.5
        XCTAssertEqual(e.topLine, 40.5, accuracy: 0.6)
        XCTAssertTrue(spin { (self.js(p, "return scrollY") as? Double ?? 0) > 100 })
        let y = js(p, "return between(positions(), scrollY, 1, 0)") as? Double ?? 0
        XCTAssertEqual(y, 40.5, accuracy: 1.5)
        _ = js(p, "mine = Date.now(); scrollTo(0, 0)")
        XCTAssertTrue(spin { e.topLine < 1 }, "\(e.topLine)")
        _ = js(p, "document.querySelector('a[href=\"src/main.rs\"]').click()")
        XCTAssertTrue(spin { self.w.allPanes.contains { $0.tab?.name == "main.rs" } })
        let s = w.state
        XCTAssertEqual(s.panes.children?.last?.tabs?.first?.preview, true)
    }
    func testMarkdownPreviewInATab() throws {
        open("notes.md")
        w.showPreview(nil)
        XCTAssertEqual(w.activePane.tabs.count, 2)
        XCTAssertEqual(w.activePane.tab?.name, "Preview notes.md")
        w.activePane.select(0)
        w.showPreview(nil)
        XCTAssertEqual(w.activePane.tabs.count, 2)
        let p = w.activePane.preview!
        XCTAssertTrue(spin(10) { p.updates > 0 })
        XCTAssertTrue(w.window!.firstResponder is PreviewWeb)
        w.closeTab(nil)
        XCTAssertEqual(w.activePane.tabs.count, 1)
        w.reopenTab(nil)
        XCTAssertNotNil(w.activePane.preview)
        open("src/main.rs")
        XCTAssertFalse(
            w.validateMenuItem(.init(title: "", action: #selector(ProjectWindow.showPreview(_:)), keyEquivalent: "")))
    }
    func testPreviewPictures() throws {
        guard Self.shots != nil else { throw XCTSkip("no folder given") }
        w.window!.setFrame(.init(x: 100, y: 60, width: 1300, height: 900), display: true)
        let i = NSImage(size: .init(width: 260, height: 90), flipped: false) {
            NSColor.systemTeal.setFill()
            $0.fill()
            return true
        }
        try NSBitmapImageRep(data: i.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(
            to: dir.appending(path: "pic.png"))
        try write("notes.md", Self.sample)
        open("notes.md")
        w.showPreviewAside(nil)
        let p = w.allPanes.last!.preview!
        XCTAssertTrue(spin(20) { p.updates > 0 })
        both("p-top")
        NSApp.appearance = nil
        for (n, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: a)
            _ = js(p, "scrollTo(0, 520)")
            _ = spin(0.8) { false }
            snap(p, "p-low-\(n)")
        }
        NSApp.appearance = nil
    }

    // MARK: Typst
    /// Stands in for tinymist: serves one page, and calls every `#bad` an error.
    static let fakeTinymist = #"""
        #!/usr/bin/python3
        import sys, json, threading, http.server
        if sys.argv[1:] == ["--version"]: print("tinymist\nTypst Version: 0.15.0"); sys.exit()
        log = open(sys.argv[0] + ".log", "a", buffering=1)
        class H(http.server.BaseHTTPRequestHandler):
            def do_GET(s): s.send_response(200); s.send_header("Content-Type", "text/html"); s.end_headers(); s.wfile.write(b"<title>pages</title><p>Pages</p><a href='https://example.com'>x</a>")
            def log_message(*a): pass
        web = http.server.HTTPServer(("127.0.0.1", 0), H); threading.Thread(target=web.serve_forever, daemon=True).start()
        def send(m): b = json.dumps({"jsonrpc": "2.0", **m}).encode(); sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); sys.stdout.buffer.flush()
        def check(u, t): send({"method": "textDocument/publishDiagnostics", "params": {"uri": u, "diagnostics": [{"range": {"start": {"line": n, "character": 0}, "end": {"line": n, "character": 4}}, "severity": 1, "message": "unknown variable: bad"} for n, l in enumerate(t.split("\n")) if "#bad" in l]}})
        while True:
            n = 0
            while (l := sys.stdin.buffer.readline().strip()):
                if l.lower().startswith(b"content-length"): n = int(l.split(b":")[1])
            if not n: break
            m = json.loads(sys.stdin.buffer.read(n)); k = m.get("method"); p = m.get("params", {})
            if k == "initialize": send({"id": m["id"], "result": {"capabilities": {"textDocumentSync": 1}}})
            elif k == "workspace/executeCommand": log.write(json.dumps([p["command"], p["arguments"]]) + "\n"); send({"id": m["id"], "result": {"staticServerPort": web.server_port} if "Start" in p["command"] else None})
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
    func testTypstPreview() throws {
        try program("tinymist", Self.fakeTinymist)
        try write("paper.typ", "= Paper\n")
        try write("one.typ", "= One\n")
        Toolbox.shared.usePath(dir.appending(path: "bin").path + ":/usr/bin:/bin")
        let e = open("one.typ")
        w.showPreviewAside(nil)
        let p = try XCTUnwrap(w.allPanes.last?.preview)
        XCTAssertTrue(p.web.isHidden, "waits for trust")
        w.intelligence!.trust(true)
        defer { State.shared.trust(dir, false) }
        XCTAssertTrue(spin(10) { !p.web.isHidden })
        XCTAssertEqual(js(p, "return document.title") as? String, "pages")
        XCTAssertNil(p.typst.error)
        XCTAssertTrue(disk("bin/tinymist.log").contains("one.typ"))
        type(e.textView, "#bad\n")
        XCTAssertTrue(spin { p.typst.error == "one.typ:1: unknown variable: bad" }, p.typst.error ?? "none")
        XCTAssertFalse(p.web.isHidden, "the last pages stay")
        _ = js(p, "window.keys = ''; document.body.addEventListener('keydown', e => keys += e.metaKey ? e.key : '')")
        let size = Settings.fontSize
        p.fontBigger(nil)
        p.fontSmaller(nil)
        p.web.tryToPerform(#selector(AppDelegate.fontBigger(_:)), with: nil)
        XCTAssertEqual(js(p, "return keys") as? String, "=-=")
        XCTAssertEqual(Settings.fontSize, size)
        w.setTypstMain(dir.appending(path: "paper.typ"))
        XCTAssertTrue(
            spin {
                self.disk("bin/tinymist.log").contains("tinymist.pinMain")
                    && self.disk("bin/tinymist.log").contains("paper.typ")
            }, disk("bin/tinymist.log"))
        XCTAssertEqual(w.typstTarget?.lastPathComponent, "paper.typ")
        w.setTypstMain(nil)
        XCTAssertEqual(w.typstTarget?.lastPathComponent, "one.typ")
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
