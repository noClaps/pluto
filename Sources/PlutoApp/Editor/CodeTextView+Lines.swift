import AppKit
import CodeEditTextView

extension CodeTextView {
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
            let r = doc.lines.content(b, in: ns)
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
                let r = doc.lines.content(b, in: ns)
                return (.init(location: r.location, length: 0), ns.substring(with: r) + newline)
            },
            selections: { () -> [(range: NSRange, pivot: Int?)] in
                var out: [(range: NSRange, pivot: Int?)] = []
                var blocks = selectedLines()[...]
                var delta = 0
                for s in selectionManager.textSelections {
                    let l = doc.lines.line(at: s.range.location)
                    while let b = blocks.first, b.lowerBound <= l {
                        delta += doc.lines.content(b, in: ns).length + newline.utf16.count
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
            let mine = doc.lines.content(b, in: ns)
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
}
