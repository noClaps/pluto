import AppKit
import Testing

@testable import CodeEditTextView
@testable import PlutoApp

extension AppTests {
    @Test func testSaving() throws {
        let e = open("src/main.rs")
        e.textView.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        type(e.textView, "x  ")
        #expect(e.document.isDirty)
        #expect(!w.activePane.tab!.temporary)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: dir.appending(path: "src/main.rs").path)
        open("notes.md")
        #expect(disk("src/main.rs").hasPrefix("x  fn"))
        #expect(!e.document.isDirty)
        #expect(
            try FileManager.default.attributesOfItem(atPath: dir.appending(path: "src/main.rs").path)[.posixPermissions]
                as? Int == 0o755)
        let v = try rust("a|", "t.rs")
        type(v, "  ")
        w.save(nil)
        #expect(disk("t.rs") == "a\n")
    }
    @Test func testDiskChanges() throws {
        let e = open("src/main.rs")
        _ = spin(1) { false }
        try write("src/main.rs", "fn changed() {}\n")
        #expect(spin { e.textView.string == "fn changed() {}\n" }, "clean file reloads")
        type(e.textView, "z")
        try write("src/main.rs", "theirs\n")
        #expect(
            spin { e.document.conflict == .changed },
            "dirty \(e.document.isDirty) text \(e.textView.string) disk \(disk("src/main.rs")) key \(w.window!.isKeyWindow)"
        )
        w.autosave(w.activePane.tab!)
        #expect(disk("src/main.rs") == "theirs\n", "autosave must not overwrite")
        e.document.takeDisk()
        #expect(e.textView.string == "theirs\n")
        #expect(e.document.conflict == .none)
        try FileManager.default.removeItem(at: dir.appending(path: "src/main.rs"))
        #expect(spin { e.document.conflict == .deleted })
        #expect(w.activePane.strip.items[0].deleted)
    }
    @Test func testBreadcrumbs() throws {
        func words(_ v: NSView) -> [String] {
            ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(words)
        }
        let e = open("src/main.rs")
        e.reveal(line: 1)
        #expect(words(w.activePane).contains("main"))
        e.reveal(line: 0, column: 3)
        type(e.textView, "re")
        #expect(spin(2) { words(w.activePane).contains("remain") }, "follows after a pause")
    }
    /// Coming back to a tab shows the same text in the same place, also when it was formatted meanwhile.
    @Test func testScrollWhenSwitchingTabs() throws {
        let words = String(repeating: "many words in one line ", count: 12)
        let text = (0..<30).map { "## Part \($0)\n\n\(words)\n\n* one\n* two `code`\n" }.joined(separator: "\n")
        for (name, language) in [("tab.md", "markdown"), ("tab.txt", "text")] {
            try write(name, text)
            let e = open(name)
            w.window!.layoutIfNeeded()
            let tab = try #require(w.activePane.tab)
            let clip = e.scroll.contentView
            func below(_ offset: Int) -> CGFloat {
                (e.textView.layoutManager.rectForOffset(offset)?.minY ?? -1) - clip.bounds.minY
            }
            func away(_ change: () -> Void) {
                open("src/main.rs")
                _ = spin(0.1) { false }
                change()
                w.activePane.select(w.activePane.tabs.firstIndex { $0 === tab }!)
                w.window!.layoutIfNeeded()
                _ = spin(0.2) { false }
            }
            for part in [0.3, 0.6, 1] {
                let at = Int(Double(e.document.text.length) * part)
                e.textView.selectionManager.setSelectedRange(.init(location: at, length: 0))
                e.textView.scrollSelectionToVisible()
                _ = spin(0.2) { false }
                var before = below(e.cursor)
                away {}
                #expect(abs(below(e.cursor) - before) <= 1, "\(language), cursor at \(part)")

                before = below(e.cursor)
                away {
                    let new = e.document.text.replacingOccurrences(of: "\n\n* one", with: "\n\n\n\n* one") as NSString
                    e.document.apply(Intelligence.changes(from: e.document.text, to: new))
                }
                #expect(abs(below(e.cursor) - before) <= 1, "\(language), formatted, cursor at \(part)")
            }
            // With the cursor out of sight, the text in view stays.
            clip.scroll(to: .init(x: 0, y: 700))
            e.scroll.reflectScrolledClipView(clip)
            _ = spin(0.2) { false }
            let first = try #require(e.textView.layoutManager.textLineForPosition(clip.bounds.minY)).range.location
            let before = below(first)
            away {}
            #expect(abs(below(first) - before) <= 1, "\(language), cursor out of sight")
        }
    }
    /// The number of a line that is partly scrolled away stays inside the editor.
    @Test func testLineNumbersStayBelowTheBars() throws {
        let long = String(repeating: "many words in one line ", count: 60)
        try write("long.md", (0..<40).map { _ in long }.joined(separator: "\n"))
        let e = open("long.md")
        let view = w.window!.contentView!
        w.window!.layoutIfNeeded()
        _ = spin(0.5) { false }
        let edge = e.gutter.convert(e.gutter.bounds, to: view)
        // Next to the gutter, from the editor's top edge to the top of the window.
        func above() throws -> Data {
            let r = NSRect(
                x: edge.minX, y: view.isFlipped ? 0 : edge.maxY, width: edge.width,
                height: view.isFlipped ? edge.minY : view.bounds.maxY - edge.maxY)
            #expect(r.height > 20)
            let b = try #require(view.bitmapImageRepForCachingDisplay(in: r))
            view.cacheDisplay(in: r, to: b)
            return try #require(b.tiffRepresentation)
        }
        e.scroll.contentView.scroll(to: .zero)
        let before = try above()
        for y in stride(from: 5.0, to: 60, by: 9) {
            e.scroll.contentView.scroll(to: .init(x: 0, y: y))
            e.scroll.reflectScrolledClipView(e.scroll.contentView)
            e.gutter.needsDisplay = true
            _ = spin(0.05) { false }
            #expect(try above() == before, "a number above the editor, scrolled by \(y)")
        }
    }
    /// They don't change with every key: not at the end of a section, and not while the code is unfinished.
    @Test func testBreadcrumbsWhileTyping() throws {
        func words(_ v: NSView) -> [String] {
            ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(words)
        }
        func start(_ name: String, _ text: String) throws -> EditorView {
            try write(name, text.replacingOccurrences(of: "|", with: ""))
            let e = open(name)
            e.textView.selectionManager.setSelectedRange(
                .init(location: (text as NSString).range(of: "|").location, length: 0))
            return e
        }
        func shows(_ s: String) -> Bool { words(w.activePane).contains(s) }
        for (name, text, typed, symbol) in [
            ("a.md", "# Title\n\nSome text|", " an\n\n- x", "Title"),
            ("a.rs", "fn main() {\n    |\n}\n\nfn b() {}\n", "let x = f(\"a b\", if y", "main"),
            ("a.ts", "function main() {\n    |\n}\n\nfunction b() {}\n", "const x = f('a', `b ${c(", "main"),
            ("a.py", "def main():\n    a = 1|\n\ndef b():\n    pass\n", "\nx = f('a', [", "main"),
        ] {
            let e = try start(name, text)
            #expect(spin(2) { shows(symbol) }, "\(name)")
            for c in typed {
                type(e.textView, String(c))
                #expect(shows(symbol), "\(name): right after \(c)")
                // Long enough for the list to be made anew.
                _ = spin(0.25) { false }
                #expect(shows(symbol), "\(name): a moment after \(c)")
            }
            #expect(!shows("…"), "\(name)")
        }
        // They still follow the cursor, and what is really gone goes.
        let e = try start("b.rs", "fn first() {\n    a();|\n}\n\nfn second() {}\n")
        #expect(spin(2) { shows("first") })
        type(e.textView, "b(")
        e.reveal(line: 4, column: 4)
        #expect(spin(2) { shows("second") && !shows("first") })
        e.reveal(line: 3)
        #expect(spin(2) { shows("…") && !shows("second") })
        let c = try start("c.rs", "fn first() {}|\n")
        #expect(spin(2) { shows("first") })
        type(c.textView, "\n")
        #expect(spin(2) { shows("…") && !shows("first") }, "past the closing brace")
        type(c.textView, "fn next() {}")
        #expect(spin(2) { shows("next") && !shows("first") })
    }
    @Test func testHex() throws {
        #expect(HexView.parse("7f 45 4c") == [0x7f, 0x45, 0x4c])
        #expect(HexView.parse("0x7F45") == [0x7f, 0x45])
        #expect(HexView.parse("7f4") == nil)
        #expect(HexView.parse("zz") == nil)
        var b = [UInt8](repeating: 0, count: 3_000_000)
        b.replaceSubrange(5..<10, with: Array("Hello".utf8))
        b.replaceSubrange((1 << 20) - 2..<(1 << 20) + 3, with: Array("hELLO".utf8))
        try Data(b).write(to: dir.appending(path: "x.bin"))
        #expect(w.activePane.open(dir.appending(path: "x.bin"), keep: true) != nil)
        let h = try #require(w.activePane.hex)
        w.window!.contentView!.layoutSubtreeIfNeeded()
        #expect(w.window!.firstResponder === h.textView)
        #expect(h.place == "\(3_000_000.formatted()) bytes")
        h.find("hello")
        #expect(spin { h.matches.count == 2 })
        #expect(h.matches == [5..<10, (1 << 20) - 2..<(1 << 20) + 3])
        #expect(spin { h.selection == 5...9 })
        w.findNext(nil)
        #expect(h.selection == (1 << 20) - 2...(1 << 20) + 2)
        w.findNext(nil)
        #expect(h.selection == 5...9)
        h.find("48 65")
        #expect(spin { h.matches == [5..<7] })
        let p = NSPasteboard.general
        let old = p.string(forType: .string)
        defer {
            p.clearContents()
            if let old { p.setString(old, forType: .string) }
        }
        h.textView.perform(#selector(NSText.copy(_:)), with: nil)
        #expect(p.string(forType: .string) == "48 65")
        h.textView.perform(NSSelectorFromString("copyText:"), with: nil)
        #expect(p.string(forType: .string) == "He")
        try Data([1, 2]).write(to: dir.appending(path: "x.bin"))
        #expect(spin { h.place.hasPrefix("2 ") }, "follows the disk")
        #expect(h.selection == nil)
        try Data([0]).write(to: dir.appending(path: "one.bin"))
        w.activePane.open(dir.appending(path: "one.bin"), keep: true)
        #expect(w.activePane.hex!.place == "1 byte")
    }
    @Test func testTabsAndPanes() throws {
        let p = w.activePane!
        p.open(dir.appending(path: "src/main.rs"), keep: false)
        p.open(dir.appending(path: "src/other.rs"), keep: false)
        #expect(p.tabs.map(\.name) == ["other.rs"], "temporary tab is reused")
        open("notes.md")
        let q = w.split(p, .maxYEdge)
        #expect(p.drop(p.tabs[0], from: p, .tab(2)))
        #expect(p.tabs.map(\.name) == ["notes.md", "other.rs"])
        #expect(q.drop(p.tabs[0], from: p, .whole))
        #expect(q.tabs.map(\.name) == ["notes.md"])
        #expect(q.strip.tall)
        #expect(!p.strip.tall)
        let r = w.split(q, .maxXEdge)
        #expect(r.drop(p.tabs[0], from: p, .whole))
        #expect(w.allPanes.count == 2)
        q.close(0)
        #expect(w.allPanes.count == 1)
        r.close(0)
        #expect(w.allPanes.count == 1)
        w.reopenTab(nil)
        #expect(w.activePane.tab?.name == "other.rs")
    }
    @Test func testRestoring() throws {
        open("src/main.rs")
        let q = w.split(w.activePane, .maxXEdge)
        q.insert(Tab(Document(untitled: "scratch")))
        q.editor?.reveal(.init(location: 3, length: 0))
        let s = w.state
        let again = ProjectWindow(
            root: dir, state: try JSONDecoder().decode(State.WindowState.self, from: JSONEncoder().encode(s)))
        defer { again.window?.close() }
        #expect(again.allPanes.map { $0.tabs.map(\.name) } == w.allPanes.map { $0.tabs.map(\.name) })
        #expect(again.activePane.editor?.textView.string == "scratch")
        #expect(again.activePane.editor?.cursor == 3)
    }
    @Test func testWrappingAfterResize() throws {
        try write(
            "long.md",
            String(
                repeating:
                    "A personal, opinionated code editor for macOS. It has a fixed set of built-in tools and no plugins.\n\n",
                count: 40))
        open("src/main.rs")
        let q = w.split(w.activePane, .maxXEdge)
        let v = q.open(dir.appending(path: "long.md"), keep: true)!.editor!.textView
        for x in stride(from: 400.0, to: 900, by: 37) {
            (q.superview as! NSSplitView).setPosition(x, ofDividerAt: 0)
            v.scroll(.init(x: 0, y: Int(x) % 2 == 0 ? -6 : 300))
            _ = spin(0.05) { false }
            let views = v.subviews.compactMap { $0 as? LineFragmentView }.filter {
                !$0.isHidden && $0.frame.intersects(v.visibleRect)
            }.sorted { $0.frame.minY < $1.frame.minY }
            #expect(views.count > 5)
            for (a, b) in zip(views, views.dropFirst()) {
                #expect(a.frame.maxY <= b.frame.minY + 0.5, "overlap at \(x)")
            }
            let texts = views.compactMap {
                $0.lineFragment.map { (v.string as NSString).substring(with: $0.documentRange) }
            }
            #expect(v.string.contains(texts.joined()), "\(x): \(texts.prefix(5))")
            for w in views {
                // The space after a word that just fits may hang over the edge, but nothing else.
                var space: CGFloat = 0
                if case .text(let line) = w.lineFragment?.contents.last?.data {
                    space = CTLineGetTrailingWhitespaceWidth(line)
                }
                #expect(space < 10)
                #expect(w.frame.maxX - space <= v.enclosingScrollView!.contentView.bounds.width + 1, "too wide at \(x)")
            }
        }
    }
}
