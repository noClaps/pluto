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
    private var newest: Int?  // where the last added cursor is, for ⌘D
    private var bracket: [NSRange] = []

    init() { super.init(string: "", wrapLines: false) }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }

    private var doc: Document { editor!.document }
    private var ns: NSString { textStorage.string as NSString }
    private var ranges: [NSRange] { selectionManager.textSelections.map(\.range) }
    private var unit: String { doc.indentation.unit }
    private var newline: String { layoutManager.detectedLineEnding.rawValue }
    private func character(_ i: Int) -> String {
        i >= 0 && i < ns.length ? ns.substring(with: ns.rangeOfComposedCharacterSequence(at: i)) : ""
    }
    static func isWord(_ s: String) -> Bool {
        s == "_" || s.unicodeScalars.first.map(CharacterSet.alphanumerics.contains) ?? false
    }
    private func isWord(_ s: String) -> Bool {
        s == "_" || s.unicodeScalars.first.map(CharacterSet.alphanumerics.contains) ?? false
    }

    // MARK: Editing helpers
    /// A replacement, and where the cursor or selection ends up inside it.
    private struct Change { var range: NSRange, string: String, select: NSRange? = nil }
    /// Makes one change per cursor as a single undo step.
    private func change(_ all: [Change]) {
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
    private func selectedLines() -> [ClosedRange<Int>] {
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
        if s == ">", language.closesTags { closeTag() }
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
    private func closeTag() {
        let empty: Set<String> = [
            "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr",
        ]
        let found = ranges.compactMap { r -> Change? in
            let a = doc.lines.start(doc.lines.line(at: r.location))
            let s = ns.substring(with: .init(location: a, length: r.location - a))
            guard let m = s.range(of: #"<([A-Za-z][\w.\-]*)(?:\s[^<>]*)?>$"#, options: .regularExpression),
                !s.hasSuffix("/>"), !s.hasSuffix("=>")
            else { return nil }
            let tag = String(s[m].dropFirst().prefix { !$0.isWhitespace && $0 != ">" })
            if empty.contains(tag.lowercased()) { return nil }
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

    // MARK: Line commands
    private func editLines(_ f: (Int, NSRange) -> (NSRange, String)?) {
        var edits: [(range: NSRange, string: String)] = []
        for block in selectedLines() {
            for l in block { if let e = f(l, doc.lines.content(l, in: ns)) { edits.append(e) } }
        }
        if !edits.isEmpty { apply(edits) }
    }
    @objc func indentLines(_ sender: Any?) {
        editLines { _, r in r.isEmpty ? nil : (.init(location: r.location, length: 0), unit) }
    }
    @objc func outdentLines(_ sender: Any?) {
        editLines { _, r in
            let s = ns.substring(with: r)
            let n = s.hasPrefix("\t") ? 1 : min(doc.indentation.width, s.prefix { $0 == " " }.count)
            return n == 0 ? nil : (.init(location: r.location, length: n), "")
        }
    }
    @objc func toggleComment(_ sender: Any?) {
        let language = doc.tree?.language(at: ranges.first?.location ?? 0, ns, doc.lines) ?? doc.language
        guard let language else { return }
        guard let mark = language.lineComment else {
            guard let (open, close) = language.blockComment else { return }
            editBlocks(open, close)
            return
        }
        let all = selectedLines().flatMap { Array($0) }.map { doc.lines.content($0, in: ns) }.filter {
            !ns.substring(with: $0).allSatisfy(\.isWhitespace)
        }
        func lead(_ r: NSRange) -> Int { ns.substring(with: r).prefix { $0 == " " || $0 == "\t" }.utf16.count }
        if all.isEmpty {
            change(ranges.map { .init(range: $0, string: mark + " ") })
            return
        }
        if all.allSatisfy({ ns.substring(with: $0).dropFirst(lead($0)).hasPrefix(mark) }) {
            apply(
                all.map { r in
                    let a = r.location + lead(r)
                    let n = mark.utf16.count
                    return (.init(location: a, length: n + (character(a + n) == " " ? 1 : 0)), "")
                })
        } else {
            let column = all.map(lead).min()!
            apply(all.map { (.init(location: $0.location + column, length: 0), mark + " ") })
        }
    }
    private func editBlocks(_ open: String, _ close: String) {
        var edits: [(range: NSRange, string: String)] = []
        for b in selectedLines() {
            let a = doc.lines.content(b.lowerBound, in: ns)
            let z = doc.lines.content(b.upperBound, in: ns)
            let r = NSRange(location: a.location, length: z.upperBound - a.location)
            let s = ns.substring(with: r)
            let t = s.trimmingCharacters(in: .whitespaces)
            let lead = (s.prefix { $0 == " " || $0 == "\t" }).utf16.count
            if t.isEmpty { continue }
            if t.hasPrefix(open), t.hasSuffix(close) {
                var inner = t.dropFirst(open.count).dropLast(close.count)
                if inner.hasPrefix(" ") { inner = inner.dropFirst() }
                if inner.hasSuffix(" ") { inner = inner.dropLast() }
                edits.append((.init(location: r.location + lead, length: t.utf16.count), String(inner)))
            } else {
                edits.append((.init(location: r.location + lead, length: 0), open + " "))
                edits.append((.init(location: r.upperBound, length: 0), " " + close))
            }
        }
        if !edits.isEmpty { apply(edits) }
    }
    @objc func deleteLines(_ sender: Any?) {
        let blocks = selectedLines()
        var after: [(range: NSRange, pivot: Int?)] = []
        var removed = 0
        let cuts = blocks.map { b -> NSRange in
            var r = doc.lines.full(b.lowerBound).union(doc.lines.full(b.upperBound))
            if b.upperBound == doc.lines.count - 1, b.lowerBound > 0 {
                let p = doc.lines.content(b.lowerBound - 1, in: ns).upperBound
                r = .init(location: p, length: r.upperBound - p)
            }
            after.append((.init(location: r.location - removed, length: 0), nil))
            removed += r.length
            return r
        }
        apply(cuts.map { ($0, "") }, selections: after)
        scrollSelectionToVisible()
    }
    @objc func duplicateLines(_ sender: Any?) {
        // The copy goes above, so the cursor stays on the lower one.
        apply(
            selectedLines().map { b in
                let r = NSRange(
                    location: doc.lines.start(b.lowerBound),
                    length: doc.lines.content(b.upperBound, in: ns).upperBound - doc.lines.start(b.lowerBound))
                return (.init(location: r.location, length: 0), ns.substring(with: r) + newline)
            },
            selections: { () -> [(range: NSRange, pivot: Int?)] in
                var out: [(range: NSRange, pivot: Int?)] = []
                var blocks = selectedLines()[...]
                var delta = 0
                for s in selectionManager.textSelections {
                    let l = doc.lines.line(at: s.range.location)
                    while let b = blocks.first, b.lowerBound <= l {
                        delta +=
                            doc.lines.content(b.upperBound, in: ns).upperBound - doc.lines.start(b.lowerBound)
                            + newline.utf16.count
                        blocks.removeFirst()
                    }
                    out.append(
                        (.init(location: s.range.location + delta, length: s.range.length), s.pivot.map { $0 + delta }))
                }
                return out
            }())
        scrollSelectionToVisible()
    }
    @objc func moveLinesUp(_ sender: Any?) { moveLines(-1) }
    @objc func moveLinesDown(_ sender: Any?) { moveLines(1) }
    private func moveLines(_ d: Int) {
        let blocks = selectedLines()
        let count = doc.lines.count
        guard let f = blocks.first, let e = blocks.last, d < 0 ? f.lowerBound > 0 : e.upperBound < count - 1 else {
            return
        }
        var edits: [(range: NSRange, string: String)] = []
        var after: [(range: NSRange, pivot: Int?)] = []
        for b in blocks {
            let other = d < 0 ? b.lowerBound - 1 : b.upperBound + 1
            let mine = NSRange(
                location: doc.lines.start(b.lowerBound),
                length: doc.lines.content(b.upperBound, in: ns).upperBound - doc.lines.start(b.lowerBound))
            let theirs = doc.lines.content(other, in: ns)
            let a = min(mine.location, theirs.location)
            let z = max(mine.upperBound, theirs.upperBound)
            let m = ns.substring(with: mine)
            let t = ns.substring(with: theirs)
            edits.append((.init(location: a, length: z - a), d < 0 ? m + newline + t : t + newline + m))
            let delta = (d < 0 ? a : a + theirs.length + newline.utf16.count) - mine.location
            for s in selectionManager.textSelections
            where s.range.location >= mine.location && s.range.location <= mine.upperBound {
                after.append(
                    (.init(location: s.range.location + delta, length: s.range.length), s.pivot.map { $0 + delta }))
            }
        }
        apply(edits, selections: after)
        scrollSelectionToVisible()
    }
    @objc func newlineBelow(_ sender: Any?) {
        selectionManager.setSelectedRanges(
            ranges.map {
                .init(location: doc.lines.content(doc.lines.line(at: $0.upperBound), in: ns).upperBound, length: 0)
            })
        insertNewline(sender)
    }
    @objc func newlineAbove(_ sender: Any?) {
        change(
            selectedLines().map { b in
                let a = doc.lines.start(b.lowerBound)
                let lead = String(
                    ns.substring(with: doc.lines.content(b.lowerBound, in: ns)).prefix { $0 == " " || $0 == "\t" })
                return .init(
                    range: .init(location: a, length: 0), string: lead + newline,
                    select: .init(location: lead.utf16.count, length: 0))
            })
    }
    @objc func joinLines(_ sender: Any?) {
        change(
            selectedLines().compactMap { b in
                guard b.upperBound + 1 < doc.lines.count || b.count > 1 else { return nil }
                let last = b.count > 1 ? b.upperBound : b.upperBound + 1
                let a = doc.lines.content(b.lowerBound, in: ns)
                let rest = (b.lowerBound + 1...last).map {
                    ns.substring(with: doc.lines.content($0, in: ns)).trimmingCharacters(in: .whitespaces)
                }.filter { !$0.isEmpty }.joined(separator: " ")
                var end = a.upperBound
                while end > a.location, " \t".contains(character(end - 1)) { end -= 1 }
                return .init(
                    range: .init(location: end, length: doc.lines.content(last, in: ns).upperBound - end),
                    string: rest.isEmpty ? "" : " " + rest, select: .init(location: 0, length: 0))
            })
    }

    // MARK: Cursors
    func word(at i: Int) -> String? { wordRange(at: i).map(ns.substring) }
    func wordStart(at i: Int) -> Int {
        var a = i
        let dashes = ["css", "scss"].contains(doc.language?.id ?? "")
        while a > 0, isWord(character(a - 1)) || (dashes && character(a - 1) == "-") { a -= 1 }
        return a
    }
    func wordRange(at i: Int) -> NSRange? {
        var a = i
        var b = i
        while a > 0, isWord(character(a - 1)) { a -= 1 }
        while b < ns.length, isWord(character(b)) { b += 1 }
        return a < b ? .init(location: a, length: b - a) : nil
    }
    override func selectWord(_ sender: Any?) {
        let r = ranges.map { r in r.isEmpty ? wordRange(at: r.location) ?? r : r }
        if r == ranges { super.selectWord(sender) } else { selectionManager.setSelections(r.map { ($0, $0.location) }) }
    }
    /// The first press selects the word; each further press adds its next occurrence.
    @objc func selectNextOccurrence(_ sender: Any?) {
        if ranges.contains(where: \.isEmpty) {
            newest = nil
            let r = ranges.map { r in r.isEmpty ? wordRange(at: r.location) ?? r : r }
            selectionManager.setSelections(r.map { ($0, $0.location) })
            wholeWord = true
            return
        }
        let from = newest.flatMap { n in ranges.first { $0.location == n } } ?? ranges.last!
        let word = ns.substring(with: from)
        var at = from.upperBound
        var wrapped = false
        let taken = Set(ranges)
        while true {
            let r = ns.range(of: word, options: .literal, range: .init(location: at, length: ns.length - at))
            if r.location == NSNotFound {
                if wrapped {
                    NSSound.beep()
                    return
                }
                wrapped = true
                at = 0
                continue
            }
            if wrapped && r.location >= from.location {
                NSSound.beep()
                return
            }
            at = r.upperBound
            if taken.contains(r) || (wholeWord && wordRange(at: r.location) != r) { continue }
            newest = r.location
            selectionManager.setSelections(
                selectionManager.textSelections.map { ($0.range, $0.pivot) } + [(r, r.location)])
            unfold(containing: r.location)
            scrollToRange(r)
            return
        }
    }
    private var wholeWord = false
    @objc func selectAllOccurrences(_ sender: Any?) {
        guard let first = ranges.last.flatMap({ $0.isEmpty ? wordRange(at: $0.location) : $0 }) else { return }
        let whole = ranges.last!.isEmpty || wholeWord
        let word = ns.substring(with: first)
        var at = 0
        var out: [NSRange] = []
        while at < ns.length {
            let r = ns.range(of: word, options: .literal, range: .init(location: at, length: ns.length - at))
            if r.location == NSNotFound { break }
            if !whole || wordRange(at: r.location) == r { out.append(r) }
            at = r.upperBound
        }
        selectionManager.setSelections(out.map { ($0, $0.location) })
    }
    /// What was selected before each expansion, to shrink back to, and what it became.
    private var expansions: [(before: [(range: NSRange, pivot: Int?)], after: [NSRange])] = []
    /// Selects the syntax around each selection. In strings and prose, the word comes first.
    @objc func expandSelection(_ sender: Any?) {
        guard let tree = doc.tree else { return }
        let old = selectionManager.textSelections.map { (range: $0.range, pivot: $0.pivot) }
        if expansions.last?.after != ranges { expansions = [] }
        let new = old.map { s -> NSRange in
            var r = s.range
            while let n = tree.larger(than: r, ns, doc.lines) {
                if r == s.range, ["string_content", "inline"].contains(n.type), let w = wordRange(at: r.location), w != r,
                    w == wordRange(at: r.upperBound)
                {
                    return w
                }
                r = n.range
                if !isInFold(r.location), !isInFold(r.upperBound) { return r }
            }
            return s.range
        }
        guard new != old.map(\.range) else { return }
        // The end that moved has the cursor, and the start if both did.
        selectSyntax(zip(old, new).map { ($1, $0.range.location != $1.location ? $1.upperBound : $1.location) })
        expansions.append((old, ranges))
    }
    @objc func shrinkSelection(_ sender: Any?) {
        guard let last = expansions.popLast() else { return }
        guard last.after == ranges else {
            expansions = []
            return
        }
        selectSyntax(last.before)
    }
    @objc func selectNextSibling(_ sender: Any?) { selectSibling(next: true) }
    @objc func selectPreviousSibling(_ sender: Any?) { selectSibling(next: false) }
    private func selectSibling(next: Bool) {
        guard let tree = doc.tree else { return }
        let new = ranges.map { tree.sibling(of: $0, next: next, ns, doc.lines) ?? $0 }
        guard new != ranges else { return }
        new.forEach { r in [r.location, r.upperBound].forEach(unfold(containing:)) }
        selectSyntax(new.map { ($0, $0.location) })
    }
    /// Selections that came to overlap become one. As much as fits is scrolled into view.
    private func selectSyntax(_ all: [(range: NSRange, pivot: Int?)]) {
        var out: [(range: NSRange, pivot: Int?)] = []
        for s in all.sorted(by: { ($0.range.location, -$0.range.length) < ($1.range.location, -$1.range.length) }) {
            if let l = out.last, s.range.location < l.range.upperBound {
                let r = l.range.union(s.range)
                out[out.count - 1] = (r, l.pivot == l.range.upperBound ? r.upperBound : r.location)
            } else {
                out.append(s)
            }
        }
        selectionManager.setSelections(out)
        if let r = out.last?.range, let a = layoutManager.rectForOffset(r.location),
            let b = layoutManager.rectForOffset(r.upperBound), b.maxY - a.minY < visibleRect.height
        {
            scrollToVisible(.init(x: visibleRect.minX, y: a.minY, width: 1, height: b.maxY - a.minY))
        }
        scrollSelectionToVisible()
    }
    private func isInFold(_ offset: Int) -> Bool {
        layoutManager.attachments.getAttachmentsOverlapping(.init(location: offset, length: 1)).contains {
            $0.attachment is FoldMark && $0.range.location < offset && offset < $0.range.upperBound
        }
    }
    @objc func addCursorAbove(_ sender: Any?) { addCursor(-1) }
    @objc func addCursorBelow(_ sender: Any?) { addCursor(1) }
    private func addCursor(_ d: CGFloat) {
        let all = selectionManager.textSelections
        guard let from = d < 0 ? all.first : all.last, let r = layoutManager.rectForOffset(from.head) else { return }
        let y = layoutManager.skippingSpace(d < 0 ? r.minY - 2 : r.maxY + 2, up: d < 0)
        guard y >= 0, y < layoutManager.estimatedHeight() else { return }
        guard let o = layoutManager.textOffsetAtPoint(.init(x: r.minX, y: y)) else { return }
        selectionManager.setSelections(all.map { ($0.range, $0.pivot) } + [(.init(location: o, length: 0), nil)])
        scrollToRange(.init(location: o, length: 0), center: false)
    }
    override func cancelOperation(_ sender: Any?) {
        if editor?.changes.closeAll() ?? false { return }
        if selectionManager.textSelections.count > 1 || !(ranges.first?.isEmpty ?? true) {
            let s = selectionManager.textSelections[0]
            selectionManager.setSelectedRange(.init(location: s.head, length: 0))
        } else {
            nextResponder?.tryToPerform(#selector(cancelOperation(_:)), with: sender)
        }
    }
    /// ⌘← goes to the start of the row in a wrapped line, then to the line's first character, then to the very start.
    override func moveToLeftEndOfLine(_ sender: Any?) { home(extend: false) }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) { home(extend: true) }
    override func moveToBeginningOfLine(_ sender: Any?) { home(extend: false) }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { home(extend: true) }
    private func home(extend: Bool) {
        selectionManager.setSelections(
            selectionManager.textSelections.map { s in
                let r = doc.lines.content(doc.lines.line(at: s.head), in: ns)
                let first = r.location + ns.substring(with: r).prefix { $0 == " " || $0 == "\t" }.utf16.count
                let row = layoutManager.rowRange(at: s.head)?.location ?? 0
                let to = row > first && row < s.head ? row : s.head == first ? r.location : first
                return moved(s, to: to, extend: extend)
            })
        scrollSelectionToVisible()
    }
    /// ⌘→ goes to the end of the row in a wrapped line, then to the end of the line.
    override func moveToRightEndOfLine(_ sender: Any?) { end(extend: false) }
    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) { end(extend: true) }
    private func end(extend: Bool) {
        selectionManager.setSelections(
            selectionManager.textSelections.map { s in
                let from = extend ? s.head : s.range.upperBound
                let stop = doc.lines.content(doc.lines.line(at: from), in: ns).upperBound
                var to = stop
                // The place after a row's last character is the start of the next row, so this is before it: a space.
                if let row = layoutManager.rowRange(at: from), row.length > 0, row.upperBound < stop {
                    let last = ns.rangeOfComposedCharacterSequence(at: row.upperBound - 1).location
                    if last > from { to = last }
                }
                return moved(s, to: to, extend: extend)
            })
        scrollSelectionToVisible()
    }
    private func moved(
        _ s: TextSelectionManager.TextSelection, to: Int, extend: Bool
    ) -> (range: NSRange, pivot: Int?) {
        guard extend else { return (.init(location: to, length: 0), nil) }
        let p = s.pivot ?? s.range.location
        return (.init(location: min(p, to), length: abs(p - to)), p)
    }
    @objc func selectLines(_ sender: Any?) {
        selectionManager.setSelections(
            selectedLines().map { b in
                let r = doc.lines.full(b.lowerBound).union(doc.lines.full(min(b.upperBound, doc.lines.count - 1)))
                return (r, r.location)
            })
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
    @objc func foldHere(_ sender: Any?) {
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
        let l = doc.lines.line(at: ranges.last?.location ?? 0)
        if isFolded(l) { toggleFold(line: l) }
    }
    @objc func foldAll(_ sender: Any?) {
        guard let all = doc.tree?.folds(in: .init(location: 0, length: ns.length), ns, doc.lines) else { return }
        var end = -1
        for (a, b) in all.sorted(by: { $0.key < $1.key }) where a > end {
            if !isFolded(a) { toggleFold(line: a) }
            end = b
        }
    }
    @objc func unfoldAll(_ sender: Any?) {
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

    // MARK: Pointer
    private var link: NSRange? {
        didSet {
            if link != oldValue {
                needsDisplay = true
                (link == nil ? NSCursor.iBeam : .pointingHand).set()
            }
        }
    }
    private var watching: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let watching { removeTrackingArea(watching) }
        let t = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self
        )
        addTrackingArea(t)
        watching = t
    }
    override func mouseMoved(with e: NSEvent) {
        super.mouseMoved(with: e)
        let p = convert(e.locationInWindow, from: nil)
        follow(p, e.modifierFlags)
        editor?.changes.pointer = p
        if link == nil { editor?.assist.pointer(at: p) }
    }
    override func mouseExited(with e: NSEvent) {
        super.mouseExited(with: e)
        link = nil
        editor?.assist.pointerLeft()
        editor?.changes.pointer = nil
    }
    override func flagsChanged(with e: NSEvent) {
        super.flagsChanged(with: e)
        if let w = window { follow(convert(w.mouseLocationOutsideOfEventStream, from: nil), e.modifierFlags) }
    }
    /// While ⌘ is held, names under the pointer look like the links they are.
    private func follow(_ p: NSPoint, _ f: NSEvent.ModifierFlags) {
        guard f.intersection([.command, .shift, .option, .control]) == .command,
            (window?.delegate as? ProjectWindow)?.intelligence?.servers.isEmpty == false, visibleRect.contains(p),
            let o = layoutManager.textOffsetAtPoint(p), let r = wordRange(at: o),
            layoutManager.rectsFor(range: r).contains(where: { $0.contains(p) })
        else {
            link = nil
            return
        }
        link = r
    }
    override func mouseDown(with e: NSEvent) {
        if e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, e.clickCount == 1,
            let o = layoutManager.textOffsetAtPoint(convert(e.locationInWindow, from: nil))
        {
            if let l = editor?.live.drawnLink(at: convert(e.locationInWindow, from: nil)) {
                link = nil
                (window?.delegate as? ProjectWindow)?.open(link: l, from: doc)
                return
            }
            window?.makeFirstResponder(self)
            selectionManager.setSelectedRange(.init(location: o, length: 0))
            link = nil
            if let n = editor?.live.note(at: o) {
                editor?.reveal(.init(location: n, length: 0))
                return
            }
            if let l = editor?.live.link(at: o) {
                if l.to.hasPrefix("#"), let h = editor?.live.heading(l.to) {
                    editor?.reveal(.init(location: h, length: 0))
                    return
                }
                (window?.delegate as? ProjectWindow)?.open(link: l.to, from: doc)
                return
            }
            editor?.assist.definition(at: o)
            return
        }
        editor?.assist.dismissCompletion()
        if e.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
            editor?.live.click(at: convert(e.locationInWindow, from: nil)) ?? false
        {
            window?.makeFirstResponder(self)
            return
        }
        if e.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty, e.clickCount == 1,
            let o = editor?.live.cell(at: convert(e.locationInWindow, from: nil))
        {
            window?.makeFirstResponder(self)
            selectionManager.setSelectedRange(.init(location: o, length: 0))
            return
        }
        super.mouseDown(with: e)
    }

    // MARK: Drawing behind the text
    static func hintText(_ s: String) -> NSAttributedString {
        .init(
            string: s,
            attributes: [
                .font: NSFont.systemFont(ofSize: Settings.fontSize - 2), .foregroundColor: NSColor.tertiaryLabelColor,
            ])
    }
    /// Names of parameters belong to what follows, so the cursor goes after them. Types belong to what comes before.
    static func leads(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).hasSuffix(":") }
    private func drawHints(_ v: NSRange) {
        guard Settings.inlayHints else { return }
        textStorage.enumerateAttribute(.hint, in: v) { s, r, _ in
            guard let s = s as? String, let q = layoutManager.rectForOffset(r.location) else { return }
            let t = Self.hintText(s)
            let z = t.size()
            t.draw(at: .init(x: Self.leads(s) ? q.maxX - z.width - 2 : q.maxX + 2, y: q.midY - z.height / 2))
        }
    }
    /// The bars of quotes, the background of code, and keys.
    private func drawDecor(_ v: NSRange, behind: Bool) {
        guard editor?.live.isOn ?? false else { return }
        let left = layoutManager.edgeInsets.left
        let right = max(left + 120, (enclosingScrollView?.contentSize.width ?? frame.width) - Metrics.liveMargin)
        var y = visibleRect.minY
        while y < visibleRect.maxY, let l = layoutManager.textLineForPosition(y), l.height > 0 {
            if l.range.length > 0, l.range.location < ns.length,
                let d = textStorage.attribute(.liveDecor, at: l.range.location, effectiveRange: nil) as? LiveDecor
            {
                // On whole pixels, so that no seam shows between lines.
                let a = (l.textY * 2).rounded() / 2
                let r = NSRect(x: left, y: a, width: right - left, height: ((l.textY + l.textHeight) * 2).rounded() / 2 - a)
                if behind { d.drawCode(r) } else { d.drawBars(r) }
            }
            // Below the text the last line is found again.
            let next = l.yPos + l.height + 0.01
            guard next > y else { break }
            y = next
        }
        textStorage.enumerateAttribute(.liveKey, in: v) { k, r, _ in
            guard k != nil else { return }
            for q in layoutManager.rectsFor(range: r) {
                let t =
                    layoutManager.textOffsetAtPoint(.init(x: q.minX + 1, y: q.midY)).flatMap(
                        layoutManager.textRectForOffset) ?? q
                let b = NSBezierPath(
                    roundedRect: .init(x: q.minX - 2.5, y: t.minY + 0.5, width: q.width + 5, height: t.height - 1),
                    xRadius: 4, yRadius: 4)
                if behind {
                    Theme.soft.setFill()
                    b.fill()
                } else {
                    Theme.quoteBar.setStroke()
                    b.stroke()
                }
            }
        }
    }
    /// Core Text leaves this out.
    private func drawStruck(_ v: NSRange) {
        guard doc.language?.id == "markdown" else { return }
        textStorage.enumerateAttribute(.strikethroughStyle, in: v) { s, r, _ in
            guard s != nil else { return }
            NSColor.secondaryLabelColor.setFill()
            for q in layoutManager.rectsFor(range: r) {
                let mid =
                    layoutManager.textOffsetAtPoint(.init(x: q.minX + 1, y: q.midY)).flatMap(
                        layoutManager.textRectForOffset)?.midY ?? q.midY
                NSRect(x: q.minX, y: mid.rounded(), width: q.width, height: 1).fill()
            }
        }
    }
    private func drawProblems(_ v: NSRange) {
        guard let all = editor?.problems(in: v) else { return }
        let tall = Settings.fontSize / 13
        // Errors last, so they stay on top.
        for (r, p) in all.sorted(by: { $0.value.severity > $1.value.severity }) where p.severity <= 3 {
            // An empty range still needs something to look at.
            var r = r
            if r.length == 0 {
                r =
                    r.location < ns.length && ns.character(at: r.location) != 10
                    ? .init(location: r.location, length: 1)
                    : r.location > 0 ? .init(location: r.location - 1, length: 1) : r
            }
            guard r.length > 0, let part = r.intersection(v), part.length > 0 else { continue }
            p.colour.setStroke()
            for q in layoutManager.rectsFor(range: part) where q.maxY > visibleRect.minY && q.minY < visibleRect.maxY {
                let b = NSBezierPath()
                let y = q.maxY - 2.5 * tall
                var x = q.minX
                var up = true
                b.move(to: .init(x: x, y: y))
                let end = max(q.maxX, q.minX + 4)
                while x < end {
                    let n = min(x + 2.5 * tall, end)
                    b.curve(
                        to: .init(x: n, y: y),
                        controlPoint1: .init(x: x + (n - x) / 3, y: y + (up ? -1.7 : 1.7) * tall),
                        controlPoint2: .init(x: x + 2 * (n - x) / 3, y: y + (up ? -1.7 : 1.7) * tall))
                    x = n
                    up.toggle()
                }
                b.lineWidth = 1.1 * tall
                b.stroke()
            }
        }
    }
    func updateMarks() {
        bracket = []
        if ranges.count > 1 { return }
        newest = nil
        guard let r = ranges.first, r.isEmpty, let tree = doc.tree else { return }
        for at in [r.location, r.location - 1] where at >= 0 && at < ns.length && "()[]{}".contains(character(at)) {
            if let p = tree.partner(of: at) {
                bracket = [.init(location: at, length: 1), .init(location: p, length: 1)]
                return
            }
        }
    }
    /// Other uses of the word under the cursor, or of the selection.
    private func occurrences(in visible: NSRange) -> [NSRange] {
        guard ranges.count == 1, let s = ranges.first, editor?.excerpts == nil,
            let w = s.isEmpty ? wordRange(at: s.location) : s, w.length > 1, w.length < 200
        else { return [] }
        let word = ns.substring(with: w)
        guard !word.contains("\n"), !word.allSatisfy(\.isWhitespace),
            s.isEmpty ? !(word.first?.isNumber ?? true) : wordRange(at: w.location) == w
        else { return [] }
        if s.isEmpty {
            let c = textStorage.attribute(.foregroundColor, at: w.location, effectiveRange: nil) as? NSColor
            if c === Theme.keyword || c === Theme.preprocessor || doc.tree?.isText(at: w.location + 1) ?? true {
                return []
            }
        }
        var at = visible.location
        var out: [NSRange] = []
        while at < visible.upperBound {
            let r = ns.range(of: word, options: .literal, range: .init(location: at, length: visible.upperBound - at))
            if r.location == NSNotFound { break }
            if wordRange(at: r.location) == r, r != s { out.append(r) }
            at = r.upperBound
        }
        return out.count > 1 || !s.isEmpty ? out : []
    }
    override func draw(_ dirty: NSRect) {
        guard editor != nil, let visible = visibleTextRange else {
            super.draw(dirty)
            return
        }
        drawDecor(visible, behind: true)
        super.draw(dirty)
        drawDecor(visible, behind: false)
        editor?.excerpts?.drawHeaders(in: self)
        editor?.changes.draw()
        drawGuides()
        func fill(_ r: NSRange, _ c: NSColor) {
            c.setFill()
            for q in layoutManager.rectsFor(range: r) {
                NSBezierPath(roundedRect: q.insetBy(dx: 0, dy: 1), xRadius: 3, yRadius: 3).fill()
            }
        }
        // A server knows which uses are really the same name. Until it answers, nothing is claimed.
        for r in editor?.assist.uses
            ?? (ranges.first?.isEmpty ?? false && editor?.assist.hasUses ?? false ? [] : occurrences(in: visible))
        where r.intersection(visible) != nil { fill(r, Theme.occurrence) }
        if !matches.isEmpty {
            var lo = 0
            var hi = matches.count
            while lo < hi {
                let m = (lo + hi) / 2
                if matches[m].upperBound <= visible.location { lo = m + 1 } else { hi = m }
            }
            let selected = Set(ranges)
            while lo < matches.count, matches[lo].location < visible.upperBound {
                if !selected.contains(matches[lo]) { fill(matches[lo], Theme.match) }
                lo += 1
            }
        }
        for r in bracket where r.upperBound <= ns.length {
            fill(r, Theme.occurrence.blended(withFraction: 0.4, of: .systemGray) ?? Theme.occurrence)
        }
        drawSpaces(visible)
        drawHints(visible)
        drawProblems(visible)
        drawStruck(visible)
        if let link, link.upperBound <= ns.length {
            NSColor.linkColor.setFill()
            for q in layoutManager.rectsFor(range: link) {
                NSRect(x: q.minX, y: q.maxY - 3, width: q.width, height: 1).fill()
            }
        }
    }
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
    private var charWidth: CGFloat { (" " as NSString).size(withAttributes: [.font: font]).width }
    private func drawGuides() {
        guard !(doc.language?.prose ?? true), editor?.excerpts == nil else { return }
        let w = doc.indentation.width
        let cw = charWidth
        let count = doc.lines.count
        /// Columns of leading space, or nil for a blank line.
        func depth(_ l: Int) -> Int? {
            let r = doc.lines.content(l, in: ns)
            var n = 0
            for i in r.location..<r.upperBound {
                switch ns.character(at: i) {
                case 32: n += 1
                case 9: n += w - n % w
                default: return n
                }
            }
            return nil
        }
        Theme.guide.setFill()
        for line in layoutManager.linesStartingAt(visibleRect.minY, until: visibleRect.maxY) {
            let l = doc.lines.line(at: line.range.location)
            var d = depth(l) ?? -1
            if d < 0 {  // blank lines continue the guides around them
                var a = l - 1
                var b = l + 1
                while a >= max(0, l - 60), depth(a) == nil { a -= 1 }
                while b < min(count, l + 60), depth(b) == nil { b += 1 }
                d = min(a >= 0 ? depth(a) ?? 0 : 0, b < count ? depth(b) ?? 0 : 0)
            }
            var x = 0
            while x < d {
                if x > 0 || d > 0 { NSRect(x: CGFloat(x) * cw, y: line.textY, width: 1, height: line.textHeight).fill() }
                x += w
            }
        }
    }
    /// Spaces and tabs show only while selected.
    private func drawSpaces(_ visible: NSRange) {
        NSColor.tertiaryLabelColor.set()
        for s in ranges where !s.isEmpty {
            guard let r = s.intersection(visible), r.length < 20000 else { continue }
            for i in r.location..<r.upperBound {
                let c = ns.character(at: i)
                guard c == 32 || c == 9, let q = layoutManager.textRectForOffset(i) else { continue }
                if c == 32 {
                    NSBezierPath(ovalIn: .init(x: q.midX - 1, y: q.midY - 1, width: 2, height: 2)).fill()
                } else {
                    let p = NSBezierPath()
                    p.move(to: .init(x: q.minX + 3, y: q.midY))
                    p.line(to: .init(x: q.maxX - 3, y: q.midY))
                    p.line(to: .init(x: q.maxX - 6, y: q.midY - 2.5))
                    p.move(to: .init(x: q.maxX - 3, y: q.midY))
                    p.line(to: .init(x: q.maxX - 6, y: q.midY + 2.5))
                    p.lineWidth = 1
                    p.stroke()
                }
            }
        }
    }
}
