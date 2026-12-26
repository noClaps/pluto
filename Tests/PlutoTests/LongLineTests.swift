import AppKit
import XCTest

@testable import CodeEditTextView
@testable import PlutoApp

extension AppTests {
    /// Where the characters of the first line are, sampled, with its last ones and its end.
    private func places(_ v: CodeTextView) -> [CGPoint] {
        w.window!.layoutIfNeeded()
        v.layoutSubtreeIfNeeded()
        let n = v.editor!.document.lines.content(0, in: v.string as NSString).upperBound
        return (Array(stride(from: 0, to: n, by: 97)) + (max(0, n - 5)...n)).map {
            v.layoutManager.rectForOffset($0)?.origin ?? .init(x: -1, y: -1)
        }
    }
    /// Waits until what an edit left for later is laid out too.
    private func finish(_ v: CodeTextView, line: UInt = #line) {
        _ = places(v)
        XCTAssertTrue(spin { !v.layoutManager.textLineForIndex(0)!.data.isUnfinished }, line: line)
    }
    /// Makes random edits to a very long first line. What is kept between them must give the result of laying it all out again.
    private func shake(
        _ v: CodeTextView, _ inserts: [String], steps: Int, reach: Int = 25_000, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var seed: UInt64 = 42
        func random(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % max(1, n)
        }
        let text = { v.string as NSString }
        for step in 0..<steps {
            let n = text().length
            let at = random(min(n, reach))
            let s = inserts[random(inserts.count)]
            let r = text().rangeOfComposedCharacterSequences(
                for: .init(location: at, length: min(n - at, [0, 0, 1, 30, 3000][random(5)])))
            if step % 9 == 8 {
                v._undoManager?.undo()
            } else {
                v.apply([(random(3) == 0 ? .init(location: r.location, length: 0) : r, s)])
            }
            if step % 3 == 0 { continue }  // several edits between two looks
            if v.editor!.live.isOn {
                XCTAssertTrue(spin(20) { !v.editor!.live.isBehind }, "step \(step)", file: file, line: line)
            }  // the parser may answer later, and what is out of sight follows
            finish(v)
            let kept = places(v)
            let height = v.layoutManager.textLineForIndex(0)!.height
            v.editor!.applyFont()
            finish(v)
            let fresh = places(v)
            XCTAssertEqual(kept.count, fresh.count, file: file, line: line)
            XCTAssertEqual(height, v.layoutManager.textLineForIndex(0)!.height, accuracy: 0.1, file: file, line: line)
            if let i = kept.indices.first(where: {
                abs(kept[$0].x - fresh[$0].x) > 0.05 || abs(kept[$0].y - fresh[$0].y) > 0.05
            }) {
                return XCTFail(
                    "step \(step), inserted \(s.prefix(9).debugDescription) at \(r): sample \(i) of \(kept.count) at \(kept[i]), not \(fresh[i])",
                    file: file, line: line)
            }
        }
    }
    private static let odd = [
        "x", "12345", "\t", "🙂", "e\u{301}", "\u{301}", String(repeating: "word ", count: 500), "a\tb\tc", " ", "\n",
        "日本語", "\r\n", String(repeating: "w", count: 300),
    ]
    func testLongLinesInPieces() throws {
        shake(
            try rust(
                "|" + (0..<900).map { "{\"key\": \($0), \"b\": \"é🙂\"}," }.joined() + "\nnext line\n", "long.json"),
            Self.odd, steps: 60)
    }
    func testLongLinesWrapped() throws {
        let v = try rust(
            "|" + (0..<900).map { "{\"key\": \($0), \"b\": \"é🙂\"}," }.joined() + "\nnext line\n", "long.json")
        v.toggleWrap(nil)
        shake(v, Self.odd, steps: 60)
    }
    /// Text that repeats never breaks where it did before an edit. What is out of sight is wrapped again later, and until then all of it is still there.
    func testRepeatedTextIsWrappedInSteps() throws {
        for (i, s) in ["hello world abc 123 ", "שלום עולם abc 123 "].enumerated() {
            let v = try rust("|" + String(repeating: s, count: 3000) + "\n\nnext\n", "again\(i).md")
            let line = { v.layoutManager.textLineForIndex(0)! }
            finish(v)
            var steps = 0
            var whole = 0
            for at in [0, 3, 20_000, 0, 9_000, 9_000] {
                v.selectionManager.setSelectedRange(.init(location: at, length: 0))
                type(v, "xy")
                w.window!.layoutIfNeeded()
                steps += line().data.isUnfinished ? 1 : 0
                XCTAssertEqual(line().data.lineFragments.length, line().range.length)
                whole = v.string.utf16.count
                let end = v.layoutManager.rectForOffset(whole)!
                XCTAssertGreaterThan(end.minY, v.layoutManager.rectForOffset(whole - 10)!.minY)
            }
            XCTAssertGreaterThan(steps, 2)
            finish(v)
            let kept = places(v)
            let height = line().height
            v.editor!.applyFont()
            finish(v)
            XCTAssertEqual(kept, places(v))
            XCTAssertEqual(height, line().height, accuracy: 0.1)
        }
        // Right after opening, what is out of sight only stands in for what comes, but it can be looked at and edited.
        let o = try rust("|" + String(repeating: "hello world abc 123 ", count: 3000) + "\n\nnext\n", "stand.md")
        let l = o.layoutManager.textLineForIndex(0)!
        XCTAssertTrue(l.data.isUnfinished)
        XCTAssertEqual(l.data.lineFragments.length, l.range.length)
        let near = o.layoutManager.rectForOffset(59_990)!
        XCTAssertGreaterThan(near.minY, 1000)
        XCTAssertGreaterThan(o.layoutManager.rectForOffset(59_995)!.minX, near.minX)
        o.moveToEndOfDocument(nil)
        w.window!.layoutIfNeeded()
        o.selectionManager.setSelectedRange(.init(location: 40_000, length: 0))
        type(o, "ab")
        finish(o)
        let had = places(o)
        o.editor!.applyFont()
        finish(o)
        XCTAssertEqual(had, places(o))
        let v = try rust("|" + String(repeating: "שלום עולם abc 123 (מה) ", count: 1500) + "\n\nnext\n", "again.md")
        shake(v, ["x", "אבג", " ", "12", String(repeating: "日本", count: 900)], steps: 40, reach: 30_000)
    }
    func testLongProse() throws {
        let v = try rust(
            "|" + String(repeating: "some *plain* words, `code` and $x^2$ in a very long paragraph ", count: 300)
                + "\n\nnext\n", "long.md")
        XCTAssertTrue(v.wrapLines)
        shake(v, Self.odd + ["*", "**bold**", "`"], steps: 30, reach: 16_000)
    }
    func testLongRightToLeft() throws {
        let line = String(repeating: "שלום עולם abc 123 (مرحبا) 🙂 ", count: 400)
        // The first letter makes the line run from left to right, so it is laid out in pieces.
        let mixed =
            "{\"key\": 1, " + String(repeating: "\"name\": \"שלום (עולם) 12\", \"b\": [\"مرحبا\"], ", count: 300)
        shake(
            try rust("|" + mixed + "\nnext\n", "mixed.json"), Self.odd + ["אבג", "(א", "ב)", "abc"], steps: 40,
            reach: 11_000)
        // Brackets whose ends are far apart, with digits at both sides of one.
        for (i, s) in ["[\"" + line + "\"]", "12 (" + line + "12) 34 [" + line + "abc] abc"].enumerated() {
            shake(
                try rust("|" + s + "\nnext\n", "far\(i).json"), ["x", "אבג", "12", ")", "(", "]", "["], steps: 30,
                reach: 24_000)
        }
        shake(try rust("|" + line + "\nnext\n", "rtl.json"), Self.odd + ["אבג"], steps: 15, reach: 10_000)
        let v = try rust("|" + line + "\nnext\n", "rtl2.json")
        v.toggleWrap(nil)
        shake(v, ["x", "אבג", " ", "12", "🙂"], steps: 30, reach: 10_000)
    }
    /// Lines end where macOS says they do, also when a large text is split over the cores.
    func testLineTreeOfLargeFiles() {
        var seed: UInt64 = 5
        func random(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % n
        }
        let bits = [
            "a", "bc", "\n", "\r", "\r\n", "\u{85}", "\u{2028}", "\u{2029}", "\u{b}", "\u{c}", "é", "\t", "🙂", "\0",
        ]
        for size in [0, 1, 3, 50, 300, 700_000] {
            for tail in size > 1000 ? [""] : ["", "\n", "\r"] {
                let s = ((0..<size).map { _ in bits[random(bits.count)] }.joined() + tail) as NSString
                var ends: [Int] = []
                var at = 0
                while at < s.length {
                    var end = 0
                    var content = 0
                    s.getLineStart(nil, end: &end, contentsEnd: &content, for: .init(location: at, length: 0))
                    if content < end { ends.append(end) }
                    at = end
                }
                XCTAssertEqual(TextLineStorage<TextLine>.lineEnds(in: s), ends, "\(size)")
                let tree = TextLineStorage<TextLine>()
                tree.buildFromTextStorage(NSTextStorage(string: s as String), estimatedLineHeight: 2)
                XCTAssertEqual(tree.count, ends.count + 1)
                XCTAssertEqual(tree.length, s.length)
                XCTAssertEqual(tree.height, CGFloat(2 * (ends.count + 1)))
                let all = ends.last == s.length ? ends : ends + [s.length]
                XCTAssertEqual(tree.map(\.range.upperBound), all)
                XCTAssertEqual(tree.map(\.index), Array(all.indices))  // an empty last line is left out
                for _ in 0..<20 where s.length > 0 {
                    let o = random(s.length)
                    let l = tree.getLine(atOffset: o)
                    XCTAssertEqual(l?.index, ends.firstIndex { $0 > o } ?? ends.count)
                }
            }
        }
    }
    /// Words in very long lines get the fonts that macOS would give them.
    func testSubstituteFonts() throws {
        for name in ["f.md", "f.txt"] {
            let s = String(repeating: "שלום עולם abc 123 مرحبا بالعالم שָׁלוֹם مَرْحَبًا 日本 🙂 ", count: 120)
            let v = try rust("|" + s + "\nשלום\n", name)
            let t = v.textStorage!
            let asked = v.typingAttributes[.font] as! NSFont
            let a = NSMutableAttributedString(string: s, attributes: [.font: asked])
            a.fixAttributes(in: .init(location: 0, length: a.length))
            t.ensureAttributesAreFixed(in: .init(location: 0, length: t.length))
            for i in stride(from: 0, to: a.length, by: 1) {
                let x = t.attribute(.font, at: i, effectiveRange: nil) as! NSFont
                let y = a.attribute(.font, at: i, effectiveRange: nil) as! NSFont
                if x != y {
                    return XCTFail(
                        "\(name) at \(i): \(x), not \(y): \((s as NSString).substring(with: .init(location: max(0, i - 5), length: 10)))"
                    )
                }
            }
        }
    }
    /// A line in pieces looks just as it does to Core Text in one go.
    func testPiecesMatchCoreText() throws {
        var seed: UInt64 = 7
        func random(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % max(1, n)
        }
        let bits = [
            "key", "\": ", "שלום", " ", "12", "(", ")", "[", "]", "مرحبا", ", ", "🙂", "x1", "e\u{301}", "{", "}", "-",
            "ab cd",
        ]
        var split = 0
        for round in 0..<Int(ProcessInfo.processInfo.environment["ROUNDS"] ?? "120")! {
            // Every other line runs from right to left, and so do its pieces.
            let isReversed = round % 2 == 1
            var s = isReversed ? "שלום " : "let "
            while s.utf16.count < 6000 { s += bits[random(bits.count)] }
            if round % 3 == 0 { s = (isReversed ? " \tב" : "a\tb") + s }
            let a = NSAttributedString(
                string: s, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)])
            let text = try XCTUnwrap(LongText(a, range: .init(location: 0, length: a.length)))
            XCTAssertEqual(text.runsLeftToRight, !isReversed)
            let pieces = text.pieces(reusing: nil) { p, r in
                let l = CTTypesetterCreateLine(
                    CTTypesetterCreateWithAttributedString(p), .init(location: r.location, length: r.length))
                return .init(ctLine: l, descent: 0, width: CTLineGetTypographicBounds(l, nil, nil, nil), height: 0)
            }
            let whole = CaretTable(CTLineCreateWithAttributedString(a))
            split += pieces.count > 1 ? 1 : 0
            XCTAssertEqual(pieces.map(\.length).reduce(0, +), a.length)
            var at = 0
            var x =
                isReversed
                ? pieces.reduce(0) { $0 + $1.data.width } - LineFragment.overhang(of: pieces.last!.data.ctLine) : 0
            for p in pieces {
                if isReversed { x = max(0, x - p.data.width) }
                let t = CaretTable(p.data.ctLine)
                for i in 1..<p.length where abs(t.x(at: i) + x - whole.x(at: at + i)) > 0.1 {
                    return XCTFail(
                        "round \(round): \(at + i) is at \(t.x(at: i) + x), not \(whole.x(at: at + i)): \((s as NSString).substring(with: .init(location: at + max(0, i - 20), length: 30)))"
                    )
                }
                at += p.length
                if !isReversed { x += p.data.width }
            }
        }
        XCTAssertGreaterThan(split, 115)  // very deep brackets keep a whole line together
    }
    /// Embedded code that is parsed again only where it changed gives the same colours as parsing it all.
    func testEmbeddedCodeIsParsedInParts() throws {
        let v = try rust(
            "|# T\n\n" + String(repeating: "some *plain* `code` and $x^2$ [link](to) ", count: 60)
                + "\n\nmore **bold** text\n\n```rust\nfn a() { let s = \"x\"; }\n```\n\n| a | *b* |\n|---|---|\n| 1 | `2` |\n",
            "in.md")
        let d = v.editor!.document
        var seed: UInt64 = 11
        func random(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % max(1, n)
        }
        let bits = ["*", "`", "x", "\n", "\n\n", "**b**", "$", "[", "](u)", " ", "```\n", "é", "|", "# "]
        for step in 0..<120 {
            let n = v.string.utf16.count
            let r = (v.string as NSString).rangeOfComposedCharacterSequences(
                for: .init(location: random(n), length: [0, 0, 1, 12][random(4)]))
            if step % 7 == 6 { v._undoManager?.undo() } else { v.apply([(r, bits[random(bits.count)])]) }
            let all = NSRange(location: 0, length: d.storage.length)
            let fresh = Syntax(d.language!)!
            fresh.parse(d.text)
            let ours = try XCTUnwrap(d.tree)
            let a = ours.colours(in: all, of: d.text, lines: d.lines)
            let b = fresh.colours(in: all, of: d.text, lines: d.lines)
            let x = ours.live(in: all, d.text, d.lines).items
            let y = fresh.live(in: all, d.text, d.lines).items
            XCTAssertEqual(a.map(\.0), b.map(\.0), "step \(step)")
            XCTAssertTrue(a.map(\.1) == b.map(\.1), "step \(step)")
            XCTAssertEqual(x.map(\.range), y.map(\.range), "step \(step)")
            if a.map(\.0) != b.map(\.0) { return }
        }
    }
    /// What undo changes back looks like it does in a new layout, also where only its colour or font changed.
    func testUndoLaysOutItsStyles() throws {
        let v = try rust("|some *plain* words\n\nlast\n", "u.md")
        _ = spin(0.3) { false }
        v.selectionManager.setSelectedRange(.init(location: 5, length: 1))
        type(v, " ")
        XCTAssertEqual(places(v).count, 7)
        _ = spin(0.3) { false }
        for undo in [true, false, true] {
            undo ? v._undoManager?.undo() : v._undoManager?.redo()
            func widths() -> [CGFloat] { (0..<18).map { v.layoutManager.rectForOffset($0)?.minX ?? -1 } }
            let kept = widths()
            v.layoutManager.resetEstimates()
            v.layoutSubtreeIfNeeded()
            XCTAssertEqual(kept, widths())
        }
    }
    /// The quick ways to place the cursor and to draw give what Core Text gives.
    func testCaretsAndGlyphsMatchCoreText() throws {
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let samples = [
            "let a = 1; // plain", "a\tb\t\tc", "é🙂 👨‍👩‍👧 e\u{301}x 日本語", "שלום עולם abc 123", "abc שלום (12) def",
            "مرحبا بالعالم ok", "x fi ffi 🇫🇷🇩🇪 end",
        ]
        for s in samples {
            let a = NSMutableAttributedString(string: s, attributes: [.font: font, .foregroundColor: Theme.plain])
            let n = a.length
            for (i, c) in [Theme.keyword, Theme.string, .labelColor].enumerated() where n > i * 5 + 3 {
                a.addAttribute(
                    .foregroundColor, value: c,
                    range: a.mutableString.rangeOfComposedCharacterSequences(for: .init(location: i * 5, length: 3)))
            }
            a.addAttribute(.kern, value: 7, range: a.mutableString.rangeOfComposedCharacterSequence(at: 1))
            if n > 8 {
                a.addAttribute(
                    .underlineStyle, value: 1, range: a.mutableString.rangeOfComposedCharacterSequence(at: 7))
            }
            let line = CTLineCreateWithAttributedString(a)
            let table = CaretTable(line)
            var at = 0
            while at < n {
                // Between two directions there are two right places.
                var other: CGFloat = 0
                let first = CTLineGetOffsetForStringIndex(line, at, &other)
                let x = table.x(at: at)
                XCTAssertEqual(
                    x, abs(x - first) < abs(x - other) ? first : other,
                    accuracy: a.attribute(.kern, at: max(0, at - 1), effectiveRange: nil) != nil
                        || a.attribute(.kern, at: at, effectiveRange: nil) != nil ? 7.1 : 0.6, "\(s) at \(at)")
                at = a.mutableString.rangeOfComposedCharacterSequence(at: at).upperBound
            }
            for x in stride(from: 45.0, to: CTLineGetTypographicBounds(line, nil, nil, nil), by: 3.3) {
                let i = CTLineGetStringIndexForPosition(line, .init(x: x, y: 5))
                let j = table.offset(atX: x)
                if i != j { XCTAssertEqual(table.x(at: i), table.x(at: j), accuracy: 16, "\(s) at x \(x): \(i), \(j)") }
            }
            func bitmap(_ draw: (CGContext) -> Void) -> Data {
                let r = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 60, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 3200, bitsPerPixel: 32)!
                let g = NSGraphicsContext(bitmapImageRep: r)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = g
                let c = g.cgContext
                c.scaleBy(x: 2, y: 2)
                c.setFillColor(.white)
                c.fill(.init(x: 0, y: 0, width: 400, height: 30))
                c.translateBy(x: 0, y: 30)
                c.scaleBy(x: 1, y: -1)
                c.textMatrix = .init(scaleX: 1, y: -1)
                c.textPosition = .init(x: 5, y: 20)
                draw(c)
                NSGraphicsContext.restoreGraphicsState()
                return Data(bytes: r.bitmapData!, count: 3200 * 60)
            }
            let ours = bitmap { GlyphPainter.draw(line, in: $0, from: -100, to: 1000) }
            let theirs = bitmap { CTLineDraw(line, $0) }
            XCTAssertNotEqual(theirs, bitmap { _ in })
            let off = zip(ours, theirs).filter { abs(Int($0) - Int($1)) > 1 }.count
            XCTAssertEqual(off, 0, "\(s) is drawn differently in \(off) places")
        }
    }
    /// Only what shows of a very long line is coloured, and it still is after an edit and after scrolling.
    func testLongLineColours() throws {
        try write("one.json", "[" + (0..<8_000).map { "{\"a\":\($0)}" }.joined(separator: ",") + "]")
        let e = open("one.json")
        let v = e.textView
        let clip = e.scroll.contentView
        w.window!.layoutIfNeeded()
        XCTAssertTrue(spin { e.document.tree?.root != nil })
        XCTAssertLessThan(try XCTUnwrap(v.visibleTextRange).length, 1000)
        func coloured(_ why: String) {
            w.window!.layoutIfNeeded()
            let r = v.visibleTextRange!
            let s = v.textStorage!
            let digit = (r.location..<r.upperBound).first {
                (48...57).contains((s.string as NSString).character(at: $0))
            }!
            XCTAssertTrue(
                s.attribute(.foregroundColor, at: digit, effectiveRange: nil) as? NSColor
                    === Theme.colour(for: "number"), why)
            XCTAssertTrue(r.contains(v.layoutManager.textOffsetAtPoint(.init(x: clip.bounds.midX, y: 5))!), why)
        }
        XCTAssertTrue(
            spin(2) {
                e.document.storage.attribute(.foregroundColor, at: 6, effectiveRange: nil) as? NSColor
                    === Theme.colour(for: "number")
            })
        coloured("at first")
        clip.scroll(to: .init(x: v.frame.width / 2, y: clip.bounds.minY))
        coloured("in the middle")
        v.moveToRightEndOfLine(nil)
        coloured("at the end")
        v.moveLeft(nil)
        type(v, ",7")
        _ = spin(0.4) { false }
        coloured("after typing")
        v.selectAll(nil)
        XCTAssertEqual(v.selectionManager.outlines(for: .init(location: 0, length: v.string.utf16.count)).count, 1)
        v.toggleWrap(nil)
        w.window!.layoutIfNeeded()
        XCTAssertGreaterThan(v.layoutManager.rectForOffset(v.string.utf16.count)!.minY, 1000, "wraps as before")
        v.toggleWrap(nil)
    }
}

extension AppTests {
    /// The hard cases, in an optimised build: PLUTO_SPEED=1, and PLUTO_CASE=name for one of them. "later" is what the main thread still does afterwards,
    /// such as painting colours that arrive from the background.
    func testSpeedOfLongLines() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PLUTO_SPEED"] != nil else { throw XCTSkip("only on request") }
        func objects(_ kb: Int) -> String { "[" + (0..<kb * 72).map { "{\"a\":\($0)}" }.joined(separator: ",") + "]" }
        func words(_ s: String, _ kb: Int) -> String {
            String(repeating: s + " ", count: kb * 1024 / (s.utf16.count + 1))
        }
        // Words that vary, as in real prose. The same phrase over and over never breaks where it did before an edit.
        func prose(_ kb: Int) -> String {
            var seed: UInt64 = 3
            var out = ""
            var n = 0
            let w =
                "some *plain* words in a very long paragraph with `code` and **bold** parts that go on without ever an end to them however far you may read"
                .split(separator: " ")
            while n < kb * 1000 {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let x = w[Int(seed >> 33) % w.count]
                out += x + " "
                n += x.count + 1
            }
            return out
        }
        let cases: [(name: String, file: String, text: () -> String, wrap: Bool)] = [
            ("line100K", "a.json", { objects(100) }, false), ("line1M", "b.json", { objects(1000) }, false),
            ("lines", "c.json", { (0..<300).map { _ in objects(10) }.joined(separator: "\n") }, false),
            ("wrap100K", "d.json", { objects(100) }, true), ("wrap1M", "e.json", { objects(1000) }, true),
            ("prose", "f.md", { "# One\n\n" + prose(100) }, true),
            ("rtl", "g.json", { "[\"" + words("שלום עולם abc 123", 100) + "\"]" }, false),
            ("rtlwrap", "h.md", { words("שלום עולם abc 123", 100) }, true),
        ]
        WarmUp.start()
        WarmUp.prepare([("a.json", 1), ("a.md", 1)])
        _ = spin(1.5) { false }  // as when Pluto opens
        for c in cases where env["PLUTO_CASE"].map({ $0 == c.name }) ?? true {
            try write(c.file, c.text())
            w.window!.orderFrontRegardless()
            var e: EditorView!
            func frame() {
                w.window!.contentView!.layoutSubtreeIfNeeded()
                w.window!.displayIfNeeded()
                CATransaction.flush()
            }
            func time(_ f: () -> Void) -> (now: Double, later: Double) {
                let t = CACurrentMediaTime()
                f()
                frame()
                let now = CACurrentMediaTime() - t
                var later = 0.0
                var last = CACurrentMediaTime()
                let end = last + 0.03
                while last < end {
                    RunLoop.main.run(mode: .default, before: Date() + 0.002)
                    let n = CACurrentMediaTime()
                    later = max(later, n - last - 0.002)
                    last = n
                }
                return (now * 1000, max(0, later) * 1000)
            }
            func report(_ what: String, _ n: Int, _ f: (Int) -> Void) {
                var x: [(now: Double, later: Double)] = []
                let long = env["PLUTO_PROFILE"] == what
                let end = Date() + (long ? 12 : 2.5)
                for i in 0..<(long ? 5000 : n) where x.count < 3 || Date() < end { x.append(time { f(i) }) }
                let s = x.map(\.now).sorted()
                print(
                    String(
                        format: "SPEED %@ %@ median %.1f worst %.1f later %.1f", c.name, what, s[s.count / 2], s.last!,
                        x.map(\.later).max()!))
            }
            report("open", 1) { _ in e = self.open(c.file) }
            let v = e.textView
            let clip = e.scroll.contentView
            _ = spin(1) { false }
            if c.wrap != v.wrapLines { report("wrap", 1) { _ in v.toggleWrap(nil) } }
            v.selectionManager.setSelectedRange(.init(location: 12, length: 0))
            report("type at start", 15) { _ in self.type(v, "1") }
            if !c.wrap {
                report("scroll across", 40) { i in clip.scroll(to: .init(x: CGFloat(i) * 400, y: clip.bounds.minY)) }
            }
            if c.wrap || c.name == "lines" {
                report("scroll down", 40) { i in
                    if env["PLUTO_PROFILE"] != nil, i % 40 == 0 { v.editor!.applyFont() }
                    clip.scroll(to: .init(x: 0, y: CGFloat(i % 40) * 130))
                }
            }
            report("go to end", 1) { _ in v.moveToEndOfDocument(nil) }
            report("type at end", 15) { _ in self.type(v, "2") }
            report("select", 1) { _ in v.selectAll(nil) }
        }
    }

    /// Lines out of view forget their layout, and get it back when something asks where their text is.
    func testLinesOutOfView() throws {
        try write("a.txt", (0..<3000).map { "\($0) some words on a line" }.joined(separator: "\n"))
        let v = open("a.txt").textView, clip = v.editor!.scroll
        func scroll(_ y: CGFloat) {
            clip.contentView.scroll(to: .init(x: 0, y: y))
            clip.reflectScrolledClipView(clip.contentView)
            w.window!.contentView!.layoutSubtreeIfNeeded()
        }
        func isAway(_ line: Int) -> Bool { v.layoutManager.textLineForIndex(line)!.data.isAway }
        scroll(0)
        let start = v.editor!.document.lines.start(3)
        v.selectionManager.setSelectedRange(.init(location: start + 7, length: 0))
        let place = try XCTUnwrap(v.layoutManager.rectForOffset(start + 7)), height = v.frame.height
        let other = try XCTUnwrap(v.layoutManager.rectForOffset(start + 40))
        XCTAssertFalse(isAway(4))
        scroll(20_000)
        XCTAssertTrue(isAway(4))  // not line 3, whose place the cursor asks for
        XCTAssertEqual(v.layoutManager.rectForOffset(start + 40), other)
        XCTAssertFalse(isAway(4))
        XCTAssertEqual(v.frame.height, height)
        XCTAssertEqual(v.layoutManager.rectForOffset(start + 7), place)
        scroll(20_100)
        v.moveDown(nil)
        XCTAssertEqual(v.selectedRange().location, v.editor!.document.lines.start(4) + 7)
        // Most of a file stays without a layout, however far it was scrolled.
        for y in stride(from: 0, to: 40_000, by: 400) { scroll(CGFloat(y)) }
        XCTAssertLessThan((0..<3000).filter { v.layoutManager.textLineForIndex($0)!.data.hasLayout }.count, 200)
    }
    func testKindsOfFiles() {
        let k = WarmUp.kinds(of: ["a/b.rs", "c.rs", "x.y/Makefile", "d.tar.gz", ".zshrc"])
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: k.map { ($0.file, $0.count) }),
            ["a/b.rs": 2, "x.y/Makefile": 1, "d.tar.gz": 1, ".zshrc": 1])
    }
    /// Line numbers are drawn from single digits, which has to look like the text it stands for.
    func testDigits() {
        func image(_ f: (CGContext) -> Void) -> Data {
            let c = CGContext(
                data: nil, width: 160, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.concatenate(.init(a: 2, b: 0, c: 0, d: -2, tx: 0, ty: 60))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
            f(c)
            NSGraphicsContext.restoreGraphicsState()
            return Data(bytes: c.data!, count: c.bytesPerRow * c.height)
        }
        for size in [9.0, 11, 12.5, 18] {
            let d = Digits(size: size)
            for n in [1, 40, 1234567, 90_817] {
                let s = NSAttributedString(
                    string: "\(n)",
                    attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
                        .foregroundColor: NSColor.black,
                    ])
                XCTAssertEqual(s.size().height, d.height)
                XCTAssertEqual(
                    image { _ in s.draw(at: .init(x: 78 - s.size().width, y: 3.5)) },
                    image {
                        $0.setFillColor(NSColor.black.cgColor)
                        $0.textMatrix = .init(scaleX: 1, y: -1)
                        d.draw(n, endingAt: 78, y: 3.5, in: $0)
                    }, "\(n) at \(size)")
            }
        }
    }
}
