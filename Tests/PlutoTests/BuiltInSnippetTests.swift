import AppKit
import Testing

@testable import PlutoApp

extension AppTests {
    private func after(_ start: String, _ typed: String, _ name: String = "s.md") throws -> String {
        let v = try rust(start, "\(UUID().uuidString.prefix(8))\(name)")
        type(v, typed)
        return shown(v)
    }
    @Test func testBuiltInSnippets() throws {
        #expect(UserSnippet.builtIn.count == 211)
        #expect(UserSnippet.all(for: nil, project: nil).count == 211, "all of them can be read")
        for (start, typed, want) in [
            ("$|$", "@a", "$\\alpha|$"), ("so |", "mk", "so ${}|{}$"), ("|", "dm", "$$\n|\n$$"),
            ("$|$", "xsr", "$x^{2}|$"), ("|", "alpha", "alpha|"),
            ("$$\n|\n$$", "pmat", "$$\n\\begin{pmatrix}\n|\n\\end{pmatrix}\n$$"),
        ] { #expect(try after(start, typed) == want, "\(typed)") }
        #expect(try after("\\[ | \\]", "@a", "s.tex") == "\\[ \\alpha| \\]")
        for n in ["s.tex", "s.rs", "s.txt"] { #expect(try after("|", "mk dm @a", n) == "mk dm @a|", "\(n)") }
    }
    @Test func testChangedSnippets() throws {
        defer { Settings.forget() }
        Settings.change {
            $0 = Settings.read(
                #"{"snippets": {"@a": {"enabled": false}, "@b": {"body": "B"}, "mine": {"prefix": "zq", "body": "Z$0", "auto": true, "math": true}, "@g": {"prefix": "gg"}, "same": {"prefix": "@d", "body": "own", "auto": true, "math": true}}}"#
            )
        }
        #expect(Settings.read(Settings.write(Settings.values)) == Settings.values)
        for (typed, want) in [("@a", "@a"), ("@b", "B"), ("zq", "Z"), ("@g", "@g"), ("gg", "\\gamma"), ("@d", "own")] {
            #expect(try after("$|$", typed) == "$\(want)|$", "\(typed)")
        }
        // The project's own go before those of the settings.
        try snippets(
            #"{"x": {"prefix": "@d", "body": "project", "auto": true}, "@e": {"prefix": "@e", "body": "e", "auto": true}}"#
        )
        #expect(try after("$|$", "@d") == "$project|$")
        #expect(try after("$|$", "@e") == "$e|$")
        Settings.change { $0.builtInSnippets = false }
        #expect(try after("$|$", "@t @b") == "$@t @b|$")
        #expect(try after("$|$", "zq") == "$Z|$")
    }
}
