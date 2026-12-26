import AppKit
import XCTest

@testable import PlutoApp

extension AppTests {
    private func after(_ start: String, _ typed: String, _ name: String = "s.md") throws -> String {
        let v = try rust(start, "\(UUID().uuidString.prefix(8))\(name)")
        type(v, typed)
        return shown(v)
    }
    private func settings(_ s: String) throws {
        try FileManager.default.createDirectory(
            at: Settings.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: Settings.url)
        Settings.load()
    }
    private func forgetSettings() {
        try? FileManager.default.removeItem(at: Settings.url)
        Settings.load()
    }
    func testBuiltInSnippets() throws {
        XCTAssertEqual(UserSnippet.builtIn.count, 211)
        XCTAssertEqual(UserSnippet.all(for: nil, project: nil).count, 211, "all of them can be read")
        for (start, typed, want) in [
            ("$|$", "@a", "$\\alpha|$"), ("so |", "mk", "so ${}|{}$"), ("|", "dm", "$$\n|\n$$"),
            ("$|$", "xsr", "$x^{2}|$"), ("|", "alpha", "alpha|"),
            ("$$\n|\n$$", "pmat", "$$\n\\begin{pmatrix}\n|\n\\end{pmatrix}\n$$"),
        ] { XCTAssertEqual(try after(start, typed), want, typed) }
        XCTAssertEqual(try after("\\[ | \\]", "@a", "s.tex"), "\\[ \\alpha| \\]")
        for n in ["s.tex", "s.rs", "s.txt"] { XCTAssertEqual(try after("|", "mk dm @a", n), "mk dm @a|", n) }
    }
    func testChangedSnippets() throws {
        defer { forgetSettings() }
        try settings(
            #"{"snippets": {"@a": {"enabled": false}, "@b": {"body": "B"}, "mine": {"prefix": "zq", "body": "Z$0", "auto": true, "math": true}, "@g": {"prefix": "gg"}, "same": {"prefix": "@d", "body": "own", "auto": true, "math": true}}}"#
        )
        XCTAssertNil(Settings.mistake)
        XCTAssertEqual(try Settings.read(Settings.write(Settings.values)), Settings.values)
        for (typed, want) in [("@a", "@a"), ("@b", "B"), ("zq", "Z"), ("@g", "@g"), ("gg", "\\gamma"), ("@d", "own")] {
            XCTAssertEqual(try after("$|$", typed), "$\(want)|$", typed)
        }
        // The project's own go before those of the settings.
        try snippets(
            #"{"x": {"prefix": "@d", "body": "project", "auto": true}, "@e": {"prefix": "@e", "body": "e", "auto": true}}"#
        )
        XCTAssertEqual(try after("$|$", "@d"), "$project|$")
        XCTAssertEqual(try after("$|$", "@e"), "$e|$")
        Settings.change { $0.builtInSnippets = false }
        XCTAssertEqual(try after("$|$", "@t @b"), "$@t @b|$")
        XCTAssertEqual(try after("$|$", "zq"), "$Z|$")
        for (bad, says) in [
            (#"{"snippets": {"x": {"prefix": "a"}}}"#, "snippets.x needs"),
            (#"{"snippets": {"@a": {"text": "a"}}}"#, "snippets.@a.text is not a setting"),
            (#"{"snippets": {"@a": false}}"#, "snippets.@a must be an object"),
        ] {
            try settings(bad)
            XCTAssertTrue(Settings.mistake?.contains(says) ?? false, Settings.mistake ?? "nothing")
        }
    }
}
