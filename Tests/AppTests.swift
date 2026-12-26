import AppKit
import XCTest

@testable import CodeEditTextView
@testable import PlutoApp

final class AppTests: XCTestCase {
    var dir: URL!, w: ProjectWindow!
    override class func setUp() {
        setenv(
            "PLUTO_STATE",
            ProcessInfo.processInfo.environment["PLUTO_DOWNLOADS"] ?? NSTemporaryDirectory()
                + "pluto-state-\(UUID().uuidString)", 1)
        setenv("SHELL", "/bin/zsh", 1)  // whose prompts the terminal knows best
        NSApplication.shared.setActivationPolicy(.accessory)
        Unseen.start()
        LiveMarkdown.isDragging = { false }
    }
    static let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    /// The ones scripts/test.sh downloaded.
    private static func useGrammars() throws {
        guard Grammars.countsStarts else { return }
        Grammars.countsStarts = false
        let fm = FileManager.default
        let from = repo.appending(path: "build/grammars")
        try fm.createDirectory(at: Toolbox.folder, withIntermediateDirectories: true)
        for n in try fm.contentsOfDirectory(atPath: from.path) where n.hasPrefix(Grammars.prefix) {
            let to = Toolbox.folder.appending(path: n)
            if !fm.fileExists(atPath: to.path) {
                try fm.createSymbolicLink(at: to, withDestinationURL: from.appending(path: n))
            }
        }
        Grammars.load()
        for l in Language.all { XCTAssertNotNil(l.grammar, "\(l.id) is missing. scripts/test.sh downloads it.") }
    }
    override func setUpWithError() throws {
        try Self.useGrammars()
        if ProcessInfo.processInfo.environment["PLUTO_SPEED"] == nil { Document.patience = 2 }  // so that colours are there right after an edit
        dir = URL(filePath: NSTemporaryDirectory()).appending(path: "pluto-test-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir.appending(path: "src"), withIntermediateDirectories: true)
        try write(
            "src/main.rs",
            "fn main() {\n    let total = add(1, 2);\n    println!(\"{}\", total);\n}\n\nfn add(a: i32, b: i32) -> i32 {\n    a + b\n}\n"
        )
        try write("src/other.rs", "fn other() {\n    add(3, 4);\n}\n")
        try write("notes.md", "# Notes\n\n- one\n")
        State.shared.trust(dir, false)
        w = ProjectWindow(root: dir)
    }
    override func tearDown() {
        w.window?.close()
        w = nil
    }
    func write(_ p: String, _ s: String) throws {
        try s.write(to: dir.appending(path: p), atomically: true, encoding: .utf8)
    }
    func disk(_ p: String) -> String {
        (try? String(contentsOf: dir.appending(path: p), encoding: .utf8)) ?? "<missing>"
    }
    /// Waits up to `t` seconds, or longer on GitHub's slower machines.
    func spin(_ t: Double = 5, until f: () -> Bool) -> Bool {
        let end = Date() + (t >= 2 && ProcessInfo.processInfo.environment["CI"] != nil ? t * 4 : t)
        while !f() {
            if Date() > end { return false }
            RunLoop.main.run(until: Date() + 0.02)
        }
        return true
    }
    @discardableResult func open(_ p: String) -> EditorView {
        w.activePane.open(dir.appending(path: p), keep: true)!.editor!
    }
    /// A Rust file holding `s`, with the cursor (or cursors) where each | is.
    func rust(_ s: String, _ name: String = "t.rs") throws -> CodeTextView {
        let parts = s.components(separatedBy: "|")
        try write(name, parts.joined())
        let v = open(name).textView
        var at = 0
        let r = parts.dropLast().map { p -> NSRange in
            at += p.utf16.count
            return .init(location: at, length: 0)
        }
        v.selectionManager.setSelectedRanges(r)
        return v
    }
    /// The text with | at every cursor.
    func shown(_ v: CodeTextView) -> String {
        let s = NSMutableString(string: v.string)
        for r in v.selectionManager.textSelections.map(\.range).reversed() { s.insert("|", at: r.upperBound) }
        return s as String
    }
    func type(_ v: CodeTextView, _ s: String) {
        for c in s {
            c == "\n"
                ? v.insertNewline(nil)
                : v.insertText(String(c), replacementRange: .init(location: NSNotFound, length: 0))
        }
    }

    func testBashBlocks() throws {
        for (before, after) in [
            ("if true; then|", "if true; then\n    |"), ("  then|", "  then\n    |"), ("else|", "else\n    |"),
            ("for i in 1 2; do |", "for i in 1 2; do \n    |"), ("while a\ndo|", "while a\ndo\n    |"),
            ("a() {|", "a() {\n    |"), ("echo do|", "echo do\n|"), ("undo|", "undo\n|"), ("# then|", "# then\n# |"),
            ("fi|", "fi\n|"), ("#!/bin/bash|", "#!/bin/bash\n|"), ("x\n#!a|", "x\n#!a\n#!|"),
        ] {
            let v = try rust(before, "\(UUID().uuidString).sh")
            type(v, "\n")
            XCTAssertEqual(shown(v), after)
        }
        let v = try rust("let then|", "then.rs")
        type(v, "\n")
        XCTAssertEqual(shown(v), "let then\n|", "only in Bash")
    }
    func testBashBlocksEnd() throws {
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
            XCTAssertEqual(shown(v), after)
        }
        // One step to undo, and several cursors.
        let v = try rust("if a; then\n    fi|\nif b; then\n    fi|", "undo.sh")
        type(v, "\n")
        XCTAssertEqual(shown(v), "if a; then\nfi\n|\nif b; then\nfi\n|")
        v._undoManager?.undo()
        XCTAssertEqual(v.string, "if a; then\n    fi\nif b; then\n    fi")
        let o = try rust("if a\n    fi|", "fi.rs")
        type(o, "\n")
        XCTAssertEqual(shown(o), "if a\n    fi\n    |", "only in Bash")
    }
    func testFilesByName() {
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
        ] { XCTAssertEqual(language(path), id, path) }
        for path in ["config", "ssh/config", "a.git/config", "exclude", "ignore", "git/other"] {
            XCTAssertNil(language(path), path)
        }
        XCTAssertEqual(language("vscode/settings.json"), "json")
    }
    /// In diff files, and below the message of `git commit -v`.
    func testDiffs() throws {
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
            XCTAssertTrue(spin { colour("+new") == Theme.tip }, name)
            XCTAssertEqual(colour("-old"), Theme.caution, name)
            // Names are not red like strings, which would look deleted.
            XCTAssertEqual(colour("b/a.c\n@@"), Theme.tip, name)
            XCTAssertEqual(colour("a/a.c\n+++"), Theme.caution, name)
            XCTAssertEqual(colour("a/a.c b"), Theme.plain, name)
            XCTAssertNotEqual(colour("a\n-old"), Theme.tip, name)
            if name == "a.diff" { XCTAssertTrue(d.tidying().isEmpty, "a patch needs its spaces") }
        }
    }
    /// Recipes only work with tabs, whatever anything else says.
    func testMakefiles() throws {
        try write(".editorconfig", "root = true\n[*]\nindent_style = space\nindent_size = 2\n")
        let v = try rust("all: a.o|", "Makefile")
        XCTAssertTrue(open("Makefile").document.indentation.tabs)
        type(v, "\necho a\necho b")
        XCTAssertEqual(v.string, "all: a.o\n\techo a\n\techo b")
        for line in ["A := b", "A = b:c", ".PHONY: all", "# a: b", "ifeq (a,b)", "\techo a: b"] {
            let u = try rust(line + "|", "\(abs(line.hashValue)).mk")
            type(u, "\n")
            let lead = line.hasPrefix("\t") ? "\t" : line.hasPrefix("#") ? "# " : ""
            XCTAssertEqual(shown(u), line + "\n" + lead + "|")
        }
        let p = try rust("a:|", "plain")
        XCTAssertFalse(open("plain").document.indentation.tabs)
        open("plain").document.language = Language.named("make")
        type(p, "\n")
        XCTAssertEqual(shown(p), "a:\n\t|")
    }
    func testSelectingSyntax() throws {
        func picked(_ v: CodeTextView) -> [String] {
            v.selectionManager.textSelections.map { (v.string as NSString).substring(with: $0.range) }
        }
        var v = try rust("fn a() {\n    f(x|y, \"one two\", z);\n}\n")
        var steps: [[String]] = [picked(v)]
        for _ in 0..<12 {
            v.expandSelection(nil)
            if picked(v) != steps.last { steps.append(picked(v)) }
        }
        XCTAssertEqual(
            steps.map { $0[0] },
            [
                "", "xy", "(xy, \"one two\", z)", "f(xy, \"one two\", z)", "f(xy, \"one two\", z);",
                "{\n    f(xy, \"one two\", z);\n}", "fn a() {\n    f(xy, \"one two\", z);\n}", v.string,
            ])
        for s in steps.dropLast().reversed() {
            v.shrinkSelection(nil)
            XCTAssertEqual(picked(v), s)
        }
        v.shrinkSelection(nil)
        XCTAssertEqual(shown(v), "fn a() {\n    f(x|y, \"one two\", z);\n}\n")

        // Another selection in between leaves nothing to shrink to.
        v.expandSelection(nil)
        v.selectionManager.setSelectedRange(.init(location: 0, length: 2))
        v.shrinkSelection(nil)
        XCTAssertEqual(picked(v), ["fn"])

        // In a string, the word comes first.
        v = try rust("fn a() { f(\"on|e two\"); }", "word.rs")
        v.expandSelection(nil)
        XCTAssertEqual(picked(v), ["one"])
        v.expandSelection(nil)
        XCTAssertEqual(picked(v), ["one two"])

        // Commas are siblings too, as in Zed. At the end it goes on with what the list is in.
        v = try rust("fn a() { f(|x, y); }", "next.rs")
        v.expandSelection(nil)
        for s in [",", "y", ")", ";"] {
            v.selectNextSibling(nil)
            XCTAssertEqual(picked(v), [s])
        }
        v.selectPreviousSibling(nil)
        XCTAssertEqual(picked(v), ["f(x, y)"])

        // Cursors that end up in one place become one.
        v = try rust("fn a() { f(|x, |y); }", "many.rs")
        v.expandSelection(nil)
        XCTAssertEqual(picked(v), ["x", "y"])
        v.expandSelection(nil)
        XCTAssertEqual(picked(v), ["(x, y)"])
        v.shrinkSelection(nil)
        XCTAssertEqual(picked(v), ["x", "y"])

        // Embedded code has its own syntax, and the file's goes on around it.
        v = try rust("<style>\na { color: r|ed; }\n</style>\n", "in.html")
        v.expandSelection(nil)
        XCTAssertEqual(picked(v), ["red"])
        v.expandSelection(nil)
        XCTAssertEqual(picked(v), ["color: red;"])
        for _ in 0..<10 where !picked(v)[0].hasPrefix("<style>") { v.expandSelection(nil) }
        XCTAssertTrue(picked(v)[0].hasPrefix("<style>"))

        // Without syntax nothing happens.
        v = try rust("a |b", "plain.txt")
        v.expandSelection(nil)
        v.selectNextSibling(nil)
        XCTAssertEqual(shown(v), "a |b")
    }
    func testHashbang() throws {
        func language(_ name: String, _ text: String) throws -> String? {
            try write(name, text)
            return open(name).document.language?.id
        }
        XCTAssertEqual(try language("one", "#!/bin/bash\necho a\n"), "bash")
        XCTAssertEqual(try language("two", "#!/usr/bin/env python3\nprint(1)\n"), "python")
        XCTAssertEqual(try language("three", "#!/usr/bin/env -S node --test\n"), "javascript")
        XCTAssertEqual(try language("four.txt", "#!/bin/sh"), "bash")
        XCTAssertEqual(try language("five.py", "#!/bin/bash\n"), "python", "the name comes first")
        XCTAssertNil(try language("six", "#!/usr/bin/perl\n"))
        XCTAssertNil(try language("seven", "echo\n#!/bin/bash\n"))
        // While typing, once the line is finished.
        try write("eight", "")
        let e = open("eight")
        type(e.textView, "#!/bin/bash")
        XCTAssertNil(e.document.language)
        type(e.textView, "\n")
        XCTAssertEqual(e.document.language?.id, "bash")
        XCTAssertEqual(e.textView.string, "#!/bin/bash\n")
        type(e.textView, "if a; then\n")
        XCTAssertEqual(e.textView.string, "#!/bin/bash\nif a; then\n    ")
        // On saving, when no line was finished.
        try write("nine", "")
        let n = open("nine")
        type(n.textView, "#!/usr/bin/env python3")
        w.save(nil)
        XCTAssertEqual(n.document.language?.id, "python")
        // What the user picked stays.
        n.document.choose(nil)
        type(n.textView, "\n")
        w.save(nil)
        XCTAssertNil(n.document.language)
        // Renaming to a name that says it.
        try write("ten", "#!/bin/bash\n")
        let t = open("ten").document
        t.moved(to: dir.appending(path: "ten.py"))
        XCTAssertEqual(t.language?.id, "python")
        XCTAssertEqual(Document(untitled: "#!/bin/sh\n").language?.id, "bash")
    }
    func testPickedLanguageStays() throws {
        func file(_ p: String) -> URL { dir.appending(path: p).standardizedFileURL.resolvingSymlinksInPath() }
        func language(_ p: String) throws -> String? {
            // Closed first, so that this is what is remembered.
            XCTAssertNil(Document.loaded(file(p)), p)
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
        XCTAssertEqual(try language("src/a.conf"), "toml")
        XCTAssertNil(try language("src/b.json"), "plain text is a choice too")
        XCTAssertEqual(try language("run"), "python")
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
            XCTAssertEqual(heard, 1)
        }
        // Picking what it would have been anyway forgets the choice.
        try pick("run", "bash")
        XCTAssertNil(State.shared.language(file("run")))
        XCTAssertEqual(try language("run"), "bash")
        // Changed extensions leave the choice alone.
        try autoreleasepool {
            let d = try Document.at(file("src/a.conf"))
            d.extensionsChanged()
            XCTAssertEqual(d.language?.id, "toml")
            // An open file that is renamed.
            try FileManager.default.moveItem(at: file("src/a.conf"), to: file("src/c.conf"))
            d.moved(to: file("src/c.conf"))
            XCTAssertEqual(d.language?.id, "toml")
        }
        XCTAssertNil(State.shared.language(file("src/a.conf")))
        // Closed ones in a folder that is renamed.
        try FileManager.default.moveItem(at: file("src"), to: file("new"))
        State.shared.moved(file("src"), to: file("new"))
        XCTAssertEqual(try language("new/c.conf"), "toml")
        XCTAssertNil(try language("new/b.json"))
        // A name that says another language wins.
        try FileManager.default.moveItem(at: file("new/c.conf"), to: file("new/c.py"))
        State.shared.moved(file("new/c.conf"), to: file("new/c.py"))
        XCTAssertEqual(try language("new/c.py"), "python")
        XCTAssertNil(State.shared.language(file("new/c.py")))
        // Untitled ones, when saved under a name that says nothing and when Pluto starts again.
        try autoreleasepool {
            let d = Document(untitled: "a = 1\n")
            d.choose(Language.named("toml"))
            try d.save(as: file("settings"))
        }
        XCTAssertEqual(try language("settings"), "toml")
        let d = Document(untitled: "scratch")
        d.choose(Language.named("rust"))
        w.activePane.insert(Tab(d))
        let s = try JSONDecoder().decode(State.WindowState.self, from: JSONEncoder().encode(w.state))
        let again = ProjectWindow(root: dir, state: s)
        defer { again.window?.close() }
        XCTAssertEqual(again.activePane.editor?.document.language?.id, "rust")
    }
    /// A script without an extension takes part in everything its language has.
    func testHashbangServersAndSearch() throws {
        let i = w.intelligence!
        Toolbox.shared.usePath("/nowhere")
        defer {
            State.shared.trust(dir, false)
            Toolbox.shared.usePath(Self.shellPath)
        }
        i.trust(true)
        try write("run", "")
        let e = open("run")
        XCTAssertNil(i.offer(e.document))
        type(e.textView, "#!/usr/bin/env python3\n")
        XCTAssertEqual(i.offer(e.document), .install(["ty", "ruff"]))
        type(e.textView, "def greet():\npass\n")
        w.save(nil)
        var r = Core.Request()
        r.query = "greet"
        r.mode = "symbol"
        r.scope = "definitions"
        var found: [String] = []
        XCTAssertNil(
            Core.search(root: dir, r) { m in
                found.append(m.path)
                return true
            })
        XCTAssertEqual(found, ["run"])
    }

    func testTyping() throws {
        var v = try rust("fn a() |")
        type(v, "{\nlet x = f(1")
        XCTAssertEqual(shown(v), "fn a() {\n    let x = f(1|)\n}")
        type(v, ");")
        XCTAssertEqual(shown(v), "fn a() {\n    let x = f(1);|\n}")
        v = try rust("a|\nb|\n", "b.rs")
        type(v, "(x")
        XCTAssertEqual(shown(v), "a(x|)\nb(x|)\n")
        v._undoManager?.undo()
        XCTAssertFalse(v.string.contains("x"))
        v = try rust("(|)", "c.rs")
        v.deleteBackward(nil)
        XCTAssertEqual(shown(v), "|")
        v = try rust("a\n    b\n        |x", "d.rs")
        v.deleteBackward(nil)
        XCTAssertEqual(shown(v), "a\n    b\n    |x")
        v = try rust("// hi|", "e.rs")
        type(v, "\n")
        XCTAssertEqual(shown(v), "// hi\n// |")
        v = try rust("- one|", "f.md")
        type(v, "\ntwo\n\n")
        XCTAssertEqual(shown(v), "- one\n- two\n|")
        v = try rust("fn a() {\n    x\n    |\n}", "g.rs")
        type(v, "}")
        XCTAssertEqual(shown(v), "fn a() {\n    x\n}|\n}")
        v = try rust("|abc", "h.rs")
        v.selectionManager.setSelectedRange(.init(location: 0, length: 3))
        type(v, "\"")
        XCTAssertEqual(v.string, "\"abc\"")
    }
    func testLineCommands() throws {
        var v = try rust("a\n|b\nc")
        v.moveLinesUp(nil)
        XCTAssertEqual(shown(v), "|b\na\nc")
        v.moveLinesDown(nil)
        v.moveLinesDown(nil)
        XCTAssertEqual(shown(v), "a\nc\n|b")
        v.duplicateLines(nil)
        XCTAssertEqual(shown(v), "a\nc\nb\n|b")
        v.deleteLines(nil)
        XCTAssertEqual(v.string, "a\nc\nb")
        v = try rust("    a|\n    b|", "b.rs")
        v.toggleComment(nil)
        XCTAssertEqual(v.string, "    // a\n    // b")
        v.toggleComment(nil)
        XCTAssertEqual(v.string, "    a\n    b")
        v.indentLines(nil)
        XCTAssertEqual(v.string, "        a\n        b")
        v.outdentLines(nil)
        v.outdentLines(nil)
        XCTAssertEqual(v.string, "a\nb")
        v = try rust("a|\n    b", "c.rs")
        v.joinLines(nil)
        XCTAssertEqual(shown(v), "a| b")
        v.newlineAbove(nil)
        XCTAssertEqual(shown(v), "|\na b")
        v.newlineBelow(nil)
        XCTAssertEqual(shown(v), "\n|\na b")
    }
    func testCursors() throws {
        let v = try rust("fo|o food foo\nfoo")
        v.selectNextOccurrence(nil)
        v.selectNextOccurrence(nil)
        v.selectNextOccurrence(nil)
        XCTAssertEqual(v.selectionManager.textSelections.map(\.range.location), [0, 9, 13])
        type(v, "x")
        XCTAssertEqual(v.string, "x food x\nx")
        let u = try rust("fo|o food foo\nfoo", "u.rs")
        u.selectAllOccurrences(nil)
        XCTAssertEqual(u.selectionManager.textSelections.count, 3)
        let c = try rust("a|b\ncd\nef", "c.rs")
        c.addCursorBelow(nil)
        c.addCursorBelow(nil)
        type(c, "-")
        XCTAssertEqual(c.string, "a-b\nc-d\ne-f")
    }
    func testClipboard() throws {
        let p = NSPasteboard.general
        let before = p.string(forType: .string)
        defer {
            p.clearContents()
            if let before { p.setString(before, forType: .string) }
        }
        let v = try rust("on|e\ntwo")
        v.copy(self)
        v.paste(self)
        XCTAssertEqual(v.string, "one\none\ntwo")
        let m = try rust("|a |b", "m.rs")
        m.selectionManager.setSelectedRanges([.init(location: 0, length: 1), .init(location: 2, length: 1)])
        m.copy(self)
        m.selectionManager.setSelectedRanges([.init(location: 1, length: 0), .init(location: 3, length: 0)])
        m.paste(self)
        XCTAssertEqual(m.string, "aa bb")
    }
    func testFolding() throws {
        let v = open("src/main.rs").textView
        let before = v.layoutManager.estimatedHeight()
        v.toggleFold(line: 0)
        XCTAssertTrue(v.isFolded(0))
        XCTAssertLessThan(v.layoutManager.estimatedHeight(), before - 30)
        v.toggleFold(line: 0)
        XCTAssertEqual(v.layoutManager.estimatedHeight(), before, accuracy: 1)
        v.foldAll(nil)
        XCTAssertTrue(v.isFolded(5))
        v.unfoldAll(nil)
        XCTAssertFalse(v.isFolded(5))
    }
    func testTwoViewsOfOneFile() throws {
        let a = open("src/main.rs")
        let other = w.split(w.activePane, .maxXEdge)
        let b = other.open(dir.appending(path: "src/main.rs"), keep: true)!.editor!
        XCTAssertTrue(a.document === b.document)
        let start = b.textView.string
        b.textView.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        type(b.textView, "// top\n")
        a.textView.selectionManager.setSelectedRange(.init(location: a.document.storage.length, length: 0))
        type(a.textView, "// end")
        XCTAssertEqual(a.textView.string, "// top\n// " + start + "// end")
        XCTAssertEqual(a.textView.layoutManager.lineCount, b.textView.layoutManager.lineCount)
        while b.document.undo.canUndo { b.textView.tryToPerform(NSSelectorFromString("undo:"), with: nil) }
        XCTAssertEqual(a.textView.string, start)
        XCTAssertEqual(b.textView.layoutManager.lineCount, a.document.lines.count)
        XCTAssertEqual(a.textView.layoutManager.lineCount, a.document.lines.count)
    }
    func testSaving() throws {
        let e = open("src/main.rs")
        e.textView.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        type(e.textView, "x  ")
        XCTAssertTrue(e.document.isDirty)
        XCTAssertFalse(w.activePane.tab!.temporary)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: dir.appending(path: "src/main.rs").path)
        open("notes.md")
        XCTAssertTrue(disk("src/main.rs").hasPrefix("x  fn"))
        XCTAssertFalse(e.document.isDirty)
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: dir.appending(path: "src/main.rs").path)[.posixPermissions]
                as? Int, 0o755)
        let v = try rust("a|", "t.rs")
        type(v, "  ")
        w.save(nil)
        XCTAssertEqual(disk("t.rs"), "a\n")
    }
    func testDiskChanges() throws {
        let e = open("src/main.rs")
        _ = spin(1) { false }
        try write("src/main.rs", "fn changed() {}\n")
        XCTAssertTrue(spin { e.textView.string == "fn changed() {}\n" }, "clean file reloads")
        type(e.textView, "z")
        try write("src/main.rs", "theirs\n")
        XCTAssertTrue(
            spin { e.document.conflict == .changed },
            "dirty \(e.document.isDirty) text \(e.textView.string) disk \(disk("src/main.rs")) key \(w.window!.isKeyWindow)"
        )
        w.autosave(w.activePane.tab!)
        XCTAssertEqual(disk("src/main.rs"), "theirs\n", "autosave must not overwrite")
        e.document.takeDisk()
        XCTAssertEqual(e.textView.string, "theirs\n")
        XCTAssertEqual(e.document.conflict, .none)
        try FileManager.default.removeItem(at: dir.appending(path: "src/main.rs"))
        XCTAssertTrue(spin { e.document.conflict == .deleted })
        XCTAssertTrue(w.activePane.strip.items[0].deleted)
    }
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
    func testBreadcrumbs() throws {
        func words(_ v: NSView) -> [String] {
            ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(words)
        }
        let e = open("src/main.rs")
        e.reveal(line: 1)
        XCTAssertTrue(words(w.activePane).contains("main"))
        e.reveal(line: 0, column: 3)
        type(e.textView, "re")
        XCTAssertTrue(spin(2) { words(w.activePane).contains("remain") }, "follows after a pause")
    }
    /// Coming back to a tab shows the same text in the same place, also when it was formatted meanwhile.
    func testScrollWhenSwitchingTabs() throws {
        let words = String(repeating: "many words in one line ", count: 12)
        let text = (0..<30).map { "## Part \($0)\n\n\(words)\n\n* one\n* two `code`\n" }.joined(separator: "\n")
        for (name, language) in [("tab.md", "markdown"), ("tab.txt", "text")] {
            try write(name, text)
            let e = open(name)
            w.window!.layoutIfNeeded()
            let tab = try XCTUnwrap(w.activePane.tab)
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
                XCTAssertEqual(below(e.cursor), before, accuracy: 1, "\(language), cursor at \(part)")

                before = below(e.cursor)
                away {
                    let new = e.document.text.replacingOccurrences(of: "\n\n* one", with: "\n\n\n\n* one") as NSString
                    e.document.apply(Intelligence.changes(from: e.document.text, to: new))
                }
                XCTAssertEqual(below(e.cursor), before, accuracy: 1, "\(language), formatted, cursor at \(part)")
            }
            // With the cursor out of sight, the text in view stays.
            clip.scroll(to: .init(x: 0, y: 700))
            e.scroll.reflectScrolledClipView(clip)
            _ = spin(0.2) { false }
            let first = try XCTUnwrap(e.textView.layoutManager.textLineForPosition(clip.bounds.minY)).range.location
            let before = below(first)
            away {}
            XCTAssertEqual(below(first), before, accuracy: 1, "\(language), cursor out of sight")
        }
    }
    /// The number of a line that is partly scrolled away stays inside the editor.
    func testLineNumbersStayBelowTheBars() throws {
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
            XCTAssertGreaterThan(r.height, 20)
            let b = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: r))
            view.cacheDisplay(in: r, to: b)
            return try XCTUnwrap(b.tiffRepresentation)
        }
        e.scroll.contentView.scroll(to: .zero)
        let before = try above()
        for y in stride(from: 5.0, to: 60, by: 9) {
            e.scroll.contentView.scroll(to: .init(x: 0, y: y))
            e.scroll.reflectScrolledClipView(e.scroll.contentView)
            e.gutter.needsDisplay = true
            _ = spin(0.05) { false }
            XCTAssertEqual(try above(), before, "a number above the editor, scrolled by \(y)")
        }
    }
    /// They don't change with every key: not at the end of a section, and not while the code is unfinished.
    func testBreadcrumbsWhileTyping() throws {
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
            XCTAssertTrue(spin(2) { shows(symbol) }, name)
            for c in typed {
                type(e.textView, String(c))
                XCTAssertTrue(shows(symbol), "\(name): right after \(c)")
                // Long enough for the list to be made anew.
                _ = spin(0.25) { false }
                XCTAssertTrue(shows(symbol), "\(name): a moment after \(c)")
            }
            XCTAssertFalse(shows("…"), name)
        }
        // They still follow the cursor, and what is really gone goes.
        let e = try start("b.rs", "fn first() {\n    a();|\n}\n\nfn second() {}\n")
        XCTAssertTrue(spin(2) { shows("first") })
        type(e.textView, "b(")
        e.reveal(line: 4, column: 4)
        XCTAssertTrue(spin(2) { shows("second") && !shows("first") })
        e.reveal(line: 3)
        XCTAssertTrue(spin(2) { shows("…") && !shows("second") })
        let c = try start("c.rs", "fn first() {}|\n")
        XCTAssertTrue(spin(2) { shows("first") })
        type(c.textView, "\n")
        XCTAssertTrue(spin(2) { shows("…") && !shows("first") }, "past the closing brace")
        type(c.textView, "fn next() {}")
        XCTAssertTrue(spin(2) { shows("next") && !shows("first") })
    }
    func testClosingRightAfterTyping() throws {
        for _ in 0..<5 {
            let n = ProjectWindow(root: dir)
            let e = n.activePane.open(dir.appending(path: "notes.md"), keep: true)!.editor!
            e.reveal(line: 0)
            n.showFind(nil)
            type(e.textView, "a")
            n.searchProject(nil)
            let s = n.activePane.tab!.view as! SearchView
            s.field.stringValue = "add"
            s.search()
            n.autosave(n.activePane.tabs[0])
            n.window?.close()
        }
        _ = spin(1.5) { false }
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
    func testSymbols() {
        let rust =
            "struct Foo { x: i32 }\nfn add(x: i32) -> Foo {\n    let y = x;\n    add(y); m::add(1); s.add; println!(\"add\");\n    Foo { x: y }\n}\ntrait T { fn add(&self); }\nfn g() { if let Some(q) = z { q } }"
        XCTAssertEqual(within(rust, "rust", "add", "symbol", scope: "definitions"), ["2:add", "7:add"])
        XCTAssertEqual(within(rust, "rust", "add", "symbol", kind: "function", scope: "uses"), ["4:add", "4:add"])
        XCTAssertEqual(within(rust, "rust", "add", "symbol").count, 5)
        XCTAssertEqual(within(rust, "rust", "Foo", "symbol", scope: "definitions"), ["1:Foo"])
        XCTAssertEqual(within(rust, "rust", "x", "symbol", kind: "variable", scope: "definitions"), ["1:x", "2:x"])
        XCTAssertEqual(within(rust, "rust", "y", "symbol", scope: "definitions"), ["3:y"])
        XCTAssertEqual(within(rust, "rust", "q", "symbol", scope: "definitions"), ["8:q"])
        XCTAssertEqual(within(rust, "rust", "Some", "symbol", scope: "definitions"), [])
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
            XCTAssertEqual(all("function"), functions, lang)
            XCTAssertEqual(all("type"), more[lang]!.types, lang)
            XCTAssertEqual(all("variable"), more[lang]!.variables, lang)
        }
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
    func git(_ a: String...) throws {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + a
        p.standardOutput = nil
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }
    func testReverting() throws {
        try git("init", "-q")
        try git("add", ".")
        try git("commit", "-qm", "x")
        let before = "a\nb\nc\nd\ne\nf"
        for (i, now) in [
            "a\nB\nc\nd\ne\nf", "a\nb\nd\ne\nf", "b\nc\nd\ne\nf", "a\nb\nc\nd", "a\nb\nc\nd\ne\nf\ng\nh",
            "x\na\nb\nc\nd\ne\nf", "a\nb\nx\ny\nc\nd\ne\nf", "a\nX\nY\nc\nd\ne\nf", "a\nb\nc\nd\ne\nF",
        ].enumerated() {
            let f = "r\(i).txt"
            try write(f, before)
            try git("add", f)
            try git("commit", "-qm", f)
            try write(f, now)
            let e = open(f)
            XCTAssertTrue(spin { !e.hunks.isEmpty }, now)
            XCTAssertEqual(e.hunks.count, 1)
            let h = e.hunks[0]
            let line = min(h.start, e.document.lines.count - 1)
            XCTAssertEqual(e.hunk(at: line), h, now)
            let layout = e.textView.layoutManager!
            let height = layout.estimatedHeight()
            e.changes.toggle([h])
            XCTAssertEqual(
                layout.estimatedHeight(), height + CGFloat(h.oldCount) * layout.estimateLineHeight(), accuracy: 0.01, now)
            e.revert(h)
            XCTAssertEqual(e.textView.string, before, now)
            XCTAssertTrue(spin { e.hunks.isEmpty && e.changes.open.isEmpty })
            XCTAssertEqual(layout.estimatedHeight(), 6 * layout.estimateLineHeight(), accuracy: 0.01, now)
            e.document.undo.undo()
            XCTAssertEqual(e.textView.string, now)
        }
    }
    func testChangesInTheText() throws {
        try git("init", "-q")
        let before = (0..<200).map { "let line\($0) = \($0);" }
        try write("a.rs", before.joined(separator: "\n"))
        try git("add", ".")
        try git("commit", "-qm", "x")
        var now = before
        now[150] = "let line150 = 7;"
        now.removeSubrange(100..<103)
        now.insert(contentsOf: ["// new", "// lines"], at: 50)
        now[10] = "let other = 10;"
        try write("a.rs", now.joined(separator: "\n"))
        let e = open("a.rs")
        let v = e.textView
        let layout = v.layoutManager!
        let h = layout.estimateLineHeight()
        XCTAssertTrue(spin { e.hunks.count == 4 })
        func old() -> [String] {
            v.layoutSubtreeIfNeeded()
            return e.changes.views.compactMap { $0 as? NSTextView }.filter { !$0.isHidden && $0.superview === v }.map(\.string)
        }
        func y(_ line: Int) -> CGFloat { layout.rectForOffset(e.document.lines.start(line))!.minY }

        // The command opens and closes the change with the cursor, and only that.
        e.reveal(line: 10)
        let place = y(10)
        v.toggleChange(nil)
        XCTAssertEqual(e.changes.open.count, 1)
        XCTAssertEqual(old(), ["let line10 = 10;"])
        XCTAssertEqual(y(10), place + h, accuracy: 0.01)
        XCTAssertEqual(y(9), place - h, accuracy: 0.01)
        XCTAssertEqual(v.string, now.joined(separator: "\n"), "the text itself stays as it is")
        // The cursor goes along with its line. It glides there, but not while the screen is asleep.
        w.window!.makeFirstResponder(v)
        v.selectionManager.updateSelectionViews()
        XCTAssertEqual(v.selectionManager.textSelections[0].boundingRect.minY, place + h + 1, accuracy: 0.5)
        // Clicks on old lines are theirs, and the lines around them are found where they are.
        let point = NSPoint(x: 60, y: place + h / 2)
        XCTAssertTrue(v.hitTest(v.convert(point, to: v.superview)) is NSTextView)
        XCTAssertEqual(layout.textOffsetAtPoint(.init(x: 0, y: place + h * 1.5)), e.document.lines.start(10))
        // The cursor passes over them.
        v.moveUp(nil)
        XCTAssertEqual(e.document.lines.line(at: e.cursor), 9)
        v.moveDown(nil)
        XCTAssertEqual(e.document.lines.line(at: e.cursor), 10)
        v.addCursorAbove(nil)
        XCTAssertEqual(v.selectionManager.textSelections.map { e.document.lines.line(at: $0.range.location) }, [9, 10])
        e.reveal(line: 10)
        // They stay with their line while the text changes.
        e.reveal(line: 5)
        v.insertText("let more = 0;\n", replacementRange: .init(location: NSNotFound, length: 0))
        XCTAssertEqual(y(11), place + h * 2, accuracy: 0.01)
        XCTAssertTrue(spin { e.hunks.count == 5 })
        XCTAssertEqual(e.changes.open.map(\.start), [11])
        XCTAssertEqual(old(), ["let line10 = 10;"])
        // Escape closes them.
        v.cancelOperation(nil)
        XCTAssertEqual(old(), [])
        XCTAssertEqual(y(11), place + h, accuracy: 0.01)

        // All at once, with what is seen staying in place.
        e.reveal(line: 151)
        v.layoutSubtreeIfNeeded()
        let seen = y(151) - v.visibleRect.minY
        v.showAllChanges(nil)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(e.changes.open.count, 5)
        XCTAssertEqual(y(151) - v.visibleRect.minY, seen + h, accuracy: 1)
        XCTAssertEqual(layout.estimatedHeight(), CGFloat(200 + 5) * h, accuracy: 0.01)
        // Through all of them, and around.
        var stops: [Int] = []
        for _ in 0..<6 {
            v.nextChange(nil)
            stops.append(e.document.lines.line(at: e.cursor))
        }
        XCTAssertEqual(stops, [5, 11, 51, 103, 150, 5])
        v.previousChange(nil)
        XCTAssertEqual(e.document.lines.line(at: e.cursor), 150)
        v.cancelOperation(nil)
        XCTAssertEqual(layout.estimatedHeight(), 200 * h, accuracy: 0.01)
    }
    func testFoldedChanges() throws {
        try git("init", "-q")
        try write("f.rs", "fn a() {\n    one();\n    two();\n    three();\n}\nfn b() {}\n")
        try git("add", ".")
        try git("commit", "-qm", "x")
        try write("f.rs", "fn a() {\n    one();\n    TWO();\n    three();\n}\nfn b() {}\n")
        let e = open("f.rs")
        let v = e.textView
        let layout = v.layoutManager!
        let h = layout.estimateLineHeight()
        XCTAssertTrue(spin { e.hunks.count == 1 })
        e.changes.open(e.hunks)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(layout.estimatedHeight(), 8 * h, accuracy: 0.01)
        v.toggleFold(line: 0)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(layout.estimatedHeight(), 3 * h, accuracy: 0.01)
        XCTAssertTrue(e.changes.views.allSatisfy { $0.isHidden })
        v.toggleFold(line: 0)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(layout.estimatedHeight(), 8 * h, accuracy: 0.01)
        // Closed while folded.
        v.toggleFold(line: 0)
        e.changes.closeAll()
        v.toggleFold(line: 0)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(layout.estimatedHeight(), 7 * h, accuracy: 0.01)
        // Opening unfolds.
        v.toggleFold(line: 0)
        e.changes.open(e.hunks)
        v.layoutSubtreeIfNeeded()
        XCTAssertFalse(v.isFolded(0))
        XCTAssertEqual(layout.estimatedHeight(), 8 * h, accuracy: 0.01)
    }
    /// The pointer can cross other names on its way to what is shown.
    func testReachingTheHover() throws {
        try write("h.rs", "one two three four\n\n\n\n\n\n")
        let e = open("h.rs")
        let v = e.textView
        v.layoutSubtreeIfNeeded()
        let j = JSON([
            "range": ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 3]], "message": "Wrong",
        ])
        e.document.problems = Marks([(.init(location: 0, length: 3), Problem(j, by: .init(server: "test")))])
        func point(_ o: Int, _ dy: CGFloat = 0) -> NSPoint {
            let r = v.layoutManager.rectForOffset(o)!
            return .init(x: r.midX, y: r.midY + dy)
        }
        e.assist.pointer(at: point(1))
        XCTAssertTrue(spin(2) { e.assist.hovered.contains("Wrong") })
        // Onto the next name, which used to hide it at once.
        e.assist.pointer(at: point(5))
        XCTAssertTrue(e.assist.hovered.contains("Wrong"))
        // Closer and closer for longer than it would stay.
        for i in 1...8 {
            _ = spin(0.1) { false }
            e.assist.pointer(at: point(5, CGFloat(i)))
        }
        XCTAssertTrue(e.assist.hovered.contains("Wrong"))
        // Away from it, and it goes.
        e.assist.pointer(at: point(5, 60))
        e.assist.pointer(at: .init(x: 500, y: 90))
        XCTAssertTrue(e.assist.hovered.contains("Wrong"))
        XCTAssertTrue(spin(2) { e.assist.hovered.isEmpty })
    }
    func testChangedWords() {
        func words(_ a: String, _ b: String) -> [[String]] {
            let d = Changes.differences(a, b)
            return [d.old.map { (a as NSString).substring(with: $0) }, d.new.map { (b as NSString).substring(with: $0) }]
        }
        XCTAssertEqual(words("let a = one(2);", "let a = two(2);"), [["one"], ["two"]])
        XCTAssertEqual(words("a b", "a b"), [[], []])
        XCTAssertEqual(words("f(a)", "f(a, b)"), [[], [", b"]])
        XCTAssertEqual(words("é1 x", "é1 y"), [["x"], ["y"]])
    }
    func testHex() throws {
        XCTAssertEqual(HexView.parse("7f 45 4c"), [0x7f, 0x45, 0x4c])
        XCTAssertEqual(HexView.parse("0x7F45"), [0x7f, 0x45])
        XCTAssertNil(HexView.parse("7f4"))
        XCTAssertNil(HexView.parse("zz"))
        var b = [UInt8](repeating: 0, count: 3_000_000)
        b.replaceSubrange(5..<10, with: Array("Hello".utf8))
        b.replaceSubrange((1 << 20) - 2..<(1 << 20) + 3, with: Array("hELLO".utf8))
        try Data(b).write(to: dir.appending(path: "x.bin"))
        XCTAssertNotNil(w.activePane.open(dir.appending(path: "x.bin"), keep: true))
        let h = try XCTUnwrap(w.activePane.hex)
        w.window!.contentView!.layoutSubtreeIfNeeded()
        XCTAssertTrue(w.window!.firstResponder === h.textView)
        XCTAssertEqual(h.place, "\(3_000_000.formatted()) bytes")
        h.find("hello")
        XCTAssertTrue(spin { h.matches.count == 2 })
        XCTAssertEqual(h.matches, [5..<10, (1 << 20) - 2..<(1 << 20) + 3])
        XCTAssertTrue(spin { h.selection == 5...9 })
        w.findNext(nil)
        XCTAssertEqual(h.selection, (1 << 20) - 2...(1 << 20) + 2)
        w.findNext(nil)
        XCTAssertEqual(h.selection, 5...9)
        h.find("48 65")
        XCTAssertTrue(spin { h.matches == [5..<7] })
        let p = NSPasteboard.general
        let old = p.string(forType: .string)
        defer {
            p.clearContents()
            if let old { p.setString(old, forType: .string) }
        }
        h.textView.perform(#selector(NSText.copy(_:)), with: nil)
        XCTAssertEqual(p.string(forType: .string), "48 65")
        h.textView.perform(NSSelectorFromString("copyText:"), with: nil)
        XCTAssertEqual(p.string(forType: .string), "He")
        try Data([1, 2]).write(to: dir.appending(path: "x.bin"))
        XCTAssertTrue(spin { h.place.hasPrefix("2 ") }, "follows the disk")
        XCTAssertNil(h.selection)
        try Data([0]).write(to: dir.appending(path: "one.bin"))
        w.activePane.open(dir.appending(path: "one.bin"), keep: true)
        XCTAssertEqual(w.activePane.hex!.place, "1 byte")
    }
    /// Slow parses move to the background, and must end up the same as parsing afresh.
    func testColoursAfterFastTyping() throws {
        let v = try rust((0..<3000).map { "fn f\($0)(a: i32) -> i32 { let b = a + \($0); b }\n" }.joined(), "big.rs")
        let e = w.activePane.editor!
        let d = e.document
        v.selectionManager.setSelectedRanges((0..<40).map { .init(location: d.lines.start($0 * 50), length: 0) })
        type(v, "/* x */ struct A; ")
        XCTAssertTrue(
            spin(3) {
                let s = Syntax(d.language!)!
                s.parse(d.text)
                let r = NSRange(location: 0, length: 4000)
                return d.tree!.colours(in: r, of: d.text, lines: d.lines).map(\.0)
                    == s.colours(in: r, of: d.text, lines: d.lines).map(\.0)
            })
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
    func testTabsAndPanes() throws {
        let p = w.activePane!
        p.open(dir.appending(path: "src/main.rs"), keep: false)
        p.open(dir.appending(path: "src/other.rs"), keep: false)
        XCTAssertEqual(p.tabs.map(\.name), ["other.rs"], "temporary tab is reused")
        open("notes.md")
        let q = w.split(p, .maxYEdge)
        XCTAssertTrue(p.drop(p.tabs[0], from: p, .tab(2)))
        XCTAssertEqual(p.tabs.map(\.name), ["notes.md", "other.rs"])
        XCTAssertTrue(q.drop(p.tabs[0], from: p, .whole))
        XCTAssertEqual(q.tabs.map(\.name), ["notes.md"])
        XCTAssertTrue(q.strip.tall)
        XCTAssertFalse(p.strip.tall)
        let r = w.split(q, .maxXEdge)
        XCTAssertTrue(r.drop(p.tabs[0], from: p, .whole))
        XCTAssertEqual(w.allPanes.count, 2)
        q.close(0)
        XCTAssertEqual(w.allPanes.count, 1)
        r.close(0)
        XCTAssertEqual(w.allPanes.count, 1)
        w.reopenTab(nil)
        XCTAssertEqual(w.activePane.tab?.name, "other.rs")
    }
    func testRestoring() throws {
        open("src/main.rs")
        let q = w.split(w.activePane, .maxXEdge)
        q.insert(Tab(Document(untitled: "scratch")))
        q.editor?.reveal(.init(location: 3, length: 0))
        let s = w.state
        let again = ProjectWindow(
            root: dir, state: try JSONDecoder().decode(State.WindowState.self, from: JSONEncoder().encode(s)))
        defer { again.window?.close() }
        XCTAssertEqual(again.allPanes.map { $0.tabs.map(\.name) }, w.allPanes.map { $0.tabs.map(\.name) })
        XCTAssertEqual(again.activePane.editor?.textView.string, "scratch")
        XCTAssertEqual(again.activePane.editor?.cursor, 3)
    }
    func testWrappingAfterResize() throws {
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
            XCTAssertGreaterThan(views.count, 5)
            for (a, b) in zip(views, views.dropFirst()) {
                XCTAssertLessThanOrEqual(a.frame.maxY, b.frame.minY + 0.5, "overlap at \(x)")
            }
            let texts = views.compactMap {
                $0.lineFragment.map { (v.string as NSString).substring(with: $0.documentRange) }
            }
            XCTAssertTrue(v.string.contains(texts.joined()), "\(x): \(texts.prefix(5))")
            for w in views {
                // The space after a word that just fits may hang over the edge, but nothing else.
                var space: CGFloat = 0
                if case .text(let line) = w.lineFragment?.contents.last?.data {
                    space = CTLineGetTrailingWhitespaceWidth(line)
                }
                XCTAssertLessThan(space, 10)
                XCTAssertLessThanOrEqual(
                    w.frame.maxX - space, v.enclosingScrollView!.contentView.bounds.width + 1, "too wide at \(x)")
            }
        }
    }
    /// Run in an optimised build: PLUTO_SPEED=1.
    func testSpeed() throws {
        guard ProcessInfo.processInfo.environment["PLUTO_SPEED"] != nil else { throw XCTSkip("only on request") }
        func ms(_ f: () -> Void) -> Double {
            let t = CACurrentMediaTime()
            f()
            return (CACurrentMediaTime() - t) * 1000
        }
        func frame() {
            w.window!.contentView!.layoutSubtreeIfNeeded()
            w.window!.displayIfNeeded()
            CATransaction.flush()
        }
        func report(_ n: String, _ x: [Double]) {
            let s = x.sorted()
            print(
                String(
                    format: "SPEED %@ median %.2f ms, 95%% %.2f, worst %.2f", n, s[s.count / 2], s[s.count * 95 / 100],
                    s.last!))
        }
        let unit =
            "fn add(a: i32, b: i32) -> i32 {\n    let total = a + b; // sum\n    println!(\"{}\", total);\n    total\n}\n\n"
        for (name, copies) in [("3500 lines", 580), ("10 MB", 100_000)]
        where ProcessInfo.processInfo.environment["PLUTO_ONLY"] == nil || copies > 1000 {
            let file = "big\(copies).rs"
            try write(file, String(repeating: unit, count: copies))
            var v: CodeTextView!
            print(
                String(
                    format: "SPEED %@ open %.0f ms", name,
                    ms {
                        v = open(file).textView
                        frame()
                    }))
            _ = spin(3) { v.editor!.document.tree != nil }
            let mid = (v.string as NSString).range(
                of: "total", options: [], range: .init(location: v.string.utf16.count / 2, length: 1000)
            ).location
            v.editor!.reveal(.init(location: mid, length: 0))
            frame()
            if ProcessInfo.processInfo.environment["PLUTO_SPEED"]?.hasPrefix("profile") ?? false {
                if ProcessInfo.processInfo.environment["PLUTO_SPEED"] == "profile50" {
                    v.selectionManager.setSelectedRanges((0..<50).map { .init(location: $0 * 97, length: 0) })
                    frame()
                }
                try "\(getpid())".write(
                    toFile: NSTemporaryDirectory() + "pluto-profile", atomically: true, encoding: .utf8)
                let end = Date() + 8
                var n = 0
                while Date() < end {
                    type(v, "x")
                    frame()
                    n += 1
                    if ProcessInfo.processInfo.environment["PLUTO_QUIET"] == nil {
                        RunLoop.main.run(until: Date() + 0.001)
                    }
                }
                print("SPEED \(n) keys")
                return
            }
            report(
                name + " typing",
                (0..<60).map { i in
                    let t = ms {
                        type(v, i % 7 == 6 ? " " : "x")
                        frame()
                    }
                    RunLoop.main.run(until: Date() + 0.005)
                    return t
                })
            for (n, c) in [
                ("arrow down", #selector(NSResponder.moveDown(_:))),
                ("arrow right", #selector(NSResponder.moveRight(_:))),
            ] {
                report(
                    name + " " + n,
                    (0..<120).map { _ in
                        let t = ms {
                            v.doCommand(by: c)
                            frame()
                        }
                        RunLoop.main.run(until: Date() + 0.002)
                        return t
                    })
            }
            report(
                name + " scrolling",
                (0..<100).map { i in
                    ms {
                        v.scroll(.init(x: 0, y: CGFloat(i) * 137))
                        frame()
                    }
                })
            v.selectionManager.setSelectedRanges(
                (0..<50).map { .init(location: mid / 97 * 97 / 97 * 0 + $0 * 97, length: 0) })
            frame()
            let each = (0..<30).map { _ in
                ms {
                    type(v, "y")
                    frame()
                }
            }
            report(name + " 50 cursors", each)
            print("SPEED each", each.map { String(format: "%.1f", $0) }.joined(separator: " "))
        }
        print(
            String(
                format: "SPEED window %.0f ms",
                ms {
                    let n = ProjectWindow(root: dir)
                    n.window!.displayIfNeeded()
                    n.window!.close()
                }))
    }
    /// Pictures of a real project, for looking at: PLUTO_SHOTS=folder PLUTO_DEMO=project.
    // MARK: Snippets and math
    func testSnippetSyntax() {
        func text(_ s: String, _ v: [String: String] = [:]) -> String { Snippet(s).expand({ v[$0] }).text }
        XCTAssertEqual(text("fn ${1:name}($2) { $0 }"), "fn name() {  }")
        XCTAssertEqual(text("$1 ${1:a}"), "a a", "mirrors take the default")
        XCTAssertEqual(text("\\$1 \\} \\\\ $"), "$1 } \\ $")
        XCTAssertEqual(text("${1|one,two\\,x|}"), "one")
        XCTAssertEqual(text("${1:a ${2:b}}"), "a b")
        XCTAssertEqual(text("${X:none} $X", ["Y": ""]), "none ")
        XCTAssertEqual(text("${F/(.*)\\.rs/${1:/upcase}/}", ["F": "main.rs"]), "MAIN")
        XCTAssertEqual(text("${F/[_-](\\w)/${1:/capitalize}/g}", ["F": "a_b-c"]), "aBC")
        XCTAssertEqual(text("${F/(x)?.*/${1:+yes}${1:-no}/}", ["F": "q"]), "no")
        let e = Snippet("a {\n\t$1\n}").expand({ _ in nil }, indent: "  ", unit: "    ")
        XCTAssertEqual(e.text, "a {\n      \n  }")
        XCTAssertEqual(e.stops.map(\.index), [1, 0])
        XCTAssertEqual(e.stops[0].range.location, 10)
        XCTAssertEqual(text("${1:{x}"), "{x")
        XCTAssertEqual(text("${oops"), "${oops")
    }
    func key(_ v: CodeTextView, _ s: Selector) { v.doCommand(by: s) }
    let tab = #selector(NSResponder.insertTab(_:)), back = #selector(NSResponder.insertBacktab(_:)),
        enter = #selector(NSResponder.insertNewline(_:))
    func snippets(_ s: String) throws {
        try FileManager.default.createDirectory(at: dir.appending(path: ".pluto"), withIntermediateDirectories: true)
        try write(".pluto/snippets.json", s)
    }
    func testSnippets() throws {
        try snippets(
            #"{ // comments are fine"# + "\n"
                + #""For": {"prefix": "forr", "body": ["for ${1:i} in ${2:items} {", "\t$1;$0", "}"], "scope": "rust"}, "Pick": {"prefix": "pick", "body": "${1|red,green|}!"}, "Guard": {"prefix": "gd", "body": "// $1\nconst ${1/(.*)/${1:/upcase}/} = $0;"},}"#
        )
        var v = try rust("    |")
        type(v, "forr")
        let c = open("t.rs").assist.completion
        XCTAssertEqual(c.shown.map(\.label), ["forr"])
        key(v, tab)
        XCTAssertEqual(v.string, "    for i in items {\n        i;\n    }")
        XCTAssertEqual(v.selectionManager.textSelections.count, 2)
        type(v, "xy")
        XCTAssertEqual(v.string, "    for xy in items {\n        xy;\n    }")
        key(v, tab)
        type(v, "all")
        key(v, back)
        XCTAssertEqual(v.selectionManager.textSelections.count, 2)
        key(v, tab)
        key(v, tab)
        XCTAssertEqual(shown(v), "    for xy in all {\n        xy;|\n    }")
        key(v, tab)
        XCTAssertTrue(v.string.contains("xy; "), "the snippet is over")
        v._undoManager?.undo()
        while v.string.contains("for") { v._undoManager?.undo() }
        XCTAssertTrue(["    ", "    forr"].contains(v.string), v.string)
        v = try rust("|\n|", "p.rs")
        type(v, "gd")
        key(v, enter)
        type(v, "ab")
        key(v, tab)
        XCTAssertEqual(v.string, "// ab\nconst AB = ;\n// ab\nconst AB = ;")
        XCTAssertEqual(v.selectionManager.textSelections.count, 2)
        v = try rust("|", "q.rs")
        type(v, "pick")
        key(v, tab)
        let q = open("q.rs").assist.completion
        XCTAssertEqual(q.shown.map(\.label), ["red", "green"])
        key(v, #selector(NSResponder.moveDown(_:)))
        key(v, tab)
        XCTAssertEqual(v.string, "green!")
        // Wherever the cursor goes, Esc and clicks elsewhere end it.
        v = try rust("|", "r.rs")
        type(v, "forr")
        key(v, #selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(open("r.rs").assist.completion.isOpen)
        key(v, enter)
        XCTAssertEqual(v.string, "forr\n")
    }
    func testMathRanges() {
        func math(_ s: String, latex: Bool = false) -> [String] {
            MathScan.ranges(s as NSString, latex: latex).map {
                ($0.display ? "D:" : "") + (s as NSString).substring(with: $0.range)
            }
        }
        XCTAssertEqual(math("a $x+1$ b $$y$$ `$n$` \\$5 and $z$"), ["x+1", "D:y", "z"])
        XCTAssertEqual(math("costs $5 and $6 today"), [])
        XCTAssertEqual(math("```\n$a$\n```\n$b$"), ["b"])
        XCTAssertEqual(math("$$\na\n\nb"), ["D:\na\n\nb"])
        XCTAssertEqual(
            math("% $a$\n\\(b\\) \\[c\\] $d$ \\begin{align*}e &= f\\end{align*} \\begin{itemize}", latex: true),
            ["b", "D:c", "d", "D:e &= f"])
        XCTAssertEqual(math("$$|$$"), ["D:|"])
        XCTAssertEqual(math("$$"), ["D:"])
        let t = "$\\text{hi there} x$" as NSString
        let r = MathScan.ranges(t, latex: false)
        XCTAssertNil(MathScan.find(r, 9, t))
        XCTAssertNotNil(MathScan.find(r, 18, t))
    }
    func testMathTyping() throws {
        try snippets(
            #"{"alpha": {"prefix": "@a", "body": "\\\\alpha", "auto": true, "math": true}, "sub": {"prefix": "([A-Za-z])(\\d)", "body": "${MATCH_1}_$MATCH_2", "auto": true, "math": true, "regex": true}, "dm": {"prefix": "dm", "body": "$$\n$1\n$$$0", "auto": true, "math": false, "word": true}, "under": {"prefix": "U", "body": "\\\\underbrace{$TM_SELECTED_TEXT}_{$1}$0", "auto": true, "math": true}, "sum": {"prefix": "sum", "body": "\\\\sum_{${1:n}}^{${2:N}} $0", "auto": true, "math": true, "word": true}}"#
        )
        func math(_ s: String, _ typed: String, _ n: String = "m\(Int.random(in: 0..<1_000_000)).md") throws
            -> CodeTextView
        {
            let v = try rust(s, n)
            type(v, typed)
            return v
        }
        XCTAssertEqual(shown(try math("$|$", "@a")), "$\\alpha|$")
        XCTAssertEqual(shown(try math("a |", "@a")), "a @a|")
        XCTAssertEqual(shown(try math("$|$", "x1")), "$x_1|$")
        XCTAssertEqual(shown(try math("$|$", "a+b/")), "$a+\\frac{b}{|}$")
        XCTAssertEqual(shown(try math("$(a+b)|$", "/2")), "$\\frac{a+b}{2|}$")
        XCTAssertEqual(shown(try math("$(a)(b)|$", "/")), "$\\frac{(a)(b)}{|}$")
        XCTAssertEqual(shown(try math("$x_{1}|$", "/")), "$\\frac{x_{1}}{|}$")
        XCTAssertEqual(shown(try math("$e^{a|}$", "/")), "$e^{a/|}$")
        XCTAssertEqual(shown(try math("a|", "/")), "a/|")
        var v = try math("$|$", "a/b")
        key(v, tab)
        XCTAssertEqual(shown(v), "$\\frac{a}{b}|$")
        key(v, tab)
        XCTAssertEqual(shown(v), "$\\frac{a}{b}$|")
        v = try math("$(a|)$", "")
        key(v, tab)
        XCTAssertEqual(shown(v), "$(a)|$")
        v = try math("$$\n\\begin{pmatrix}\na|\n\\end{pmatrix}\n$$", "")
        key(v, tab)
        type(v, "b")
        key(v, enter)
        XCTAssertEqual(shown(v), "$$\n\\begin{pmatrix}\na & b \\\\\n|\n\\end{pmatrix}\n$$")
        v = try math("|", "dm")
        XCTAssertEqual(shown(v), "$$\n|\n$$")
        type(v, "sum")
        XCTAssertEqual(v.string, "$$\n\\sum_{n}^{N} \n$$")
        type(v, "i")
        key(v, tab)
        type(v, "9")
        key(v, tab)
        type(v, "x")
        key(v, tab)
        XCTAssertEqual(shown(v), "$$\n\\sum_{i}^{9} x\n$$|", "leaves the inner snippet, then the outer one")
        v = try math("$abc$|", "")
        v.selectionManager.setSelectedRange(.init(location: 1, length: 3))
        type(v, "U")
        XCTAssertEqual(shown(v), "$\\underbrace{abc}_{|}$")
        XCTAssertEqual(shown(try math("\\[ x| \\]", "/2", "a.tex")), "\\[ \\frac{x}{2|} \\]")
    }
    /// The user's own snippets, turned into Pluto's format by scripts/convert-latex-suite.ts.
    func testConvertedSnippets() throws {
        let u = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(
            path: "build/latex-suite-snippets.json")
        guard let j = try? String(contentsOf: u, encoding: .utf8) else { throw XCTSkip("not converted") }
        try snippets(j)
        XCTAssertEqual(
            UserSnippet.all(for: nil, project: dir).filter { $0.source == .project }.count,
            JSON(data: Data(j.utf8)).object.count,
            "all of them can be read")
        var n = 0
        var times: [(Double, String)] = []
        for (start, typed, want) in [
            ("$|$", "@ax", "$\\alpha x|$"), ("$|$", "x3", "$x_{3}|$"), ("$|$", "x34", "$x_{34}|$"),
            ("$|$", "@a3", "$\\alpha_{3}|$"), ("$|$", "\\sum", "$\\sum|$"), ("$|$", "sum", "$\\sum|$"),
            ("$|$", "\\top", "$\\top|$"), ("$|$", "xsr", "$x^{2}|$"), ("$|$", "(a", "$(a|)$"),
            ("$|$", "lr(a", "$\\left( a| \\right) $"),
            ("$|$", "xhat", "$\\hat{x}|$"), ("$|$", "xddot", "$\\ddot{x}|$"), ("$|$", "sqx\t+1", "$\\sqrt{ x }+1|$"),
            ("$|$", "par\tf\tt\t", "$\\frac{ \\partial f }{ \\partial t } |$"), ("$|$", "rd2\t+", "$^{2}+|$"),
            ("$|$", "x_i\t>=", "$x_{i}\\geq|$"),
            ("$|$", "iden2", "$\\begin{pmatrix}\n1 & 0 \\\\\n0 & 1\n\\end{pmatrix}|$"), ("$|$", "a sin", "$a \\sin|$"),
            ("$|$", "a/2\t", "$\\frac{a}{2}|$"),
            ("|", "dm", "$$\n|\n$$"), ("- a |", "dm", "- a \n  $$\n  |\n  $$"), ("so |", "mk", "so ${}|{}$"),
            ("|", "alpha sum", "alpha sum|"), ("$$\n|\n$$", "pmat", "$$\n\\begin{pmatrix}\n|\n\\end{pmatrix}\n$$"),
            ("$|$", "pmat", "$\\begin{pmatrix}|\\end{pmatrix}$"), ("$|$", "@a sr", "$\\alpha^{2}|$"),
            ("$|$", "dint", "$\\int_{0|}^{1}  \\, dx $"),
        ] {
            n += 1
            let v = try rust(start, "c\(n).md")
            for c in typed {
                let t = Date()
                if c == "\t" { key(v, tab) } else { type(v, String(c)) }
                times.append((Date().timeIntervalSince(t) * 1000, "\(typed):\(c)"))
            }
            var got = shown(v)
            if typed == "dint" {
                v.selectionManager.setSelectedRange(.init(location: v.selectedRange().upperBound, length: 0))
                got = shown(v)
            }
            XCTAssertEqual(got, want, typed)
        }
        let v = try rust("$ab$|", "v.md")
        v.selectionManager.setSelectedRange(.init(location: 1, length: 2))
        type(v, "S")
        XCTAssertEqual(shown(v), "$\\sqrt{ ab }|$")
        times.sort { $0.0 > $1.0 }
        print(
            "DBG keys in ms: slowest", times.prefix(6).map { "\($0.1) \(Int($0.0))" }, "middle",
            times[times.count / 2].0)
    }
    func testMathPreview() throws {
        let v = try rust("The sum $\\frac{a}{b}|$ is", "k.md")
        w.window!.makeFirstResponder(v)
        type(v, "+1")
        XCTAssertTrue(spin(15) { MathPreview.shared.isShown })
        XCTAssertTrue(MathPreview.shared.isVisible, "drawn in a colour that shows")
        v.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        XCTAssertFalse(MathPreview.shared.isShown)
    }
    func testEmmet() throws {
        func offer(_ s: String, _ n: String) throws -> String? {
            let v = try rust(s, n)
            let e = open(n)
            _ = v
            return Emmet.suggest(e.document, at: e.cursor)?.text
        }
        XCTAssertEqual(try offer("<body>ul>li*2|</body>", "a.html"), "<ul>\n\t<li>${1}</li>\n\t<li>${2}</li>\n</ul>")
        XCTAssertNil(try offer("<body>hello|</body>", "b.html"))
        XCTAssertNil(try offer("<body><p class=\"a|\"></body>", "c.html"))
        XCTAssertEqual(try offer("<style>a { m10| }</style>", "d.html"), "margin: 10px;")
        XCTAssertEqual(try offer("a {\n  m10|\n}", "a.css"), "margin: 10px;")
        XCTAssertNil(try offer("a|", "b.css"))
        XCTAssertEqual(try offer("$x: 1px;\n.a {\n  &:hover { m10| }\n}", "a.scss"), "margin: 10px;")
        XCTAssertEqual(try offer("const a = <div>p.x|</div>", "a.tsx"), "<p className=\"x\">${1}</p>")
        XCTAssertNil(try offer("const b = p.x|", "b.tsx"))
        XCTAssertNil(try offer("const a = <div>{p.x|}</div>", "c.tsx"))
        let v = try rust("<body>|</body>", "e.html")
        type(v, "ul>li")
        XCTAssertEqual(open("e.html").assist.completion.shown.first?.label, "ul>li")
        key(v, tab)
        XCTAssertEqual(shown(v), "<body><ul>\n    <li>|</li>\n</ul></body>")
    }
    func testHintPlaces() throws {
        let v = try rust("let ab = f(12)|")
        let d = open("t.rs").document
        func x(_ i: Int) -> CGFloat { v.layoutManager.rectForOffset(i)!.minX }
        v.layoutSubtreeIfNeeded()
        let before = (6...12).map(x)
        let wide = CodeTextView.hintText(": i32").size().width + 4
        let named = CodeTextView.hintText("count:").size().width + 4
        d.show(hints: [(6, ": i32"), (11, "count:")])
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(x(6), before[0], accuracy: 1, "before a type")
        XCTAssertEqual(x(7), before[1] + wide, accuracy: 1.5)
        XCTAssertEqual(x(11), before[5] + wide + named, accuracy: 1.5, "after a parameter's name")
        d.show(hints: [(14, ": T")])
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(x(14), before[5] + (before[6] - before[5]) * 3, accuracy: 1.5, "at the very end")
        d.show(hints: [])
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(x(12), before[6], accuracy: 0.5)
    }
    func testDocumentation() {
        XCTAssertEqual(
            Markup.markdown("One\ntwo.\n\nThree\n- a\n  b\n- c\n```\nx\ny\n```\n# H\nend  \nlast").string,
            "One two.\n\nThree\n•  a b\n•  c\nx\ny\n\nH\nend\nlast")
    }
    func testPicturesInDocumentation() throws {
        let svg = #"<svg width="18" height="10" xmlns="http://www.w3.org/2000/svg"><path d="M0 0H18V10H0Z"/></svg>"#
        let u = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        let s = Markup.markdown("![Baseline icon](\(u)) _Widely available_")
        XCTAssertEqual(s.string, "\u{FFFC} Widely available")
        let a = try XCTUnwrap(s.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertEqual(a.bounds.size, .init(width: 18, height: 10))
        XCTAssertEqual(a.image?.accessibilityDescription, "Baseline icon")
        for u in ["https://example.invalid/a.png", "file:///a.png", "data:image/png;base64,AAAA"] {
            let s = Markup.markdown("![alt](\(u)) text")
            XCTAssertEqual(s.string, "alt text", "nothing is loaded from elsewhere")
        }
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
    func testMarks() {
        var m = Marks([
            (NSRange(location: 2, length: 3), "a"), (NSRange(location: 8, length: 2), "b"),
            (NSRange(location: 12, length: 0), "c"),
        ])
        m.edit(.init(location: 8, length: 0), "xx")
        m.edit(.init(location: 0, length: 1), "")
        XCTAssertEqual(
            m.list().map(\.range),
            [.init(location: 1, length: 3), .init(location: 9, length: 2), .init(location: 13, length: 0)])
        m.edit(.init(location: 4, length: 0), "n")
        XCTAssertEqual(m.list()[0].range.length, 4)
        m.edit(.init(location: 5, length: 0), " ")
        XCTAssertEqual(m.list()[0].range.length, 4)
        m.edit(.init(location: 0, length: 6), "")
        XCTAssertEqual(m.list().map(\.value), ["b", "c"])
    }
    func testSmallestChanges() {
        func apply(_ a: String, _ b: String) -> (String, Int) {
            let e = Intelligence.changes(from: a as NSString, to: b as NSString)
            let s = NSMutableString(string: a)
            for x in e.reversed() { s.replaceCharacters(in: x.range, with: x.string) }
            return (s as String, e.reduce(0) { $0 + $1.range.length + $1.string.utf16.count })
        }
        for (a, b, n) in [
            ("a\n  b\nc\n", "a\n    b\nc\n", 2), ("x\ny\n", "x\ny\nz\n", 2), ("a\nb\nc", "a\nc", 2),
            ("é😀x\n", "é😁x\n", 4), ("", "a\n", 2), ("a", "", 1),
        ] {
            let r = apply(a, b)
            XCTAssertEqual(r.0, b)
            XCTAssertLessThanOrEqual(r.1, n, "\(a) → \(b)")
        }
    }

    // MARK: Language servers
    /// Trusts the project, using the servers already on this Mac.
    static let shellPath: String = {
        let p = Process()
        let o = Pipe()
        p.executableURL = URL(filePath: "/bin/zsh")
        p.arguments = ["-lic", "printf '%s' \"$PATH\""]
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        try? p.run()
        return String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }()
    func serve(_ id: String) throws -> Intelligence {
        let i = w.intelligence!
        Toolbox.shared.usePath(Self.shellPath)
        guard case .command = Toolbox.shared.availability(ServerKind.named(id)!) else {
            throw XCTSkip("\(id) is not installed")
        }
        i.trust(true)
        XCTAssertTrue(spin(30) { i.servers[id]?.phase == .ready })
        return i
    }
    /// Asks until the server has loaded the project.
    func eventually(_ t: Double = 60, _ what: String = "", _ f: @escaping (@escaping (Bool) -> Void) -> Void) {
        var ok = false
        let end = Date() + t
        while !ok, Date() < end {
            var back = false
            f {
                ok = ok || $0
                back = true
            }
            _ = spin(10) { back }
            if !ok { _ = spin(0.3) { false } }
        }
        XCTAssertTrue(ok, what)
    }
    func testFormatFile() throws {
        func can() -> Bool {
            w.validateMenuItem(NSMenuItem(title: "", action: #selector(ProjectWindow.format(_:)), keyEquivalent: ""))
        }
        let ugly = "fn main( ) {\nlet x=1;\n}\n"
        let neat = "fn main() {\n    let x = 1;\n}\n"
        try write("Cargo.toml", "[package]\nname = \"t\"\nversion = \"0.1.0\"\nedition = \"2021\"\n")
        try write("src/main.rs", ugly)
        defer { Settings.change { $0.languages["rust"] = nil } }
        Settings.change { $0.languages["rust"] = .init(formatOnSave: false) }
        let e = open("src/main.rs")
        XCTAssertFalse(can(), "nothing can format it yet")
        _ = try serve("rust-analyzer")
        XCTAssertTrue(spin(30) { can() })
        type(e.textView, " ")
        w.save(nil)
        _ = spin(1) { false }
        XCTAssertEqual(disk("src/main.rs"), " " + ugly, "saving does not format")
        w.format(nil)
        XCTAssertTrue(spin(12) { e.textView.string == neat }, e.textView.string)
        XCTAssertEqual(disk("src/main.rs"), " " + ugly, "formatting does not save")
        e.textView._undoManager?.undo()
        XCTAssertEqual(e.textView.string, " " + ugly, "one step back")
        try write("a.txt", "a")
        open("a.txt")
        XCTAssertFalse(can())
    }
    func testRustServer() throws {
        try write("Cargo.toml", "[package]\nname = \"t\"\nversion = \"0.1.0\"\nedition = \"2021\"\n")
        try write(
            "src/main.rs",
            "mod util;\nuse util::double;\n\nstruct Point {\n    across: i32,\n}\n\nfn main() {\n    let p = Point { across: double(2) };\n    println!(\"{}\", p.across);\n    let wrong: i32 = \"text\";\n}\n"
        )
        try write("src/util.rs", "/// Twice as much.\npub fn double(n: i32) -> i32 {\n    n * 2\n}\n")
        let e = open("src/main.rs")
        let v = e.textView
        let d = e.document
        let i = try serve("rust-analyzer")
        func at(_ s: String, _ n: Int = 0) -> Int { d.text.range(of: s).location + n }
        func cursor(_ o: Int) { v.selectionManager.setSelectedRange(.init(location: o, length: 0)) }
        eventually { back in
            i.servers["rust-analyzer"]!.ask(
                "textDocument/hover", i.servers["rust-analyzer"]!.about(d, at: at("double(2)", 1))
            ) { back($0?.contents.value.string?.contains("Twice") ?? false) }
        }
        XCTAssertTrue(
            spin(60) { d.problems.list().contains { $0.value.severity == 1 && $0.range.location == at("\"text\"") } },
            "\(d.problems.list().map(\.value.message))")
        XCTAssertEqual(i.counts.errors, 1)
        XCTAssertTrue(spin { !d.tokens.isEmpty })
        // Completion, narrowed by typing, with its snippet.
        cursor(at("    let wrong"))
        type(v, "dou")
        let c = e.assist.completion
        XCTAssertTrue(spin(20) { c.shown.contains { $0.label.hasPrefix("double") } })
        XCTAssertTrue(c.shown[0].label.hasPrefix("double"), "\(c.shown.prefix(4).map(\.label))")
        XCTAssertTrue(spin { c.documentation.contains("Twice") }, c.documentation)
        key(v, tab)
        XCTAssertTrue(d.text.contains("double(n)"), v.string)
        XCTAssertTrue(spin(10) { e.assist.signatureShown.contains("double") }, "help with the arguments")
        type(v, "4")
        key(v, tab)
        type(v, ";\n")
        XCTAssertTrue(v.string.contains("double(4);\n"), v.string)
        // Problems stay on their text while typing.
        XCTAssertTrue(spin(20) { d.problems.list().contains { $0.range.location == at("\"text\"") } })  // the server may take them back for a moment while it works
        // Other uses, definition, references.
        cursor(at("across", 2))
        XCTAssertTrue(spin(20) { e.assist.uses?.count == 3 }, "\(e.assist.uses ?? [])")
        cursor(at("double(4)", 2))
        w.goToDefinition(nil)
        XCTAssertTrue(spin(20) { self.w.activePane.tab?.name == "util.rs" })
        XCTAssertEqual(w.activePane.editor!.position.line, 1)
        w.goBack(nil)
        XCTAssertEqual(w.activePane.tab?.name, "main.rs")
        w.findReferences(nil)
        XCTAssertTrue(spin(20) { if case .list? = self.w.activePane.tab?.kind { true } else { false } })
        XCTAssertEqual(w.activePane.editor!.excerpts!.allMatches.count, 4, w.activePane.editor!.textView.string)
        // Renaming from inside an excerpt changes and saves every file.
        let x = w.activePane.editor!
        x.textView.selectionManager.setSelectedRange(.init(location: x.excerpts!.allMatches[1].location + 1, length: 0))
        w.rename(nil)
        XCTAssertTrue(spin(8) { x.textView.subviews.contains { $0 is NSTextField } })
        x.assist.commitRename("twice")
        XCTAssertTrue(
            spin(20) {
                self.disk("src/util.rs").contains("fn twice(") && self.disk("src/main.rs").contains("use util::twice;")
            }, disk("src/util.rs") + w.activePane.tab!.name + "\(x.position) \(x.assist.window != nil)")
        XCTAssertTrue(disk("src/main.rs").contains("twice(4);"), disk("src/main.rs"))
        // Formatting on save, and not when asked not to.
        w.activePane.open(dir.appending(path: "src/main.rs"), keep: true)
        cursor(at("    let wrong"))
        type(v, "let   a=1;")
        w.saveWithoutFormatting(nil)
        XCTAssertTrue(disk("src/main.rs").contains("let   a=1;"))
        w.save(nil)
        XCTAssertTrue(spin(20) { self.disk("src/main.rs").contains("    let a = 1;\n") }, disk("src/main.rs"))
        w.showProblems(nil)
        let l = w.activePane.tab!.view as! ListView
        XCTAssertTrue(
            spin(30) {
                l.editor.textView.string.contains("mismatched types")
                    || l.editor.textView.string.contains("expected i32")
            }, l.editor.textView.string)
        XCTAssertFalse(l.editor.problems().isEmpty)
        w.activePane.open(dir.appending(path: "src/main.rs"), keep: true)
        cursor(0)
        w.nextProblem(nil)
        XCTAssertGreaterThan(e.cursor, 0)
        Settings.inlayHints = true
        defer { Settings.inlayHints = false }
        i.hint(d)
        XCTAssertTrue(
            spin(20) {
                var n = 0
                d.storage.enumerateAttribute(.hint, in: .init(location: 0, length: d.storage.length)) { v, _, _ in
                    if v != nil { n += 1 }
                }
                return n > 0
            })
        Settings.inlayHints = false
        i.hint(d)
        d.storage.enumerateAttribute(.hint, in: .init(location: 0, length: d.storage.length)) { v, _, _ in
            XCTAssertNil(v)
        }
        i.trust(false)
        XCTAssertTrue(i.servers.isEmpty)
        XCTAssertTrue(d.problems.isEmpty)
    }
    func testClangServer() throws {
        try write(
            "a.c",
            "#include <stdio.h>\nint add(int a, int b) { return a + b; }\nint main(void) {\n    int unused = 1\n    return add(1, 2);\n}\n"
        )
        let e = open("a.c")
        let d = e.document
        let i = try serve("clangd")
        XCTAssertTrue(spin(30) { i.counts.errors == 1 })
        e.reveal(line: 4, column: 4)
        XCTAssertTrue(spin(20) { e.assist.fixes == [4] }, "lightbulb")
        var names: [String] = []
        e.assist.fixNames { names = $0 }
        XCTAssertTrue(spin { !names.isEmpty })
        e.assist.performFix(names.first { $0.contains("';'") } ?? "")
        XCTAssertTrue(spin { d.text.contains("int unused = 1;") }, "\(names)")
        XCTAssertTrue(spin(20) { i.counts.errors == 0 })
        type(e.textView, "\n    add(")
        XCTAssertTrue(spin(20) { e.assist.signatureShown.contains("add(int a, int b)") }, e.assist.signatureShown)
        // A server that dies comes back and knows the file.
        kill(pid(of: "clangd"), SIGKILL)
        XCTAssertTrue(spin(10) { i.servers["clangd"] == nil })
        XCTAssertTrue(spin(20) { i.servers["clangd"]?.phase == .ready })
        XCTAssertTrue(spin(20) { i.counts.errors > 0 })
    }
    func pid(of n: String) -> Int32 {
        let p = Process()
        let o = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/pgrep")
        p.arguments = ["-P", "\(getpid())", n]
        p.standardOutput = o
        try? p.run()
        return Int32(
            String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").first
                ?? "") ?? 0
    }
    func testSwiftServer() throws {
        try write(
            "Package.swift",
            "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"T\", targets: [.executableTarget(name: \"T\", path: \"Sources\")])\n"
        )
        try FileManager.default.createDirectory(at: dir.appending(path: "Sources"), withIntermediateDirectories: true)
        try write(
            "Sources/main.swift", "struct Box { var width = 1 }\nlet b = Box()\nprint(b.width)\nlet n: Int = \"no\"\n")
        let e = open("Sources/main.swift")
        let i = try serve("sourcekit-lsp")
        XCTAssertTrue(spin(60) { i.counts.errors == 1 })
        e.reveal(.init(location: e.document.text.length, length: 0))
        type(e.textView, "b.")
        XCTAssertTrue(spin(30) { e.assist.completion.shown.contains { $0.label == "width" } })
    }
    // MARK: Servers Pluto downloads. Only run when given a folder for them:
    // PLUTO_DOWNLOADS=folder PLUTO_KINDS=ty,ruff swift test --filter testDownloading, then --filter testOwn
    var downloads: String? { ProcessInfo.processInfo.environment["PLUTO_DOWNLOADS"] }
    func testDownloading() throws {
        guard downloads != nil, let ids = ProcessInfo.processInfo.environment["PLUTO_KINDS"] else {
            throw XCTSkip("no folder given")
        }
        let t = Toolbox.shared
        let start = Date()
        t.usePath(Self.shellPath)
        t.install(ids.split(separator: ",").map { ServerKind.named(String($0))! })
        var most: [String: Double] = [:]
        XCTAssertTrue(
            spin(280) {
                for (k, p) in t.installing { most[k] = max(most[k] ?? 0, p) }
                return t.installing.isEmpty
            }, "\(t.installing)")
        print("DBG", ids, t.failures, "progress", most, "seconds", Int(Date().timeIntervalSince(start)))
        XCTAssertTrue(t.failures.isEmpty)
    }
    /// Opens a sample with Pluto's own servers, then checks each thing they should do.
    func own(
        _ ids: [String], _ file: String, _ text: String, problems: [(by: String, says: String)] = [],
        complete: (typed: String, label: String)? = nil, at: String? = nil, formatted: (String, String)? = nil
    ) throws {
        guard let downloads,
            try FileManager.default.contentsOfDirectory(atPath: downloads + "/servers").contains(where: {
                ServerKind.named($0) != nil
            })
        else { throw XCTSkip("no folder with servers given") }
        try write(file, text)
        let e = open(file)
        let d = e.document
        Toolbox.shared.usePath(Self.shellPath)
        let i = w.intelligence!
        i.trust(true)
        for id in ids {
            if case .command(let c) = Toolbox.shared.availability(ServerKind.named(id)!) {
                XCTAssertTrue(
                    c[0].hasPrefix(downloads)
                        || c[0].hasPrefix(downloads.replacingOccurrences(of: "/private", with: "")), c[0])
            }
            XCTAssertTrue(
                spin(20) { i.servers[id]?.phase == .ready },
                "\(id) starts: \(Toolbox.shared.availability(ServerKind.named(id)!))")
        }
        for p in problems {
            XCTAssertTrue(
                spin(12) {
                    d.problems.list().contains {
                        $0.value.by.server.hasPrefix(p.by) && (p.says.isEmpty || $0.value.message.contains(p.says))
                    }
                }, "\(p) in \(d.problems.list().map { ($0.value.by, $0.value.message) })")
        }
        if let c = complete {
            e.reveal(.init(location: at.map { d.text.range(of: $0).upperBound } ?? d.text.length, length: 0))
            type(e.textView, c.typed)
            XCTAssertTrue(
                spin(12) { e.assist.completion.shown.contains { $0.label.hasPrefix(c.label) } },
                "completion of \(c.typed): \(e.assist.completion.shown.prefix(8).map(\.label))")
            e.assist.dismissCompletion()
        }
        if let f = formatted {
            e.textView.selectionManager.setSelectedRange(.init(location: 0, length: 0))
            d.apply([(.init(location: 0, length: d.text.length), f.0)])
            w.save(nil)
            XCTAssertTrue(spin(10) { self.disk(file) == f.1 }, "formatted: \(disk(file).debugDescription)")
        }
    }
    func testOwnTypeScript() throws {
        try own(
            ["typescript", "oxlint", "oxfmt"], "a.tsx",
            "const n: number = \"x\";\ndebugger;\nexport const who = { name: \"a\" };\n",
            problems: [("typescript", "not assignable"), ("oxlint", "debugger")], complete: ("who.", "name"),
            formatted: ("const  a = {b:1}\nexport default a", "const a = { b: 1 };\nexport default a;\n"))
    }
    func testOwnJavaScript() throws {
        try own(
            ["typescript", "oxlint", "oxfmt"], "a.js", "const list = [1];\ndebugger;\n",
            problems: [("oxlint", "debugger")], complete: ("list.", "map"), formatted: ("let  a=1", "let a = 1;\n"))
    }
    func testOwnPython() throws {
        try own(
            ["ty", "ruff"], "a.py", "import json\nimport os\n\nn: int = \"x\"\n",
            problems: [("ty", "assignable"), ("ruff", "json")], complete: ("os.", "getcwd"),
            formatted: ("x = {'a':1}\n", "x = {\"a\": 1}\n"))
    }
    func testOwnBash() throws {
        try own(
            ["bash-language-server"], "a.sh", "#!/bin/bash\ngreet() { echo \"$1\"; }\nname=a\necho $undefined_name\n",
            problems: [("bash-language-server", "undefined_name")], complete: ("gre", "greet"),
            formatted: ("if true;then\necho   a\nfi\n", "if true; then\n    echo a\nfi\n"))
    }
    func testOwnHTML() throws {
        try own(
            ["superhtml"], "a.html",
            "<!DOCTYPE html>\n<html>\n<head><title>a</title></head>\n<body><div></body>\n</html>\n",
            problems: [("superhtml", "")],
            formatted: (
                "<!DOCTYPE html>\n<html>\n<head><title>a</title></head>\n<body>\n<p>a</p>\n</body>\n</html>\n",
                "<!DOCTYPE html>\n<html>\n\t<head><title>a</title></head>\n\t<body>\n\t\t<p>a</p>\n\t</body>\n</html>\n"
            ))
    }
    func testOwnCSS() throws {
        try own(
            ["css-language-server", "oxfmt"], "a.css", "a { colr: red }\nb {  }\n",
            problems: [("css-language-server", "nknown property")], complete: ("backg", "background"), at: "b { ",
            formatted: ("a{color:red}", "a {\n  color: red;\n}\n"))
    }
    func testOwnSCSS() throws {
        try own(
            ["css-language-server", "oxfmt"], "a.scss", "$c: red;\n.a { &:hover { colr: $c; } }\n.b {  }\n",
            problems: [("css-language-server", "nknown property")], complete: ("backg", "background"), at: ".b { ",
            formatted: (".a{&:hover{color:$c}}", ".a {\n  &:hover {\n    color: $c;\n  }\n}\n"))
    }
    func testOwnJSON() throws {
        try own(
            ["json-language-server", "oxfmt"], "a.json", "{\"a\": 1,, \"b\": 2}\n",
            problems: [("json-language-server", "")], formatted: ("{\"a\":1}", "{ \"a\": 1 }\n"))
    }
    func testOwnYAML() throws {
        try own(
            ["yaml-language-server", "oxfmt"], "a.yaml", "a: [1, 2\nb: 3\n", problems: [("yaml-language-server", "")],
            formatted: ("a:   1\nb:  [1,2]\n", "a: 1\nb: [1, 2]\n"))
    }
    func testOwnTOML() throws {
        try own(
            ["tombi", "oxfmt"], "a.toml", "a = \nb = 1\n", problems: [("tombi", "")],
            formatted: ("a=1\nb  =  2\n", "a = 1\nb = 2\n"))
    }
    func testOwnMarkdown() throws {
        try own(
            ["marksman", "oxfmt"], "a.md", "# One\n\n## Two\n\n[[#nothing]]\n\n", problems: [("marksman", "nothing")],
            complete: ("[y](#t", "Two"), formatted: ("# A\n* b\n* c\n", "# A\n\n- b\n- c\n"))
    }
    func testOwnLaTeX() throws {
        try own(
            ["texlab"], "a.tex", "\\documentclass{article}\n\\begin{document}\n\\begin{center}\n\\end{document}\n",
            problems: [("texlab", "")], complete: ("\\alp", "alpha"), at: "{document}\n",
            formatted: ("\\begin{a}\nb\n\\end{a}\n", "\\begin{a}\nb\n\\end{a}\n"))
    }
    func testOwnTypst() throws {
        try own(
            ["tinymist"], "a.typ", "= A\n#nothing\n\n", problems: [("tinymist", "unknown variable")],
            complete: ("#tex", "text"), formatted: ("#let a=1\n", "#let a = 1\n"))
    }
    func testOwnGo() throws {
        try write("go.mod", "module t\n\ngo 1.24\n")
        try own(
            ["gopls"], "a.go",
            "package main\n\nimport \"strings\"\n\nfunc main() {\n\tvar n int = \"x\"\n\t_ = n\n\t_ = strings.ToUpper(\"a\")\n\t\n}\n",
            problems: [("gopls", "cannot use")], complete: ("strings.", "Contains"), at: "(\"a\")\n\t",
            formatted: (
                "package main\nfunc main(){\nprintln( 1 )\n}\n", "package main\n\nfunc main() {\n\tprintln(1)\n}\n"
            ))
    }

    /// Puts a script where Pluto installs a helper.
    func standIn(_ id: String, _ script: String) throws {
        let f = Toolbox.folder.appending(path: id)
        try FileManager.default.createDirectory(at: f.appending(path: "v-1"), withIntermediateDirectories: true)
        let p = f.appending(path: "v-1/\(id)").path
        try ("#!/bin/sh\n" + script).write(toFile: p, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: p)
        try #"{"version":"1","folder":"v-1"}"#.write(
            to: f.appending(path: "installed.json"), atomically: true, encoding: .utf8)
    }
    /// Programs a server does more with are offered with it, and it starts again once they are there.
    func testHelpers() throws {
        let i = w.intelligence!
        let box = Toolbox.shared
        let k = ServerKind.named("bash-language-server")!
        let all = ["bash-language-server", "shellcheck", "shfmt"]
        defer {
            for id in all { try? FileManager.default.removeItem(at: Toolbox.folder.appending(path: id)) }
            State.shared.trust(dir, false)
            box.usePath(Self.shellPath)
        }
        try write("a.sh", "echo a\n")
        let d = open("a.sh").document
        box.usePath("/nowhere")
        i.trust(true)
        XCTAssertEqual(i.offer(d), .install(all))
        // Without the server they are of no use.
        State.shared.decline(["bash-language-server"])
        defer { all.forEach(State.shared.accept) }
        XCTAssertNil(i.offer(d))
        State.shared.accept("bash-language-server")
        // A server from PATH that writes down the PATH it was given. Its own output stays open, or it would count as crashed.
        let bin = dir.appending(path: "bin")
        let seen = dir.appending(path: "seen").path
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let server = bin.appending(path: "bash-language-server").path
        try "#!/bin/sh\necho \"$PATH\" >> '\(seen)'\n/bin/cat > /dev/null\n".write(
            toFile: server, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server)
        func starts() -> [String] {
            ((try? String(contentsOfFile: seen, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        box.usePath(bin.path + ":/usr/bin:/bin")
        XCTAssertTrue(spin(10) { starts().count == 1 })
        XCTAssertEqual(i.offer(d), .install(["shellcheck", "shfmt"]))
        XCTAssertEqual(box.path(for: k), bin.path + ":/usr/bin:/bin")
        try standIn("shfmt", "cat\n")
        box.settingsChanged()
        XCTAssertTrue(spin(10) { starts().count == 2 }, "it starts again to find it")
        XCTAssertTrue(starts()[1].hasSuffix("/servers/shfmt/v-1"), starts()[1])
        XCTAssertTrue(starts()[1].hasPrefix(bin.path + ":"), "the user's own programs come first")
        XCTAssertEqual(i.offer(d), .install(["shellcheck"]))
        box.settingsChanged()
        _ = spin(1.5) { false }
        XCTAssertEqual(starts().count, 2, "and only then")
        State.shared.decline(["shellcheck"])
        XCTAssertNil(i.offer(d))
    }
    func testOffers() throws {
        let i = w.intelligence!
        try write("a.py", "x = 1\n")
        try write("b.go", "package p\n")
        let p = open("a.py").document
        Toolbox.shared.usePath("/nowhere")
        XCTAssertNil(i.offer(p), "nothing before trust")
        i.trust(true)
        XCTAssertEqual(i.offer(p), .install(["ty", "ruff"]))
        State.shared.decline(["ty"])
        XCTAssertEqual(i.offer(p), .install(["ruff"]))
        XCTAssertEqual(
            i.offer(open("b.go").document), .advice("Install Go from go.dev to get completion and errors here."))
        XCTAssertNil(i.offer(open("src/main.rs").document).flatMap { if case .install = $0 { $0 } else { nil } })
        XCTAssertNil(ProjectWindow(root: nil).intelligence)
    }
    func testEditorConfig() {
        func hit(_ g: String, _ p: String) -> Bool { EditorConfig.matches(g, p) }
        for (g, yes, no) in [
            ("*.{js,ts}", "/a/x.ts", "/x.tsx"), ("{1..3}.txt", "/2.txt", "/4.txt"), ("{3..-1}.txt", "/-1.txt", "/-2.txt"),
            ("a/**/b.c", "/a/b.c", "/ab.c"), ("a/**/b.c", "/a/x/y/b.c", "/a/xb.c"), ("lib/**.js", "/lib/x/y.js", "/x.js"),
            ("{one}.md", "/{one}.md", "/one.md"), ("{a,{one}}.md", "/{one}.md", "/one.md"), ("{a.md", "/{a.md", "/a.md"),
            ("{a,{b,c}}.md", "/c.md", "/{b.md"), ("[!a]b.y", "/bb.y", "/ab.y"), ("[!a]b", "/bb", "/b"), ("[ab.y", "/[ab.y", "/a.y"),
            (#"a\*b.c"#, "/a*b.c", "/axb.c"), (#"\{a,b}"#, "/{a,b}", "/a"), ("/top.x", "/top.x", "/in/top.x"),
            ("*/*", "/a/b", "/ab"), ("*/*", "/b/a", "/a"), ("Makefile", "/x/Makefile", "/x/Makefiles"),
        ] {
            XCTAssertTrue(hit(g, yes), "\(g) \(yes)")
            XCTAssertFalse(hit(g, no), "\(g) \(no)")
        }
    }
    func testGlobs() {
        func hit(_ g: String, _ p: String) -> Bool {
            Core.Globs([g]).match(p)
        }
        XCTAssertTrue(hit("**/*.{go,mod}", "/a/b/x.go"))
        XCTAssertFalse(hit("**/*.go", "/a/x.gob"))
        XCTAssertTrue(hit("/a/**/Cargo.toml", "/a/Cargo.toml"))
        XCTAssertFalse(hit("/a/*.rs", "/a/b/c.rs"))
        XCTAssertTrue(hit("**/tsconfig.json", "/a/tsconfig.json"))
        XCTAssertTrue(hit("src/*.py", "/a/src/x.py"))
        XCTAssertTrue(hit("**/[!a]x.py", "/a/bx.py"))
        XCTAssertFalse(hit("**/[!a]x.py", "/a/ax.py"))
        XCTAssertTrue(hit("**/*.{ts,js}{,x}", "/a/b.tsx"))
        XCTAssertFalse(hit("**/{a", "/a/{a"))
    }

    func testPictures() throws {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["PLUTO_SHOTS"], let demo = env["PLUTO_DEMO"] else { throw XCTSkip("no folder given") }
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
    func testIntelligencePictures() throws {
        guard let out = ProcessInfo.processInfo.environment["PLUTO_SHOTS"] else { throw XCTSkip("no folder given") }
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
        XCTAssertTrue(spin(60) { i.counts.errors > 0 && !d.tokens.isEmpty })
        w.window!.makeFirstResponder(v)
        e.reveal(.init(location: at("steps: i32", 2), length: 0))
        snap("i-problems-light")
        let q = v.layoutManager.rectForOffset(at("distance(&end)", 2))!
        e.assist.pointer(at: .init(x: q.midX, y: q.midY))
        XCTAssertTrue(spin(10) { e.assist.hovered.contains("steps") })
        snap("i-hover-light")
        e.reveal(.init(location: at("    println!"), length: 0))
        type(v, "    let far = start.")
        XCTAssertTrue(spin(10) { e.assist.completion.isOpen })
        type(v, "d")
        XCTAssertTrue(spin(10) { e.assist.completion.shown.contains { $0.label.hasPrefix("distance") } })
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
    func testEveryLanguageColours() throws {
        for l in Language.all {
            let s = Syntax(l)!
            let t = "a = \"b\" # // <p>1</p>\n" as NSString
            s.parse(t)
            _ = s.colours(in: .init(location: 0, length: t.length), of: t, lines: LineIndex(t))
        }
        let e = open("src/main.rs")
        XCTAssertTrue(
            spin {
                e.colour()
                return e.document.storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                    === Theme.keyword
            })
    }
}
