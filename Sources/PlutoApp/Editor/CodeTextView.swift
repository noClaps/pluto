import AppKit
import CodeEditTextView

/// Stands in for folded lines.
final class FoldMark: TextAttachment {
    let width: CGFloat = 26
    var isSelected = false
    func attachmentAction() -> TextAttachmentAction { .discard }
    func draw(in context: CGContext, rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(
            roundedRect: .init(x: rect.minX + 3, y: rect.midY - 5, width: 20, height: 10), xRadius: 5, yRadius: 5
        ).fill()
        NSColor.secondaryLabelColor.setFill()
        for i in -1...1 {
            NSBezierPath(ovalIn: .init(x: rect.minX + 13 + CGFloat(i) * 5 - 1, y: rect.midY - 1, width: 2, height: 2))
                .fill()
        }
    }
}

/// The fork's text view with Pluto's editing behaviour.
final class CodeTextView: TextView {
    weak var editor: EditorView?
    /// Find's results, in order.
    var matches: [NSRange] = [] { didSet { needsDisplay = true } }
    var newest: Int?  // where the last added cursor is, for ⌘D
    var bracket: [NSRange] = []
    var wholeWord = false
    /// What was selected before each expansion, to shrink back to, and what it became.
    var expansions: [(before: [(range: NSRange, pivot: Int?)], after: [NSRange])] = []
    var link: NSRange? {
        didSet {
            if link != oldValue {
                needsDisplay = true
                (link == nil ? NSCursor.iBeam : .pointingHand).set()
            }
        }
    }
    var watching: NSTrackingArea?

    init() { super.init(string: "", wrapLines: false) }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }

    var doc: Document { editor!.document }
    var ns: NSString { textStorage.string as NSString }
    var ranges: [NSRange] { selectionManager.textSelections.map(\.range) }
    var unit: String { doc.indentation.unit }
    var newline: String { layoutManager.detectedLineEnding.rawValue }
    func character(_ i: Int) -> String {
        i >= 0 && i < ns.length ? ns.substring(with: ns.rangeOfComposedCharacterSequence(at: i)) : ""
    }
    static func isWord(_ s: String) -> Bool {
        s == "_" || s.unicodeScalars.first.map(CharacterSet.alphanumerics.contains) ?? false
    }
    func isWord(_ s: String) -> Bool { Self.isWord(s) }

    /// New text looks like what it follows. That's nearly always right, and then nothing is laid out twice.
    override func attributesForNewText(at o: Int) -> [NSAttributedString.Key: Any] {
        var a = typingAttributes
        guard let s = textStorage, o > 0, o <= s.length,
            ![10, 13].contains((s.string as NSString).character(at: o - 1))
        else { return a }
        if let c = s.attribute(.foregroundColor, at: o - 1, effectiveRange: nil) { a[.foregroundColor] = c }
        if let f = s.attribute(.askedFont, at: o - 1, effectiveRange: nil) {
            a[.font] = f
            a[.askedFont] = f
        }
        for k in [NSAttributedString.Key.lineIndent, .liveDecor, .liveTone] {
            if let v = s.attribute(k, at: o - 1, effectiveRange: nil) { a[k] = v }
        }
        return a
    }

    // MARK: Editing helpers
    /// A replacement, and where the cursor or selection ends up inside it.
    struct Change { var range: NSRange, string: String, select: NSRange? = nil }
    /// Makes one change per cursor as a single undo step.
    func change(_ all: [Change]) {
        guard !all.isEmpty else { return }
        var delta = 0
        var after: [(range: NSRange, pivot: Int?)] = []
        for c in all.sorted(by: { $0.range.location < $1.range.location }) {
            let n = (c.string as NSString).length
            let s = c.select ?? .init(location: n, length: 0)
            after.append((.init(location: c.range.location + delta + s.location, length: s.length), nil))
            delta += n - c.range.length
        }
        apply(all.map { ($0.range, $0.string) }, selections: after)
        scrollSelectionToVisible()
    }
    /// The lines each selection touches, without repeats. A selection ending at a line's start leaves that line out.
    func selectedLines() -> [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        for r in ranges {
            let a = doc.lines.line(at: r.location)
            var b = doc.lines.line(at: r.upperBound)
            if b > a && doc.lines.start(b) == r.upperBound { b -= 1 }
            if let l = out.last, a <= l.upperBound {
                out[out.count - 1] = l.lowerBound...max(l.upperBound, b)
            } else {
                out.append(a...b)
            }
        }
        return out
    }

    // MARK: Typing
    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard replacementRange.location == NSNotFound, !hasMarkedText(), isEditable,
            let s = (string as? String) ?? (string as? NSAttributedString)?.string, let a = editor?.assist
        else {
            type(string, replacementRange)
            return
        }
        // Never what is typed.
        CrashLog.step("typing", state)
        if a.willType(s) { return }
        type(string, replacementRange)
        if s.count == 1 { a.typed(s) }
    }
    // Both also happen when the window gets or loses the keyboard.
    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.editor?.madeAssist?.cameBack() }
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        editor?.madeAssist?.leave()
        return super.resignFirstResponder()
    }
    override func doCommand(by s: Selector) {
        CrashLog.step(NSStringFromSelector(s), state)
        if !(editor?.assist.handle(s) ?? false) { super.doCommand(by: s) }
    }
    /// Where the selections are, for the log of a crash.
    private var state: String {
        let all = selectionManager.textSelections
        let some = all.prefix(3).map { s in
            "\(s.range.location)+\(s.range.length)" + (s.pivot.map { " from \($0)" } ?? "")
        }
        return "at \(some.joined(separator: ", "))\(all.count > 3 ? " and \(all.count - 3) more" : "") of \(textStorage.length)"
    }
    private func type(_ string: Any, _ replacementRange: NSRange) {
        guard replacementRange.location == NSNotFound, !hasMarkedText(), isEditable,
            let s = (string as? String) ?? (string as? NSAttributedString)?.string, s.count == 1,
            let language = doc.language
        else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        let pairs = Array(language.pairs)
        let openIndex = stride(from: 0, to: pairs.count, by: 2).first { pairs[$0] == Character(s) }
        let isClose = stride(from: 1, to: pairs.count, by: 2).contains { pairs[$0] == Character(s) }
        let rs = ranges
        // Typing the closing half over one that is already there steps past it.
        if isClose, rs.allSatisfy({ $0.isEmpty && character($0.location) == s }),
            openIndex == nil || rs.allSatisfy({ character($0.location - 1) != "\\" })
        {
            selectionManager.setSelections(rs.map { (.init(location: $0.location + 1, length: 0), nil) })
            return
        }
        if let i = openIndex {
            let close = String(pairs[i + 1])
            let symmetric = close == s
            if rs.contains(where: { !$0.isEmpty }) {
                change(
                    rs.map {
                        .init(
                            range: $0, string: s + ns.substring(with: $0) + close,
                            select: .init(location: 1, length: $0.length))
                    })
                return
            }
            let fits = rs.allSatisfy { r in
                let next = character(r.location)
                let before = character(r.location - 1)
                guard next.isEmpty || [")", "]", "}", ">", ",", ";", ":", ".", " ", "\t", "\n", "\r\n"].contains(next)
                else { return false }
                if symmetric {
                    return !isWord(before) && before != s && before != "\\"
                        && !(doc.tree?.isText(at: r.location) ?? false)
                }
                return !(doc.tree?.isText(at: r.location) ?? false) || language.prose
            }
            if fits {
                change(rs.map { .init(range: $0, string: s + close, select: .init(location: 1, length: 0)) })
                return
            }
        }
        // So does the word that ends a block in Bash, once it is clear that it is no longer one, such as `find`.
        if " ;|&<>".contains(s), rs.allSatisfy(\.isEmpty) {
            let leads = rs.map { blockLead($0.location) }
            if leads.contains(where: { $0 != nil }) {
                change(
                    zip(rs, leads).map { r, lead in
                        guard let lead else { return .init(range: r, string: s) }
                        let a = doc.lines.start(doc.lines.line(at: r.location))
                        let word = ns.substring(with: .init(location: a, length: r.location - a)).drop {
                            $0 == " " || $0 == "\t"
                        }
                        return .init(range: .init(location: a, length: r.location - a), string: lead + word + s)
                    })
                return
            }
        }
        // A closing bracket alone on its line moves out one level.
        if "}])".contains(s),
            rs.allSatisfy({ r in
                r.isEmpty
                    && {
                        let a = doc.lines.start(doc.lines.line(at: r.location))
                        return r.location > a
                            && ns.substring(with: .init(location: a, length: r.location - a)).allSatisfy {
                                $0 == " " || $0 == "\t"
                            }
                    }()
            })
        {
            change(
                rs.map { r in
                    let a = doc.lines.start(doc.lines.line(at: r.location))
                    let lead = ns.substring(with: .init(location: a, length: r.location - a))
                    return .init(range: .init(location: a, length: lead.utf16.count), string: outdented(lead) + s)
                })
            return
        }
        super.insertText(string, replacementRange: replacementRange)
        if s == ">", language.closesTags { closeTag(leavingOpen: language.id != "xml") }
    }
    private static let blockWord = try! NSRegularExpression(
        pattern: #"(?:^|[;&|({]|\b(?:then|do|else)\s)\s*(if|fi|do|done)(?=$|[\s;&|<>)])"#)
    /// The indentation of the `if` or `do` that a Bash word right before `at` belongs to, if the word is alone on its line and further in than that.
    private func blockLead(_ at: Int) -> String? {
        guard doc.language?.id == "bash" else { return nil }
        func lead(_ s: String) -> String { String(s.prefix { $0 == " " || $0 == "\t" }) }
        let l = doc.lines.line(at: at)
        let a = doc.lines.start(l)
        let line = ns.substring(with: .init(location: a, length: at - a))
        let now = lead(line)
        let word = String(line.dropFirst(now.count))
        guard !now.isEmpty, ["fi", "else", "elif", "done"].contains(word), !(doc.tree?.isText(at: a + now.count) ?? false)
        else { return nil }
        let (opens, closes) = word == "done" ? ("do", "done") : ("if", "fi")
        // Blocks that ended in between are passed over.
        var ended = 0
        for k in stride(from: l - 1, through: max(0, l - 5000), by: -1) {
            let b = doc.lines.start(k)
            let s = ns.substring(with: .init(location: b, length: doc.lines.start(k + 1) - b)).trimmingCharacters(
                in: .newlines)
            for m in Self.blockWord.matches(in: s, range: .init(location: 0, length: s.utf16.count)).reversed() {
                let r = m.range(at: 1)
                let found = (s as NSString).substring(with: r)
                guard found == opens || found == closes, !(doc.tree?.isText(at: b + r.location) ?? false) else {
                    continue
                }
                if found == closes {
                    ended += 1
                } else if ended > 0 {
                    ended -= 1
                } else {
                    let to = lead(s)
                    return to.count < now.count ? to : nil
                }
            }
        }
        return nil
    }
    private func outdented(_ lead: String) -> String {
        if lead.hasSuffix("\t") { return String(lead.dropLast()) }
        let n = lead.reversed().prefix { $0 == " " }.count
        let w = doc.indentation.width
        return String(lead.dropLast(min(n, n % w == 0 ? w : n % w)))
    }
    private func closeTag(leavingOpen: Bool) {
        let empty: Set<String> = [
            "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr",
        ]
        let found = ranges.compactMap { r -> Change? in
            let a = doc.lines.start(doc.lines.line(at: r.location))
            let s = ns.substring(with: .init(location: a, length: r.location - a))
            guard let m = s.range(of: #"<([A-Za-z][\w.:\-]*)(?:\s[^<>]*)?>$"#, options: .regularExpression),
                !s.hasSuffix("/>"), !s.hasSuffix("=>")
            else { return nil }
            let tag = String(s[m].dropFirst().prefix { !$0.isWhitespace && $0 != ">" })
            if leavingOpen, empty.contains(tag.lowercased()) { return nil }
            return .init(range: r, string: "</\(tag)>", select: .init(location: 0, length: 0))
        }
        if found.count == ranges.count { change(found) }
    }

    override func insertNewline(_ sender: Any?) {
        let lines = doc.lines
        change(
            ranges.map { r in
                let l = lines.line(at: r.location)
                let a = lines.start(l)
                let before = ns.substring(with: .init(location: a, length: r.location - a))
                var lead = String(before.prefix { $0 == " " || $0 == "\t" })
                let body = before.dropFirst(lead.count)
                // The word that ends a block in Bash moves out first, and the new line starts from there.
                var r = r
                var moved = ""
                if let to = blockLead(r.location) {
                    r = .init(location: a, length: r.upperBound - a)
                    moved = to + body
                    lead = to
                }
                let trimmed = body.trimmingCharacters(in: .whitespaces)
                // Lists and quotes continue, and an empty item ends them.
                if doc.language?.id == "markdown",
                    let m = body.range(of: #"^(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] |> ?)"#, options: .regularExpression)
                {
                    let mark = String(body[m])
                    if body.count == mark.count {
                        return .init(range: .init(location: a, length: r.upperBound - a), string: "")
                    }
                    var next = mark.replacingOccurrences(of: #"\[[xX]\]"#, with: "[ ]", options: .regularExpression)
                    if let n = Int(mark.prefix { $0.isNumber }) { next = "\(n + 1)" + mark.drop { $0.isNumber } }
                    return .init(range: r, string: newline + lead + next)
                }
                if let mark = doc.language?.lineComment, trimmed.hasPrefix(mark), l > 0 || !before.hasPrefix("#!"),
                    let m = body.range(
                        of: "^" + NSRegularExpression.escapedPattern(for: mark) + "[/!]? ?", options: .regularExpression
                    )
                {
                    return .init(
                        range: r,
                        string: newline + lead
                            + (trimmed.count <= 3 && trimmed.allSatisfy { "/!#%".contains($0) }
                                && body.count > mark.count + 1 ? "" : String(body[m])))
                }
                if trimmed.hasPrefix("/*") || trimmed.hasPrefix("* ") || trimmed == "*", !trimmed.hasSuffix("*/"),
                    doc.language?.blockComment?.0 == "/*", doc.tree?.isText(at: r.location) ?? false
                {
                    return .init(range: r, string: newline + lead + (trimmed.hasPrefix("/*") ? " * " : "* "))
                }
                let last = trimmed.last.map(String.init) ?? ""
                let next = character(r.upperBound)
                let text = doc.tree?.isText(at: a + before.utf16.count) ?? false
                let opens =
                    !text
                    && ("{[(".contains(last) && !last.isEmpty
                        || (last == ":" && ["yaml", "python"].contains(doc.language?.id ?? ""))
                        || (doc.language?.id == "bash"
                            && trimmed.range(of: #"(^|;)\s*(then|do|else)$"#, options: .regularExpression) != nil)
                        // A rule, but not an assignment or a special target like `.PHONY`.
                        || (doc.language?.id == "make"
                            && before.range(of: #"^(?!\.[A-Z])[^\s#=:][^=:]*::?(?!=)[^=]*$"#, options: .regularExpression)
                                != nil))
                let closes = ["{": "}", "[": "]", "(": ")"][last] == next && !next.isEmpty
                let tag =
                    doc.language?.closesTags ?? false && last == ">" && next == "<"
                    && character(r.upperBound + 1) == "/" && !trimmed.hasPrefix("</")
                let inner = moved + newline + lead + (opens || tag ? unit : "")
                return closes && opens || tag
                    ? .init(
                        range: r, string: inner + newline + lead, select: .init(location: inner.utf16.count, length: 0))
                    : .init(range: r, string: inner)
            })
    }
    override func insertTab(_ sender: Any?) {
        if ranges.contains(where: { !$0.isEmpty }) {
            indentLines(sender)
            return
        }
        change(
            ranges.map { r in
                if doc.indentation.tabs { return .init(range: r, string: "\t") }
                let w = doc.indentation.width
                let column = r.location - doc.lines.start(doc.lines.line(at: r.location))
                return .init(range: r, string: String(repeating: " ", count: w - column % w))
            })
    }
    override func insertBacktab(_ sender: Any?) { outdentLines(sender) }
    override func deleteBackward(_ sender: Any?) {
        let rs = ranges
        let pairs = Array(doc.language?.pairs ?? "")
        guard rs.allSatisfy(\.isEmpty), rs.contains(where: { $0.location > 0 }) else {
            super.deleteBackward(sender)
            return
        }
        let between = rs.allSatisfy { r in
            let a = character(r.location - 1)
            let b = character(r.location)
            return stride(from: 0, to: pairs.count, by: 2).contains {
                String(pairs[$0]) == a && String(pairs[$0 + 1]) == b
            }
        }
        if between {
            change(rs.map { .init(range: .init(location: $0.location - 1, length: 2), string: "") })
            return
        }
        let w = doc.indentation.width
        let leads = rs.map { r -> Int in
            let a = doc.lines.start(doc.lines.line(at: r.location))
            let s = ns.substring(with: .init(location: a, length: r.location - a))
            return !s.isEmpty && s.allSatisfy { $0 == " " } ? (s.count - 1) % w + 1 : 0
        }
        if !doc.indentation.tabs, leads.allSatisfy({ $0 > 1 }) {
            change(zip(rs, leads).map { .init(range: .init(location: $0.location - $1, length: $1), string: "") })
            return
        }
        super.deleteBackward(sender)
    }
    /// As in Zed: the whole line up to here, however it is wrapped, along with what is selected. At its start, the line
    /// break before it.
    override func deleteToBeginningOfLine(_ sender: Any?) {
        deleteLinePart { r in
            let start = doc.lines.start(doc.lines.line(at: r.location))
            if r.isEmpty, r.location == start {
                return start > 0 ? ns.rangeOfComposedCharacterSequence(at: start - 1) : r
            }
            return .init(location: start, length: r.upperBound - start)
        }
    }
    /// The same to the end of the line. At its end, the line break after it.
    override func deleteToEndOfLine(_ sender: Any?) {
        deleteLinePart { r in
            let end = doc.lines.content(doc.lines.line(at: r.upperBound), in: ns).upperBound
            if r.isEmpty, r.location == end { return end < ns.length ? ns.rangeOfComposedCharacterSequence(at: end) : r }
            return .init(location: r.location, length: max(end, r.upperBound) - r.location)
        }
    }
    private func deleteLinePart(_ part: (NSRange) -> NSRange) {
        var all: [NSRange] = []
        for r in ranges {
            var p = part(r)
            if !(editor?.excerpts?.mayEdit(p) ?? true) { p = r }
            // Several cursors in one line delete it once.
            if let last = all.last, p.location < last.upperBound || p == last {
                all[all.count - 1] = last.union(p)
            } else {
                all.append(p)
            }
        }
        change(all.map { .init(range: $0, string: "") })
    }

    // MARK: Clipboard
    private static let wholeLines = NSPasteboard.PasteboardType("dev.pluto.lines")
    override func copy(_ sender: AnyObject) {
        let whole = ranges.allSatisfy(\.isEmpty)
        let parts =
            whole
            ? selectedLines().flatMap { Array($0) }.map { ns.substring(with: doc.lines.content($0, in: ns)) }
            : ranges.map { ns.substring(with: $0) }
        let p = NSPasteboard.general
        p.clearContents()
        p.setString(parts.joined(separator: "\n") + (whole ? "\n" : ""), forType: .string)
        p.setString(whole ? "lines" : "\(parts.count)", forType: Self.wholeLines)
    }
    override func cut(_ sender: AnyObject) {
        copy(sender)
        if ranges.allSatisfy(\.isEmpty) { deleteLines(sender) } else { super.deleteBackward(sender) }
    }
    override func paste(_ sender: AnyObject) {
        let p = NSPasteboard.general
        guard
            let s = p.string(forType: .string)?.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
                of: "\n", with: newline)
        else { return }
        let kind = p.string(forType: Self.wholeLines)
        let parts = s.components(separatedBy: newline)
        if kind == "lines", ranges.allSatisfy(\.isEmpty) {
            apply(selectedLines().map { (.init(location: doc.lines.start($0.lowerBound), length: 0), s) })
            scrollSelectionToVisible()
        } else if ranges.count > 1, parts.count == ranges.count {
            change(zip(ranges, parts).map { .init(range: $0, string: $1) })
        } else {
            change(ranges.map { .init(range: $0, string: s) })
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        editor?.madeAssist?.makeRoom()
        let m = NSMenu()
        if let w = window?.delegate as? ProjectWindow, w.intelligence?.trusted == true {
            if let o = layoutManager.textOffsetAtPoint(convert(event.locationInWindow, from: nil)),
                !ranges.contains(where: { $0.contains(o) })
            {
                selectionManager.setSelectedRange(.init(location: o, length: 0))
            }
            for (t, a) in [
                ("Go to Definition", #selector(ProjectWindow.goToDefinition(_:))),
                ("Find References", #selector(ProjectWindow.findReferences(_:))),
                ("Rename Symbol…", #selector(ProjectWindow.rename(_:))),
                ("Code Actions…", #selector(ProjectWindow.codeActions(_:))),
            ] { m.addItem(withTitle: t, action: a, keyEquivalent: "").target = w }
            m.addItem(.separator())
        }
        for (t, a) in [("Cut", #selector(cut(_:))), ("Copy", #selector(copy(_:))), ("Paste", #selector(paste(_:)))] {
            m.addItem(withTitle: t, action: a, keyEquivalent: "")
        }
        return m
    }

    // MARK: Folding
    private func fold(on line: Int) -> AnyTextAttachment? {
        guard line < doc.lines.count else { return nil }
        let r = doc.lines.full(line)
        return layoutManager.attachments.getAttachmentsStartingIn(.init(location: r.location, length: r.length)).first {
            $0.attachment is FoldMark
        }
    }
    func isFolded(_ line: Int) -> Bool { fold(on: line) != nil }
    func toggleFold(line: Int) {
        if let f = fold(on: line) {
            layoutManager.attachments.remove(atOffset: f.range.location)
            refreshFolds(f.range)
            return
        }
        guard let last = doc.tree?.folds(in: doc.lines.full(line), ns, doc.lines)[line] else { return }
        let start = doc.lines.content(line, in: ns).upperBound
        let end = doc.lines.content(last, in: ns)
        let tail = ns.substring(with: end)
        let lead = tail.prefix { $0 == " " || $0 == "\t" }.utf16.count
        let stop = "}])<".contains(tail.dropFirst(lead).first ?? " ") ? end.location + lead : end.upperBound
        guard stop > start else { return }
        let range = NSRange(location: start, length: stop - start)
        for inner in layoutManager.attachments.getAttachmentsStartingIn(range) {
            layoutManager.attachments.remove(atOffset: inner.range.location)
        }
        // Cursors inside would be lost, so they wait at the fold.
        if ranges.contains(where: { $0.location > start && $0.location < stop }) {
            selectionManager.setSelectedRange(.init(location: start, length: 0))
        }
        layoutManager.attachments.add(FoldMark(), for: range)
        refreshFolds()
    }
    /// Lines that come back may have live Markdown to show.
    private func refreshFolds(_ shown: NSRange? = nil) {
        if let shown, editor?.live.isOn ?? false { editor?.live.update(shown) }
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateFrameIfNeeded()
        selectionManager.updateSelectionViews()
        needsDisplay = true
        editor?.gutter.needsDisplay = true
    }
    /// Hides what the collapsed files have, and shows the rest.
    func foldExcerpts() {
        guard let x = editor?.excerpts else { return }
        let want = x.folds
        let have = layoutManager.attachments.getAttachmentsOverlapping(.init(location: 0, length: ns.length)).filter {
            $0.attachment is FoldMark
        }.map(\.range)
        guard want != have else { return }
        let old = Set(have), new = Set(want)
        for r in have where !new.contains(r) { layoutManager.attachments.remove(atOffset: r.location) }
        for r in want where !old.contains(r) {
            if ranges.contains(where: { $0.upperBound > r.location && $0.location <= r.upperBound }) {
                selectionManager.setSelectedRange(.init(location: r.location, length: 0))
            }
            layoutManager.attachments.add(FoldMark(), for: r)
        }
        refreshFolds()
    }
    @objc func foldHere(_ sender: Any?) {
        if let x = editor?.excerpts {
            x.collapse(true, at: ranges.last?.location ?? 0)
            return
        }
        let l = doc.lines.line(at: ranges.last?.location ?? 0)
        guard
            let all = doc.tree?.folds(
                in: .init(location: 0, length: min(ns.length, doc.lines.full(l).upperBound)), ns, doc.lines)
        else { return }
        if let a = all.filter({ $0.key <= l && $0.value >= l && !isFolded($0.key) }).max(by: { $0.key < $1.key })?.key {
            toggleFold(line: a)
        }
    }
    @objc func unfoldHere(_ sender: Any?) {
        if let x = editor?.excerpts {
            x.collapse(false, at: ranges.last?.location ?? 0)
            return
        }
        let l = doc.lines.line(at: ranges.last?.location ?? 0)
        if isFolded(l) { toggleFold(line: l) }
    }
    @objc func foldAll(_ sender: Any?) {
        if let x = editor?.excerpts {
            x.collapse(true)
            return
        }
        guard let all = doc.tree?.folds(in: .init(location: 0, length: ns.length), ns, doc.lines) else { return }
        var end = -1
        for (a, b) in all.sorted(by: { $0.key < $1.key }) where a > end {
            if !isFolded(a) { toggleFold(line: a) }
            end = b
        }
    }
    @objc func unfoldAll(_ sender: Any?) {
        if let x = editor?.excerpts {
            x.collapse(false)
            return
        }
        var shown: NSRange?
        for f in layoutManager.attachments.getAttachmentsOverlapping(.init(location: 0, length: ns.length))
        where f.attachment is FoldMark {
            layoutManager.attachments.remove(atOffset: f.range.location)
            shown = shown?.union(f.range) ?? f.range
        }
        refreshFolds(shown)
    }
    func unfold(containing offset: Int) {
        let all = layoutManager.attachments.getAttachmentsOverlapping(.init(location: offset, length: 1)).filter {
            $0.attachment is FoldMark && $0.range.location < offset && offset < $0.range.upperBound
        }
        guard !all.isEmpty else { return }
        if let x = editor?.excerpts {
            x.collapse(false, at: offset)
            return
        }
        all.forEach { layoutManager.attachments.remove(atOffset: $0.range.location) }
        refreshFolds(all.dropFirst().reduce(all[0].range) { $0.union($1.range) })
    }
    @objc func toggleWrap(_ sender: Any?) {
        wrapLines.toggle()
        needsLayout = true
        updateFrameIfNeeded()
        editor?.gutter.needsDisplay = true
    }

    // MARK: Changes since the last commit
    @objc func toggleChange(_ sender: Any?) {
        guard let e = editor else { return }
        let lines = selectedLines()
        e.changes.toggle(e.hunks.filter { h in lines.contains { $0.contains { e.hunk(at: $0) == h } } })
    }
    @objc func showAllChanges(_ sender: Any?) { editor?.changes.open(editor?.hunks ?? []) }
    @objc func nextChange(_ sender: Any?) { editor?.changes.go(1) }
    @objc func previousChange(_ sender: Any?) { editor?.changes.go(-1) }
    /// Old lines and their buttons take their own clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        for v in editor?.changes.views ?? [] where !v.isHidden && v.superview === self && v.frame.contains(p) {
            if let hit = v.hitTest(p) { return hit }
        }
        return super.hitTest(point)
    }
}
