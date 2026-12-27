import AppKit
import XCTest

@testable import PlutoApp

extension AppTests {
    func testProjectSearch() throws {
        let e = open("src/main.rs")
        w.searchProject(nil)
        let s = w.activePane.tab!.view as! SearchView
        s.field.stringValue = "add"
        s.search()
        XCTAssertTrue(spin { !s.isSearching })
        XCTAssertEqual(s.excerpts.allMatches.count, 3)
        let v = s.editor.textView
        let r = s.excerpts.allMatches.last!
        XCTAssertEqual((v.string as NSString).substring(with: r), "add")
        v.selectionManager.setSelectedRange(r)
        type(v, "sum")
        XCTAssertFalse(disk("src/other.rs").contains("sum"))
        XCTAssertTrue(s.excerpts.isDirty)
        w.activePane.select(0)
        XCTAssertTrue(disk("src/other.rs").contains("sum(3, 4)"))
        w.activePane.select(1)
        let header = v.string
        v.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        type(v, "q")
        XCTAssertEqual(v.string, header, "headers are read-only")
        let n = v.string.count
        e.textView.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        type(e.textView, "pub ")
        XCTAssertEqual(v.string.count, n + 4, "edits elsewhere show up")
    }
    func testFind() throws {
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
        XCTAssertEqual(e.textView.matches.count, 2)
        f[1].stringValue = "sum"
        bar.replaceAll()
        XCTAssertFalse(e.textView.string.contains("add"))
        e.document.undo.undo()
        XCTAssertTrue(e.textView.string.contains("add(1"))
        XCTAssertTrue(e.textView.string.contains("fn add"))
    }
    /// The highlights stay on their text while an edit waits for the next search, also when the text is drawn by then.
    func testFindFollowsEdits() throws {
        try write("Makefile", "gallery:\n\techo gallery\n\techo gallery\n")
        let e = open("Makefile")
        let v = e.textView
        w.window!.layoutIfNeeded()
        w.showFind(nil)
        func find(_ v: NSView) -> FindBar? { (v as? FindBar) ?? v.subviews.lazy.compactMap(find).first }
        func field(_ v: NSView) -> NSSearchField? { (v as? NSSearchField) ?? v.subviews.lazy.compactMap(field).first }
        let bar = try XCTUnwrap(find(w.window!.contentView!))
        let f = try XCTUnwrap(field(bar))
        f.stringValue = "gallery"
        bar.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: f))
        XCTAssertEqual(v.matches.count, 3)
        func check(_ n: Int, _ what: String) throws {
            let found = v.matches.map { (v.string as NSString).substring(with: $0) }
            XCTAssertEqual(found, .init(repeating: "gallery", count: n), what)
            let b = try XCTUnwrap(v.bitmapImageRepForCachingDisplay(in: v.visibleRect))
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
        XCTAssertTrue(spin { v.matches.count > 1 }, "the next search finds it again")
    }
    func testRangesFollowEdits() {
        func at(_ a: [(Int, Int)]) -> [NSRange] { a.map { .init(location: $0.0, length: $0.1) } }
        func after(_ r: NSRange, _ n: Int) -> [NSRange] {
            var a = at([(2, 3), (5, 3), (10, 2)])
            a.follow(r, by: n - r.length)
            return a
        }
        XCTAssertEqual(after(.init(location: 0, length: 0), 4), at([(6, 3), (9, 3), (14, 2)]))
        XCTAssertEqual(after(.init(location: 5, length: 0), 1), at([(2, 3), (6, 3), (11, 2)]), "between two")
        XCTAssertEqual(after(.init(location: 6, length: 0), 1), at([(2, 3), (11, 2)]), "inside one")
        XCTAssertEqual(after(.init(location: 4, length: 2), 0), at([(8, 2)]), "over two")
        XCTAssertEqual(after(.init(location: 8, length: 2), 2), at([(2, 3), (5, 3), (10, 2)]), "in a gap")
        XCTAssertEqual(after(.init(location: 0, length: 12), 0), [])
        XCTAssertEqual(after(.init(location: 12, length: 0), 5), at([(2, 3), (5, 3), (10, 2)]), "after all")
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
    func testGuessingModes() {
        for (q, m) in [
            ("foo", .text), ("a $5 bill", .text), ("$HOMEdir", .text), ("foo($A)", .pattern), ("f($$$ARGS)", .pattern),
            ("/a+/", .regex), ("/", .text), ("//", .text), ("a/b/", .text), ("fn parse", .symbol),
            ("struct Lexer", .symbol), ("fn", .text), ("the class of", .text), ("fn parse(", .text),
        ] as [(String, SearchMode)] { XCTAssertEqual(SearchMode.guess(q), m, q) }
        let c = SearchControls()
        XCTAssertEqual(c.request("fn parse").query, "parse")
        XCTAssertEqual(c.request("fn parse").kind, "function")
        XCTAssertEqual(c.request("/a+/").query, "a+")
        XCTAssertEqual(c.modes.selectedSegment, 1)
        c.choose(.text)
        XCTAssertEqual(c.request("fn parse").query, "fn parse")
        _ = c.request("")
        XCTAssertEqual(c.request("fn parse").mode, "symbol")
    }
    func testPatterns() {
        XCTAssertEqual(
            within("fn a() { foo(1, b(2)); é😀; foo(\n  3, 4); foo(5) }", "rust", "foo($A, $B)", "pattern"),
            ["1:foo(1, b(2))", "1:foo(\n  3, 4)"].map { $0 })
        XCTAssertEqual(
            within("fn a() { foo(1, b(2)) }", "rust", "foo($A, $B)", "pattern", with: "bar($B, $A)"), ["bar(b(2), 1)"])
        XCTAssertEqual(within("fn a() { foo(foo(1)) }", "rust", "foo($A)", "pattern"), ["1:foo(foo(1))"])
        for (lang, s) in [
            ("go", "package p\nfunc a() { foo(1, 2) }"), ("typescript", "let a = foo(1, 2)"),
            ("tsx", "let a = <b>{foo(1, 2)}</b>"), ("javascript", "foo(1, 2)"),
            ("c", "int a() { int b = foo(1, 2); foo(1, 2); }"), ("swift", "func a() { foo(1, 2) }"),
        ] { XCTAssertEqual(within(s, lang, "foo($A, $B)", "pattern").first?.hasSuffix(":foo(1, 2)"), true, lang) }
        XCTAssertEqual(
            within("fn a(x: i32) -> u8 { 1 }", "rust", "fn $N($$$P) -> $R { $$$B }", "pattern").count, 1, "fn")
        XCTAssertEqual(within("a { color: red }", "css", "color: $A", "pattern").count, 1, "css")
        XCTAssertEqual(within("a { b { color: $red } }", "scss", "color: $A", "pattern").count, 1, "scss")
        XCTAssertEqual(within("select count(a) from b;", "sql", "count($A)", "pattern"), ["1:count(a)"])
        let l = Language.named("rust")!
        XCTAssertNotNil(Core.search(text: "", l, .init(query: "foo($A", mode: "pattern")).error)
    }
    func testCodeSearchInTheApp() throws {
        w.searchProject(nil)
        let s = w.activePane.tab!.view as! SearchView
        func go(_ q: String) {
            s.field.stringValue = q
            s.search()
            XCTAssertTrue(spin { !s.isSearching })
        }
        go("fn add")
        XCTAssertEqual(s.excerpts.allMatches.count, 1)
        XCTAssertEqual(s.controls.modes.selectedSegment, 2)
        go("add($A, $B)")
        XCTAssertEqual(s.excerpts.allMatches.count, 2)
        s.with.stringValue = "sum($B, $A)"
        s.replaceAll()
        XCTAssertTrue(s.editor.textView.string.contains("sum(2, 1)"))
        XCTAssertTrue(s.editor.textView.string.contains("sum(4, 3)"))
        XCTAssertFalse(disk("src/other.rs").contains("sum"))
        try s.excerpts.save()
        XCTAssertTrue(disk("src/other.rs").contains("sum(4, 3)"))
        XCTAssertTrue(disk("src/main.rs").contains("sum(2, 1)"))
        s.excerpts.document.undo.undo()
        try s.excerpts.save()
        XCTAssertTrue(disk("src/other.rs").contains("add(3, 4)"))
        XCTAssertTrue(disk("src/main.rs").contains("add(1, 2)"))
        go("/a(d+)/")
        s.with.stringValue = "o$1"
        s.replaceAll()
        XCTAssertTrue(s.editor.textView.string.contains("odd(1, 2)"))
        s.excerpts.document.undo.undo()
        go("add($A")
        XCTAssertEqual(s.excerpts.allMatches.count, 0)
    }
    func testMoreContext() throws {
        try write("long.rs", (0..<100).map { "// line \($0)" }.joined(separator: "\n"))
        w.searchProject(nil)
        let s = w.activePane.tab!.view as! SearchView
        s.field.stringValue = "/line (40|60)$/"
        s.search()
        XCTAssertTrue(spin { !s.isSearching })
        let x = s.excerpts
        XCTAssertEqual(x.parts.count, 2)
        XCTAssertTrue(x.expand(header: 0))
        XCTAssertEqual(x.sourceLine(1), 28)
        XCTAssertEqual(x.allMatches.count, 2)
        let gap = x.document.lines.line(at: x.parts[1].header.location)
        XCTAssertTrue(x.expand(header: gap))
        XCTAssertEqual(x.parts.count, 1, "the parts meet")
        XCTAssertEqual(x.allMatches.map { (x.document.text as NSString).substring(with: $0) }, ["line 40", "line 60"])
        XCTAssertTrue(x.expandBelow(line: x.document.lines.count - 2))
        XCTAssertEqual(x.parts[0].source.lines.line(at: x.parts[0].range.upperBound), 72)
    }
    func testFinderAndHistory() throws {
        XCTAssertTrue(spin { w.files != nil })
        open("src/main.rs")
        open("notes.md")
        let f = FileFinder(w)
        f.show()
        f.type("oth")
        XCTAssertEqual(f.shown.first, "src/other.rs")
        f.type("oth:2")
        f.open(split: false)
        XCTAssertEqual(w.activePane.tab?.name, "other.rs")
        XCTAssertEqual(w.activePane.editor?.position.line, 1)
        w.goBack(nil)
        XCTAssertEqual(w.activePane.tab?.name, "notes.md")
        w.goForward(nil)
        XCTAssertEqual(w.activePane.tab?.name, "other.rs")
    }
    func testFuzzy() {
        func order(_ t: String, _ n: [String]) -> [String] {
            n.compactMap { x in Fuzzy.match(t, x).map { (x, $0.score) } }.sorted { $0.1 > $1.1 }.map(\.0)
        }
        XCTAssertEqual(
            order("get", ["target", "widget", "forget_it", "getName", "get", "try_get"]), ["get", "getName", "try_get"])
        XCTAssertEqual(order("sN", ["setName", "snap", "assign"]), ["snap", "setName"])
        XCTAssertEqual(Fuzzy.match("gn", "getName")?.hits, [0, 3])
    }
}
