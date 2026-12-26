import AppKit
import WebKit
import XCTest

@testable import PlutoApp

extension AppTests {
    private func ask(_ p: SVGPreview, _ js: String) -> Any? {
        var done = false
        var out: Any?
        (p.focus as! WKWebView).evaluateJavaScript(
            js,
            completionHandler: { v, _ in
                out = v
                done = true
            })
        XCTAssertTrue(spin(5) { done }, js)
        return out
    }
    private func width(_ p: SVGPreview) -> Double { ask(p, "image.getBoundingClientRect().width") as? Double ?? -1 }
    func testSVGPreview() throws {
        try write("a.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100\" height=\"50\">\n<g/>\n</svg>\n")
        let e = open("a.svg")
        w.showPreviewAside(nil)
        let p = try XCTUnwrap(w.allPanes.last?.preview as? SVGPreview)
        XCTAssertEqual(p.title, "Preview a.svg")
        XCTAssertTrue(w.activePane.editor === e, "the code keeps the focus")
        XCTAssertTrue(spin(10) { p.updates == 1 }, p.error ?? "nothing")
        XCTAssertNil(p.error)
        XCTAssertNil(p.message)
        XCTAssertEqual(width(p), 100, "its own size")
        // It follows the typing without saving.
        put(e, "width=\"1", 8)
        type(e.textView, "2")
        XCTAssertTrue(spin(5) { p.updates == 2 })
        XCTAssertLessThanOrEqual(width(p), p.focus.bounds.width - 47, "1200 wide gets smaller")
        XCTAssertGreaterThan(width(p), 50)
        // The text size shortcuts change only the drawing, which keeps its size while it is typed.
        let (size, fit) = (Settings.fontSize, width(p))
        p.focus.tryToPerform(#selector(AppDelegate.fontBigger(_:)), with: nil)
        XCTAssertEqual(width(p), fit * 1.1, accuracy: 0.5)
        put(e, "<g/>")
        type(e.textView, "<!-- -->")
        XCTAssertTrue(spin(5) { p.updates == 3 })
        XCTAssertEqual(width(p), fit * 1.1, accuracy: 0.5)
        p.fontReset(nil)
        XCTAssertEqual(width(p), fit, accuracy: 0.5)
        XCTAssertEqual(Settings.fontSize, size)
        // The last good drawing stays below an error.
        type(e.textView, "</b>")
        XCTAssertTrue(spin(5) { p.error != nil })
        XCTAssertEqual(p.error, "a.svg:2: Opening and ending tag mismatch: svg line 1 and b")
        XCTAssertEqual(width(p), fit, accuracy: 0.5)
        XCTAssertNil(p.message)
        for _ in 1...4 { e.textView.deleteBackward(nil) }
        XCTAssertTrue(spin(5) { p.error == nil })
        // Closing it and opening it again.
        w.focus(w.allPanes.last!)
        w.closeTab(nil)
        w.reopenTab(nil)
        XCTAssertTrue(w.activePane.preview is SVGPreview)
    }
    func testSVGMistakes() {
        for (s, line, says) in [
            ("", nil, "empty"), ("<p/>", nil, "outermost"), ("<svg/>", nil, "xmlns"), ("<svg>\n&nope;</svg>", 1, "nope"),
        ] as [(String, Int?, String)] {
            let m = SVGPreview.mistake(Data(s.utf8))
            XCTAssertEqual(m?.line, line, s)
            XCTAssertTrue(m?.text.contains(says) ?? false, "\(s): \(m?.text ?? "none")")
        }
        XCTAssertNil(SVGPreview.mistake(Data("<x:svg xmlns:x=\"http://www.w3.org/2000/svg\"/>".utf8)))
    }
    func testXMLFiles() {
        for n in ["a.xml", "a.svg", "a.plist", "a.atom", "a.rss"] {
            XCTAssertEqual(Language.of(URL(filePath: "/" + n))?.id, "xml", n)
        }
    }
    func testSVGColours() throws {
        try write(
            "a.svg",
            "<svg id=\"x\">\n<!-- c -->\n<style>.f { fill: red }</style>\n<style><![CDATA[.g { fill: red }]]></style>\n"
                + "<script>let a = 1</script>\n<text>words</text>\n</svg>\n")
        let e = open("a.svg")
        XCTAssertEqual(e.document.language?.id, "xml")
        XCTAssertTrue(spin(10) { e.document.tree != nil })
        e.colour()
        func colour(_ s: String) -> NSColor? {
            e.document.storage.attribute(
                .foregroundColor, at: e.document.text.range(of: s).location, effectiveRange: nil) as? NSColor
        }
        for s in ["svg id", "id=", "x\"", "c --", "fill: red }<", "fill: red }]", "let a"] {
            XCTAssertFalse(colour(s) === Theme.plain, s)
        }
        XCTAssertTrue(colour("words") === Theme.plain)
        XCTAssertTrue(colour("let a") === Theme.keyword)
        // Tags close themselves, also those that HTML leaves open.
        for t in ["link", "a:b"] {
            put(e, "<text>words")
            type(e.textView, "<\(t)>")
            XCTAssertTrue(e.document.text.contains("<\(t)></\(t)><text>"), e.textView.string)
        }
    }
    /// A drawing can come from anyone, so it runs nothing and asks for nothing.
    func testSVGPreviewRunsNothing() throws {
        try write(
            "a.svg",
            "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"9\" height=\"9\" onload=\"parent.bad = 1\"><script>parent.bad = 1; window.bad = 1</script></svg>"
        )
        open("a.svg")
        w.showPreview(nil)
        let p = try XCTUnwrap(w.activePane.preview as? SVGPreview)
        XCTAssertTrue(spin(10) { p.updates == 1 })
        _ = spin(0.3) { false }
        XCTAssertEqual(ask(p, "typeof window.bad") as? String, "undefined")
    }
}
