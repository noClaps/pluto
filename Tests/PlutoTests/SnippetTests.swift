import AppKit
import Testing

@testable import PlutoApp

extension AppTests {
    /// Pictures of a real project, for looking at: PLUTO_SHOTS=folder PLUTO_DEMO=project.
    @Test func testSnippetSyntax() {
        func text(_ s: String, _ v: [String: String] = [:]) -> String { Snippet(s).expand({ v[$0] }).text }
        #expect(text("fn ${1:name}($2) { $0 }") == "fn name() {  }")
        #expect(text("$1 ${1:a}") == "a a", "mirrors take the default")
        #expect(text("\\$1 \\} \\\\ $") == "$1 } \\ $")
        #expect(text("${1|one,two\\,x|}") == "one")
        #expect(text("${1:a ${2:b}}") == "a b")
        #expect(text("${X:none} $X", ["Y": ""]) == "none ")
        #expect(text("${F/(.*)\\.rs/${1:/upcase}/}", ["F": "main.rs"]) == "MAIN")
        #expect(text("${F/[_-](\\w)/${1:/capitalize}/g}", ["F": "a_b-c"]) == "aBC")
        #expect(text("${F/(x)?.*/${1:+yes}${1:-no}/}", ["F": "q"]) == "no")
        let e = Snippet("a {\n\t$1\n}").expand({ _ in nil }, indent: "  ", unit: "    ")
        #expect(e.text == "a {\n      \n  }")
        #expect(e.stops.map(\.index) == [1, 0])
        #expect(e.stops[0].range.location == 10)
        #expect(text("${1:{x}") == "{x")
        #expect(text("${oops") == "${oops")
    }
    @Test func testSnippets() throws {
        try snippets(
            #"{ // comments are fine"# + "\n"
                + #""For": {"prefix": "forr", "body": ["for ${1:i} in ${2:items} {", "\t$1;$0", "}"], "scope": "rust"}, "Pick": {"prefix": "pick", "body": "${1|red,green|}!"}, "Guard": {"prefix": "gd", "body": "// $1\nconst ${1/(.*)/${1:/upcase}/} = $0;"},}"#
        )
        var v = try rust("    |")
        type(v, "forr")
        let c = open("t.rs").assist.completion
        #expect(c.shown.map(\.label) == ["forr"])
        key(v, tab)
        #expect(v.string == "    for i in items {\n        i;\n    }")
        #expect(v.selectionManager.textSelections.count == 2)
        type(v, "xy")
        #expect(v.string == "    for xy in items {\n        xy;\n    }")
        key(v, tab)
        type(v, "all")
        key(v, back)
        #expect(v.selectionManager.textSelections.count == 2)
        key(v, tab)
        key(v, tab)
        #expect(shown(v) == "    for xy in all {\n        xy;|\n    }")
        key(v, tab)
        #expect(v.string.contains("xy; "), "the snippet is over")
        v._undoManager?.undo()
        while v.string.contains("for") { v._undoManager?.undo() }
        #expect(["    ", "    forr"].contains(v.string), "\(v.string)")
        v = try rust("|\n|", "p.rs")
        type(v, "gd")
        key(v, enter)
        type(v, "ab")
        key(v, tab)
        #expect(v.string == "// ab\nconst AB = ;\n// ab\nconst AB = ;")
        #expect(v.selectionManager.textSelections.count == 2)
        v = try rust("|", "q.rs")
        type(v, "pick")
        key(v, tab)
        let q = open("q.rs").assist.completion
        #expect(q.shown.map(\.label) == ["red", "green"])
        key(v, #selector(NSResponder.moveDown(_:)))
        key(v, tab)
        #expect(v.string == "green!")
        // Wherever the cursor goes, Esc and clicks elsewhere end it.
        v = try rust("|", "r.rs")
        type(v, "forr")
        key(v, #selector(NSResponder.cancelOperation(_:)))
        #expect(!open("r.rs").assist.completion.isOpen)
        key(v, enter)
        #expect(v.string == "forr\n")
    }
    @Test func testConvertingLatexSuite() throws {
        let source = #"""
            // Math
            export default [
                {trigger: "@q", replacement: "\\alpha", options: "mA"},
                {trigger: /([a-z]{2})(${GREEK})}/, replacement: "\\[[0]]{$0}[[1]]$1", options: "mA", priority: 2},
                {trigger: "U", replacement: "\\under{${VISUAL}}_{${0:x}}", options: "m", description: "Under"},
                {trigger: /x/, replacement: m => m[0], options: "mA", description: "Code"},
                {trigger: /b/, replacement: () => 1, options: "mA", description: "N x N identity matrix"},
            ]
            """#
        try JSONSerialization.data(withJSONObject: ["snippets": source, "snippetVariables": ["${GREEK}": "pi|mu"]])
            .write(to: dir.appending(path: "data.json"))
        let p = Process()
        let said = Pipe()
        p.executableURL = Bundle(for: AppTests.self).bundleURL.deletingLastPathComponent().appending(path: "LanguageTool")
        p.arguments = ["latex-suite", dir.appending(path: "data.json").path, dir.appending(path: "out.json").path]
        p.standardOutput = said
        try p.run()
        let report = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        #expect(report == "12 snippets written\nleft out: Code\n")
        let all = JSON(data: Data(disk("out.json").utf8)).object
        func check(_ name: String, _ prefix: String, _ body: String, at: SourceLocation = #_sourceLocation) {
            #expect(all[name]?.prefix.string == prefix, sourceLocation: at)
            #expect(all[name]?.body.string == body, sourceLocation: at)
        }
        check("@q", "@q", #"\\alpha"#)
        check(#"\[[0]]{$0}[[1]]$1"#, #"([a-z]{2})((?:pi|mu))\}"#, #"\\${MATCH_1}{${1}}${MATCH_2}$0"#)
        check("Under", "U", #"\\under{$TM_SELECTED_TEXT}_{${1:x}}"#)
        check("iden2", "iden2", "\\\\begin{pmatrix}\n1 & 0 \\\\\\\\\n0 & 1\n\\\\end{pmatrix}")
        try snippets(disk("out.json"))
        #expect(UserSnippet.all(for: nil, project: dir).count { $0.source == .project } == 12, "Pluto reads all of them")
    }
    /// The user's own snippets, turned into Pluto's format by `LanguageTool latex-suite`.
    @Test func testConvertedSnippets() throws {
        let u = Self.repo.appending(path: "build/latex-suite-snippets.json")
        guard let j = try? String(contentsOf: u, encoding: .utf8) else { try Test.cancel("not converted") }
        try snippets(j)
        #expect(
            UserSnippet.all(for: nil, project: dir).filter { $0.source == .project }.count
                == JSON(data: Data(j.utf8)).object.count, "all of them can be read")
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
            #expect(got == want, "\(typed)")
        }
        let v = try rust("$ab$|", "v.md")
        v.selectionManager.setSelectedRange(.init(location: 1, length: 2))
        type(v, "S")
        #expect(shown(v) == "$\\sqrt{ ab }|$")
        times.sort { $0.0 > $1.0 }
        print(
            "DBG keys in ms: slowest", times.prefix(6).map { "\($0.1) \(Int($0.0))" }, "middle",
            times[times.count / 2].0)
    }
    @Test func testEmmet() throws {
        func offer(_ s: String, _ n: String) throws -> String? {
            let v = try rust(s, n)
            let e = open(n)
            _ = v
            return Emmet.suggest(e.document, at: e.cursor)?.text
        }
        #expect(try offer("<body>ul>li*2|</body>", "a.html") == "<ul>\n\t<li>${1}</li>\n\t<li>${2}</li>\n</ul>")
        #expect(try offer("<body>hello|</body>", "b.html") == nil)
        #expect(try offer("<body><p class=\"a|\"></body>", "c.html") == nil)
        #expect(try offer("<style>a { m10| }</style>", "d.html") == "margin: 10px;")
        #expect(try offer("a {\n  m10|\n}", "a.css") == "margin: 10px;")
        #expect(try offer("a|", "b.css") == nil)
        #expect(try offer("$x: 1px;\n.a {\n  &:hover { m10| }\n}", "a.scss") == "margin: 10px;")
        #expect(try offer("const a = <div>p.x|</div>", "a.tsx") == "<p className=\"x\">${1}</p>")
        #expect(try offer("const b = p.x|", "b.tsx") == nil)
        #expect(try offer("const a = <div>{p.x|}</div>", "c.tsx") == nil)
        let v = try rust("<body>|</body>", "e.html")
        type(v, "ul>li")
        #expect(open("e.html").assist.completion.shown.first?.label == "ul>li")
        key(v, tab)
        #expect(shown(v) == "<body><ul>\n    <li>|</li>\n</ul></body>")
    }
}
