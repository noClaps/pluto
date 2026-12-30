import AppKit
import Testing

@testable import PlutoApp

/// Servers Pluto downloads. Only run when given a folder for them:
extension AppTests {
    // PLUTO_DOWNLOADS=folder PLUTO_KINDS=ty,ruff swift test --filter testDownloading, then --filter testOwn
    var downloads: String? { ProcessInfo.processInfo.environment["PLUTO_DOWNLOADS"] }
    @Test func testDownloading() throws {
        guard downloads != nil, let ids = ProcessInfo.processInfo.environment["PLUTO_KINDS"] else {
            try Test.cancel("no folder given")
        }
        let t = Toolbox.shared
        let start = Date()
        t.usePath(Self.shellPath)
        t.install(ids.split(separator: ",").map { ServerKind.named(String($0))! })
        var most: [String: Double] = [:]
        #expect(
            spin(280) {
                for (k, p) in t.installing { most[k] = max(most[k] ?? 0, p) }
                return t.installing.isEmpty
            }, "\(t.installing)")
        print("DBG", ids, t.failures, "progress", most, "seconds", Int(Date().timeIntervalSince(start)))
        #expect(t.failures.isEmpty)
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
        else { try Test.cancel("no folder with servers given") }
        try write(file, text)
        let e = open(file)
        let d = e.document
        Toolbox.shared.usePath(Self.shellPath)
        let i = w.intelligence!
        i.trust(true)
        for id in ids {
            if case .command(let c) = Toolbox.shared.availability(ServerKind.named(id)!) {
                #expect(
                    c[0].hasPrefix(downloads)
                        || c[0].hasPrefix(downloads.replacingOccurrences(of: "/private", with: "")), "\(c[0])")
            }
            #expect(
                spin(20) { i.servers[id]?.phase == .ready },
                "\(id) starts: \(Toolbox.shared.availability(ServerKind.named(id)!))")
        }
        for p in problems {
            #expect(
                spin(12) {
                    d.problems.list().contains {
                        $0.value.by.server.hasPrefix(p.by) && (p.says.isEmpty || $0.value.message.contains(p.says))
                    }
                }, "\(p) in \(d.problems.list().map { ($0.value.by, $0.value.message) })")
        }
        if let c = complete {
            e.reveal(.init(location: at.map { d.text.range(of: $0).upperBound } ?? d.text.length, length: 0))
            type(e.textView, c.typed)
            #expect(
                spin(12) { e.assist.completion.shown.contains { $0.label.hasPrefix(c.label) } },
                "completion of \(c.typed): \(e.assist.completion.shown.prefix(8).map(\.label))")
            e.assist.dismissCompletion()
        }
        if let f = formatted {
            e.textView.selectionManager.setSelectedRange(.init(location: 0, length: 0))
            d.apply([(.init(location: 0, length: d.text.length), f.0)])
            w.save(nil)
            #expect(spin(10) { self.disk(file) == f.1 }, "formatted: \(disk(file).debugDescription)")
        }
    }
    @Test func testOwnTypeScript() throws {
        try own(
            ["typescript", "oxlint", "oxfmt"], "a.tsx",
            "const n: number = \"x\";\ndebugger;\nexport const who = { name: \"a\" };\n",
            problems: [("typescript", "not assignable"), ("oxlint", "debugger")], complete: ("who.", "name"),
            formatted: ("const  a = {b:1}\nexport default a", "const a = { b: 1 };\nexport default a;\n"))
    }
    @Test func testOwnJavaScript() throws {
        try own(
            ["typescript", "oxlint", "oxfmt"], "a.js", "const list = [1];\ndebugger;\n",
            problems: [("oxlint", "debugger")], complete: ("list.", "map"), formatted: ("let  a=1", "let a = 1;\n"))
    }
    @Test func testOwnPython() throws {
        try own(
            ["ty", "ruff"], "a.py", "import json\nimport os\n\nn: int = \"x\"\n",
            problems: [("ty", "assignable"), ("ruff", "json")], complete: ("os.", "getcwd"),
            formatted: ("x = {'a':1}\n", "x = {\"a\": 1}\n"))
    }
    @Test func testOwnBash() throws {
        try own(
            ["bash-language-server"], "a.sh", "#!/bin/bash\ngreet() { echo \"$1\"; }\nname=a\necho $undefined_name\n",
            problems: [("bash-language-server", "undefined_name")], complete: ("gre", "greet"),
            formatted: ("if true;then\necho   a\nfi\n", "if true; then\n    echo a\nfi\n"))
    }
    @Test func testOwnHTML() throws {
        try own(
            ["superhtml"], "a.html",
            "<!DOCTYPE html>\n<html>\n<head><title>a</title></head>\n<body><div></body>\n</html>\n",
            problems: [("superhtml", "")],
            formatted: (
                "<!DOCTYPE html>\n<html>\n<head><title>a</title></head>\n<body>\n<p>a</p>\n</body>\n</html>\n",
                "<!DOCTYPE html>\n<html>\n\t<head><title>a</title></head>\n\t<body>\n\t\t<p>a</p>\n\t</body>\n</html>\n"
            ))
    }
    @Test func testOwnCSS() throws {
        try own(
            ["css-language-server", "oxfmt"], "a.css", "a { colr: red }\nb {  }\n",
            problems: [("css-language-server", "nknown property")], complete: ("backg", "background"), at: "b { ",
            formatted: ("a{color:red}", "a {\n  color: red;\n}\n"))
    }
    @Test func testOwnSCSS() throws {
        try own(
            ["css-language-server", "oxfmt"], "a.scss", "$c: red;\n.a { &:hover { colr: $c; } }\n.b {  }\n",
            problems: [("css-language-server", "nknown property")], complete: ("backg", "background"), at: ".b { ",
            formatted: (".a{&:hover{color:$c}}", ".a {\n  &:hover {\n    color: $c;\n  }\n}\n"))
    }
    @Test func testOwnJSON() throws {
        try own(
            ["json-language-server", "oxfmt"], "a.json", "{\"a\": 1,, \"b\": 2}\n",
            problems: [("json-language-server", "")], formatted: ("{\"a\":1}", "{ \"a\": 1 }\n"))
    }
    @Test func testOwnYAML() throws {
        try own(
            ["yaml-language-server", "oxfmt"], "a.yaml", "a: [1, 2\nb: 3\n", problems: [("yaml-language-server", "")],
            formatted: ("a:   1\nb:  [1,2]\n", "a: 1\nb: [1, 2]\n"))
    }
    @Test func testOwnTOML() throws {
        try own(
            ["tombi", "oxfmt"], "a.toml", "a = \nb = 1\n", problems: [("tombi", "")],
            formatted: ("a=1\nb  =  2\n", "a = 1\nb = 2\n"))
    }
    @Test func testOwnMarkdown() throws {
        try own(
            ["marksman", "oxfmt"], "a.md", "# One\n\n## Two\n\n[[#nothing]]\n\n", problems: [("marksman", "nothing")],
            complete: ("[y](#t", "Two"), formatted: ("# A\n* b\n* c\n", "# A\n\n- b\n- c\n"))
    }
    @Test func testOwnLaTeX() throws {
        try own(
            ["texlab"], "a.tex", "\\documentclass{article}\n\\begin{document}\n\\begin{center}\n\\end{document}\n",
            problems: [("texlab", "")], complete: ("\\alp", "alpha"), at: "{document}\n",
            formatted: ("\\begin{a}\nb\n\\end{a}\n", "\\begin{a}\nb\n\\end{a}\n"))
    }
    @Test func testOwnTypst() throws {
        try own(
            ["tinymist"], "a.typ", "= A\n#nothing\n\n", problems: [("tinymist", "unknown variable")],
            complete: ("#tex", "text"), formatted: ("#let a=1\n", "#let a = 1\n"))
    }
    @Test func testOwnGo() throws {
        try write("go.mod", "module t\n\ngo 1.24\n")
        try own(
            ["gopls"], "a.go",
            "package main\n\nimport \"strings\"\n\nfunc main() {\n\tvar n int = \"x\"\n\t_ = n\n\t_ = strings.ToUpper(\"a\")\n\t\n}\n",
            problems: [("gopls", "cannot use")], complete: ("strings.", "Contains"), at: "(\"a\")\n\t",
            formatted: (
                "package main\nfunc main(){\nprintln( 1 )\n}\n", "package main\n\nfunc main() {\n\tprintln(1)\n}\n"
            ))
    }
}
