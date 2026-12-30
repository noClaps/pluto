import AppKit
import Testing

@testable import PlutoApp

extension AppTests {
    @Test func testProjectSearch() throws {
        let e = open("src/main.rs")
        w.searchProject(nil)
        let s = w.activePane.tab!.view as! SearchView
        s.field.stringValue = "add"
        s.search()
        #expect(spin { !s.isSearching })
        #expect(s.excerpts.allMatches.count == 3)
        let v = s.editor.textView
        let r = s.excerpts.allMatches.last!
        #expect((v.string as NSString).substring(with: r) == "add")
        v.selectionManager.setSelectedRange(r)
        type(v, "sum")
        #expect(!disk("src/other.rs").contains("sum"))
        #expect(s.excerpts.isDirty)
        w.activePane.select(0)
        #expect(disk("src/other.rs").contains("sum(3, 4)"))
        w.activePane.select(1)
        let header = v.string
        v.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        type(v, "q")
        #expect(v.string == header, "headers are read-only")
        let n = v.string.count
        e.textView.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        type(e.textView, "pub ")
        #expect(v.string.count == n + 4, "edits elsewhere show up")
    }
    /// There is one search tab in a window, wherever it is.
    @Test func testOneSearchTab() throws {
        func searches() -> Int { w.allTabs.count { $0.view is SearchView } }
        func isTyping(_ s: SearchView) -> Bool {
            (w.window!.firstResponder as? NSTextView)?.delegate === s.field
        }
        let e = open("src/main.rs")
        let first = w.activePane!
        w.searchProject(nil)
        let s = w.activePane.tab!.view as! SearchView
        s.search(for: "add", mode: nil)
        #expect(spin { !s.isSearching })
        #expect(s.excerpts.allMatches.count == 3)
        // Back to it from another pane, with its query and results.
        w.focus(w.split(first, .maxXEdge))
        open("src/other.rs")
        #expect(w.activePane !== first)
        w.searchProject(nil)
        #expect(w.activePane === first)
        #expect(w.activePane.tab!.view === s)
        #expect(isTyping(s))
        #expect(s.field.stringValue == "add")
        #expect(s.excerpts.allMatches.count == 3)
        // A selected result keeps the query too.
        s.editor.textView.selectionManager.setSelectedRange(s.excerpts.allMatches[0])
        s.search(for: "/ad+/", mode: nil)
        #expect(spin { !s.isSearching })
        s.editor.textView.selectionManager.setSelectedRange(s.excerpts.allMatches[0])
        w.searchProject(nil)
        #expect(s.field.stringValue == "/ad+/")
        // Selected text is searched for.
        first.select(0)
        e.textView.selectionManager.setSelectedRange((e.document.text as NSString).range(of: "main"))
        w.searchProject(nil)
        #expect(s.field.stringValue == "main")
        #expect(spin { !s.isSearching })
        #expect(!s.excerpts.allMatches.isEmpty)
        #expect(searches() == 1)
        // A closed one opens again, but never beside another.
        w.closeTab(nil)
        #expect(searches() == 0)
        w.searchProject(nil)
        let new = w.activePane.tab!.view as! SearchView
        #expect(new !== s)
        w.reopenTab(nil)
        #expect(searches() == 1)
        #expect(new.field.stringValue == "main")
        // Windows from before had more.
        func tab(_ q: String) -> State.TabState { .init(query: q) }
        let old = State.WindowState(
            root: dir.path, frame: NSStringFromRect(w.window!.frame), sidebarHidden: false, sidebarWidth: 200,
            panes: .init(children: [
                .init(
                    tabs: [tab("a"), tab("b"), .init(path: dir.appending(path: "src/main.rs").path)], active: 2,
                    focused: true)
            ]), recent: [], expanded: [], terminalShown: false, terminalHeight: 200)
        let n = ProjectWindow(root: dir, state: old)
        defer { n.window?.close() }
        #expect(n.allTabs.count == 2)
        #expect(n.activePane.tab?.name == "main.rs")
        #expect(n.searchTab?.view.field.stringValue == "a")
    }
    @Test func testFind() throws {
        let e = open("src/main.rs")
        w.showReplace(nil)
        func find(_ v: NSView) -> FindBar? { (v as? FindBar) ?? v.subviews.lazy.compactMap(find).first }
        let bar = find(w.window!.contentView!)!
        func fields(_ v: NSView) -> [NSTextField] {
            v.subviews.flatMap { ($0 as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? fields($0) }
        }
        let f = fields(bar)
        f[0].stringValue = "ADD"
        w.activePane.findNext(nil)
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: f[0])
        bar.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: f[0]))
        #expect(e.textView.matches.count == 2)
        f[1].stringValue = "sum"
        bar.replaceAll()
        #expect(!e.textView.string.contains("add"))
        e.document.undo.undo()
        #expect(e.textView.string.contains("add(1"))
        #expect(e.textView.string.contains("fn add"))
    }
    /// The highlights stay on their text while an edit waits for the next search, also when the text is drawn by then.
    @Test func testFindFollowsEdits() throws {
        try write("Makefile", "gallery:\n\techo gallery\n\techo gallery\n")
        let e = open("Makefile")
        let v = e.textView
        w.window!.layoutIfNeeded()
        w.showFind(nil)
        func find(_ v: NSView) -> FindBar? { (v as? FindBar) ?? v.subviews.lazy.compactMap(find).first }
        func field(_ v: NSView) -> NSSearchField? { (v as? NSSearchField) ?? v.subviews.lazy.compactMap(field).first }
        let bar = try #require(find(w.window!.contentView!))
        let f = try #require(field(bar))
        f.stringValue = "gallery"
        bar.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: f))
        #expect(v.matches.count == 3)
        func check(_ n: Int, _ what: String) throws {
            let found = v.matches.map { (v.string as NSString).substring(with: $0) }
            #expect(found == .init(repeating: "gallery", count: n), "\(what)")
            let b = try #require(v.bitmapImageRepForCachingDisplay(in: v.visibleRect))
            v.cacheDisplay(in: v.visibleRect, to: b)
        }
        v.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        type(v, "my")
        try check(3, "typed before them")
        v.selectionManager.setSelectedRange(v.matches[1])
        v.deleteBackward(nil)
        try check(2, "one deleted")
        v.selectionManager.setSelectedRange(v.matches[1])
        v.deleteBackward(nil)
        try check(1, "the last one deleted")
        e.document.undo.undo()
        try check(1, "undone")
        #expect(spin { v.matches.count > 1 }, "the next search finds it again")
    }
    @Test func testRangesFollowEdits() {
        func at(_ a: [(Int, Int)]) -> [NSRange] { a.map { .init(location: $0.0, length: $0.1) } }
        func after(_ r: NSRange, _ n: Int) -> [NSRange] {
            var a = at([(2, 3), (5, 3), (10, 2)])
            a.follow(r, by: n - r.length)
            return a
        }
        #expect(after(.init(location: 0, length: 0), 4) == at([(6, 3), (9, 3), (14, 2)]))
        #expect(after(.init(location: 5, length: 0), 1) == at([(2, 3), (6, 3), (11, 2)]), "between two")
        #expect(after(.init(location: 6, length: 0), 1) == at([(2, 3), (11, 2)]), "inside one")
        #expect(after(.init(location: 4, length: 2), 0) == at([(8, 2)]), "over two")
        #expect(after(.init(location: 8, length: 2), 2) == at([(2, 3), (5, 3), (10, 2)]), "in a gap")
        #expect(after(.init(location: 0, length: 12), 0) == [])
        #expect(after(.init(location: 12, length: 0), 5) == at([(2, 3), (5, 3), (10, 2)]), "after all")
    }
    func within(
        _ s: String, _ lang: String, _ q: String, _ mode: String, kind: String = "", scope: String = "",
        with r: String? = nil
    ) -> [String] {
        var q = Core.Request(
            query: q, mode: mode, caseSensitive: true, word: mode == "symbol", kind: kind, scope: scope)
        q.replacement = r
        let l = LineIndex(s as NSString)
        return Core.search(text: s, Language.named(lang)!, q).matches.map { m in
            m.replacement
                ?? {
                    let a = m.range(l)
                    return "\(l.line(at: a.location) + 1):" + (s as NSString).substring(with: a)
                }()
        }
    }
    @Test func testGuessingModes() {
        for (q, m) in [
            ("foo", .text), ("a $5 bill", .text), ("$HOMEdir", .text), ("foo($A)", .pattern), ("f($$$ARGS)", .pattern),
            ("/a+/", .regex), ("/", .text), ("//", .text), ("a/b/", .text), ("fn parse", .symbol),
            ("struct Lexer", .symbol), ("fn", .text), ("the class of", .text), ("fn parse(", .text),
        ] as [(String, SearchMode)] { #expect(SearchMode.guess(q) == m, "\(q)") }
        let c = SearchControls()
        #expect(c.request("fn parse").query == "parse")
        #expect(c.request("fn parse").kind == "function")
        #expect(c.request("/a+/").query == "a+")
        #expect(c.modes.selectedSegment == 1)
        c.choose(.text)
        #expect(c.request("fn parse").query == "fn parse")
        _ = c.request("")
        #expect(c.request("fn parse").mode == "symbol")
    }
    @Test func testPatterns() {
        #expect(
            within("fn a() { foo(1, b(2)); é😀; foo(\n  3, 4); foo(5) }", "rust", "foo($A, $B)", "pattern")
                == ["1:foo(1, b(2))", "1:foo(\n  3, 4)"].map { $0 })
        #expect(
            within("fn a() { foo(1, b(2)) }", "rust", "foo($A, $B)", "pattern", with: "bar($B, $A)") == ["bar(b(2), 1)"]
        )
        #expect(within("fn a() { foo(foo(1)) }", "rust", "foo($A)", "pattern") == ["1:foo(foo(1))"])
        for (lang, s) in [
            ("go", "package p\nfunc a() { foo(1, 2) }"), ("typescript", "let a = foo(1, 2)"),
            ("tsx", "let a = <b>{foo(1, 2)}</b>"), ("javascript", "foo(1, 2)"),
            ("c", "int a() { int b = foo(1, 2); foo(1, 2); }"), ("swift", "func a() { foo(1, 2) }"),
        ] { #expect(within(s, lang, "foo($A, $B)", "pattern").first?.hasSuffix(":foo(1, 2)") == true, "\(lang)") }
        #expect(within("fn a(x: i32) -> u8 { 1 }", "rust", "fn $N($$$P) -> $R { $$$B }", "pattern").count == 1, "fn")
        #expect(within("a { color: red }", "css", "color: $A", "pattern").count == 1, "css")
        #expect(within("a { b { color: $red } }", "scss", "color: $A", "pattern").count == 1, "scss")
        #expect(within("select count(a) from b;", "sql", "count($A)", "pattern") == ["1:count(a)"])
        let l = Language.named("rust")!
        #expect(
            Core.search(text: "// \0\nfoo(1);\n", l, .init(query: "foo($A)", mode: "pattern")).matches.map(\.line) == [
                1
            ])
        #expect(Core.search(text: "", l, .init(query: "foo($A", mode: "pattern")).error != nil)
    }
    @Test func testCodeSearchInTheApp() throws {
        w.searchProject(nil)
        let s = w.activePane.tab!.view as! SearchView
        func go(_ q: String) {
            s.field.stringValue = q
            s.search()
            #expect(spin { !s.isSearching })
        }
        go("fn add")
        #expect(s.excerpts.allMatches.count == 1)
        #expect(s.controls.modes.selectedSegment == 2)
        go("add($A, $B)")
        #expect(s.excerpts.allMatches.count == 2)
        s.with.stringValue = "sum($B, $A)"
        s.replaceAll()
        #expect(s.editor.textView.string.contains("sum(2, 1)"))
        #expect(s.editor.textView.string.contains("sum(4, 3)"))
        #expect(!disk("src/other.rs").contains("sum"))
        try s.excerpts.save()
        #expect(disk("src/other.rs").contains("sum(4, 3)"))
        #expect(disk("src/main.rs").contains("sum(2, 1)"))
        s.excerpts.document.undo.undo()
        try s.excerpts.save()
        #expect(disk("src/other.rs").contains("add(3, 4)"))
        #expect(disk("src/main.rs").contains("add(1, 2)"))
        go("/a(d+)/")
        s.with.stringValue = "o$1"
        s.replaceAll()
        #expect(s.editor.textView.string.contains("odd(1, 2)"))
        s.excerpts.document.undo.undo()
        go("add($A")
        #expect(s.excerpts.allMatches.count == 0)
    }
    @Test func testMoreContext() throws {
        try write("long.rs", (0..<100).map { "// line \($0)" }.joined(separator: "\n"))
        w.searchProject(nil)
        let s = w.activePane.tab!.view as! SearchView
        s.field.stringValue = "/line (40|60)$/"
        s.search()
        #expect(spin { !s.isSearching })
        let x = s.excerpts
        #expect(x.parts.count == 2)
        #expect(!x.expand(0), "the file's name")
        #expect(!x.expand(2), "neither the first line nor the last")
        #expect(x.expand(1))
        #expect(x.sourceLine(1) == 28)
        #expect(x.allMatches.count == 2)
        let gap = x.document.lines.line(at: x.parts[1].header.location)
        #expect(x.expand(gap))
        #expect(x.parts.count == 1, "the parts meet")
        #expect(x.allMatches.map { (x.document.text as NSString).substring(with: $0) } == ["line 40", "line 60"])
        #expect(x.expand(x.document.lines.count - 2))
        #expect(x.parts[0].source.lines.line(at: x.parts[0].range.upperBound) == 72)
    }
    /// Clicking in the results: names, numbers, and the arrows beside them.
    @Test func testClickingResults() throws {
        for n in ["one.rs", "two.rs"] {
            try write(n, (0..<100).map { "// line \($0)" }.joined(separator: "\n") + "\n")
        }
        w.searchProject(nil)
        let s = w.activePane.tab!.view as! SearchView
        s.field.stringValue = "/line (40|60)$/"
        s.search()
        #expect(spin { !s.isSearching })
        let x = s.excerpts, v = s.editor.textView, g = s.editor.gutter
        s.layoutSubtreeIfNeeded()
        func y(_ line: Int) -> CGFloat { v.layoutManager.rectForOffset(x.document.lines.start(line))!.midY }
        func press(_ view: NSView, _ p: NSPoint, _ keys: NSEvent.ModifierFlags = []) throws {
            view.mouseDown(
                with: try #require(
                    NSEvent.mouseEvent(
                        with: .leftMouseDown, location: view.convert(p, to: nil), modifierFlags: keys, timestamp: 0,
                        windowNumber: w.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        func gutter(_ line: Int, arrow: Bool, _ keys: NSEvent.ModifierFlags = []) throws {
            try press(g, .init(x: arrow ? g.bounds.width - 12 : 24, y: y(line) - s.editor.scroll.contentView.bounds.minY), keys)
        }
        func line(_ text: String, last: Bool = false) -> Int {
            x.document.lines.line(at: x.document.text.range(of: text, options: last ? .backwards : []).location)
        }
        func here() -> String {
            let e = w.activePane.editor!
            return "\(e.document.url!.lastPathComponent):\(e.position.line)"
        }
        func isHidden(_ line: Int) -> Bool { y(line) == y(0) }
        // A name opens the file at its first result, and a number at its line.
        try press(v, .init(x: 10, y: y(line("two.rs"))))
        #expect(here() == "two.rs:40")
        w.activePane.select(w.activePane.tabs.firstIndex { $0.view === s }!)
        try gutter(line("line 61", last: true), arrow: false)
        #expect(here() == "two.rs:61")
        w.activePane.select(w.activePane.tabs.firstIndex { $0.view === s }!)
        // The arrow at a name hides the file's results. They are still there to be replaced.
        let second = line("two.rs"), below = y(second)
        try gutter(0, arrow: true)
        #expect(isHidden(3))
        #expect(y(second) < below - 100)
        #expect(!x.isCollapsed(second))
        s.with.stringValue = "LINE"
        s.replaceAll()
        #expect(isHidden(3), "still hidden after a change inside")
        #expect(x.document.text.components(separatedBy: "LINE").count == 5)
        x.document.undo.undo()
        #expect(x.document.text.components(separatedBy: "LINE").count == 1)
        #expect(isHidden(3))
        // Going to a result inside opens it.
        s.editor.reveal(x.document.text.range(of: "line 40"))
        #expect(!isHidden(3))
        #expect(y(second) == below)
        // With ⌥, all of them.
        try gutter(0, arrow: true, .option)
        #expect(isHidden(3))
        #expect(abs(y(second) - (y(0) + v.layoutManager.estimateLineHeight())) <= 1)
        #expect(x.isCollapsed(second))
        // Showing more elsewhere leaves them hidden.
        try gutter(second, arrow: true)
        #expect(!x.isCollapsed(second))
        v.selectionManager.setSelectedRange(.init(location: x.document.lines.start(second + 3), length: 0))
        try gutter(second + 1, arrow: true)
        #expect(isHidden(3))
        #expect(x.sourceLine(second + 1) == 28)
        #expect(x.document.lines.line(at: v.selectedRange().location) == second + 13, "the cursor stays")
        v.selectionManager.setSelectedRange(.init(location: 6, length: 0))
        s.editor.showMore(second + 1)
        #expect(v.selectedRange().location == 6, "beside the name of a hidden file, not inside it")
        // A gap opens from anywhere on its line, until the parts meet.
        let gap = line("⋯", last: true)
        #expect(gap > second)
        try press(v, .init(x: 200, y: y(gap)))
        #expect(line("⋯", last: true) < second)
        // Below the last line, down to the end of the file, where nothing more is offered.
        for _ in 0..<4 {
            v.scrollToRange(.init(location: x.parts.last!.buffer.upperBound, length: 0))
            try gutter(x.document.lines.line(at: x.parts.last!.buffer.upperBound), arrow: true)
        }
        #expect(!x.more(x.document.lines.line(at: x.parts.last!.buffer.upperBound)).down)
        v.unfoldAll(nil)
        #expect(!isHidden(3))
        // The next search starts with everything shown.
        v.foldAll(nil)
        s.search()
        #expect(spin { !s.isSearching })
        #expect(!isHidden(3))
    }
    @Test func testFinderAndHistory() throws {
        #expect(spin { w.files != nil })
        open("src/main.rs")
        open("notes.md")
        let f = FileFinder(w)
        f.show()
        f.type("oth")
        #expect(f.shown.first == "src/other.rs")
        f.type("oth:2")
        f.open(split: false)
        #expect(w.activePane.tab?.name == "other.rs")
        #expect(w.activePane.editor?.position.line == 1)
        w.goBack(nil)
        #expect(w.activePane.tab?.name == "notes.md")
        w.goForward(nil)
        #expect(w.activePane.tab?.name == "other.rs")
    }
    /// The name of the open tab and the line of its cursor.
    private var place: String {
        "\(w.activePane.tab?.name ?? "nothing"):\(w.activePane.tab?.document == nil ? 0 : w.activePane.editor!.position.line)"
    }
    private func numbered(_ n: String...) throws {
        for n in n { try write(n, (0..<200).map { "\(n) line \($0)\n" }.joined()) }
    }
    @Test func testGoingBackFromJumps() throws {
        try numbered("a.txt", "b.txt")
        open("a.txt").reveal(line: 50)
        // To a line of another file, and to one nearby: each is one step.
        w.openFound(dir.appending(path: "b.txt"), at: (100, 0), split: false)
        w.show(.init(url: dir.appending(path: "b.txt"), start: .init(line: 103, column: 0), end: .init()))
        #expect(place == "b.txt:103")
        w.goBack(nil)
        #expect(place == "b.txt:100")
        w.goBack(nil)
        #expect(place == "a.txt:50")
        // Moving a little keeps the way forward.
        w.activePane.editor!.reveal(line: 52)
        w.goForward(nil)
        w.goForward(nil)
        #expect(place == "b.txt:103")
        #expect(!w.history.canGoForward)
        // Text added above moves the places with it, also in a file that isn't shown.
        let a = try Document.at(dir.appending(path: "a.txt"))
        a.replace(.init(location: 0, length: 0), with: "new\nnew\n", from: nil)
        a.finish()
        w.goBack(nil)
        w.goBack(nil)
        #expect(place == "a.txt:54")
    }
    @Test func testGoingBackToTabs() throws {
        try numbered("a.txt", "b.txt", "c.txt")
        w.window!.setContentSize(.init(width: 900, height: 600))
        open("a.txt").reveal(line: 50)
        let s = SearchView(root: dir, query: "")
        w.activePane.insert(Tab(s))
        let b = try Document.at(dir.appending(path: "b.txt"))
        w.open(b, at: b.lines.start(100))
        // Back to the results, and from there to where the search began.
        w.goBack(nil)
        #expect(w.activePane.tab?.view === s)
        w.goBack(nil)
        #expect(place == "a.txt:50")
        w.goForward(nil)
        w.goForward(nil)
        #expect(place == "b.txt:100")
        // Closed results can't be shown again, so they are passed over.
        w.activePane.close(w.activePane.tabs.firstIndex { $0.view === s }!)
        w.goBack(nil)
        #expect(place == "a.txt:50")
        // A tab in another pane is shown there, not opened twice.
        let left = w.activePane!, right = w.split(left, .maxXEdge)
        right.open(dir.appending(path: "c.txt"), keep: true)
        w.goBack(nil)
        #expect(w.activePane === left)
        #expect(place == "a.txt:50")
        #expect(right.tabs.count == 1)
        // The arrows are the window's, so the ones of the other pane do the same.
        right.goForward()
        #expect(w.activePane === right)
        #expect(place == "c.txt:0")
        left.goBack()
        #expect(place == "a.txt:50")
    }
    @Test func testGoingBackToClosedFiles() throws {
        try numbered("a.txt", "b.txt", "c.txt")
        for (n, l) in [("a.txt", 50), ("b.txt", 60), ("c.txt", 70)] {
            w.activePane.open(dir.appending(path: n), keep: false)!.editor!.reveal(line: l)
        }
        #expect(w.activePane.tabs.map(\.name) == ["c.txt"])
        // Passing over a deleted file, and still in the temporary tab.
        try FileManager.default.removeItem(at: dir.appending(path: "b.txt"))
        w.goBack(nil)  // to the top of c.txt, where it opened
        w.goBack(nil)
        #expect(place == "a.txt:50")
        #expect(w.activePane.tabs.map(\.temporary) == [true])
        // With nothing open, the last place comes first.
        w.activePane.close(0)
        #expect(place == "nothing:0")
        #expect(w.history.canGoBack)
        w.goBack(nil)
        #expect(place == "a.txt:50")
    }
    @Test func testGoingBackFromMatches() throws {
        try numbered("a.txt")
        let e = open("a.txt")
        e.reveal(line: 20)
        w.showFind(nil)
        for l in [45, 70, 95] { e.step(to: .init(location: e.document.lines.start(l), length: 3)) }
        #expect(place == "a.txt:95")
        w.goBack(nil)
        #expect(place == "a.txt:20", "the matches on the way are one step")
        w.goForward(nil)
        #expect(place == "a.txt:95")
        // Stopping at a match to do something makes it a place of its own.
        e.step(to: .init(location: e.document.lines.start(120), length: 3))
        type(e.textView, "new")
        e.step(to: .init(location: e.document.lines.start(150), length: 3))
        w.goBack(nil)
        #expect(place == "a.txt:120")
    }
    @Test func testFuzzy() {
        func order(_ t: String, _ n: [String]) -> [String] {
            n.compactMap { x in Fuzzy.match(t, x).map { (x, $0.score) } }.sorted { $0.1 > $1.1 }.map(\.0)
        }
        #expect(
            order("get", ["target", "widget", "forget_it", "getName", "get", "try_get"]) == [
                "get", "getName", "try_get",
            ])
        #expect(order("sN", ["setName", "snap", "assign"]) == ["snap", "setName"])
        #expect(Fuzzy.match("gn", "getName")?.hits == [0, 3])
    }
}
