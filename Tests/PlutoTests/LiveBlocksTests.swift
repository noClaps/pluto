import AppKit
import CodeEditTextView
import XCTest

@testable import PlutoApp

extension AppTests {
    private func start(_ s: String, _ n: String = "b.md") throws -> EditorView {
        try write(n, s)
        let e = open(n)
        put(e, "END")
        XCTAssertTrue(spin(10) { !e.live.isBehind && e.document.tree != nil })
        _ = spin(0.2) { false }
        return e
    }
    private func at(_ e: EditorView, _ s: String) -> Int { e.document.text.range(of: s).location }
    private func x(_ e: EditorView, _ s: String) -> CGFloat {
        e.textView.layoutManager.rectForOffset(at(e, s))!.minX - e.textView.layoutManager.edgeInsets.left
    }
    private func y(_ e: EditorView, _ s: String) -> CGFloat {
        e.textView.layoutManager.rectForOffset(at(e, s))!.minY
    }
    private func colour(_ e: EditorView, _ s: String) -> NSColor? {
        e.document.storage.attribute(.foregroundColor, at: at(e, s), effectiveRange: nil) as? NSColor
    }
    private func keys(_ e: EditorView, _ prefix: String) -> [String] {
        marks(e).filter { $0.mark.key.hasPrefix(prefix) }.map { e.document.text.substring(with: $0.range) }
    }
    /// Where something drawn is, in the text view.
    private func place(_ e: EditorView, _ s: String) -> NSPoint {
        let r = e.textView.layoutManager.rectForOffset(at(e, s))!
        return .init(x: r.minX, y: r.midY)
    }

    func testLiveLists() throws {
        let long = String(repeating: "words that wrap ", count: 30)
        let e = try start(
            "- one \(long)\n  - two\n    - three\n    again\n\n9. nine\n10. ten \(long)\n\n* star\n+ plus\n\nEND\n")
        let shapes = marks(e).compactMap { ($0.mark as? LiveBullet)?.shape }
        XCTAssertEqual(shapes, [.bullet(0), .bullet(1), .bullet(2), .bullet(0), .bullet(0)])
        // Wrapped lines start where the text does.
        let l = e.textView.layoutManager
        let line = l!.textLineForOffset(0)!
        XCTAssertGreaterThan(line.data.lineFragments.count, 1)
        for f in line.data.lineFragments.dropFirst() { XCTAssertEqual(f.data.indent, x(e, "one"), accuracy: 0.6) }
        XCTAssertEqual(x(e, "two"), x(e, "one") * 2, accuracy: 0.6)
        XCTAssertEqual(x(e, "three"), x(e, "again"), accuracy: 0.6)
        // Numbers end in the same place.
        XCTAssertEqual(x(e, "nine"), x(e, "ten"), accuracy: 0.6)
        // Only touching the marker shows it, and the text stays where it is.
        for (s, by, shown) in [("two", 1, false), ("- two", 1, true), ("- one", 0, true), ("three", 2, false)] {
            let was = x(e, "two")
            put(e, s, by)
            XCTAssertEqual(keys(e, "bullet").count, shown ? 4 : 5, s)
            XCTAssertEqual(x(e, "two"), was, accuracy: 0.6, s)
        }
        // A click in front of a wrapped line goes to its start.
        let f = line.data.lineFragments.first { $0.range.location > 0 }!
        XCTAssertEqual(
            l!.textOffsetAtPoint(.init(x: l!.edgeInsets.left + 2, y: line.yPos + f.yPos + f.height / 2)),
            f.range.location)
        // Typing a list from nothing.
        put(e, "END")
        type(e.textView, "- ")
        XCTAssertEqual(keys(e, "bullet").count, 5)
        type(e.textView, "new")
        XCTAssertEqual(keys(e, "bullet").count, 6)
        e.document.isLive = false
        XCTAssertNil(e.document.storage.attribute(.lineIndent, at: 0, effectiveRange: nil))
    }
    /// Each view of a file shows the source at its own cursor.
    func testLiveListInTwoSplits() throws {
        let e = try start("- one\n- two\n\nEND\n")
        let split = w.split(w.activePane, .maxXEdge)
        _ = split.open(dir.appending(path: "b.md"), keep: true)
        XCTAssertTrue(spin { e.document.editors.count == 2 })
        let other = try XCTUnwrap(e.document.editors.first { $0 !== e })
        put(other, "END")
        put(e, "- one")
        _ = spin(0.3) { false }
        XCTAssertEqual(keys(e, "bullet").count, 1)
        XCTAssertEqual(keys(other, "bullet").count, 2)
        XCTAssertEqual(x(e, "one"), x(other, "one"), accuracy: 0.6)
    }
    func testLiveCheckboxes() throws {
        let text = "- [ ] open\n- [x] done\n  - [X] inner\n\nEND\n"
        let e = try start(text)
        func boxes() -> [LiveBullet.Shape] { marks(e).compactMap { ($0.mark as? LiveBullet)?.shape } }
        XCTAssertEqual(boxes(), [.box(false), .box(true), .box(true)])
        let cursor = e.textView.selectionManager.textSelections.map(\.range)
        func click(_ s: String) -> Bool { e.live.click(at: { .init(x: $0.x + 12, y: $0.y) }(place(e, s))) }
        XCTAssertTrue(click("- [ ] open"))
        XCTAssertEqual(boxes(), [.box(true), .box(true), .box(true)])
        XCTAssertTrue(e.document.storage.string.hasPrefix("- [x] open\n"))
        XCTAssertEqual(e.textView.selectionManager.textSelections.map(\.range), cursor)
        XCTAssertTrue(click("- [x] done"))
        XCTAssertTrue(click("- [X] inner"))
        XCTAssertEqual(boxes(), [.box(true), .box(false), .box(false)])
        XCTAssertFalse(click("END"))
        XCTAssertFalse(e.live.click(at: { .init(x: $0.x + 2, y: $0.y) }(place(e, "done"))), "only the box itself")
        while e.textView.undoManager?.canUndo ?? false { e.textView.undoManager?.undo() }
        XCTAssertEqual(e.document.storage.string, text)
        XCTAssertEqual(boxes(), [.box(false), .box(true), .box(true)])
        XCTAssertTrue(colour(e, "done") === Theme.plain)
    }
    func testLiveFormulaClicks() throws {
        let e = try start(
            "A $x+1$ b\n\n$$y^2$$\n\n$$\n\\begin{aligned}\nr &= 1 \\\\\ns &= 2 \\\\\nt &= 3\n\\end{aligned}\n$$\n\n> $$\n> q\n> $$\n\n```math\nm+n\n```\n\nEND\n")
        w.window!.makeFirstResponder(e.textView)
        /// Clicks on the formula that starts with `s`, that far down, and gives the text before the cursor.
        func click(_ s: String, _ down: CGFloat = 0.5) throws -> String {
            put(e, "END")
            _ = spin(0.1) { false }
            let m = try XCTUnwrap(marks(e).first { e.document.text.substring(with: $0.range).hasPrefix(s) }, s)
            let r = try XCTUnwrap(e.textView.layoutManager.rectForOffset(m.range.location))
            let p = NSPoint(x: r.minX + m.mark.width / 2, y: r.minY + r.height * down)
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: e.textView.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: w.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            e.textView.mouseDown(with: event)
            XCTAssertFalse(marks(e).contains { $0.range == m.range }, "\(s) shows its source")
            XCTAssertTrue(spin(3) { MathPreview.shared.isShown } || s.hasPrefix("```"), s)
            let row = e.document.lines.start(e.position.line)
            return e.document.text.substring(with: .init(location: row, length: e.cursor - row))
        }
        XCTAssertEqual(try click("$x"), "A $x+1")
        XCTAssertEqual(try click("$$y"), "$$y^2")
        let block = "$$\n\\begin"
        XCTAssertEqual(try click(block, 0.15), "r &= 1 \\\\")
        XCTAssertEqual(try click(block, 0.5), "s &= 2 \\\\")
        XCTAssertEqual(try click(block, 0.85), "t &= 3")
        XCTAssertEqual(try click("$$\n> q"), "> q")
        XCTAssertEqual(try click("```"), "m+n")
    }
    func testLiveCallouts() throws {
        let e = try start(
            "> [!note] Prerequisites\n>\n> This post\n\n> [!Danger]- Of *very* `high` $x$ volts\n> zap\n> > [!faq]+\n> > inner\n\n> [!own thing]\n> mine\n\n> [!note](a.md) link\n\n> [!cite|x] Who\n\n[!tip] none\n\nEND\n")
        func bars(_ s: String) -> [NSColor] {
            (e.document.storage.attribute(.liveDecor, at: at(e, s), effectiveRange: nil) as? LiveDecor)?.bars.map(
                \.colour) ?? []
        }
        func isBold(_ s: String) -> Bool {
            let f = e.document.storage.attribute(.font, at: at(e, s), effectiveRange: nil) as! NSFont
            return f.fontDescriptor.symbolicTraits.contains(.bold)
        }
        XCTAssertEqual(keys(e, "alert"), ["[!faq]+", "[!own thing]"])
        XCTAssertEqual(
            hidden(e).filter { $0.hasPrefix("[!") }, ["[!note] ", "[!Danger]- ", "[!cite|x] "])
        for (s, c) in [
            ("Prerequisites", Theme.note), ("Of", Theme.caution), ("very", Theme.caution), ("volts", Theme.caution),
            ("Who", Theme.quote),
        ] {
            XCTAssertTrue(colour(e, s) === c, s)
            XCTAssertTrue(isBold(s), s)
        }
        XCTAssertEqual(keys(e, "math"), ["$x$"])
        for s in ["This post", "zap", "inner", "mine"] {
            XCTAssertTrue(colour(e, s) === Theme.plain, s)
            XCTAssertFalse(isBold(s), s)
        }
        XCTAssertEqual(bars("inner"), [Theme.caution, Theme.warning])
        XCTAssertEqual(bars("mine"), [Theme.note])
        XCTAssertEqual(bars("link"), [Theme.quoteBar])
        XCTAssertEqual(bars("none"), [])
        // The cursor shows how it is written, and the title stays as it is.
        put(e, "Prerequisites", 3)
        XCTAssertFalse(hidden(e).contains("[!note] "))
        XCTAssertTrue(colour(e, "Prerequisites") === Theme.note && isBold("Prerequisites"))
        // Text typed into the title looks like it, and without its kind it is a quote.
        type(e.textView, "new")
        XCTAssertTrue(spin(5) { self.colour(e, "new") === Theme.note })
        put(e, "[!note] P", 1)
        e.textView.deleteForward(nil)
        XCTAssertTrue(spin(5) { self.colour(e, "Prenew") === Theme.quote && !isBold("Prenew") })
    }
    func testMathInQuotes() throws {
        let tex = "\n\\begin{aligned}\na = b \\\\\n> c = 1\n\\end{aligned}\n"
        func quoted(_ by: String) -> String { ("$$" + tex + "$$").split(separator: "\n").map { by + $0 }.joined(separator: "\n") }
        for (s, by) in [("$$" + tex + "$$", ""), (quoted("> "), "> "), (quoted("> > "), "> > "), (quoted(">"), ">")] {
            let t = s as NSString
            let m = MathScan.ranges(t, latex: false)[0].range
            XCTAssertEqual(MathScan.tex(t, m), tex, by)
            XCTAssertEqual(MathScan.quote(t, at: m.location), by)
        }
        let crlf = "> $$\r\n> a\r\n> $$" as NSString
        XCTAssertEqual(MathScan.tex(crlf, MathScan.ranges(crlf, latex: false)[0].range), "\na\n")
        // Drawn on its own like one that isn't in a quote, beside the bar.
        let e = try start("$$\na\n$$\n\n> $$\n> a\n> $$\n\n> [!tip] T\n> x $b\n> + c$ y\n\nEND\n", "q.md")
        XCTAssertEqual(keys(e, "math"), ["$$\na\n$$", "$$\n> a\n> $$", "$b\n> + c$"])
        let blocks = marks(e).filter { $0.mark.key.hasPrefix("math") && $0.mark is LiveBlock }.map(\.mark)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks.map(\.inset), [0, Settings.fontSize + 3])
        XCTAssertTrue(e.document.storage.attribute(.liveDecor, at: at(e, "$$\n> a"), effectiveRange: nil) is LiveDecor)
        // Return in a matrix goes on in the quote.
        let v = try start("> $$\n> \\begin{pmatrix}\n> a\n> \\end{pmatrix}\n> $$\n\nEND\n", "r.md")
        put(v, "a\n> \\end", 1)
        v.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(v.document.storage.string.contains("> a \\\\\n> \n> \\end"), v.document.storage.string)
    }
    func testLiveQuotes() throws {
        let e = try start(
            "> a quote\n> with `code`\n> > deeper\n\n> [!WARNING]\n> Careful\n\n> [OTHER]\n> no\n\n---\n\nEND\n")
        XCTAssertTrue(colour(e, "a quote") === Theme.quote)
        XCTAssertTrue(colour(e, "Careful") === Theme.plain)
        XCTAssertTrue(colour(e, "END") === Theme.plain)
        XCTAssertEqual(keys(e, "alert"), ["[!WARNING]"])
        XCTAssertEqual(keys(e, "rule"), ["---"])
        func bars(_ s: String) -> [NSColor] {
            (e.document.storage.attribute(.liveDecor, at: at(e, s), effectiveRange: nil) as? LiveDecor)?.bars.map(
                \.colour) ?? []
        }
        XCTAssertEqual(bars("deeper").count, 2)
        XCTAssertTrue(bars("Careful").first === Theme.warning)
        XCTAssertTrue(bars("no\n").first === Theme.quoteBar)
        XCTAssertEqual(bars("END").count, 0)
        // Only the cursor's line shows its marker, and nothing moves.
        let was = x(e, "with")
        XCTAssertFalse(hidden(e).isEmpty)
        let all = hidden(e).filter { $0.hasPrefix(">") }.count
        put(e, "with", 2)
        XCTAssertEqual(hidden(e).filter { $0.hasPrefix(">") }.count, all - 1)
        XCTAssertEqual(x(e, "with"), was, accuracy: 0.6)
        put(e, "WARN")
        XCTAssertEqual(keys(e, "alert"), [])
        put(e, "---", 1)
        XCTAssertEqual(keys(e, "rule"), [])
        // New text in a quote looks like it, and text after it doesn't.
        put(e, "quote", 5)
        type(e.textView, " typed")
        XCTAssertTrue(colour(e, "typed") === Theme.quote)
        put(e, "END")
        type(e.textView, "plain ")
        XCTAssertTrue(colour(e, "plain") === Theme.plain)
        // A quote that ends gets its colour back.
        e.textView.selectionManager.setSelectedRange(.init(location: 0, length: 2))
        e.textView.insertText("")
        _ = spin(0.3) { false }
        XCTAssertTrue(colour(e, "a quote") === Theme.plain)
        XCTAssertEqual(x(e, "a quote"), 0, accuracy: 0.1)
    }
    func testLiveNotes() throws {
        let e = try start(
            "First[^b], then[^a] and[^b] and [^none].\n\n`[^a]` stays\n\n[^a]: About a\n[^b]: About b\n\nEND\n")
        XCTAssertEqual(
            marks(e).map(\.mark.key).filter { $0.hasPrefix("note") }.map { $0.split(separator: " ")[1] },
            ["1", "2", "1", "2", "1"])
        XCTAssertEqual(e.live.note(at: at(e, "[^b]")), at(e, "About b"))
        XCTAssertEqual(e.live.note(at: at(e, "[^a]:") + 1), at(e, "[^a]"))
        XCTAssertNil(e.live.note(at: at(e, "[^none]") + 1))
        XCTAssertNil(e.live.note(at: at(e, "`[^a]") + 2))
        XCTAssertEqual(x(e, "About a"), x(e, "About b"), accuracy: 0.6)
        put(e, "[^b]", 1)
        XCTAssertEqual(keys(e, "note").count, 4)
        // A note mentioned earlier renumbers the ones after it, and a new address makes links of what names it.
        put(e, "First")
        type(e.textView, "Now[^a] ")
        XCTAssertTrue(
            spin(2) {
                self.marks(e).map(\.mark.key).filter { $0.hasPrefix("note") }.map { $0.split(separator: " ")[1] }
                    == ["1", "2", "1", "2", "1", "2"]
            })
        put(e, "END")
        type(e.textView, "[late]\n\n[late]: a.md\n\n")
        XCTAssertTrue(spin(2) { self.hidden(e).contains("[") })
    }
    func testLiveReferenceLinks() throws {
        let e = try start(
            "See [the site][s], [s][], [S] and [none][x] or <https://a.b>.\n\n[s]: https://x.y \"Title\"\n\nEND\n")
        for s in ["the site", "s][]", "S] and"] {
            XCTAssertEqual(e.live.link(at: at(e, s))?.to, "https://x.y", s)
        }
        XCTAssertEqual(e.live.link(at: at(e, "a.b"))?.to, "https://a.b")
        XCTAssertNil(e.live.link(at: at(e, "none")))
        XCTAssertTrue(hidden(e).contains("][s]"))
        XCTAssertTrue(hidden(e).contains("<"))
        for s in ["[s]: ", "https://x", "\"Title"] { XCTAssertTrue(colour(e, s) === Theme.symbol, s) }
        // What was dimmed gets its colours back.
        put(e, "[s]: ")
        type(e.textView, "x ")
        XCTAssertTrue(spin(5) { colour(e, "Title") === Theme.plain })
    }
    func testLiveCode() throws {
        let e = try start("text\n\n```rust\nfn a() {}\n```\n\n- in\n\n  ```\n  b\n  ```\n\n```math\nx^2\n```\n\nEND\n")
        XCTAssertEqual(hidden(e).filter { $0.hasPrefix("```") }, ["```rust", "```", "```", "```"])
        XCTAssertEqual(keys(e, "math"), ["```math\nx^2\n```"])
        func box(_ s: String) -> CGFloat? {
            (e.document.storage.attribute(
                .liveDecor, at: e.document.lines.full(e.document.lines.line(at: at(e, s))).location, effectiveRange: nil
            )
                as? LiveDecor)?.code
        }
        XCTAssertEqual(box("fn a"), 0)
        XCTAssertEqual(try XCTUnwrap(box("  b\n")), x(e, "in\n"), accuracy: 0.6)
        XCTAssertNil(box("text"))
        let was = y(e, "END")
        put(e, "fn a")
        XCTAssertEqual(hidden(e).filter { $0.hasPrefix("```") }.count, 2)
        XCTAssertEqual(y(e, "END"), was, accuracy: 0.6, "nothing jumps")
        XCTAssertTrue(colour(e, "fn a") === Theme.keyword)
    }
    /// The parser counts the ">" of the next line as part of a block in a quote.
    func testLiveBlocksEndInQuotes() throws {
        func looks(_ s: String) throws -> [String] {
            let e = try start(s + "\nEND\n")
            let l = e.document.lines
            return (0..<l.count).map { l.full($0) }.prefix { !e.document.text.substring(with: $0).hasPrefix("END") }.map {
                guard $0.length > 0,
                    let d = e.document.storage.attribute(.liveDecor, at: $0.location, effectiveRange: nil) as? LiveDecor
                else { return "" }
                return String(repeating: ">", count: d.bars.count) + (d.code == nil ? "" : d.isBottom ? "end" : "code")
            }
        }
        let code = [">code", ">code", ">end", ">"]
        XCTAssertEqual(try looks("> ```\n> a\n> ```\n> \n> some\n"), code + [">", ""])
        XCTAssertEqual(try looks("> ```\n> a\n> ```\n>\n> some\n"), code + [">", ""])
        XCTAssertEqual(try looks("> ```\n> a\n> ```\n> some\n"), code + [""])
        XCTAssertEqual(try looks("> ```\n> a\n> ```\n"), code.dropLast() + [""])
        XCTAssertEqual(try looks("> ```\n> >\n> ```\n> some\n"), code + [""], "a > in the code")
        XCTAssertEqual(try looks(">     a\n>\n> some\n"), [">end", ">", ">", ""])
        XCTAssertEqual(
            try looks("> > ```\n> > a\n> > ```\n> > \n> some\n"), [">>code", ">>code", ">>end", ">>", ">", ""])
        XCTAssertEqual(try looks("> > a\n>\n> some\n"), [">>", ">", ">", ""])
        // Text after a list in a quote isn't moved with the list.
        let e = try start("> first\n>\n> - a\n> - b\n>\n> some\n\nEND\n")
        XCTAssertEqual(x(e, "some"), x(e, "first"), accuracy: 0.6)
    }
    func testLiveHTML() throws {
        try picture("pic.png")
        let e = try start(
            """
            a <b>bold</b> <i>slanted</i> <s>struck</s> <u>under</u> <kbd>K</kbd> x<sup>up</sup> <a href="to.md">link</a><br>next <b>open

            <p align="center"><img src="pic.png" height="45"><br>words &amp; <a href="x.md">more</a></p>

            <!-- a comment -->

            <video src="x.mp4" controls></video>

            <iframe src="b">
            </iframe>

            <table><tr><th>A</th></tr><tr><td>1</td></tr></table>

            END

            """)
        func has(_ s: String, _ k: NSAttributedString.Key) -> Bool {
            e.document.storage.attribute(k, at: at(e, s), effectiveRange: nil) != nil
        }
        XCTAssertTrue(fontAt(e, "bold").fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(fontAt(e, "slanted").fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertTrue(has("struck", .strikethroughStyle))
        XCTAssertTrue(has("under", .underlineStyle))
        XCTAssertTrue(has("K</kbd>", .liveKey))
        XCTAssertTrue(has("up</sup>", .baselineOffset))
        XCTAssertEqual(e.live.link(at: at(e, "link</a>"))?.to, "to.md")
        XCTAssertTrue(hidden(e).contains("</b>"))
        XCTAssertFalse(keys(e, "").contains("<b>open"))
        XCTAssertGreaterThan(y(e, "next"), y(e, "a <b>"), "a line break")
        XCTAssertTrue(spin(5) { keys(e, "html").count == 2 })
        XCTAssertTrue(spin(5) { (marks(e).first { $0.mark is LiveHTML }?.mark.height ?? 0) > 60 })
        XCTAssertTrue(colour(e, "<!-- a") === Theme.symbol)
        for s in ["video", "iframe"] { XCTAssertFalse(colour(e, s) === Theme.plain, "\(s) is highlighted") }
        // A link in it can be clicked.
        let m = try XCTUnwrap(marks(e).first { $0.mark is LiveHTML })
        let r = e.textView.layoutManager.rectForOffset(m.range.location)!
        let h = m.mark as! LiveHTML
        let found = stride(from: CGFloat(0), to: h.width, by: 4).contains {
            e.live.drawnLink(at: .init(x: r.minX + $0, y: r.minY + h.height! - 14)) == "x.md"
        }
        XCTAssertTrue(found)
        put(e, "words")
        XCTAssertEqual(keys(e, "html").count, 1)
    }
    func testLiveSides() throws {
        try picture("pic.png")
        let long = String(repeating: "words that wrap ", count: 30)
        let e = try start(
            """
            <div align="center">

            # Title

            short **text**

            \(long)

            ```
            code
            ```

            - item

            <h2>Head</h2>

            </div>

            left

            <p align="right">

            moved

            <div align="right">

            right

            </div>

            END

            """)
        let l = e.textView.layoutManager!
        func middle(_ s: String) -> CGFloat {
            let line = l.textLineForOffset(at(e, s))!
            let f = line.data.lineFragments.first!.data
            return (f.indent + f.width) / 2
        }
        let room = min(720, l.wrapLinesWidth)
        for s in ["Title", "short"] { XCTAssertEqual(middle(s), room / 2, accuracy: 14, s) }
        XCTAssertGreaterThan(x(e, "Title"), 60)
        let wrapped = Array(l.textLineForOffset(at(e, "words that"))!.data.lineFragments).map(\.data)
        XCTAssertGreaterThan(wrapped.count, 1)
        for f in wrapped {
            // The space a row breaks at may hang over the edge.
            guard case .text(let t)? = f.contents.last?.data else { return XCTFail("no text") }
            XCTAssertLessThanOrEqual(f.width - CTLineGetTrailingWhitespaceWidth(t), room + 1)
        }
        XCTAssertGreaterThan(wrapped.last!.indent, 1)
        for s in ["code", "item"] { XCTAssertLessThan(x(e, s), 40, s) }
        for s in ["left", "moved"] { XCTAssertEqual(x(e, s), 0, accuracy: 0.6, s) }
        XCTAssertGreaterThan(x(e, "right\n"), room - 80)
        // Clicks land on the letter that is there.
        let p = l.rectForOffset(at(e, "short") + 3)!
        XCTAssertEqual(l.textOffsetAtPoint(.init(x: p.minX + 1, y: p.midY)), at(e, "short") + 3)
        // Typing keeps it in the middle, and taking the tag away moves everything back.
        put(e, "short")
        type(e.textView, "very ")
        XCTAssertEqual(middle("very"), room / 2, accuracy: 30)
        let tag = e.document.text.range(of: " align=\"center\"")
        e.textView.selectionManager.setSelectedRange(tag)
        e.textView.insertText("")
        XCTAssertTrue(spin(3) { self.x(e, "very") < 1 && self.x(e, "Title") < 40 })
    }
    func testLiveMergedCells() throws {
        let e = try start(
            """
            <table>
            <tr><th colspan="2">Wide</th><th>C</th></tr>
            <tr><td rowspan="2"><a href="tall.md">tall</a></td><td>b</td><td>c</td></tr>
            <tr><td>d</td><td>e <span>odd</span></td></tr>
            </table>

            END

            """)
        let m = try XCTUnwrap(marks(e).first { $0.mark is LiveHTML }?.mark as? LiveHTML)
        guard case .table(let t, _)? = m.parts.first else { return XCTFail("no table") }
        XCTAssertEqual(t.cells.map(\.count), [3, 3, 3])
        let odd = t.cells[2][2].text
        XCTAssertEqual(odd.string, "e <span>odd</span>")
        for i in [4, 13] {
            XCTAssertFalse(odd.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor === Theme.plain)
        }
        // Anywhere in a merged cell is that cell.
        for (at, r, c) in [(NSPoint(x: 5, y: 12), 0, 0), (.init(x: 5, y: t.height! - 12), 1, 0)] {
            XCTAssertEqual(t.cell(at: at)?.row, r)
            XCTAssertEqual(t.cell(at: at)?.column, c)
        }
    }
    func testLiveSplitTables() throws {
        try picture("pic.png")
        let e = try start(
            """
            before

            <div align="center">
            <table>
            <tr>
            <td>

            **bold** and [ref]
            goes on

            - item
              - inner
            - [x] done

            # Head

            ```rust
            let a = 1;

            let b = 2;
            ```

            </td>

            <td><b>html</b>

            words</td><td>

            ![alt](pic.png)

            </td>
            </tr>

            <tr><td colspan="3">last</td></tr>
            </table>

            middle

            </div>

            left

            <table>
            <tr>

            never ends

            [ref]: there.md

            END

            """)
        func table() -> LiveTable? {
            marks(e).lazy.compactMap { $0.mark as? LiveHTML }.compactMap {
                for case .table(let t, _) in $0.parts { return t }
                return nil
            }.first
        }
        XCTAssertTrue(spin(5) { (table()?.cells[0][2].text.length ?? 0) == 1 }, "the picture")
        let t = try XCTUnwrap(table())
        XCTAssertEqual(t.cells.map(\.count), [3, 3])
        let a = t.cells[0][0].text
        let lines = a.string.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "bold and ref goes on")
        XCTAssertEqual(lines.dropFirst().prefix(4), ["\u{FFFC}item", "\u{FFFC}inner", "\u{FFFC}done", "Head"])
        XCTAssertEqual(lines.suffix(3), ["let a = 1;", "", "let b = 2;"])
        func at(_ s: String, _ k: NSAttributedString.Key) -> Any? {
            a.attribute(k, at: (a.string as NSString).range(of: s).location, effectiveRange: nil)
        }
        XCTAssertEqual(at("ref", .liveLink) as? String, "there.md")
        XCTAssertFalse(at("let", .foregroundColor) as? NSColor === Theme.plain)
        XCTAssertGreaterThan((at("Head", .font) as! NSFont).pointSize, Settings.fontSize)
        XCTAssertEqual(t.cells[0][1].text.string, "html\nwords")
        XCTAssertEqual(t.cells[1][0].text.string, "last")
        // What is around it keeps its place.
        XCTAssertGreaterThan(x(e, "middle"), 60)
        XCTAssertEqual(x(e, "left"), 0, accuracy: 0.6)
        XCTAssertFalse(
            marks(e).contains { $0.range.location >= self.at(e, "<table>\n<tr>\n\nnever") && $0.mark is LiveHTML })
        // The cursor shows all of it, and an edit is drawn.
        put(e, "item")
        XCTAssertNil(table())
        type(e.textView, "new ")
        put(e, "END")
        XCTAssertTrue(spin(3) { table()?.cells[0][0].text.string.contains("new item") ?? false })
        put(e, "</table>\n\nmiddle", 3)
        type(e.textView, "x")
        put(e, "END")
        _ = spin(0.3) { false }
        XCTAssertNil(table(), "without its end")
    }
    func testLiveTablePictures() throws {
        try picture("pic.png")
        let e = try start("| a | b |\n| --- | --- |\n| ![x](pic.png) | [r] |\n\n[r]: to.md\n\nEND\n")
        func cells() -> [LiveTable.Cell]? { marks(e).compactMap { $0.mark as? LiveTable }.first?.cells[1] }
        XCTAssertTrue(spin(5) { cells()?[0].text.string == "\u{FFFC}" })
        XCTAssertEqual(cells()?[1].text.attribute(.liveLink, at: 0, effectiveRange: nil) as? String, "to.md")
    }
    func testLiveDetails() throws {
        let e = try start(
            "before\n\n<details>\n<summary>More</summary>\n\ninside **it**\n\n- a\n\n</details>\n\nafter\n\nEND\n")
        func click() -> Bool { e.live.click(at: { .init(x: $0.x + 6, y: $0.y) }(place(e, "<details>"))) }
        let open = y(e, "after")
        XCTAssertTrue(click())
        XCTAssertEqual(keys(e, "folded").count, 1)
        XCTAssertLessThan(y(e, "after"), open - 60)
        // It stays folded while the text around it changes.
        put(e, "before")
        type(e.textView, "typed\n\n")
        _ = spin(0.3) { false }
        XCTAssertEqual(keys(e, "folded").count, 1)
        // Going inside, such as for something searched, opens it.
        e.reveal(e.document.text.range(of: "inside"))
        XCTAssertEqual(keys(e, "folded").count, 0)
        put(e, "END")
        XCTAssertTrue(click())
        XCTAssertEqual(keys(e, "folded").count, 1)
        XCTAssertTrue(click())
        XCTAssertEqual(keys(e, "folded").count, 0)
        XCTAssertTrue(e.document.storage.string.contains("inside **it**"))
    }
    func testLiveHeadingLinks() throws {
        let e = try start("[a](#some-title) [b](#some-title-1)\n\n# Some *Title*!\n\n## Some title\n\nEND\n")
        XCTAssertEqual(e.live.target("#some-title"), at(e, "Some *"))
        XCTAssertEqual(e.live.target("#some-title-1"), at(e, "Some title"))
        XCTAssertNil(e.live.target("#other"))
    }
    func testHTMLPages() throws {
        func blocks(_ s: String) -> Int? { HTMLPage.read(s)?.blocks.count }
        XCTAssertEqual(blocks("<h1 align=center>a<br>b</h1><p>c</p>"), 2)
        XCTAssertEqual(blocks("<div><p>a<p>b</div><hr>"), 3)
        for s in [
            "<span>a</span>", "<script>1 < 2</script>", "<td>", "<td rowspan=2>", "<svg/>", "<table><tr>",
            "<video controls></video>",
        ] {
            XCTAssertNil(HTMLPage.read(s), s)
        }
        XCTAssertTrue(try XCTUnwrap(HTMLPage.read("<!-- x -->")).isComment)
        XCTAssertEqual(HTMLPage.read("<details><summary>a</summary>")?.open, [0])
        XCTAssertEqual(HTMLPage.read("</details>")?.ends, 1)
        // Only what isn't known stays as it is written.
        func written(_ s: String) -> [String] {
            (HTMLPage.read(s)?.blocks ?? []).flatMap(\.pieces).compactMap {
                if case .source(let s) = $0 { s } else { nil }
            }
        }
        XCTAssertEqual(written("<p>a <span>b</span> c</p>"), ["<span>", "</span>"])
        XCTAssertEqual(written("<p>a</p>\n<pre>x <b>y</b></pre>\n<p>c</p>"), ["<pre>x <b>y</b></pre>"])
        XCTAssertEqual(written("<div>\n  <video src=a controls>\n</div>"), ["  <video src=a controls>"])
        XCTAssertEqual(written("<p>a < b</p>"), [])
        XCTAssertEqual(blocks("<p>a < b</p>"), 1)
        // Tags that go on decide the side of what follows.
        let div = try XCTUnwrap(HTMLPage.read("<div align=\"center\">")).sides
        XCTAssertEqual(div.map(\.side), [.center])
        XCTAssertEqual(HTMLPage.read("<h1>a</h1>", in: div)?.blocks.first?.side, .center)
        XCTAssertEqual(HTMLPage.read("</div>", in: div)?.sides, [])
        XCTAssertEqual(HTMLPage.read("<p align=center>a")?.sides, [])
        // Merged cells.
        func grid(_ s: String) -> [[String]] {
            guard case .table(let rows)? = HTMLPage.read("<table>\(s)</table>")?.blocks.first?.kind else { return [] }
            return HTMLPage.grid(rows) { _ in 0 }.map { $0.map { "\($0.row)\($0.column)\($0.across)\($0.down)" } }
        }
        XCTAssertEqual(
            grid("<tr><td colspan=2>a<td rowspan=2>b<tr><td>c<td>d"),
            [["0021", "0021", "0212"], ["1011", "1111", "0212"]])
        XCTAssertEqual(grid("<tr><td rowspan=0>a<td>b<tr><td>c"), [["0012", "0111"], ["0012", "1111"]])
        XCTAssertEqual(grid("<tr><td colspan=1000>a<tr><td>b<td>c"), [["0021", "0021"], ["1011", "1111"]])
        XCTAssertEqual(grid("<tr><td rowspan=9>a<td>b"), [["0011", "0111"]])
        XCTAssertEqual(HTMLTag.unescaped("&lt;&#65;&#x42;&nope;"), "<AB&nope;")
        XCTAssertEqual(HTMLTag.unescaped("&alpha;&eacute;&frac12;&infin;"), "αé½∞")
        XCTAssertEqual(HTMLTag("<a href=\"?a=1&copy=2&amp;b\">")?.attributes["href"], "?a=1&copy=2&b")
    }
    /// After any edits everything looks as it does in a file that was just opened.
    func testLiveLooksTheSameAfterEdits() throws {
        let pieces = [
            "- item\n", "  - inner\n", "- [ ] task\n", "1. one\n", "> quote\n", "> [!NOTE]\n> note\n",
            "```rust\nlet a = 1\n```\n",
            "\n", "---\n", "text[^a] <b>bold</b> [r]\n", "[^a]: note\n", "[r]: a.md\n", "<!-- c -->\n", "> ", "- ",
            "```\n", "    ",
            "<p align=center>hi</p>\n", "<div align=\"center\">\n\n", "\n</div>\n\n",
            "<div align=right>\n<span>x</span>\n\n",
            "<table>\n<tr>\n<td>\n\n**a**\n\n</td>\n</tr>\n</table>\n\n", "<table><tr><td>\n\n",
            "\n</td></tr></table>\n\n", "word ", "# Head\n", "\n\n",
        ]
        var seed: UInt64 = 7
        func random(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % max(1, n)
        }
        func look(_ e: EditorView) -> [String] {
            let s = e.document.storage
            let line = e.document.lines
            var out: [String] = []
            for l in 0..<line.count {
                let r = line.full(l)
                guard r.length > 0 else { continue }
                let i = s.attribute(.lineIndent, at: r.location, effectiveRange: nil) as? LineIndent
                let d = s.attribute(.liveDecor, at: r.location, effectiveRange: nil) as? LiveDecor
                var t =
                    "\(l) \(i?.width ?? 0) \(i?.prefix ?? 0) \(i?.leading ?? 0) \(d?.bars.count ?? 0) \(d?.code ?? -1) \(d?.isTop ?? false) \(d?.isBottom ?? false)"
                for k in r.location..<r.upperBound where ![10, 32].contains(e.document.text.character(at: k)) {
                    let c = s.attribute(.foregroundColor, at: k, effectiveRange: nil) as? NSColor
                    let f = s.attribute(.askedFont, at: k, effectiveRange: nil) as? NSFont
                    t +=
                        " \(c.map { "\(ObjectIdentifier($0).hashValue)" } ?? "") \(f?.fontName ?? "") \(f?.pointSize ?? 0)"
                }
                out.append(t)
            }
            return out
        }
        let e = try start((0..<12).map { _ in pieces[random(pieces.count)] }.joined() + "\nEND\n", "edits.md")
        for step in 0..<25 {
            for _ in 0..<4 {
                let n = e.document.storage.length
                let at = random(n)
                if random(3) == 0 {
                    e.textView.selectionManager.setSelectedRange(.init(location: at, length: min(random(12), n - at)))
                    e.textView.insertText("")
                } else {
                    e.textView.selectionManager.setSelectedRange(.init(location: at, length: 0))
                    e.textView.insertText(pieces[random(pieces.count)])
                }
            }
            if e.document.storage.length > 500 {
                e.textView.selectionManager.setSelectedRange(
                    .init(location: 200, length: e.document.storage.length - 400))
                e.textView.insertText("")
            }
            e.textView.selectionManager.setSelectedRange(.init(location: 0, length: 0))
            _ = spin(0.12) { false }
            let text = e.document.storage.string
            try write("fresh\(step).md", text)
            let ours = look(e)
            let f = open("fresh\(step).md")
            _ = spin(0.12) { false }
            let new = look(f)
            if ours != new {
                let k = zip(ours, new).enumerated().first { $0.element.0 != $0.element.1 }
                return XCTFail(
                    "step \(step), line \(k?.element.0.prefix(60) ?? "") not \(k?.element.1.prefix(60) ?? "") in\n\(text)"
                )
            }
            open("edits.md")
        }
    }
    func testNamedBlocks() throws {
        let e = try start(
            """
            top

            Text here
            goes on ^end-of-text

            | a | b |
            |---|---|
            | 1 | 2 |

            ^Table-1

            > quoted
            > words

            ^quote

            - one
            - two ^item

            $$
            x
            $$

            ^math

            2 ^ 3 and a^b

            [go](#^table-1)
            """)
        for (n, s) in [
            ("end-of-text", "Text"), ("table-1", "| a"), ("quote", "> quoted"), ("item", "two"), ("math", "$$"),
        ] { XCTAssertEqual(e.live.target("#^" + n), at(e, s), n) }
        XCTAssertNil(e.live.target("#^b"))
        XCTAssertNil(e.live.target("#^other"))
        XCTAssertEqual(e.live.link(at: at(e, "go]"))?.to, "#^table-1")
        let t = e.document.tree!
        let named = t.live(in: .init(location: 0, length: e.document.text.length), e.document.text, e.document.lines)
            .items.compactMap { i -> String? in
                if case .definition = i.kind { e.document.text.substring(with: i.range) } else { nil }
            }
        XCTAssertEqual(named, ["^end-of-text", "^Table-1", "^quote", "^item", "^math"])
    }
    func testLinksInCaptions() throws {
        let i = NSImage(size: .init(width: 200, height: 100), flipped: false) {
            NSColor.systemTeal.setFill()
            $0.fill()
            return true
        }
        try NSBitmapImageRep(data: i.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(
            to: dir.appending(path: "pic.png"))
        let e = try start("# Top\n\n![Photo by [someone](https://x.y) at [top](#top)](pic.png)\n\nEND\n")
        XCTAssertTrue(spin(10) { self.marks(e).contains { $0.mark is LiveBlock } })
        let m = marks(e).first { $0.mark is LiveBlock }!.mark as! LiveBlock
        XCTAssertEqual(m.caption?.string, "Photo by someone at top")
        let r = e.textView.layoutManager.rectForOffset(at(e, "![Photo"))!
        func links(_ up: CGFloat) -> [String] {
            stride(from: 0, to: m.width, by: 3).compactMap {
                e.live.drawnLink(at: .init(x: r.minX + $0, y: r.minY + m.height! - up))
            }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }
        XCTAssertEqual(links(14), ["https://x.y", "#top"])
        XCTAssertEqual(links(60), [], "the picture itself")
        let c = m.caption!
        XCTAssertTrue(c.attribute(.foregroundColor, at: 9, effectiveRange: nil) as? NSColor === Theme.link)
        XCTAssertTrue(
            c.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor === NSColor.secondaryLabelColor)
        XCTAssertNotNil(e.live.target("#top"))
    }
}
