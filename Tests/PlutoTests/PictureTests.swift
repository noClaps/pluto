import AppKit
import WebKit
import Testing

@testable import PlutoApp

extension AppTests {
    @Test func testPictures() throws {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["PLUTO_SHOTS"], let demo = env["PLUTO_DEMO"] else { try Test.cancel("no folder given") }
        let sel = NSSelectorFromString("engine:willBreakConstraint:dueToMutuallyExclusiveConstraints:")
        if let m = class_getInstanceMethod(NSView.self, sel) {
            let f: @convention(block) (AnyObject, AnyObject, AnyObject, AnyObject) -> Void = { _, _, c, all in
                print("BREAK", c, "\n AMONG", all)
            }
            method_setImplementation(m, imp_implementationWithBlock(f))
        }
        let root = URL(filePath: demo)
        let w = ProjectWindow(root: root)
        defer { w.window?.close() }
        func snap(_ n: String) {
            _ = spin(0.7) { false }
            let p = Process()
            p.executableURL = URL(filePath: "/usr/sbin/screencapture")
            let id = n.hasPrefix("new") ? w.window!.childWindows!.first!.windowNumber : w.window!.windowNumber
            p.arguments = ["-x", "-o", "-l", "\(id)", "\(out)/\(n).png"]
            try? p.run()
            p.waitUntilExit()
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        NSApp.activate()
        let e = w.activePane.open(root.appending(path: "src/search.rs"), keep: true)!.editor!
        e.reveal(line: 30, column: 12)
        let q = w.split(w.activePane, .maxXEdge)
        q.open(root.appending(path: "CONTEXT.md"), keep: false)
        w.focus(w.allPanes[0])
        w.showReplace(nil)
        let low = w.split(q, .minYEdge)
        low.open(root.appending(path: "src/lib.rs"), keep: true)
        low.open(root.appending(path: "Cargo.toml"), keep: true)
        snap("split-light")
        w.focus(w.allPanes[0])
        e.textView.selectionManager.setSelectedRange(.init(location: 200, length: 700))
        e.textView.toggleFold(line: 40)
        snap("select-light")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        while w.allPanes.count > 1 { w.allPanes.last!.close(0) }
        w.searchProject(nil)
        let s = w.activePane.tab!.view as! SearchView
        s.field.stringValue = "status"
        s.search()
        _ = spin { !s.isSearching }
        snap("search-dark")
        w.activePane.select(0)
        w.showFind(nil)
        let g = w.activePane.editor!
        g.reveal(line: g.document.lines.count - 1)
        snap("bottom-dark")
        w.newTab(nil)
        snap("new-tab-dark")
        w.window!.childWindows?.forEach { $0.orderOut(nil) }
        w.activePane.open(root.appending(path: "blob.bin"), keep: true)
        let h = w.activePane.hex!
        h.showFind()
        h.find("pluto")
        _ = spin { !h.matches.isEmpty }
        snap("hex-dark")
        NSApp.appearance = NSAppearance(named: .aqua)
        snap("hex-light")
        w.searchProject(nil)
        let c = w.activePane.tab!.view as! SearchView
        c.field.stringValue = "fn status"
        c.search()
        _ = spin { !c.isSearching }
        c.showReplace(true)
        snap("symbol-light")
        c.field.stringValue = "Some($A)"
        c.search()
        _ = spin { !c.isSearching }
        snap("pattern-light")
        let ed = w.activePane.open(root.appending(path: "src/search.rs"), keep: true)!.editor!
        _ = spin { !ed.hunks.isEmpty }
        ed.textView.apply([(ed.document.lines.content(9, in: ed.document.text), "    let repo = open(root);")])
        _ = spin { ed.hunks.count > 1 }
        if let k = ed.hunks.first(where: { $0.oldCount > 0 }) ?? ed.hunks.first {
            ed.reveal(line: k.start)
            w.showFind(nil)
            ed.changes.toggle([k])
            snap("changes-light")
            ed.changes.closeAll()
        }
        snap("git-light")
        w.split(w.activePane, .maxXEdge).open(root.appending(path: "Cargo.toml"), keep: true)
        w.focus(w.allPanes[0])
        ed.document.undo.undo()
        w.window!.setContentSize(.init(width: 760, height: 500))
        snap("narrow-light")
        NSApp.appearance = nil
    }
    @Test func testIntelligencePictures() throws {
        guard let out = ProcessInfo.processInfo.environment["PLUTO_SHOTS"] else { try Test.cancel("no folder given") }
        func shoot(_ win: NSWindow?, _ n: String) {
            guard let win else {
                print("DBG no window", n)
                return
            }
            let p = Process()
            p.executableURL = URL(filePath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", "\(win.windowNumber)", "\(out)/\(n).png"]
            try? p.run()
            p.waitUntilExit()
        }
        /// The window, then each panel over it.
        func snap(_ n: String) {
            _ = spin(0.7) { false }
            shoot(w.window, n)
            for (k, c) in (w.window!.childWindows ?? []).filter(\.isVisible).enumerated() { shoot(c, "\(n)-\(k)") }
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        NSApp.activate()
        try write("Cargo.toml", "[package]\nname = \"t\"\nversion = \"0.1.0\"\nedition = \"2021\"\n")
        try write("page.py", "import os\n\n\ndef area(width, height):\n    return width * height\n")
        try write(
            "src/main.rs",
            "use std::collections::HashMap;\n\n/// A point on a **grid**.\n///\n/// # Example\n/// ```\n/// let p = Point { x: 1, y: 2 };\n/// ```\nstruct Point {\n    x: i32,\n    y: i32,\n}\n\nimpl Point {\n    /// Its distance from `other`, counted in steps.\n    fn distance(&self, other: &Point) -> i32 {\n        (self.x - other.x).abs() + (self.y - other.y).abs()\n    }\n}\n\nfn main() {\n    let start = Point { x: 1, y: 2 };\n    let end = Point { x: 4, y: 6 };\n    let unused = HashMap::<String, i32>::new();\n    let steps: i32 = \"none\";\n    println!(\"{}\", start.distance(&end));\n}\n"
        )
        let e = open("src/main.rs")
        let d = e.document
        let i = try serve("rust-analyzer")
        let v = e.textView
        func at(_ s: String, _ n: Int = 0) -> Int { d.text.range(of: s).location + n }
        #expect(spin(60) { i.counts.errors > 0 && !d.tokens.isEmpty })
        w.window!.makeFirstResponder(v)
        e.reveal(.init(location: at("steps: i32", 2), length: 0))
        snap("i-problems-light")
        let q = v.layoutManager.rectForOffset(at("distance(&end)", 2))!
        e.assist.pointer(at: .init(x: q.midX, y: q.midY))
        #expect(spin(10) { e.assist.hovered.contains("steps") })
        snap("i-hover-light")
        e.reveal(.init(location: at("    println!"), length: 0))
        type(v, "    let far = start.")
        #expect(spin(10) { e.assist.completion.isOpen })
        type(v, "d")
        #expect(spin(10) { e.assist.completion.shown.contains { $0.label.hasPrefix("distance") } })
        _ = spin(10) { e.assist.completion.documentation.contains("steps") }
        snap("i-complete-light")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        type(v, "i")
        snap("i-complete-dark")
        v.doCommand(by: tab)
        _ = spin(3) { !e.assist.signatureShown.isEmpty }
        snap("i-signature-dark")
        type(v, "&end")
        v.doCommand(by: tab)
        type(v, ";\n")
        Settings.inlayHints = true
        i.hint(d)
        _ = spin(2) { false }
        e.reveal(.init(location: at("steps: i32", 2), length: 0))
        snap("i-hints-dark")
        w.showProblems(nil)
        _ = spin(5) { false }
        snap("i-list-dark")
        Settings.inlayHints = false
        i.hint(d)
        NSApp.appearance = NSAppearance(named: .aqua)
        w.activePane.select(0)
        e.reveal(.init(location: at("distance(&end)", 2), length: 0))
        w.rename(nil)
        snap("i-rename-light")
        w.window!.makeFirstResponder(v)
        w.findReferences(nil)
        _ = spin(2) { false }
        snap("i-references-light")
        try write("m.md", "# Notes\n\nThe area is $\\frac{1}{2} b h$ in general.\n")
        let m = open("m.md")
        m.reveal(.init(location: m.document.text.range(of: "b h").location, length: 0))
        w.window!.makeFirstResponder(m.textView)
        type(m.textView, "\\pi ")
        _ = spin(10) { MathPreview.shared.isShown }
        snap("i-math-light")
        open("page.py")
        snap("i-offer-light")
        let x = ProjectWindow(root: dir.appending(path: "src"))
        _ = spin(1) { false }
        shoot(x.window, "i-trust")
        shoot(x.window!.attachedSheet, "i-trust-sheet")
        if let s = x.window!.attachedSheet { x.window!.endSheet(s, returnCode: .alertSecondButtonReturn) }
        x.window!.close()
        NSApp.appearance = nil
    }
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
            if let t = x as? TerminalView,
                let i = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(f.width * 2), pixelsHigh: Int(f.height * 2),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            {
                t.suspendsRenderingWhenNotVisible = false
                NSGraphicsContext.saveGraphicsState()
                _ = spin(0.3) { false }
                t.displayIfNeeded()
                NSGraphicsContext.restoreGraphicsState()
                i.size = f.size
                let c = NSGraphicsContext(bitmapImageRep: i)!
                if t.layer!.isGeometryFlipped {
                    c.cgContext.translateBy(x: 0, y: f.height)
                    c.cgContext.scaleBy(x: 1, y: -1)
                }
                t.layer!.render(in: c.cgContext)
                NSColor(cgColor: t.layer!.backgroundColor!)!.setFill()  // it clears what is under it as it draws
                f.fill()
                i.draw(
                    in: f, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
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
}
