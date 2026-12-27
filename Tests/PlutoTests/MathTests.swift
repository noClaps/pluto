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
    func testMathPreviewSpot() {
        let area = NSRect(x: 100, y: 100, width: 800, height: 600)
        func spot(_ w: CGFloat, _ h: CGFloat, _ y: CGFloat, _ height: CGFloat, right: CGFloat = 400) -> NSRect? {
            let block = NSRect(x: 160, y: y, width: 20, height: height)
            guard let s = MathPreview.spot(for: .init(width: w, height: h), at: block, in: area, right: { right })
            else { return nil }
            let r = NSRect(
                origin: s.origin, size: .init(width: w * s.scale + 16, height: h * s.scale + 16))
            XCTAssertTrue(area.contains(r), "\(r) is inside the editor")
            XCTAssertFalse(r.intersects(.init(x: 160, y: y, width: right - 160, height: height)), "\(r) covers it")
            return r
        }
        XCTAssertEqual(spot(200, 100, 300, 60), .init(x: 160, y: 364, width: 216, height: 116), "above")
        XCTAssertEqual(spot(200, 100, 600, 60), .init(x: 160, y: 480, width: 216, height: 116), "below")
        XCTAssertEqual(spot(200, 100, 600, 300), .init(x: 160, y: 480, width: 216, height: 116), "top out of sight")
        XCTAssertEqual(spot(200, 100, 150, 500), .init(x: 412, y: 534, width: 216, height: 116), "beside")
        XCTAssertEqual(spot(200, 100, 0, 900), .init(x: 412, y: 580, width: 216, height: 116), "both ends out of sight")
        XCTAssertEqual(spot(700, 100, 300, 60), .init(x: 160, y: 364, width: 716, height: 116))
        XCTAssertEqual(spot(760, 100, 300, 60)?.minX, 120, "moves left to fit")
        XCTAssertEqual(spot(200, 100, 200, 400, right: 850)?.height, 92, "smaller")
        XCTAssertNil(spot(200, 100, 140, 520, right: 850), "no room")
        XCTAssertNil(spot(200, 100, 700, 60), "scrolled away")
        XCTAssertNil(spot(200, 100, 40, 60), "scrolled away")
    }
    func testMathPreviewFollows() throws {
        let filler = String(repeating: "Words.\n\n", count: 60)
        let v = try rust(filler + "$$\na\n+ b|\n$$\n\n" + filler, "f.md")
        w.window!.makeFirstResponder(v)
        v.scrollSelectionToVisible()
        type(v, "+1")
        XCTAssertTrue(spin(15) { MathPreview.shared.isShown })
        let a = w.activePane.editor!.assist, clip = v.enclosingScrollView!.contentView, start = clip.bounds.minY
        func scroll(_ d: CGFloat) {
            clip.scroll(to: .init(x: 0, y: start + d))
            v.enclosingScrollView!.reflectScrolledClipView(clip)
        }
        for d in stride(from: CGFloat(0), through: 600, by: 60) {
            scroll(d)
            guard let (block, area) = a.mathPlace(), block.maxY > area.minY + 1, block.minY < area.maxY - 1 else {
                XCTAssertFalse(MathPreview.shared.isShown, "out of sight")
                continue
            }
            let p = try XCTUnwrap(MathPreview.shared.shownAt)
            XCTAssertTrue(p.minY == block.maxY + 4 || p.maxY == block.minY - 4, "\(p) is at the edge of \(block)")
        }
        scroll(3000)
        XCTAssertFalse(MathPreview.shared.isShown)
        scroll(0)
        XCTAssertTrue(MathPreview.shared.isShown, "back in sight")
    }
    func testMathPreviewScrolls() throws {
        let rows = (1...30).map { "x_{\($0)} &= \\frac{a}{b} \\\\" }
        func at(_ row: Int) throws -> (part: NSRect, whole: NSSize) {
            var all = rows
            all[row] = "|" + all[row]
            let v = try rust("$$\n\\begin{aligned}\n\(all.joined(separator: "\n"))\n\\end{aligned}\n$$", "s\(row).md")
            w.window!.makeFirstResponder(v)
            type(v, "y")
            XCTAssertTrue(spin(15) { MathPreview.shared.isShown })
            XCTAssertTrue(MathPreview.shared.canScroll)
            shoot(NSApp.windows.first { $0.isVisible && $0.frame == MathPreview.shared.shownAt }, "math-row-\(row)")
            return MathPreview.shared.seen
        }
        let top = try at(0)
        XCTAssertGreaterThan(top.whole.height, 600)
        XCTAssertEqual(top.part.height, 400)
        XCTAssertEqual(top.part.minY, 0)
        let middle = try at(15)
        XCTAssertEqual(middle.part.midY, middle.whole.height / 2, accuracy: 40)
        let end = try at(29)
        XCTAssertEqual(end.part.maxY, end.whole.height, accuracy: 1)
        // By hand, with the pointer over it.
        let panel = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.frame == MathPreview.shared.shownAt })
        let view = try XCTUnwrap(panel.contentView?.hitTest(.init(x: 40, y: 200))?.enclosingScrollView)
        // A scroll view takes no wheel before the event loop has run, which a slow Mac may not have come to yet.
        let moved = spin(3) {
            let wheel = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 100, wheel2: 0, wheel3: 0)
            if let e = wheel.flatMap(NSEvent.init) { view.scrollWheel(with: e) }
            return MathPreview.shared.seen.part.minY < end.part.minY - 20
        }
        XCTAssertTrue(
            moved,
            "\(MathPreview.shared.seen) was \(end), panel \(panel.frame), visible \(panel.isVisible), view \(view.frame)")
        let v = try rust("$a|$", "small.md")
        w.window!.makeFirstResponder(v)
        type(v, "b")
        XCTAssertTrue(spin(15) { MathPreview.shared.isShown })
        XCTAssertFalse(MathPreview.shared.canScroll, "the text under it can be clicked")
    }
}
