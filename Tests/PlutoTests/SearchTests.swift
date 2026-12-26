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
