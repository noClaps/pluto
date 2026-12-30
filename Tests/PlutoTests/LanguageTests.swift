import AppKit
import Testing

@testable import CodeEditTextView
@testable import PlutoApp

extension AppTests {
    @Test func testBashBlocks() throws {
        for (before, after) in [
            ("if true; then|", "if true; then\n    |"), ("  then|", "  then\n    |"), ("else|", "else\n    |"),
            ("for i in 1 2; do |", "for i in 1 2; do \n    |"), ("while a\ndo|", "while a\ndo\n    |"),
            ("a() {|", "a() {\n    |"), ("echo do|", "echo do\n|"), ("undo|", "undo\n|"), ("# then|", "# then\n# |"),
            ("fi|", "fi\n|"), ("#!/bin/bash|", "#!/bin/bash\n|"), ("x\n#!a|", "x\n#!a\n#!|"),
        ] {
            let v = try rust(before, "\(UUID().uuidString).sh")
            type(v, "\n")
            #expect(shown(v) == after)
        }
        let v = try rust("let then|", "then.rs")
        type(v, "\n")
        #expect(shown(v) == "let then\n|", "only in Bash")
    }
    @Test func testBashBlocksEnd() throws {
        for (before, typed, after) in [
            ("|", "if a; then\nb\nelse\nc\nfi\nd", "if a; then\n    b\nelse\n    c\nfi\nd|"),
            ("|", "if a; then\nb\nelif c; then\nd\nfi\n", "if a; then\n    b\nelif c; then\n    d\nfi\n|"),
            (
                "|", "for i in 1; do\nif a; then\nb\nfi\ndone < c\n",
                "for i in 1; do\n    if a; then\n        b\n    fi\ndone < c\n|"
            ),
            ("|", "ls | while read x; do\na\ndone; b", "ls | while read x; do\n    a\ndone; b|"),
            ("|", "while a\ndo\nb\ndone\n", "while a\ndo\n    b\ndone\n|"),
            // Not other words that start the same way.
            ("if a; then\n    |", "find b\n", "if a; then\n    find b\n    |"),
            ("if a; then\n    |", "echo fi\n", "if a; then\n    echo fi\n    |"),
            // Moved by hand already.
            ("if a; then\n    b\n|", "fi\n", "if a; then\n    b\nfi\n|"),
            ("a() {\n    if b; then\n        c\n    |", "fi\n", "a() {\n    if b; then\n        c\n    fi\n    |"),
            // What ended in between, or on one line, does not count.
            (
                "if a; then\n    if b; then c; fi\n    if d; then\n        e\n    fi\n    |", "fi\n",
                "if a; then\n    if b; then c; fi\n    if d; then\n        e\n    fi\nfi\n|"
            ),
            ("if a; then\n    # if b\n    |", "fi\n", "if a; then\n    # if b\nfi\n|"),
            ("    |", "fi\n", "    fi\n    |"),
        ] {
            let v = try rust(before, "\(UUID().uuidString).sh")
            type(v, typed)
            #expect(shown(v) == after)
        }
        // One step to undo, and several cursors.
        let v = try rust("if a; then\n    fi|\nif b; then\n    fi|", "undo.sh")
        type(v, "\n")
        #expect(shown(v) == "if a; then\nfi\n|\nif b; then\nfi\n|")
        v._undoManager?.undo()
        #expect(v.string == "if a; then\n    fi\nif b; then\n    fi")
        let o = try rust("if a\n    fi|", "fi.rs")
        type(o, "\n")
        #expect(shown(o) == "if a\n    fi\n    |", "only in Bash")
    }
    @Test func testFilesByName() {
        func language(_ path: String) -> String? { Language.of(URL(fileURLWithPath: "/p/" + path))?.id }
        for (path, id) in [
            (".gitignore", "gitignore"), (".git/info/exclude", "gitignore"), (".prettierignore", "gitignore"),
            (".gitattributes", "gitattributes"), (".gitmodules", "git_config"), (".gitconfig", "git_config"),
            (".git/config", "git_config"), (".config/git/config", "git_config"), (".config/git/ignore", "gitignore"),
            (".git/COMMIT_EDITMSG", "gitcommit"), (".git/MERGE_MSG", "gitcommit"),
            (".git/rebase-merge/git-rebase-todo", "git_rebase"),
            ("a.diff", "diff"), ("0001-a.patch", "diff"),
            ("Makefile", "make"), ("GNUmakefile", "make"), ("a.mk", "make"),
            ("a.json", "json"), ("package.json", "json"), ("a.jsonc", "jsonc"), ("tsconfig.json", "jsonc"),
            ("tsconfig.app.json", "jsonc"), (".vscode/settings.json", "jsonc"), ("bun.lock", "jsonc"),
        ] { #expect(language(path) == id, "\(path)") }
        for path in ["config", "ssh/config", "a.git/config", "exclude", "ignore", "git/other"] {
            #expect(language(path) == nil, "\(path)")
        }
        #expect(language("vscode/settings.json") == "json")
    }
    /// In diff files, and below the message of `git commit -v`.
    @Test func testDiffs() throws {
        let diff = "diff --git a/a.c b/a.c\nindex 1a2b3c4..5d6e7f8 100644\n--- a/a.c\n+++ b/a.c\n@@ -1,3 +1,3 @@\n a\n-old  \n+new  \n \n"
        let line = "# ------------------------ >8 ------------------------\n"
        let message = "Fix it\n\n# On branch main\n" + line + "# Do not modify or remove the line above.\n"
        for (name, text) in [("a.diff", diff), ("COMMIT_EDITMSG", message + diff)] {
            try write(".editorconfig", "root = true\n[*]\ntrim_trailing_whitespace = true\n")
            try write(name, text)
            let e = open(name)
            let d = e.document
            func colour(_ s: String) -> NSColor? {
                let o = (text as NSString).range(of: s).location
                return d.tree?.colours(in: .init(location: o, length: 1), of: d.text, lines: d.lines).last?.1
            }
            #expect(spin { colour("+new") == Theme.tip }, "\(name)")
            #expect(colour("-old") == Theme.caution, "\(name)")
            // Names are not red like strings, which would look deleted.
            #expect(colour("b/a.c\n@@") == Theme.tip, "\(name)")
            #expect(colour("a/a.c\n+++") == Theme.caution, "\(name)")
            #expect(colour("a/a.c b") == Theme.plain, "\(name)")
            #expect(colour("a\n-old") != Theme.tip, "\(name)")
            if name == "a.diff" { #expect(d.tidying().isEmpty, "a patch needs its spaces") }
        }
    }
    /// Recipes only work with tabs, whatever anything else says.
    @Test func testMakefiles() throws {
        try write(".editorconfig", "root = true\n[*]\nindent_style = space\nindent_size = 2\n")
        let v = try rust("all: a.o|", "Makefile")
        #expect(open("Makefile").document.indentation.tabs)
        type(v, "\necho a\necho b")
        #expect(v.string == "all: a.o\n\techo a\n\techo b")
        for line in ["A := b", "A = b:c", ".PHONY: all", "# a: b", "ifeq (a,b)", "\techo a: b"] {
            let u = try rust(line + "|", "\(abs(line.hashValue)).mk")
            type(u, "\n")
            let lead = line.hasPrefix("\t") ? "\t" : line.hasPrefix("#") ? "# " : ""
            #expect(shown(u) == line + "\n" + lead + "|")
        }
        let p = try rust("a:|", "plain")
        #expect(!open("plain").document.indentation.tabs)
        open("plain").document.language = Language.named("make")
        type(p, "\n")
        #expect(shown(p) == "a:\n\t|")
    }
    @Test func testSelectingSyntax() throws {
        func picked(_ v: CodeTextView) -> [String] {
            v.selectionManager.textSelections.map { (v.string as NSString).substring(with: $0.range) }
        }
        var v = try rust("fn a() {\n    f(x|y, \"one two\", z);\n}\n")
        var steps: [[String]] = [picked(v)]
        for _ in 0..<12 {
            v.expandSelection(nil)
            if picked(v) != steps.last { steps.append(picked(v)) }
        }
        #expect(
            steps.map { $0[0] } == [
                "", "xy", "(xy, \"one two\", z)", "f(xy, \"one two\", z)", "f(xy, \"one two\", z);",
                "{\n    f(xy, \"one two\", z);\n}", "fn a() {\n    f(xy, \"one two\", z);\n}", v.string,
            ])
        for s in steps.dropLast().reversed() {
            v.shrinkSelection(nil)
            #expect(picked(v) == s)
        }
        v.shrinkSelection(nil)
        #expect(shown(v) == "fn a() {\n    f(x|y, \"one two\", z);\n}\n")

        // Another selection in between leaves nothing to shrink to.
        v.expandSelection(nil)
        v.selectionManager.setSelectedRange(.init(location: 0, length: 2))
        v.shrinkSelection(nil)
        #expect(picked(v) == ["fn"])

        // In a string, the word comes first.
        v = try rust("fn a() { f(\"on|e two\"); }", "word.rs")
        v.expandSelection(nil)
        #expect(picked(v) == ["one"])
        v.expandSelection(nil)
        #expect(picked(v) == ["one two"])

        // Commas are siblings too, as in Zed. At the end it goes on with what the list is in.
        v = try rust("fn a() { f(|x, y); }", "next.rs")
        v.expandSelection(nil)
        for s in [",", "y", ")", ";"] {
            v.selectNextSibling(nil)
            #expect(picked(v) == [s])
        }
        v.selectPreviousSibling(nil)
        #expect(picked(v) == ["f(x, y)"])

        // Cursors that end up in one place become one.
        v = try rust("fn a() { f(|x, |y); }", "many.rs")
        v.expandSelection(nil)
        #expect(picked(v) == ["x", "y"])
        v.expandSelection(nil)
        #expect(picked(v) == ["(x, y)"])
        v.shrinkSelection(nil)
        #expect(picked(v) == ["x", "y"])

        // Embedded code has its own syntax, and the file's goes on around it.
        v = try rust("<style>\na { color: r|ed; }\n</style>\n", "in.html")
        v.expandSelection(nil)
        #expect(picked(v) == ["red"])
        v.expandSelection(nil)
        #expect(picked(v) == ["color: red;"])
        for _ in 0..<10 where !picked(v)[0].hasPrefix("<style>") { v.expandSelection(nil) }
        #expect(picked(v)[0].hasPrefix("<style>"))

        // Without syntax nothing happens.
        v = try rust("a |b", "plain.txt")
        v.expandSelection(nil)
        v.selectNextSibling(nil)
        #expect(shown(v) == "a |b")
    }
    @Test func testHashbang() throws {
        func language(_ name: String, _ text: String) throws -> String? {
            try write(name, text)
            return open(name).document.language?.id
        }
        #expect(try language("one", "#!/bin/bash\necho a\n") == "bash")
        #expect(try language("two", "#!/usr/bin/env python3\nprint(1)\n") == "python")
        #expect(try language("three", "#!/usr/bin/env -S node --test\n") == "javascript")
        #expect(try language("four.txt", "#!/bin/sh") == "bash")
        #expect(try language("five.py", "#!/bin/bash\n") == "python", "the name comes first")
        #expect(try language("six", "#!/usr/bin/perl\n") == nil)
        #expect(try language("seven", "echo\n#!/bin/bash\n") == nil)
        // While typing, once the line is finished.
        try write("eight", "")
        let e = open("eight")
        type(e.textView, "#!/bin/bash")
        #expect(e.document.language == nil)
        type(e.textView, "\n")
        #expect(e.document.language?.id == "bash")
        #expect(e.textView.string == "#!/bin/bash\n")
        type(e.textView, "if a; then\n")
        #expect(e.textView.string == "#!/bin/bash\nif a; then\n    ")
        // On saving, when no line was finished.
        try write("nine", "")
        let n = open("nine")
        type(n.textView, "#!/usr/bin/env python3")
        w.save(nil)
        #expect(n.document.language?.id == "python")
        // What the user picked stays.
        n.document.choose(nil)
        type(n.textView, "\n")
        w.save(nil)
        #expect(n.document.language == nil)
        // Renaming to a name that says it.
        try write("ten", "#!/bin/bash\n")
        let t = open("ten").document
        t.moved(to: dir.appending(path: "ten.py"))
        #expect(t.language?.id == "python")
        #expect(Document(untitled: "#!/bin/sh\n").language?.id == "bash")
    }
    @Test func testPickedLanguageStays() throws {
        func file(_ p: String) -> URL { dir.appending(path: p).standardizedFileURL.resolvingSymlinksInPath() }
        func language(_ p: String) throws -> String? {
            // Closed first, so that this is what is remembered.
            #expect(Document.loaded(file(p)) == nil, "\(p)")
            return try autoreleasepool { try Document.at(file(p)).language?.id }
        }
        func pick(_ p: String, _ id: String) throws {
            try autoreleasepool { try Document.at(file(p)).choose(Language.named(id)) }
        }
        try write("src/a.conf", "x = 1\n")
        try write("src/b.json", "{}\n")
        try write("run", "#!/bin/bash\n")
        try pick("src/a.conf", "toml")
        try pick("src/b.json", "")
        try pick("run", "python")
        #expect(try language("src/a.conf") == "toml")
        #expect(try language("src/b.json") == nil, "plain text is a choice too")
        #expect(try language("run") == "python")
        // Servers hear of it at once, and only when something changed.
        try autoreleasepool {
            let d = try Document.at(file("run"))
            var heard = 0
            let o = NotificationCenter.default.addObserver(
                forName: Document.languageChanged, object: d, queue: nil
            ) { _ in heard += 1 }
            defer { NotificationCenter.default.removeObserver(o) }
            d.choose(Language.named("rust"))
            d.choose(Language.named("rust"))
            #expect(heard == 1)
        }
        // Picking what it would have been anyway forgets the choice.
        try pick("run", "bash")
        #expect(State.shared.language(file("run")) == nil)
        #expect(try language("run") == "bash")
        // Changed extensions leave the choice alone.
        try autoreleasepool {
            let d = try Document.at(file("src/a.conf"))
            d.extensionsChanged()
            #expect(d.language?.id == "toml")
            // An open file that is renamed.
            try FileManager.default.moveItem(at: file("src/a.conf"), to: file("src/c.conf"))
            d.moved(to: file("src/c.conf"))
            #expect(d.language?.id == "toml")
        }
        #expect(State.shared.language(file("src/a.conf")) == nil)
        // Closed ones in a folder that is renamed.
        try FileManager.default.moveItem(at: file("src"), to: file("new"))
        State.shared.moved(file("src"), to: file("new"))
        #expect(try language("new/c.conf") == "toml")
        #expect(try language("new/b.json") == nil)
        // A name that says another language wins.
        try FileManager.default.moveItem(at: file("new/c.conf"), to: file("new/c.py"))
        State.shared.moved(file("new/c.conf"), to: file("new/c.py"))
        #expect(try language("new/c.py") == "python")
        #expect(State.shared.language(file("new/c.py")) == nil)
        // Untitled ones, when saved under a name that says nothing and when Pluto starts again.
        try autoreleasepool {
            let d = Document(untitled: "a = 1\n")
            d.choose(Language.named("toml"))
            try d.save(as: file("settings"))
        }
        #expect(try language("settings") == "toml")
        let d = Document(untitled: "scratch")
        d.choose(Language.named("rust"))
        w.activePane.insert(Tab(d))
        let s = try JSONDecoder().decode(State.WindowState.self, from: JSONEncoder().encode(w.state))
        let again = ProjectWindow(root: dir, state: s)
        defer { again.window?.close() }
        #expect(again.activePane.editor?.document.language?.id == "rust")
    }
    /// A script without an extension takes part in everything its language has.
    @Test func testHashbangServersAndSearch() throws {
        let i = w.intelligence!
        Toolbox.shared.usePath("/nowhere")
        defer {
            State.shared.trust(dir, false)
            Toolbox.shared.usePath(Self.shellPath)
        }
        i.trust(true)
        try write("run", "")
        let e = open("run")
        #expect(i.offer(e.document) == nil)
        type(e.textView, "#!/usr/bin/env python3\n")
        #expect(i.offer(e.document) == .install(["ty", "ruff"]))
        type(e.textView, "def greet():\npass\n")
        w.save(nil)
        var r = Core.Request()
        r.query = "greet"
        r.mode = "symbol"
        r.scope = "definitions"
        var found: [String] = []
        #expect(
            Core.search(root: dir, r) { m in
                found.append(m.path)
                return true
            } == nil)
        #expect(found == ["run"])
    }
    @Test func testSymbols() {
        let rust =
            "struct Foo { x: i32 }\nfn add(x: i32) -> Foo {\n    let y = x;\n    add(y); m::add(1); s.add; println!(\"add\");\n    Foo { x: y }\n}\ntrait T { fn add(&self); }\nfn g() { if let Some(q) = z { q } }"
        #expect(within(rust, "rust", "add", "symbol", scope: "definitions") == ["2:add", "7:add"])
        #expect(within(rust, "rust", "add", "symbol", kind: "function", scope: "uses") == ["4:add", "4:add"])
        #expect(within(rust, "rust", "add", "symbol").count == 5)
        #expect(within(rust, "rust", "Foo", "symbol", scope: "definitions") == ["1:Foo"])
        #expect(within(rust, "rust", "x", "symbol", kind: "variable", scope: "definitions") == ["1:x", "2:x"])
        #expect(within(rust, "rust", "y", "symbol", scope: "definitions") == ["3:y"])
        #expect(within(rust, "rust", "q", "symbol", scope: "definitions") == ["8:q"])
        #expect(within(rust, "rust", "Some", "symbol", scope: "definitions") == [])
        let defs: [(String, String, String, String)] = [
            (
                "go",
                "package p\ntype A struct { b int }\nfunc (a A) c(d int) { e, f := 1, 2; for g := range f {} }\nvar h = 1",
                "function", "c"
            ),
            (
                "typescript", "class A { b = 1; c(d: number) {} }\nconst e = () => 1; interface F { g: string }",
                "function", "c e"
            ), ("tsx", "function A() { return <B/> }", "function", "A"),
            ("javascript", "const { a, b: c } = d; function e(f) {}; let g = h => h", "function", "e g"),
            (
                "c", "struct a { int b; };\ntypedef struct a A;\nint *c(int d) { int e = d; struct a f; return 0; }",
                "function", "c"
            ),
            (
                "swift", "struct A { var b = 1; func c(d: Int) { let e = d } }\nenum F { case g }\nprotocol H {}",
                "function", "c"
            ),
        ]
        let more: [String: (types: String, variables: String)] = [
            "go": ("A", "a b d e f g h"), "typescript": ("A F", "b d g"), "tsx": ("", ""),
            "javascript": ("", "a c f h"), "c": ("a A", "b d e f"), "swift": ("A F H", "b d e g"),
        ]
        for (lang, s, _, functions) in defs {
            func all(_ kind: String) -> String {
                (UnicodeScalar("a").value...UnicodeScalar("z").value).flatMap {
                    [String(UnicodeScalar($0)!), String(UnicodeScalar($0)!).uppercased()]
                }.filter { !within(s, lang, $0, "symbol", kind: kind, scope: "definitions").isEmpty }.joined(
                    separator: " ")
            }
            #expect(all("function") == functions, "\(lang)")
            #expect(all("type") == more[lang]!.types, "\(lang)")
            #expect(all("variable") == more[lang]!.variables, "\(lang)")
        }
    }
    @Test func testEditorConfig() {
        func hit(_ g: String, _ p: String) -> Bool { Globs([g], .editorConfig).match(p) }
        for (g, yes, no) in [
            ("*.{js,ts}", "/a/x.ts", "/x.tsx"), ("{1..3}.txt", "/2.txt", "/4.txt"), ("{3..-1}.txt", "/-1.txt", "/-2.txt"),
            ("a/**/b.c", "/a/b.c", "/ab.c"), ("a/**/b.c", "/a/x/y/b.c", "/a/xb.c"), ("lib/**.js", "/lib/x/y.js", "/x.js"),
            ("{one}.md", "/{one}.md", "/one.md"), ("{a,{one}}.md", "/{one}.md", "/one.md"), ("{a.md", "/{a.md", "/a.md"),
            ("{a,{b,c}}.md", "/c.md", "/{b.md"), ("[!a]b.y", "/bb.y", "/ab.y"), ("[!a]b", "/bb", "/b"), ("[ab.y", "/[ab.y", "/a.y"),
            (#"a\*b.c"#, "/a*b.c", "/axb.c"), (#"\{a,b}"#, "/{a,b}", "/a"), ("/top.x", "/top.x", "/in/top.x"),
            ("*/*", "/a/b", "/ab"), ("*/*", "/b/a", "/a"), ("Makefile", "/x/Makefile", "/x/Makefiles"),
        ] {
            #expect(hit(g, yes), "\(g) \(yes)")
            #expect(!hit(g, no), "\(g) \(no)")
        }
    }
    @Test func testGlobs() {
        func hit(_ g: String, _ p: String) -> Bool {
            Globs([g], .server).match(p)
        }
        #expect(hit("**/*.{go,mod}", "/a/b/x.go"))
        #expect(!hit("**/*.go", "/a/x.gob"))
        #expect(hit("/a/**/Cargo.toml", "/a/Cargo.toml"))
        #expect(!hit("/a/*.rs", "/a/b/c.rs"))
        #expect(hit("**/tsconfig.json", "/a/tsconfig.json"))
        #expect(hit("src/*.py", "/a/src/x.py"))
        #expect(hit("**/[!a]x.py", "/a/bx.py"))
        #expect(!hit("**/[!a]x.py", "/a/ax.py"))
        #expect(hit("**/*.{ts,js}{,x}", "/a/b.tsx"))
        #expect(!hit("**/{a", "/a/{a"))
        #expect(hit("{**/*.rs,**/Cargo.toml}", "/a/b/Cargo.toml"))
        #expect(hit("{/a/x,/b/**}", "/b/c/d"))
        #expect(!hit("{/a/x,/b/**}", "/a/b"))
        #expect(hit("/a/{b}/*", "/a/b/c"))
        #expect(hit("**/?.py", "/a/é.py"))
        #expect(!hit("/a/b**", "/a/bc/d"))
        // Several at once, also when one makes no sense.
        let some = Globs(["/a/b/**/*.rs", "**/[", "/a/c.d", "*.go", "}"], .server)
        for (p, yes) in [
            ("/a/b/c/d.rs", true), ("/a/b/d.rs", true), ("/a/x/d.rs", false), ("/a/c.d", true), ("/a/cxd", false),
            ("/x/y.go", true), ("/x/[", false), ("/x/}", false),
        ] { #expect(some.match(p) == yes, "\(p)") }
        #expect(!Globs([], .server).match("/a"))
    }
    @Test func testEveryLanguageColours() throws {
        for l in Language.all {
            let s = Syntax(l)!
            let t = "a = \"b\" # // <p>1</p>\n" as NSString
            s.parse(t)
            _ = s.colours(in: .init(location: 0, length: t.length), of: t, lines: LineIndex(t))
        }
        let e = open("src/main.rs")
        #expect(
            spin {
                e.colour()
                return e.document.storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                    === Theme.keyword
            })
    }
    @Test func testExtensionsChange() throws {
        defer { Settings.forget() }
        try write("a.foo", "fn main() {}\n")
        let e = open("a.foo")
        #expect(e.document.language == nil)
        Settings.change { $0.languages["rust", default: .init()].extensions = ["rs", "foo"] }
        #expect(e.document.language?.id == "rust")
        e.colour()
        #expect(
            e.document.storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor === Theme.keyword)
        Settings.change { $0.languages["rust"] = nil }
        #expect(e.document.language == nil)
        e.colour()
        #expect(e.document.storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor === Theme.plain)
    }
}
