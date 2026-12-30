import AppKit
import CodeEditTextView
import PDFKit
import XCTest

@testable import PlutoApp

/// Promises of docs/design.md that no other test covers.
extension AppTests {
    private func views<T: NSView>(_ v: NSView, _: T.Type) -> [T] {
        (v as? T).map { [$0] } ?? v.subviews.flatMap { views($0, T.self) }
    }
    private var tree: NSOutlineView { views(w.window!.contentView!, NSOutlineView.self)[0] }
    private func row(_ name: String) -> Int {
        (0..<tree.numberOfRows).first { (tree.item(atRow: $0) as? Node)?.name == name } ?? -1
    }
    private func cell(_ name: String) -> NSTableCellView? {
        let r = row(name)
        return r < 0 ? nil : tree.view(atColumn: 0, row: r, makeIfNecessary: true) as? NSTableCellView
    }
    private func pick(_ name: String, _ action: String) {
        w.window!.makeFirstResponder(tree)
        tree.selectRowIndexes([row(name)], byExtendingSelection: false)
        _ = w.sidebar!.perform(Selector((action)))
    }
    /// Ends a rename the way Return does.
    private func finishName(_ s: String) {
        let e = w.window!.firstResponder as! NSTextView
        e.string = s
        w.window!.makeFirstResponder(tree)
    }
    private func repository(at d: URL) throws {
        func g(_ a: String...) throws {
            let p = Process()
            p.executableURL = URL(filePath: "/usr/bin/git")
            p.arguments = ["-C", d.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + a
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
        }
        try g("init", "-b", "main")
        try g("add", "-A")
        try g("commit", "-m", "x")
    }

    func testTreeActions() throws {
        XCTAssertTrue(spin { row("notes.md") >= 0 })
        pick("notes.md", "newFile")
        finishName("made.txt")
        XCTAssertEqual(disk("made.txt"), "")
        XCTAssertEqual(w.activePane.tab?.name, "made.txt", "a new file opens")
        XCTAssertTrue(spin { row("made.txt") >= 0 })
        pick("made.txt", "rename")
        let e = w.window!.firstResponder as! NSTextView
        XCTAssertEqual((e.string as NSString).substring(with: e.selectedRange()), "made")
        finishName("moved.rs")
        XCTAssertEqual(w.activePane.tab?.name, "moved.rs", "the tab goes along")
        XCTAssertEqual(w.activePane.tab?.document?.language?.id, "rust")
        XCTAssertEqual(disk("made.txt"), "<missing>")
        pick("notes.md", "duplicate")
        XCTAssertEqual(disk("notes copy.md"), disk("notes.md"))
        pick("notes.md", "duplicate")
        XCTAssertEqual(disk("notes copy 2.md"), disk("notes.md"))
        pick("notes.md", "newFolder")
        finishName("folder")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: "folder").path))
        XCTAssertTrue(spin { row("folder") >= 0 })
        XCTAssertLessThan(row("src"), row("moved.rs"), "folders first")
        XCTAssertLessThan(row("folder"), row("src"))
        // Names that are taken are never overwritten.
        pick("moved.rs", "rename")
        finishName("notes.md")
        XCTAssertEqual(disk("notes.md"), "# Notes\n\n- one\n")
        XCTAssertEqual(disk("moved.rs"), "")
        w.window!.attachedSheet.map { w.window!.endSheet($0) }
        pick("notes.md", "copyPath")
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), dir.appending(path: "notes.md").path)
        open("notes copy.md")
        XCTAssertTrue(spin { row("notes copy.md") >= 0 })
        pick("notes copy.md", "trash")
        XCTAssertEqual(disk("notes copy.md"), "<missing>")
        XCTAssertTrue(spin { w.activePane.tab?.isDeleted ?? false }, "its tab stays, struck through")
    }
    func testFoldersInNames() throws {
        XCTAssertTrue(spin { row("notes.md") >= 0 })
        func make(_ at: String, _ name: String, _ action: String = "newFile") {
            pick(at, action)
            finishName(name)
        }
        func isFolder(_ p: String) -> Bool { dir.appending(path: p).isFolder }
        func refused(_ line: UInt = #line) {
            XCTAssertTrue(spin(2) { w.window!.attachedSheet != nil }, "says why", line: line)
            w.window!.attachedSheet.map { w.window!.endSheet($0) }
        }
        // New folders, and then the same ones again.
        make("notes.md", "a/b/c.rs")
        XCTAssertEqual(disk("a/b/c.rs"), "")
        XCTAssertEqual(disk("untitled"), "<missing>")
        XCTAssertEqual(w.activePane.tab?.url?.path, dir.appending(path: "a/b/c.rs").path)
        XCTAssertGreaterThan(row("c.rs"), row("b"), "it shows in the tree")
        make("notes.md", "a/b/d.rs")
        XCTAssertEqual(disk("a/b/d.rs"), "")
        XCTAssertEqual(w.activePane.tab?.name, "d.rs")
        XCTAssertGreaterThan(row("d.rs"), row("c.rs"))
        // From the folder it was made in, up to the top of the project and no further.
        make("c.rs", "../../src/e.rs")
        XCTAssertEqual(disk("src/e.rs"), "")
        make("notes.md", "../out.rs")
        refused()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appending(path: "../out.rs").path))
        XCTAssertTrue(spin { row("untitled") >= 0 })
        pick("untitled", "trash")
        // Folders are found whatever the case, where the disk doesn't tell it apart either.
        if isFolder("SRC") {
            make("notes.md", "SRC/f.rs")
            XCTAssertEqual(w.activePane.tab?.url?.path, dir.appending(path: "src/f.rs").path)
            XCTAssertGreaterThan(row("f.rs"), row("src"))
        }
        // Folders alone.
        make("notes.md", "one/two", "newFolder")
        XCTAssertTrue(isFolder("one/two"))
        XCTAssertGreaterThan(row("two"), row("one"))
        make("notes.md", "one/three/")
        XCTAssertTrue(isFolder("one/three"))
        XCTAssertEqual(disk("untitled"), "<missing>")
        // Renaming moves, and takes the tab along.
        make("d.rs", "new/g.rs", "rename")
        XCTAssertEqual(disk("a/b/new/g.rs"), "")
        XCTAssertTrue(w.activePane.tabs.contains { $0.url?.path == dir.appending(path: "a/b/new/g.rs").path })
        make("notes.md", "one/", "rename")
        XCTAssertEqual(disk("one/notes.md"), "# Notes\n\n- one\n")
        // A file in the way, a name that is taken, and a folder into itself change nothing.
        make("notes.md", "main.rs/h.rs", "rename")
        XCTAssertEqual(disk("one/main.rs/h.rs"), "# Notes\n\n- one\n", "not a file here")
        make("h.rs", "../../../a/b/c.rs/i.rs", "rename")
        refused()
        make("h.rs", "../../../a/b/c.rs", "rename")
        refused()
        XCTAssertEqual(disk("a/b/c.rs"), "")
        make("a", "a/x/y", "rename")
        refused()
        XCTAssertFalse(isFolder("a/x"))
        XCTAssertEqual(disk("one/main.rs/h.rs"), "# Notes\n\n- one\n")
    }
    func testTreeLooks() throws {
        try write(".gitignore", "out\n.cache\nlogs/\nold\n")
        try write("out", "x")
        for (f, n) in [(".github", "a.yml"), (".cache", "b"), ("logs", "c"), ("half", "out"), ("empty", nil)] {
            try FileManager.default.createDirectory(at: dir.appending(path: f), withIntermediateDirectories: true)
            if let n { try write("\(f)/\(n)", "") }
        }
        try FileManager.default.createSymbolicLink(
            at: dir.appending(path: "old"), withDestinationURL: dir.appending(path: "src"))
        try repository(at: dir)
        try write("notes.md", "changed\n")
        try write("src/new.rs", "")
        try FileManager.default.createSymbolicLink(
            at: dir.appending(path: "link"), withDestinationURL: dir.appending(path: "src"))
        func words(_ n: String) -> [String] { cell(n).map { views($0, NSTextField.self).map(\.stringValue) } ?? [] }
        XCTAssertTrue(
            spin {
                words("notes.md").contains("M") && words("src").contains("•")
                    && cell("out")?.textField?.textColor == .tertiaryLabelColor
            }, "\(words("notes.md")) \(words("src"))")
        XCTAssertEqual(cell("notes.md")?.textField?.textColor, .labelColor)
        func dim(_ n: String) -> Bool? {
            cell(n).map { $0.textField?.textColor == .tertiaryLabelColor && $0.imageView?.alphaValue == 0.5 }
        }
        for n in [".gitignore", ".github", "half", "empty", "src"] {
            XCTAssertEqual(dim(n), false, "\(n) is not ignored")
        }
        for n in ["out", ".cache", "logs", "old"] { XCTAssertTrue(spin { dim(n) == true }, "\(n) is ignored") }
        for n in [".gitignore", ".github", "half", "empty", "src", "link"] {
            XCTAssertEqual(dim(n), false, "\(n) is still not ignored")
        }
        let c = cell("notes.md")!
        let m = views(c, NSTextField.self).last!
        XCTAssertEqual(m.textColor, .systemOrange)
        c.backgroundStyle = .emphasized
        XCTAssertEqual(m.textColor, .white)
        // A link to a folder opens like one, and is not a file to find.
        XCTAssertTrue(spin { row("link") >= 0 })
        let n = tree.item(atRow: row("link")) as! Node
        XCTAssertTrue(n.isFolder)
        XCTAssertEqual(n.kids.map(\.name).sorted(), ["main.rs", "new.rs", "other.rs"])
        XCTAssertEqual(cell("link")?.textField?.textColor, .labelColor)
        XCTAssertTrue(
            spin {
                let f = w.files?.find("", limit: 99).map(\.path) ?? []
                return f.contains("src/new.rs") && !f.contains("link") && !f.contains("out")
            })
        try FileManager.default.createDirectory(at: dir.appending(path: "parser"), withIntermediateDirectories: true)
        try write("parser/mod.rs", "")
        try write("src/mod.rs", "")
        open("parser/mod.rs")
        open("src/mod.rs")
        XCTAssertEqual(TabItem.items(w.activePane.tabs).map(\.folder), ["parser", "src"])
        XCTAssertEqual(w.sidebar?.selected?.lastPathComponent, "mod.rs", "the tree follows")
    }
    func testCommitsRecordedElsewhere() throws {
        let outer = dir!
        let inner = dir.appending(path: "src")
        try repository(at: outer)
        State.shared.trust(inner, false)
        let p = ProjectWindow(root: inner)
        defer { p.window?.close() }
        let e = p.activePane.open(inner.appending(path: "main.rs"), keep: true)!.editor!
        XCTAssertTrue(spin { p.branch == "main" })
        XCTAssertTrue(spin { e.hunks.isEmpty })
        type(e.textView, "x")
        XCTAssertTrue(spin { !e.hunks.isEmpty })
        p.autosaveAll()
        _ = spin(0.6) { false }
        try git("commit", "-qam", "y")
        XCTAssertTrue(spin { e.hunks.isEmpty }, "a commit above the project clears the marks")
        try git("switch", "-qc", "side")
        XCTAssertTrue(spin { p.branch == "side" })
    }
    func testOtherFiles() throws {
        func pdf(_ n: Int) -> Data {
            let d = PDFDocument()
            for i in 0..<n {
                d.insert(
                    PDFPage(
                        image: NSImage(size: .init(width: 100, height: 140), flipped: false) { r in
                            NSColor.red.setFill()
                            r.fill()
                            return true
                        })!, at: i)
            }
            return d.dataRepresentation()!
        }
        func png(_ s: Int) -> Data {
            let r = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: s, pixelsHigh: s, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            return r.representation(using: .png, properties: [:])!
        }
        let a = dir.appending(path: "a.pdf")
        let b = dir.appending(path: "b.png")
        let c = dir.appending(path: "c.bin")
        try pdf(3).write(to: a)
        try png(10).write(to: b)
        try Data([0, 1, 2]).write(to: c)
        let p = w.activePane!
        func other(_ u: URL) -> OtherFileView { p.open(u, keep: true)!.view as! OtherFileView }
        let x = other(a)
        let y = other(b)
        let z = other(c)
        XCTAssertEqual(x.pdf?.document?.pageCount, 3)
        XCTAssertEqual(y.picture?.image?.size.width, 10)
        XCTAssertNotNil(z.hex)
        _ = spin(1.1) { false }
        try pdf(5).write(to: a)
        try png(20).write(to: b)
        try Data([0, 1]).write(to: c)
        XCTAssertTrue(
            spin { x.pdf?.document?.pageCount == 5 && y.picture?.image?.size.width == 20 && z.hex?.place == "2 bytes" })
        XCTAssertTrue(spin { row("b.png") >= 0 })
        pick("b.png", "rename")
        finishName("d.png")
        XCTAssertEqual(p.tabs.map(\.name), ["a.pdf", "d.png", "c.bin"])
        XCTAssertFalse(p.tabs[1].isDeleted)
        try FileManager.default.removeItem(at: c)
        XCTAssertTrue(spin { p.strip.items.last?.deleted ?? false }, "struck through")
    }
    func testScrollingRules() throws {
        let v = try rust((0..<300).map { "let a\($0) = 0;" }.joined(separator: "\n"))
        let m = v.layoutManager!
        func line() -> NSRect { m.rectForOffset(v.selectionManager.textSelections[0].range.location)! }
        w.window!.layoutIfNeeded()
        v.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        for _ in 0..<120 { v.moveDown(nil) }
        XCTAssertGreaterThanOrEqual(v.visibleRect.maxY - line().maxY, line().height * 3 - 1, "three lines stay below")
        for _ in 0..<60 { v.moveUp(nil) }
        XCTAssertGreaterThanOrEqual(line().minY - v.visibleRect.minY, line().height * 3 - 1, "and above")
        v.scroll(.init(x: 0, y: 1e6))
        let clip = v.enclosingScrollView!.contentView
        clip.scroll(
            to: clip.constrainBoundsRect(.init(x: 0, y: 1e6, width: clip.bounds.width, height: clip.bounds.height))
                .origin)
        XCTAssertEqual(
            m.rectForOffset(v.string.utf16.count)!.maxY - clip.bounds.minY, clip.bounds.height / 2, accuracy: 30,
            "the last line stops mid-window")
        XCTAssertFalse(v.wrapLines)
        XCTAssertTrue(open("notes.md").textView.wrapLines)
    }
    func testBareWindow() throws {
        let b = ProjectWindow(root: nil)
        defer { b.window?.close() }
        XCTAssertNil(b.sidebar)
        XCTAssertNil(b.intelligence)
        let e = b.activePane.open(dir.appending(path: "src/main.rs"), keep: true)!.editor!
        XCTAssertEqual(e.document.language?.id, "rust")
        func can(_ s: Selector) -> Bool { b.validateMenuItem(NSMenuItem(title: "", action: s, keyEquivalent: "")) }
        XCTAssertFalse(can(#selector(ProjectWindow.searchProject(_:))))
        XCTAssertFalse(can(#selector(ProjectWindow.toggleSidebar(_:))))
        XCTAssertFalse(can(#selector(ProjectWindow.showProblems(_:))))
        XCTAssertTrue(can(#selector(ProjectWindow.showFind(_:))))
        _ = b.split(b.activePane, .maxXEdge)
        XCTAssertEqual(b.allPanes.count, 2)
    }
    func testLargeFilesArePlain() throws {
        try write("big.rs", String(repeating: "fn a() {}\n", count: 1_010_000))
        let e = open("big.rs")
        XCTAssertNil(e.document.language)
        XCTAssertNil(e.document.tree)
    }
    /// Every shortcut is used once, and everything a menu names exists.
    func testMenus() {
        let old = NSApp.mainMenu
        let help = NSApp.helpMenu
        AppDelegate.shared.buildMenus()
        defer {
            NSApp.mainMenu = old
            NSApp.helpMenu = help
        }
        var seen: [String: String] = [:]
        let takers: [AnyClass] = [
            ProjectWindow.self, AppDelegate.self, CodeTextView.self, NSApplication.self, NSWindow.self, NSText.self,
            NSTextView.self,
        ]
        for i in NSApp.mainMenu!.items.flatMap({ $0.submenu!.items }) where !i.isSeparatorItem && i.action != nil {
            XCTAssertTrue(
                takers.contains { $0.instancesRespond(to: i.action!) }
                    || ["undo:", "redo:"].contains(NSStringFromSelector(i.action!)), "\(i.title) does nothing")
            guard !i.keyEquivalent.isEmpty else { continue }
            let k = "\(i.keyEquivalentModifierMask.rawValue) \(i.keyEquivalent)"
            XCTAssertNil(seen[k], "\(i.title) and \(seen[k] ?? "")")
            seen[k] = i.title
        }
        // The last menu is the one macOS searches all menus from.
        XCTAssertEqual(NSApp.mainMenu!.items.last?.submenu?.title, "Help")
        XCTAssertTrue(NSApp.helpMenu === NSApp.mainMenu!.items.last?.submenu)
        func has(_ t: String, _ k: String, _ f: NSEvent.ModifierFlags) { XCTAssertEqual(seen["\(f.rawValue) \(k)"], t) }
        has("Toggle Sidebar", "b", .command)
        has("Add Next Occurrence", "d", .command)
        let (left, right) = ("\u{F702}", "\u{F703}")
        has("Expand Selection", right, [.control, .command])
        has("Expand Selection", right, [.control, .shift])
        has("Shrink Selection", left, [.control, .command])
        has("Shrink Selection", left, [.control, .shift])
        has("Select Next Sibling", "\u{F701}", [.control, .command])
        has("Select Previous Sibling", "\u{F700}", [.control, .command])
        has("Select All Occurrences", "l", [.command, .shift])
        has("Save Without Formatting", "s", [.command, .option])
        has("Toggle Change", "'", .command)
        has("Show All Changes", "'", [.command, .shift])
        has("Next Change", "\u{F70B}", .command)
        has("Previous Change", "\u{F70B}", [.command, .shift])
        has("Preview", "v", [.command, .shift])
        has("Preview to the Side", "v", [.command, .option])
        has("Export Typst…", "e", [.command, .shift])
        has("Problems", "m", [.command, .shift])
        has("Wrap Lines", "z", .option)
        has("Format File", "i", [.command, .shift])
        has("Code Actions…", ".", .command)
        has("Find and Replace…", "f", [.command, .option])
        has("Last Tab", "9", .command)
    }
    func testTabShortcuts() throws {
        for i in 1...10 {
            try write("t\(i).txt", "")
            open("t\(i).txt")
        }
        func press(_ n: Int) -> String? {
            let i = NSMenuItem()
            i.tag = n
            w.pickTab(i)
            return w.activePane.tab?.name
        }
        XCTAssertEqual(press(1), "t1.txt")
        XCTAssertEqual(press(8), "t8.txt")
        XCTAssertEqual(press(9), "t10.txt")
        w.previousTab(nil)
        XCTAssertEqual(w.activePane.tab?.name, "t9.txt")
        // The empty pane explains itself.
        while !w.activePane.tabs.isEmpty { w.closeTab(nil) }
        XCTAssertTrue(
            views(w.activePane, NSTextField.self).contains { $0.stringValue == "⌘P" && !$0.isHiddenOrHasHiddenAncestor }
        )
        XCTAssertEqual(w.allPanes.count, 1)
        // A temporary tab stays once it is edited, and ⌘T's empty one gives way.
        let e = w.activePane.open(dir.appending(path: "t1.txt"), keep: false)!
        XCTAssertTrue(e.temporary)
        type(e.editor!.textView, "a")
        XCTAssertFalse(e.temporary)
        XCTAssertTrue(w.activePane.strip.items[0].dirty)
        w.newTab(nil)
        XCTAssertEqual(w.activePane.tabs.count, 2)
        w.openFound(dir.appending(path: "t2.txt"), at: nil, split: false)
        XCTAssertEqual(w.activePane.tabs.map(\.name), ["t1.txt", "t2.txt"])
        XCTAssertEqual(disk("t1.txt"), "a\n", "leaving a tab saves")
        w.closeTab(nil)
        w.closeTab(nil)
        w.reopenTab(nil)
        w.reopenTab(nil)
        XCTAssertEqual(Set(w.activePane.tabs.map(\.name)), ["t1.txt", "t2.txt"])
    }
    func testSidebarButton() throws {
        let b = views(w.window!.contentView!, NSButton.self).first {
            $0.toolTip == "Toggle Sidebar" || $0.accessibilityLabel() == "Toggle Sidebar"
        }!
        w.window!.layoutIfNeeded()
        func x() -> CGFloat { b.convert(b.bounds, to: nil).minX }
        XCTAssertEqual(b.frame.width, 36)
        XCTAssertEqual(b.frame.height, 36)
        let open = x()
        XCTAssertEqual(open, w.sidebar!.view.convert(w.sidebar!.view.bounds, to: nil).maxX - 44, accuracy: 12)
        w.toggleSidebar(nil)
        XCTAssertTrue(
            spin {
                w.window!.layoutIfNeeded()
                return abs(x() - Metrics.trafficLightWidth) < 1
            }, "\(x())")
        w.toggleSidebar(nil)
        XCTAssertTrue(spin { abs(x() - open) < 1 })
    }
}
extension AppTests {
    /// Against an index made afresh, after every one of many random edits.
    func testLineIndex() {
        let s = NSMutableString(string: "a\nbb\n\nccc\r\nd")
        var l = LineIndex(s)
        var seed = 7 as UInt64
        func random(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % n
        }
        for k in 0..<3000 {
            let a = random(s.length + 1)
            let n = min(s.length - a, random(k % 9 == 0 ? 12 : 3))
            let r = NSRange(location: a, length: n)
            let t = ["", "x", "\n", "yy\nz\n", "\n\n"][random(5)] as NSString
            l.edit(r, t)
            s.replaceCharacters(in: r, with: t as String)
            let fresh = LineIndex(s)
            guard l.count == fresh.count, l.length == fresh.length,
                (0...l.count).allSatisfy({ l.start($0) == fresh.start($0) }), l.line(at: a) == fresh.line(at: a)
            else {
                XCTFail("edit \(k): \(r) \(t)")
                return
            }
        }
    }
}
extension AppTests {
    /// The shell that runs is the one that Pluto expects, also where the account's own is another.
    func testTerminalRunsTheChosenShell() throws {
        XCTAssertEqual(Ghostty.shell, "zsh")
        let t = try startTerminal()
        run(t, "echo is $0 $ZSH_VERSION")
        XCTAssertTrue(spin { t.read().range(of: #"is -?\S*zsh 5"#, options: .regularExpression) != nil }, t.read())
    }
}
extension AppTests {
    /// The terminal's divider goes away with it, instead of doubling the status bar's line.
    func testTerminalLeavesNoLine() throws {
        open("src/main.rs")
        w.window!.layoutIfNeeded()
        let panes = w.allPanes[0]
        let before = panes.convert(panes.bounds, to: nil)
        func now() -> NSRect {
            w.window!.layoutIfNeeded()
            return panes.convert(panes.bounds, to: nil)
        }
        let t = try startTerminal()
        XCTAssertEqual(now().minY - w.terminal.convert(w.terminal.bounds, to: nil).maxY, 1, accuracy: 0.1)
        let split = w.terminal.superview!
        w.expandTerminal(nil)
        w.window!.layoutIfNeeded()
        XCTAssertEqual(w.terminal.frame.height, split.bounds.height, accuracy: 0.1)
        w.expandTerminal(nil)
        w.toggleTerminal(nil)
        XCTAssertEqual(now(), before)
        w.toggleTerminal(nil)
        XCTAssertTrue(w.terminal.current === t)
        w.toggleTerminal(nil)
        XCTAssertEqual(now(), before)
    }
}
extension AppTests {
    /// A held arrow key moves once for each time the Mac repeats it, and never by itself.
    func testHoldingAnArrowKey() throws {
        let v = try rust("|" + String(repeating: "x", count: 100))
        w.window!.makeFirstResponder(v)
        func at() -> Int { v.selectionManager.textSelections[0].range.location }
        func press(again: Bool) {
            v.keyDown(
                with: NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.window!.windowNumber, context: nil,
                    characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: again, keyCode: 124)!)
        }
        press(again: false)
        XCTAssertEqual(at(), 1)
        _ = spin(NSEvent.keyRepeatDelay + 0.2) { false }
        XCTAssertEqual(at(), 1, "only the Mac repeats it")
        for _ in 0..<5 { press(again: true) }
        XCTAssertEqual(at(), 6)
    }
    /// Lines longer than the pane can be scrolled to, as far as the longest one goes.
    func testScrollingSideways() throws {
        let long = "let long = \"" + String(repeating: "abcdefghi ", count: 60) + "\";"
        let v = try rust("|fn a() {}\n" + long + "\nlet b = 1;\n")
        let m = v.layoutManager!
        let scroll = v.enclosingScrollView!
        let clip = scroll.contentView
        func settle() {
            w.window!.layoutIfNeeded()
            v.layoutSubtreeIfNeeded()
        }
        func farthest() -> CGFloat {
            settle()
            return clip.constrainBoundsRect(
                .init(x: 1e6, y: clip.bounds.minY, width: clip.bounds.width, height: clip.bounds.height)
            ).minX
        }
        func sees(_ o: Int, _ s: String) {
            settle()
            let r = m.rectForOffset(o)!
            XCTAssertTrue(
                r.minX >= clip.bounds.minX && r.minX + 2 <= clip.bounds.maxX, "\(s): \(r.minX) in \(clip.bounds)")
        }
        settle()
        let end = 10 + long.utf16.count
        let edge = m.rectForOffset(end)!.minX
        XCTAssertGreaterThan(edge, clip.bounds.width)
        XCTAssertEqual(farthest() + clip.bounds.width, edge + 20, accuracy: 2, "stops just past the longest line")
        _ = spin(0.05) { false }  // a scroll view takes no wheel before the event loop has run once
        let wheel = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -120, wheel3: 0)!
        scroll.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        XCTAssertTrue(spin(2) { clip.bounds.minX > 50 }, "the wheel scrolls it")
        // The cursor is followed both ways.
        v.selectionManager.setSelectedRange(.init(location: 12, length: 0))
        v.moveToRightEndOfLine(nil)
        sees(end, "end of line")
        XCTAssertGreaterThan(clip.bounds.minX, 0)
        v.moveToBeginningOfLine(nil)
        settle()
        XCTAssertEqual(clip.bounds.minX, 0)
        // Going somewhere scrolls sideways only when it must.
        let e = v.editor!
        e.reveal(.init(location: end - 5, length: 3))
        sees(end - 5, "revealed")
        e.reveal(.init(location: 3, length: 1))
        settle()
        XCTAssertEqual(clip.bounds.minX, 0, "back to the left")
        // Wrapping leaves nothing to scroll, and comes back.
        v.moveToRightEndOfLine(nil)
        v.selectionManager.setSelectedRange(.init(location: end, length: 0))
        v.scrollSelectionToVisible()
        v.toggleWrap(nil)
        XCTAssertEqual(farthest(), 0)
        XCTAssertEqual(clip.bounds.minX, 0)
        v.toggleWrap(nil)
        XCTAssertGreaterThan(farthest(), 100)
        // Without the long line there is nothing to scroll to, and a pasted one is followed.
        v.apply([(.init(location: 10, length: long.utf16.count), "")])
        XCTAssertEqual(farthest(), 0, "the long line is gone")
        XCTAssertEqual(clip.bounds.minX, 0)
        v.selectionManager.setSelectedRange(.init(location: 10, length: 0))
        v.insertText(long, replacementRange: .init(location: NSNotFound, length: 0))
        sees(v.editor!.cursor, "inserted")
        XCTAssertGreaterThan(clip.bounds.minX, 0)
        v._undoManager?.undo()
        XCTAssertEqual(farthest(), 0, "undone")
        // Smaller text needs less room.
        v._undoManager?.redo()
        let wide = farthest()
        let size = Settings.fontSize
        defer { Settings.fontSize = size }
        Settings.fontSize = size - 3
        XCTAssertLessThan(farthest(), wide - 50)
    }
    /// Brackets find each other at once, also around a hundred thousand items.
    func testBracketsAroundManyItems() throws {
        let many = "[" + (0..<100_000).map(String.init).joined(separator: ",") + "]"
        let s = Syntax(Language.named("json")!)!
        s.parse(many as NSString)
        let end = many.utf16.count - 1
        let t = CACurrentMediaTime()
        XCTAssertEqual(s.partner(of: 0), end)
        XCTAssertEqual(s.partner(of: end), 0)
        XCTAssertNil(s.partner(of: 1))
        XCTAssertLessThan(CACurrentMediaTime() - t, 0.1)
        print("DBG brackets", (CACurrentMediaTime() - t) * 1000)
        let r = Syntax(Language.named("rust")!)!
        let code = "fn a(b: [u8; 3]) { (1, (2), [3]); }" as NSString
        r.parse(code)
        for (a, b) in [("(b", ") {"), ("[u8", "])"), ("{", "}"), ("(1", ");"), ("(2", "), [")] {
            let x = code.range(of: a).location
            let y = code.range(of: b).location
            XCTAssertEqual(r.partner(of: x), y, a)
            XCTAssertEqual(r.partner(of: y), x, b)
        }
    }
    /// The breadcrumbs of a large file are found in the background, and follow the cursor and what is typed.
    func testBreadcrumbsOfLargeFiles() throws {
        try write("big.rs", (0..<2000).map { "fn number_\($0)() {\n    let x = 1;\n}\n" }.joined())
        let e = open("big.rs")
        func all(_ v: NSView) -> [String] {
            [(v as? NSTextField)?.stringValue].compactMap { $0 } + v.subviews.flatMap(all)
        }
        func shows(_ s: String) -> Bool { spin { all(w.window!.contentView!).contains(s) } }
        e.reveal(line: 4501, column: 4)
        XCTAssertTrue(shows("number_1500"))
        type(e.textView, "let y = 2; ")
        e.reveal(line: 0, column: 9)
        type(e.textView, "z")
        XCTAssertTrue(shows("numberz_0"))
        XCTAssertTrue(shows("numberz_0"))
    }
    /// Tabs are kept when another changes, and always show what they stand for, in order.
    func testTabsAreKept() throws {
        for n in "abcde" { try write("\(n).txt", "x\n") }
        let p = w.activePane!
        for n in "abcde" { open("\(n).txt") }
        func find(_ v: NSView) -> [NSView] {
            v.accessibilityRole() == .radioButton && v.frame.height == Metrics.tabHeight
                ? [v] : v.subviews.flatMap(find)
        }
        func views() -> [NSView] {
            p.strip.layoutSubtreeIfNeeded()
            return find(p.strip)
        }
        func check(_ names: [String], _ active: Int, line: UInt = #line) {
            let v = views()
            XCTAssertEqual(v.map { $0.accessibilityLabel() }, names.map { $0 + ".txt" }, line: line)
            XCTAssertEqual(v.map(\.toolTip), names.map { $0 + ".txt" }, line: line)
            XCTAssertEqual(
                v.map { $0.accessibilityValue() as? Int }, names.indices.map { $0 == active ? 1 : 0 }, line: line)
            XCTAssertEqual(v.map(\.frame.minX), v.map(\.frame.minX).sorted(), line: line)
            XCTAssertEqual(Set(v.map(\.frame.minX)).count, names.count, line: line)
        }
        check(["a", "b", "c", "d", "e"], 4)
        let before = views()
        p.select(1)
        check(["a", "b", "c", "d", "e"], 1)
        type(p.tabs[1].editor!.textView, "y")
        XCTAssertTrue(p.strip.items[1].dirty)
        XCTAssertEqual(views(), before)
        try p.tabs[1].document!.save()
        p.close(2)
        check(["a", "b", "d", "e"], p.active)
        XCTAssertEqual(views(), [before[0], before[1], before[3], before[4]])
        let last = views()[3]
        XCTAssertTrue(last.accessibilityPerformPress())
        check(["a", "b", "d", "e"], 3)
        p.close(0)
        check(["b", "d", "e"], 2)
        open("c.txt")
        check(["b", "d", "e", "c"], 3)
    }
    /// Whatever happens to a file outside is noticed, though a file that looks untouched isn't read again.
    func testDiskIsCompared() throws {
        let u = dir.appending(path: "a.txt")
        let old = dir.appending(path: "a.bak")
        let fm = FileManager.default
        try write("a.txt", "one é 🙂\r\n")
        let e = open("a.txt")
        let d = e.document
        d.checkDisk()
        d.checkDisk()
        XCTAssertEqual(d.conflict, .none)
        try fm.moveItem(at: u, to: old)
        try write("a.txt", "two\n")
        d.checkDisk()
        XCTAssertEqual(e.textView.string, "two\n")
        d.checkDisk()
        try fm.removeItem(at: u)
        d.checkDisk()
        XCTAssertEqual(d.conflict, .deleted)
        try fm.moveItem(at: old, to: u)
        d.checkDisk()
        XCTAssertEqual(e.textView.string, "one é 🙂\r\n")
        XCTAssertEqual(d.conflict, .none)
        e.textView.moveToBeginningOfDocument(nil)
        type(e.textView, "ü")
        try d.save()
        XCTAssertEqual(disk("a.txt"), "üone é 🙂\r\n")
        let ours = try Data(contentsOf: u)
        d.checkDisk()
        XCTAssertFalse(d.isDirty)
        type(e.textView, "x")
        d.checkDisk()
        XCTAssertEqual(d.conflict, .none)
        try write("a.txt", "three\n")
        d.checkDisk()
        XCTAssertEqual(d.conflict, .changed)
        d.takeDisk()
        XCTAssertEqual(e.textView.string, "three\n")
        try ours.write(to: u)
        d.checkDisk()
        XCTAssertEqual(e.textView.string, "üone é 🙂\r\n", "what was written before is there again")
        try write("b.txt", String(repeating: "é日🙂a\n", count: 5000))
        let b = open("b.txt")
        type(b.textView, "z")
        try b.document.save()
        XCTAssertEqual(disk("b.txt"), b.textView.string)
    }
}
