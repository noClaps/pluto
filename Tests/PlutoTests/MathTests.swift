import AppKit
import XCTest

@testable import CodeEditTextView
@testable import PlutoApp

extension AppTests {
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
    func testMathPreview() throws {
        let v = try rust("The sum $\\frac{a}{b}|$ is", "k.md")
        w.window!.makeFirstResponder(v)
        type(v, "+1")
        XCTAssertTrue(spin(15) { MathPreview.shared.isShown })
        XCTAssertTrue(MathPreview.shared.isVisible, "drawn in a colour that shows")
        v.selectionManager.setSelectedRange(.init(location: 0, length: 0))
        XCTAssertFalse(MathPreview.shared.isShown)
    }
}
