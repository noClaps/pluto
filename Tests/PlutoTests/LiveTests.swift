import AppKit
import PDFKit
import SwaTex
import SwaTexRender
import XCTest

@testable import CodeEditTextView
@testable import PlutoApp

extension AppTests {
    static let lively = """
        # Notes on *Pluto*

        Some **bold**, *slanted*, ~~gone~~ and `code` text with a [link](src/main.rs) and \\* a star.
        Energy is $E = mc^2$ here, but $5 and $6 is money. A tall one: $\\frac{\\sum_{i=0}^n x_i}{\\sqrt{2}}$ in a line.

        $$
        \\int_0^1 x^2 \\, dx = \\frac{1}{3}
        $$

        ## Pictures

        ![A *teal* box with $x^2$](pic.png)

        An icon ![](pic.png) between words.

        | a | b |
        |---|---|
        | **x** | `y` |

        ```rust
        fn main() { let x = "**no**"; }
        ```

        Underlined
        ----------

        > A quote with **bold** text

        - [ ] a task
        - [x] done

        """
    func picture(_ n: String, _ w: CGFloat = 260, _ h: CGFloat = 90) throws {
        let i = NSImage(size: .init(width: w, height: h), flipped: false) {
            NSColor.systemTeal.setFill()
            $0.fill()
            return true
        }
        try NSBitmapImageRep(data: i.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(
            to: dir.appending(path: n))
    }
    func marks(_ e: EditorView) -> [(range: NSRange, mark: LiveMark)] {
        e.textView.layoutManager.attachments.getAttachmentsStartingIn(
            .init(location: 0, length: e.document.storage.length)
        ).compactMap { a in (a.attachment as? LiveMark).map { (a.range, $0) } }
    }
    func hidden(_ e: EditorView) -> [String] {
        marks(e).filter { $0.mark.key == "hidden" }.map { e.document.text.substring(with: $0.range) }
    }
    func drawn(_ e: EditorView) -> [String] {
        marks(e).filter { $0.mark.key != "hidden" && !($0.mark is LiveTable) && !($0.mark is LiveBullet) }.map {
            e.document.text.substring(with: $0.range)
        }
    }
    func put(_ e: EditorView, _ s: String, _ by: Int = 0) {
        e.textView.selectionManager.setSelectedRange(
            .init(location: e.document.text.range(of: s).location + by, length: 0))
    }
    func fontAt(_ e: EditorView, _ s: String) -> NSFont {
        e.document.storage.attribute(.font, at: e.document.text.range(of: s).location, effectiveRange: nil) as! NSFont
    }

    /// Prose is sans serif, and what depends on columns is not, also right after typing and when the language changes.
    func testLiveMarkdownFonts() throws {
        try write(
            "f.md",
            "# Head `span`\n\nprose with `code` and $x^2$ in it שלום 🙂\n\n    indented\n\n```rust\nfn fenced() {}\n```\n\n| cell | b |\n| --- | --- |\n| 1 | 2 |\n\nlast line\n"
        )
        let e = open("f.md")
        let v = e.textView
        let s = e.document.storage
        put(e, "last")
        func mono(_ t: String) -> Bool {
            (s.attribute(.askedFont, at: e.document.text.range(of: t).location, effectiveRange: nil) as! NSFont)
                .isFixedPitch
        }
        XCTAssertTrue(spin { mono("code") })
        for t in ["span", "x^2", "indented", "fenced", "cell", "| 1"] { XCTAssertTrue(mono(t), t) }
        for t in ["Head", "prose", "in it", "last", "שלום"] { XCTAssertFalse(mono(t), t) }
        XCTAssertEqual(fontAt(e, "prose").familyName, NSFont.systemFont(ofSize: 13).familyName)
        XCTAssertEqual(fontAt(e, "span").pointSize, (Settings.fontSize * 1.6).rounded())
        type(v, "typed ")
        XCTAssertFalse(mono("typed"))
        put(e, "fenced")
        type(v, "inside")
        XCTAssertTrue(mono("inside"))
        put(e, "last")
        type(v, "`new` ")
        XCTAssertTrue(spin { mono("new") })
        XCTAssertFalse(mono("last"))
        shoot(w.window, "live-fonts")
        e.document.isLive = false
        XCTAssertTrue(mono("prose"))
        XCTAssertTrue(mono("last"))
        e.document.isLive = true
        XCTAssertFalse(mono("prose"))
        XCTAssertTrue(mono("code"))
        e.document.language = Language.named("json")
        XCTAssertTrue(mono("prose"))
        XCTAssertTrue(hidden(e).isEmpty)
        e.document.language = Language.named("markdown")
        XCTAssertTrue(spin { !mono("prose") && mono("code") })
    }
    /// Italic and bold where Markdown means them, also where its grammar does not see them.
    func testEmphasis() throws {
        // Each with what is hidden of it, and what is italic (i), bold (b) or both (x).
        let all: [(String, String)] = [
            ("_Updated: 2023-01-31_", " iiiiiiiiiiiiiiiiiii "), ("__2023__", "  bbbb  "), ("*2023* _2_", " iiii   i "),
            ("“_one_”", "  iii  "), ("—_one_—", "  iii  "), ("_one_’s", " iii   "), ("**“a”**b", "--------"),
            ("a_b_c 1_2_3", "-----------"), ("***a***", "   x   "), ("**a *b***", "  bbx   "), ("*a **b***", " iix   "),
            ("_a `b_` c_", " iiiiiiii "), ("[_a](b) c_", ""), ("_a\\_b_", " iiii "), ("x * a * b", ""),
        ]
        try write("e.md", "top\n\n" + all.map(\.0).joined(separator: "\n\n") + "\n\n> _a\n> 1_\n\nend\n")
        let e = open("e.md")
        XCTAssertTrue(spin { self.fontAt(e, "Updated").fontDescriptor.symbolicTraits.contains(.italic) })
        for (s, looks) in all where looks.count == s.utf16.count {
            let r = e.document.text.range(of: "\n\n" + s + "\n\n")
            for (i, l) in looks.enumerated() where l != " " {
                let f = e.document.storage.attribute(.font, at: r.location + 2 + i, effectiveRange: nil) as! NSFont
                let t = f.fontDescriptor.symbolicTraits
                XCTAssertEqual(t.contains(.italic), l == "i" || l == "x", "\(s) at \(i)")
                XCTAssertEqual(t.contains(.bold), l == "b" || l == "x", "\(s) at \(i)")
            }
        }
        for s in ["a](b)", "* a *", "a_b_c"] {
            XCTAssertFalse(fontAt(e, s).fontDescriptor.symbolicTraits.contains(.italic), s)
        }
        let quote = e.document.text.range(of: "> 1_").location + 2
        XCTAssertTrue(
            (e.document.storage.attribute(.font, at: quote, effectiveRange: nil) as! NSFont).fontDescriptor
                .symbolicTraits.contains(.italic), "over two lines of a quote")
        // The marks are hidden, and dimmed where they show.
        let r = e.document.text.range(of: "31_")
        XCTAssertTrue(marks(e).contains { $0.mark.key == "hidden" && $0.range == .init(location: r.upperBound - 1, length: 1) })
        let c = try XCTUnwrap(e.document.colours(in: r))
        XCTAssertEqual(c.map(\.0), [.init(location: r.upperBound - 1, length: 1)])
        // While typing.
        put(e, "end")
        type(e.textView, "_in 2023_ ")
        XCTAssertTrue(spin { self.fontAt(e, "in 2023").fontDescriptor.symbolicTraits.contains(.italic) })
    }
    func testLiveMarkdown() throws {
        try picture("pic.png")
        try write("notes.md", Self.lively)
        let e = open("notes.md")
        let v = e.textView
        put(e, "Some")
        XCTAssertTrue(spin(20) { self.drawn(e).count == 5 }, "\(drawn(e))")
        XCTAssertEqual(drawn(e).map { String($0.prefix(6)) }, ["$E = m", "$\\frac", "$$\n\\in", "![A *t", "![](pi"])
        // The cursor is at the start of the paragraph, which touches nothing in it.
        XCTAssertEqual(hidden(e).prefix(4), ["# ", "*", "*", "**"])
        XCTAssertTrue(hidden(e).contains("](src/main.rs)"))
        XCTAssertTrue(hidden(e).contains("\\"))
        XCTAssertEqual(hidden(e).filter { $0 == "**" }.count, 4, "not in the table or the code")
        XCTAssertEqual(fontAt(e, "Notes").pointSize, (Settings.fontSize * 1.6).rounded())
        XCTAssertEqual(fontAt(e, "Underlined").pointSize, (Settings.fontSize * 1.4).rounded())
        XCTAssertTrue(fontAt(e, "bold").fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(fontAt(e, "slanted").fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertFalse(fontAt(e, "Some").fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertEqual(e.document.storage.string, Self.lively)
        XCTAssertFalse(e.document.isDirty)
        // What the cursor touches shows its source.
        put(e, "bold", 2)
        XCTAssertEqual(hidden(e).filter { $0 == "**" }.count, 2)
        put(e, "slanted", 1)
        XCTAssertEqual(hidden(e).filter { $0 == "**" }.count, 4)
        put(e, "Notes", 2)
        XCTAssertFalse(hidden(e).contains("# "))
        put(e, "mc^2")
        XCTAssertTrue(hidden(e).contains("# "))
        XCTAssertEqual(drawn(e).count, 4)
        put(e, "\\int", 2)
        XCTAssertEqual(drawn(e).count, 4)
        XCTAssertFalse(drawn(e).contains { $0.hasPrefix("$$") })
        XCTAssertEqual(hidden(e).filter { $0 == "\\" }.count, 1, "nothing in the formula")
        put(e, "teal", 1)
        XCTAssertFalse(drawn(e).contains { $0.hasPrefix("![A") })
        XCTAssertEqual(drawn(e).count, 4)
        // Lines grow for what they hold.
        put(e, "Some")
        XCTAssertEqual(drawn(e).count, 5)
        func height(_ s: String) -> CGFloat {
            v.layoutManager.textLineForOffset(e.document.text.range(of: s).location)!.height
        }
        XCTAssertGreaterThan(height("![A"), 115)
        XCTAssertGreaterThan(height("Notes"), 25)
        XCTAssertGreaterThan(height("An icon"), 90)
        XCTAssertEqual(height("Some"), 20, accuracy: 0.6)
        // Typing, and taking it back.
        put(e, " text with")
        type(v, " and **new**")
        XCTAssertTrue(fontAt(e, "new").fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertEqual(hidden(e).filter { $0 == "**" }.count, 4, "the cursor still touches it")
        put(e, "Some")
        XCTAssertEqual(hidden(e).filter { $0 == "**" }.count, 6)
        v.undoManager?.undo()
        while v.undoManager?.canUndo ?? false { v.undoManager?.undo() }
        XCTAssertEqual(e.document.storage.string, Self.lively)
        put(e, "Some")
        XCTAssertEqual(hidden(e).filter { $0 == "**" }.count, 4)
        XCTAssertEqual(drawn(e).count, 5)
        // Copying takes the source.
        v.selectAll(nil)
        v.copy(v)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), Self.lively)
        // Links
        XCTAssertEqual(e.live.link(at: e.document.text.range(of: "link").location)?.to, "src/main.rs")
        XCTAssertNil(e.live.link(at: 0))
    }
    func testLiveMarkdownKeys() throws {
        try write("a.md", "one **two** three\n\nnext\n")
        let e = open("a.md")
        let v = e.textView
        put(e, "next")
        XCTAssertEqual(hidden(e), ["**", "**"])
        // Moving through hidden characters never skips over what they hold.
        v.selectionManager.setSelectedRange(.init(location: 3, length: 0))
        var seen: [Int] = []
        for _ in 0..<11 {
            v.moveRight(nil)
            seen.append(v.selectedRange().location)
        }
        XCTAssertEqual(seen, Array(4...14))
        for _ in 0..<11 { v.moveLeft(nil) }
        XCTAssertEqual(v.selectedRange().location, 3)
        // Deleting backwards from behind takes one character.
        v.selectionManager.setSelectedRange(.init(location: 11, length: 0))
        v.deleteBackward(nil)
        XCTAssertEqual(e.document.storage.string, "one **two* three\n\nnext\n")
        v.undoManager?.undo()
        XCTAssertEqual(e.document.storage.string, "one **two** three\n\nnext\n")
        put(e, "next")
        XCTAssertEqual(hidden(e), ["**", "**"])
        // Folding still works next to it.
        try write("b.md", "# One\n\n**a**\n\nb\n\n# Two\n\nc\n")
        let f = open("b.md")
        put(f, "c\n")
        f.textView.toggleFold(line: 0)
        XCTAssertTrue(f.textView.isFolded(0))
        f.textView.toggleFold(line: 0)
        XCTAssertFalse(f.textView.isFolded(0))
        put(f, "b\n")
        put(f, "c\n")
        XCTAssertEqual(hidden(f), ["# ", "**", "**", "# "])
    }
    func testLiveMarkdownIsOptional() throws {
        try write("a.md", "# One\n\ntext **b** ~~c~~\n")
        let e = open("a.md")
        put(e, "text")
        XCTAssertEqual(hidden(e).count, 5)
        let m = NSMenuItem(title: "", action: #selector(ProjectWindow.toggleLive(_:)), keyEquivalent: "")
        XCTAssertTrue(w.validateMenuItem(m))
        XCTAssertEqual(m.state, .on)
        let two = w.split(w.activePane, .maxXEdge).open(dir.appending(path: "a.md"), keep: true)!.editor!
        XCTAssertTrue(two !== e)
        XCTAssertTrue(spin { self.hidden(two).count >= 4 }, "\(hidden(two))")
        put(two, "b**")
        XCTAssertEqual(hidden(e).count, 5, "each side has its own cursor")
        XCTAssertEqual(hidden(two).count, 3)
        w.toggleLive(nil)
        XCTAssertEqual(marks(e).count + marks(two).count, 0)
        XCTAssertEqual(fontAt(e, "One").pointSize, 14)
        XCTAssertNil(
            e.document.storage.attribute(
                .strikethroughStyle, at: e.document.text.range(of: "c~~").location, effectiveRange: nil))
        _ = w.validateMenuItem(m)
        XCTAssertEqual(m.state, .off)
        XCTAssertEqual(w.state.panes.children?.first?.tabs?.first?.source, true)
        w.toggleLive(nil)
        XCTAssertEqual(hidden(two).count, 3)
        XCTAssertEqual(fontAt(e, "One").pointSize, 22)
        Settings.fontSize = 15
        XCTAssertEqual(fontAt(e, "One").pointSize, (15 * 1.6).rounded())
        Settings.fontSize = 14
        open("src/main.rs")
        XCTAssertFalse(w.validateMenuItem(m))
    }
    func testLiveMarkdownRemote() throws {
        try write("a.md", "text\n\n![x](https://example.invalid/a.png)\n\n![y](../../../none.png)\n")
        let e = open("a.md")
        _ = spin(0.5) { false }
        XCTAssertEqual(drawn(e), [])
        XCTAssertFalse(w.intelligence?.trusted ?? false)
    }
    func testLiveMarkdownPictures() throws {
        guard Self.shots != nil else { throw XCTSkip("no folder given") }
        w.window!.setFrame(.init(x: 100, y: 40, width: 1000, height: 940), display: true)
        try picture("pic.png")
        try write("notes.md", Self.lively)
        let e = open("notes.md")
        put(e, "Some")
        XCTAssertTrue(spin(20) { self.drawn(e).count == 5 })
        for (n, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: a)
            _ = spin(1.5) { false }
            XCTAssertEqual(drawn(e).count, 5)
            shoot(w.window!, "live-\(n)")
        }
        NSApp.appearance = nil
        put(e, "\\int", 2)
        shoot(w.window!, "live-source")
        e.textView.selectAll(nil)
        shoot(w.window!, "live-selected")
    }
    func testLiveMarkdownSpeed() throws {
        let part =
            "## Part\n\nSome **bold** and *slanted* text with `code` and a [link](a.md), and more words to fill the line.\n\n- item **one**\n- item two\n\n"
        try write("big.md", String(repeating: part, count: 500))
        let t0 = Date()
        let e = open("big.md")
        let opened = Date().timeIntervalSince(t0) * 1000
        put(e, "Some", 4)
        var all: [Double] = []
        for c in "hello there friend " {
            let t = Date()
            type(e.textView, String(c))
            e.textView.layoutSubtreeIfNeeded()
            all.append(Date().timeIntervalSince(t) * 1000)
        }
        var moves: [Double] = []
        for _ in 0..<20 {
            let t = Date()
            e.textView.moveDown(nil)
            moves.append(Date().timeIntervalSince(t) * 1000)
        }
        print(
            "DBG open \(Int(opened)) ms, typing \(all.sorted()[all.count / 2]) max \(all.max()!), moving \(moves.sorted()[10]) max \(moves.max()!), marks \(marks(e).count), length \(e.document.storage.length)"
        )
    }
}

extension AppTests {
    func testBranches() throws {
        XCTAssertEqual(
            Branch.parse(
                "refs/heads/main\t*\t\nrefs/heads/a/b\t \t\nrefs/remotes/origin/HEAD\t \trefs/remotes/origin/main\nrefs/remotes/origin/main\t \t\nrefs/remotes/origin/x/y\t \t\n"
            ), [.init(name: "main", current: true), .init(name: "a/b"), .init(name: "x/y", remote: "origin")])
        Toolbox.shared.usePath("/usr/bin:/bin")
        let hook = dir.appending(path: "ran")
        try write("a.txt", "one\n")
        try git("init", "-q", "-b", "main")
        try git("add", ".")
        try git("commit", "-qm", "x")
        try git("branch", "other")
        try git("update-ref", "refs/remotes/origin/far", "HEAD")
        try git("remote", "add", "origin", dir.path)
        try write(".git/hooks/post-checkout", "#!/bin/sh\ntouch '\(hook.path)'\n")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: dir.appending(path: ".git/hooks/post-checkout").path)
        w.refreshGit()
        XCTAssertTrue(spin { self.w.branch == "main" })
        func list() -> [Branch] {
            var out: [Branch]?
            w.listBranches { out = $0 }
            _ = spin { out != nil }
            return out ?? []
        }
        XCTAssertEqual(Set(list().map(\.name)), ["main", "other", "far"])
        let m = w.branchMenu(list())
        XCTAssertEqual(m.items.first { $0.state == .on }?.title, "main")
        XCTAssertEqual(m.items.last?.title, "New Branch…")
        XCTAssertTrue(m.items.contains { $0.title == "origin/far" })
        var done = false
        w.createBranch("new/one") { done = true }
        XCTAssertTrue(spin { done && self.w.branch == "new/one" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: hook.path), "hooks wait for trust")
        try write("a.txt", "two\n")
        try git("commit", "-qam", "y")
        let e = open("a.txt")
        XCTAssertEqual(e.document.storage.string, "two\n")
        done = false
        w.switchTo(.init(name: "other")) { done = true }
        XCTAssertTrue(spin { done && self.w.branch == "other" })
        XCTAssertTrue(spin { e.document.storage.string == "one\n" }, "open files follow")
        // Changes that would be lost stop the switch, and stay.
        try write("a.txt", "mine\n")
        done = false
        w.switchTo(.init(name: "new/one")) { done = true }
        XCTAssertTrue(spin { done && self.w.window!.attachedSheet != nil })
        XCTAssertEqual(try String(contentsOf: dir.appending(path: "a.txt"), encoding: .utf8), "mine\n")
        XCTAssertEqual(list().first { $0.current }?.name, "other")
        shoot(w.window!, "branch-refused")
        shoot(w.window!.attachedSheet, "branch-sheet")
        w.window!.endSheet(w.window!.attachedSheet!)
        try write("a.txt", "one\n")
        done = false
        w.switchTo(.init(name: "far", remote: "origin")) { done = true }
        XCTAssertTrue(spin { done && self.w.branch == "far" })
    }
    func testFileIcons() throws {
        guard let o = Self.shots else { throw XCTSkip("no folder given") }
        for (n, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSAppearance(named: a)!.performAsCurrentDrawingAppearance {
                for (f, k) in [
                    ("a.swift", "swift"), ("a.py", "py"), ("a.css", "css"), ("a.ts", "ts"), ("Dockerfile", "docker"),
                    (".gitignore", "git"), ("vite.config.ts", "vite"), ("a.toml", "toml"),
                ] {
                    let i = FileIcon.image(f)
                    let r = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128, bitsPerSample: 8, samplesPerPixel: 4,
                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
                    NSColor.windowBackgroundColor.setFill()
                    NSRect(x: 0, y: 0, width: 128, height: 128).fill()
                    i.draw(in: .init(x: 0, y: 0, width: 128, height: 128))
                    NSGraphicsContext.restoreGraphicsState()
                    try? r.representation(using: .png, properties: [:])?.write(
                        to: URL(filePath: "\(o)/icon-\(k)-\(n).png"))
                }
            }
        }
    }
    /// Against the real program, when PLUTO_TINYMIST names one.
    func testRealTypstPreview() throws {
        guard let real = ProcessInfo.processInfo.environment["PLUTO_TINYMIST"] else {
            throw XCTSkip("no tinymist given")
        }
        try write("one.typ", "= One\nSome text and $x^2$.\n#pagebreak()\n= Two\n")
        Toolbox.shared.usePath((real as NSString).deletingLastPathComponent + ":/usr/bin:/bin")
        w.window!.setFrame(.init(x: 100, y: 60, width: 1300, height: 900), display: true)
        let e = open("one.typ")
        w.showPreviewAside(nil)
        let p = try XCTUnwrap(w.allPanes.last?.preview as? TypstPreview)
        w.intelligence!.trust(true)
        defer { State.shared.trust(dir, false) }
        func text() -> String { p.pdf.document?.string ?? "" }
        XCTAssertTrue(spin(20) { p.pdf.document?.pageCount == 2 }, "\(p.error ?? p.message ?? "")")
        XCTAssertTrue(text().contains("Some text"), text())
        XCTAssertEqual(p.pdf.scaleFactor, p.pdf.scaleFactorForSizeToFit, accuracy: 0.01, "fits the width")
        var times: [Double] = []
        for k in 0..<6 {
            let t = Date()
            type(e.textView, "Typed\(k) ")
            XCTAssertTrue(spin(5) { text().contains("Typed\(k)") }, text())
            times.append(Date().timeIntervalSince(t) * 1000)
        }
        print("DBG typed to shown", times.map { Int($0) })
        type(e.textView, "\n\n#bad\n")
        XCTAssertTrue(spin(8) { p.error != nil })
        XCTAssertEqual(p.error, "one.typ:3: unknown variable: bad")
        XCTAssertTrue(text().contains("Typed5"), "the last good pages stay")
    }
    /// Against the real program, when PLUTO_TYPST names one.
    /// What waits for a program holds a dialog, so only the main thread may be the last to let go of it.
    func testTypstLetsGoOnTheMainThread() {
        final class Held {
            nonisolated(unsafe) static var away = 0, gone = 0
            deinit {
                if !Thread.isMainThread { Self.away += 1 }
                Self.gone += 1
            }
        }
        for _ in 1...150 {
            let held = Held()
            TypstExport.run("/usr/bin/true", [], in: URL(filePath: "/")) { _, _ in _ = held }
        }
        XCTAssertTrue(spin(10) { Held.gone == 150 })
        XCTAssertEqual(Held.away, 0)
    }
    func testRealTypstExport() throws {
        guard let real = ProcessInfo.processInfo.environment["PLUTO_TYPST"] else { throw XCTSkip("no typst given") }
        typealias X = TypstExport
        try FileManager.default.createDirectory(at: dir.appending(path: "chapters"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appending(path: "out put"), withIntermediateDirectories: true)
        try write("shared.typ", "#let hi = [Hello]\n")
        try write(
            "chapters/paper.typ",
            "#import \"/shared.typ\": hi\n#set document(title: \"Paper\")\n#set page(width: 100pt, height: 50pt, margin: 5pt)\n"
                + (1...12).map { "#hi \($0)" }.joined(separator: "\n#pagebreak()\n"))
        let m = dir.appending(path: "chapters/paper.typ")
        func export(_ n: String, _ o: X.Options, _ file: URL? = nil) -> (Int32, String) {
            var got: (Int32, String)?
            X.run(real, X.arguments(file ?? m, to: dir.appending(path: n), root: dir, o), in: dir) { got = ($0, $1) }
            _ = spin(20) { got != nil }
            return got ?? (-9, "no answer")
        }
        func pages(_ n: String) -> Int { PDFDocument(url: dir.appending(path: n))?.pageCount ?? -1 }
        var r = export("out put/all.pdf", .init())
        XCTAssertEqual(r.0, 0, r.1)
        XCTAssertEqual(pages("out put/all.pdf"), 12)
        r = export("some.pdf", .init(pages: "1-3, 5, 11-"))
        XCTAssertEqual(r.0, 0, r.1)
        XCTAssertEqual(pages("some.pdf"), 6)
        for k in 1...4 {
            r = export("k\(k).png", .init(format: .png, pages: "2", scale: Double(k)))
            XCTAssertEqual(r.0, 0, r.1)
            let all = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("k\(k)-") }
            XCTAssertEqual(all.count, 1)
            let i = NSBitmapImageRep(data: try Data(contentsOf: dir.appending(path: all.first ?? "x")))
            XCTAssertEqual(i?.pixelsWide, 100 * k)
            print("DBG", all)
        }
        r = export("vec.svg", .init(format: .svg))
        XCTAssertEqual(r.0, 0, r.1)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("vec-") }.count, 12)
        // Every standard its help lists.
        var help = ""
        X.run(real, ["compile", "--help"], in: dir) { help = $1 }
        XCTAssertTrue(spin { !help.isEmpty })
        let all = X.values(String(help[help.range(of: "--pdf-standard")!.upperBound...]))
        XCTAssertEqual(all.count, 17, "\(all)")
        for a in all {
            r = export("s.pdf", .init(standard: a))
            print("DBG", a, X.title(a), r.0, r.1.prefix(160).replacingOccurrences(of: "\n", with: " "))
        }
        try write("bad.typ", "= A\n#nope\n")
        r = export("bad.pdf", .init(), dir.appending(path: "bad.typ"))
        XCTAssertNotEqual(r.0, 0)
        print("DBG", r.1.debugDescription)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appending(path: "bad.pdf").path))
        XCTAssertEqual(X.version(in: "typst 0.15.1 (9dfd3a08)"), "0.15.1")
    }
    func testRealTypstDialog() throws {
        guard let t = ProcessInfo.processInfo.environment["PLUTO_TYPST"],
            let m = ProcessInfo.processInfo.environment["PLUTO_TINYMIST"]
        else { throw XCTSkip("no typst given") }
        try write("paper.typ", "= Paper\n")
        Toolbox.shared.usePath(
            [t, m].map { ($0 as NSString).deletingLastPathComponent }.joined(separator: ":") + ":/usr/bin:/bin")
        open("paper.typ")
        w.exportTypst(nil)
        XCTAssertTrue(spin { self.w.window!.attachedSheet is NSSavePanel })
        let panel = w.window!.attachedSheet as! NSSavePanel
        _ = spin(2) { false }
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let pops = all(panel.accessoryView!).compactMap { $0 as? NSPopUpButton }
        print("DBG", pops.map(\.itemTitles))
        XCTAssertEqual(pops.last?.numberOfItems, 18)
        XCTAssertFalse(
            all(panel.accessoryView!).contains {
                ($0 as? NSTextField)?.stringValue.contains("may look different") == true
                    && !$0.isHiddenOrHasHiddenAncestor
            }, "both are the same version")
        if Self.shots != nil { shoot(panel, "p-export-real") }
        // As the Export button does, with SVG chosen.
        pops[0].selectItem(at: 1)
        pops[0].sendAction(pops[0].action, to: pops[0].target)
        XCTAssertTrue(spin { panel.url?.pathExtension == "svg" })
        _ = spin(0.5) { false }
        w.window!.endSheet(panel, returnCode: .OK)
        XCTAssertTrue(spin { self.disk("paper.svg").contains("<svg") }, "\(panel.url?.path ?? "no name")")
    }
    /// Markdown reads as prose, whether it is shown live or as source.
    func testMarkdownHasNoColours() throws {
        let v = try rust(
            "|# Title\n\n> a *b* **c** `d` [link](to)\n\n- item\n\n```rust\nfn a() {}\n```\n\nend\n", "plain.md")
        _ = spin(0.5) { false }
        func colour(_ s: String) -> NSColor? {
            v.textStorage.attribute(
                .foregroundColor, at: (v.string as NSString).range(of: s).location, effectiveRange: nil) as? NSColor
        }
        for s in ["Title", "- item", "```rust"] { XCTAssertTrue(colour(s) === Theme.plain, s) }
        for s in ["> a", "b*", "c**", "d`"] { XCTAssertTrue(colour(s) === Theme.quote, s) }
        for s in ["# Title", "*b*", "* **", "**c**", "`d`", "` [", "[link", "](to"] {
            XCTAssertTrue(colour(s) === Theme.symbol, s)
        }
        XCTAssertTrue(colour("link]") === Theme.link)
        XCTAssertTrue(colour("fn a") === Theme.keyword)
    }
    /// A table is drawn until the cursor is in it. Its cells hold what Markdown allows there.
    func testLiveTables() throws {
        let t =
            "| Name | *Kind* | Size |\n| :--- | :---: | ---: |\n| `one` | **bold** and a [link](src/main.rs) | 1 |\n| a \\| b | $x^2$ | |\n| short |"
        try write(
            "t.md",
            "First line\n\n\(t)\n\nlast line\n\n> | q | r |\n> |---|---|\n> | 1 | 2 |\n\n| long | words |\n|--|--|\n| \(String(repeating: "many words in one cell ", count: 30)) | x |\n"
        )
        let e = open("t.md")
        let v = e.textView
        put(e, "last")
        func tables() -> [LiveTable] { marks(e).compactMap { $0.mark as? LiveTable } }
        XCTAssertTrue(spin(20) { tables().count == 3 })
        XCTAssertTrue(
            tables()[0].cells.joined().contains {
                $0.text.containsAttachments(in: .init(location: 0, length: $0.text.length))
            }, "the formula")
        func source() -> String { e.document.text.substring(with: marks(e).first { $0.mark is LiveTable }!.range) }
        XCTAssertEqual(source(), t)
        let a = tables()[0]
        let text = { (r: Int, c: Int) in a.cells[r][c].text }
        XCTAssertEqual(a.cells.count, 4)
        XCTAssertTrue(a.cells.allSatisfy { $0.count == 3 })
        XCTAssertEqual(
            [text(0, 0), text(0, 1), text(1, 0), text(1, 1), text(2, 0), text(2, 2), text(3, 0), text(3, 1)].map(
                \.string), ["Name", "Kind", "one", "bold and a link", "a | b", "", "short", ""])
        func font(_ s: NSAttributedString) -> NSFont { s.attribute(.font, at: 0, effectiveRange: nil) as! NSFont }
        XCTAssertFalse(font(text(0, 0)).isFixedPitch)
        XCTAssertTrue(font(text(1, 0)).isFixedPitch)
        XCTAssertEqual(
            (text(1, 2).attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle).alignment, .right)
        XCTAssertNotNil(text(2, 1).attribute(.attachment, at: 0, effectiveRange: nil), "the formula")
        let room = e.scroll.contentSize.width
        for t in tables() { XCTAssertLessThanOrEqual(t.width, room) }
        XCTAssertGreaterThan(tables()[2].height!, tables()[1].height! + 30, "it wraps")
        shoot(w.window, "live-tables")
        // A click goes to the cell's source, and leaving draws the table again.
        let at = e.document.text.range(of: "| Name").location
        let q = try XCTUnwrap(v.layoutManager.rectForOffset(at))
        let line = v.layoutManager.textLineForOffset(at)!
        XCTAssertEqual(line.height, a.height!, accuracy: 1)
        let k = NSPoint(x: q.minX + 12, y: line.yPos + LiveBlock.gap + 38)
        XCTAssertEqual(e.live.cell(at: k), e.document.text.range(of: "`one`").location)
        XCTAssertNil(e.live.drawnLink(at: k))
        XCTAssertTrue(
            stride(from: q.minX, to: q.minX + a.width, by: 3).contains {
                e.live.drawnLink(at: .init(x: $0, y: k.y)) == "src/main.rs"
            })
        put(e, "`one`")
        XCTAssertEqual(tables().count, 2)
        shoot(w.window, "live-table-source")
        type(v, "x")
        put(e, "last")
        XCTAssertEqual(tables().count, 3)
        XCTAssertTrue(source().contains("x`one`"))
        put(e, "short", 2)
        XCTAssertEqual(tables().count, 2)
        e.document.isLive = false
        XCTAssertTrue(tables().isEmpty)
    }
    func testFormulas() throws {
        func made(_ t: String, _ display: Bool = false) -> MathPictures.Picture? {
            MathPictures.shared.picture(.init(tex: t, display: display, size: 13, dark: true))
        }
        let p = try XCTUnwrap(made("a^{17}"))
        XCTAssertTrue(p.baseline > 5 && p.baseline < p.size.height)
        XCTAssertNil(made("\\frac{"), "it is wrong")
        XCTAssertNil(made("\\nothing"))
        XCTAssertGreaterThan(try XCTUnwrap(made("\\sum_a^b", true)).size.height, 30)
        // KaTeX's own letters, not the ones that stand in for them.
        for id in FontId.allCases where ![.cjkRegular, .cjkFallback, .emojiFallback].contains(id) {
            let font = KaTeXFontProvider.shared.font(for: id, size: 12)
            XCTAssertTrue((CTFontCopyFamilyName(font) as String).hasPrefix("KaTeX"), id.rawValue)
        }
        // The number of an equation stands apart from it.
        let one = try XCTUnwrap(made("x", true)).size.width
        let number = try XCTUnwrap(made("(1)", true)).size.width
        XCTAssertGreaterThan(try XCTUnwrap(made("x \\tag{1}", true)).size.width, one + number + 8)
        // Equations have no numbers of their own, only those given with \tag.
        for (n, columns) in [("equation", ""), ("align", ""), ("gather", ""), ("alignat", "{1}")] {
            func lines(_ name: String, _ end: String = "") -> String {
                "\\begin{\(name)}\(columns) x = y \(end) \\end{\(name)}"
            }
            let plain = try XCTUnwrap(made(lines(n), true), n).size.width
            XCTAssertEqual(plain, try XCTUnwrap(made(lines(n + "*"), true), n).size.width, n)
            XCTAssertGreaterThan(try XCTUnwrap(made(lines(n, "\\tag{7}"), true), n).size.width, plain + number, n)
        }
    }
}
extension AppTests {
    /// Words with punctuation in them, and next to hidden markers, stay whole at every width.
    /// Nothing in live Markdown reaches the scroll bar. The plain source uses the whole width.
    func testMarginAtTheRightEdge() throws {
        let words = String(repeating: "many words in one line ", count: 30)
        try write("m.md", "\(words)\n\n- \(words)\n\n> \(words)\n\n```\n\(words)\n```\n")
        let e = open("m.md")
        let v = e.textView
        w.window!.layoutIfNeeded()
        _ = spin(0.5) { false }
        let layout = v.layoutManager!
        func furthest() -> CGFloat {
            layout.rectsFor(range: .init(location: 0, length: v.string.utf16.count)).map(\.maxX).max() ?? 0
        }
        let edge = e.scroll.contentSize.width - Metrics.liveMargin
        XCTAssertEqual(layout.wrapLinesWidth, edge, accuracy: 0.5)
        // Only the space after the last word may hang over.
        XCTAssertLessThan(furthest(), edge + 6)
        XCTAssertGreaterThan(furthest(), edge - 60)
        w.toggleLive(nil)
        XCTAssertEqual(layout.wrapLinesWidth, e.scroll.contentSize.width, accuracy: 0.5)
    }
    /// ⌘← and ⌘→ stop at the edges of a wrapped line's rows, and go to those of the whole line when pressed again.
    func testLineEdgesInWrappedLines() throws {
        let words = "  " + String(repeating: "many words in one line ", count: 30) + "end"
        try write("rows.txt", "first\n\(words)\nlast")
        let v = open("rows.txt").textView
        if !v.wrapLines { v.toggleWrap(nil) }
        w.window!.layoutIfNeeded()
        _ = spin(0.2) { false }
        let ns = v.string as NSString
        let line = ns.range(of: words)
        let rows = Array(v.layoutManager.textLineForOffset(line.location)!.data.lineFragments).map {
            $0.range.translate(location: line.location)
        }
        XCTAssertGreaterThan(rows.count, 3)
        func at(_ o: Int) { v.selectionManager.setSelectedRange(.init(location: o, length: 0)) }
        var here: NSRange { v.selectionManager.textSelections[0].range }
        func y(_ o: Int) -> CGFloat { v.layoutManager.rectForOffset(o)!.minY }

        let row = rows[1]
        let middle = row.location + row.length / 2
        at(middle)
        v.moveToRightEndOfLine(nil)
        XCTAssertEqual(here.location, row.upperBound - 1, "before the space at the end of the row")
        XCTAssertEqual(y(here.location), y(middle))
        v.moveToRightEndOfLine(nil)
        XCTAssertEqual(here.location, line.upperBound, "then to the end of the line")
        v.moveToRightEndOfLine(nil)
        XCTAssertEqual(here.location, line.upperBound)

        at(middle)
        v.moveToLeftEndOfLine(nil)
        XCTAssertEqual(here.location, row.location)
        XCTAssertEqual(y(here.location), y(middle))
        v.moveToLeftEndOfLine(nil)
        XCTAssertEqual(here.location, line.location + 2, "then to the first character")
        v.moveToLeftEndOfLine(nil)
        XCTAssertEqual(here.location, line.location, "then to the very start")

        at(middle)
        v.moveToRightEndOfLineAndModifySelection(nil)
        XCTAssertEqual(here, .init(location: middle, length: row.upperBound - 1 - middle))
        v.moveToLeftEndOfLineAndModifySelection(nil)
        XCTAssertEqual(here, .init(location: row.location, length: middle - row.location), "from the same place")

        // The last row, and the end of the file.
        at(rows.last!.location + 1)
        v.moveToRightEndOfLine(nil)
        XCTAssertEqual(here.location, line.upperBound)
        at(ns.length - 2)
        v.moveToRightEndOfLine(nil)
        XCTAssertEqual(here.location, ns.length)
        v.moveToLeftEndOfLine(nil)
        XCTAssertEqual(here.location, ns.length - 4)
        // Without wrapping, a line is one row.
        v.toggleWrap(nil)
        w.window!.layoutIfNeeded()
        _ = spin(0.1) { false }
        at(middle)
        v.moveToRightEndOfLine(nil)
        XCTAssertEqual(here.location, line.upperBound)
        v.moveToLeftEndOfLine(nil)
        XCTAssertEqual(here.location, line.location + 2)
    }
    /// ⌘⌫ and ⌘⌦ do what they do in Zed.
    func testDeletingToTheEdgesOfALine() throws {
        try write("delete.txt", "")
        let v = open("delete.txt").textView
        // "|" is a cursor, and "[" and "]" are around a selection.
        func check(_ before: String, start: String, end: String, _ line: UInt = #line) throws {
            for (toStart, want) in [(true, start), (false, end)] {
                var text = ""
                var selections: [(range: NSRange, pivot: Int?)] = []
                var from = 0
                for c in before {
                    let at = text.utf16.count
                    switch c {
                    case "|": selections.append((.init(location: at, length: 0), nil))
                    case "[": from = at
                    case "]": selections.append((.init(location: from, length: at - from), nil))
                    default: text.append(c)
                    }
                }
                v.selectAll(nil)
                v.insertText(text, replacementRange: .init(location: NSNotFound, length: 0))
                v.selectionManager.setSelections(selections)
                if toStart { v.deleteToBeginningOfLine(nil) } else { v.deleteToEndOfLine(nil) }
                let got = NSMutableString(string: v.string)
                for s in v.selectionManager.textSelections.map({ $0.range }).reversed() {
                    XCTAssertTrue(s.isEmpty, line: line)
                    got.insert("|", at: s.location)
                }
                XCTAssertEqual(got as String, want, "to the \(toStart ? "start" : "end")", line: line)
            }
        }
        try check("one two| three", start: "| three", end: "one two|")
        try check("a\n    in|dented\nb", start: "a\n|dented\nb", end: "a\n    in|\nb")
        try check("one [two three] four", start: "| four", end: "one |")
        try check("one\n|two", start: "one|two", end: "one\n|")
        try check("one|\ntwo", start: "|\ntwo", end: "one|two")
        try check("|", start: "|", end: "|")
        try check("a|b\nc|d", start: "|b\n|d", end: "a|\nc|")
        try check("a|b|c", start: "|c", end: "a|")
        try check("a[b\nc]d", start: "|d", end: "a|")
        // However it is wrapped, and in one step for undo.
        let long = String(repeating: "many words in one line ", count: 40)
        if !v.wrapLines { v.toggleWrap(nil) }
        try check("x\n\(long)|\(long)", start: "x\n|\(long)", end: "x\n\(long)|")
        v.undoManager?.undo()
        XCTAssertEqual(v.string, "x\n\(long)\(long)")
    }
    func testWrappingWholeWords() throws {
        let p =
            "I don't think it's 3.14159, e.g. \"quoted words\" (and brackets) can't be split; it\u{2019}s 1,000 to 1 that they'd fit in **bold text** or `code` here "
        try write("wrap.md", "# Wrapping\n\n\(p)\n\n- \(p)\n")
        let v = open("wrap.md").textView
        w.window!.makeFirstResponder(v)
        _ = spin(1) { false }
        let ns = v.string as NSString
        let ends = [ns.range(of: "here \n").upperBound - 1, ns.length - 1]
        for width in stride(from: 600.0, to: 760, by: 7) {
            w.window!.setContentSize(.init(width: width, height: 700))
            w.window!.layoutIfNeeded()
            v.layoutSubtreeIfNeeded()
            for line in v.layoutManager.linesInRange(.init(location: 0, length: ns.length)) {
                for f in Array(line.data.lineFragments).dropLast() {
                    let end = line.range.location + f.range.upperBound
                    let around = ns.substring(with: .init(location: end - 2, length: 4))
                    XCTAssertTrue(
                        [" ", "*", "`"].contains(ns.substring(with: .init(location: end - 1, length: 1))),
                        "\(width): split at \(around)")
                }
            }
            for end in ends {
                v.selectionManager.setSelectedRange(.init(location: end, length: 0))
                let c = v.selectionManager.textSelections[0].boundingRect
                XCTAssertLessThanOrEqual(c.maxX, v.frame.width, "\(width): the cursor is out of sight")
                XCTAssertGreaterThan(c.width, 0)
            }
        }
    }
    /// The arrow keys go one row up or down, however tall the rows are.
    func testArrowsPastHeadings() throws {
        try write("a.md", "# One\nab\n\n## Two\n### Three\n\n# Four\n\ncd\n")
        let v = open("a.md").textView
        w.window!.makeFirstResponder(v)
        _ = spin(0.5) { false }
        let lines = v.editor!.document.lines
        func line() -> Int { lines.line(at: v.selectedRange().location) }
        for column in [0, 2] {
            v.selectionManager.setSelectedRange(.init(location: column, length: 0))
            var down = [line()]
            for _ in 0..<8 {
                v.moveDown(nil)
                _ = spin(0.05) { false }
                down.append(line())
            }
            XCTAssertEqual(down, Array(0...8), "down from column \(column)")
            var up = [line()]
            for _ in 0..<8 {
                v.moveUp(nil)
                _ = spin(0.05) { false }
                up.append(line())
            }
            XCTAssertEqual(up, (0...8).reversed(), "up from column \(column)")
        }
        v.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        v.moveDownAndModifySelection(nil)
        XCTAssertEqual(v.selectedRange(), .init(location: 0, length: lines.start(1)))
    }
}
