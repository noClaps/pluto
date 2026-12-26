import AppKit
import CodeEditTextView

extension CodeTextView {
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
    @objc func selectAllOccurrences(_ sender: Any?) {
        guard let first = ranges.last.flatMap({ $0.isEmpty ? wordRange(at: $0.location) : $0 }) else { return }
        let whole = ranges.last!.isEmpty || wholeWord
        let word = ns.substring(with: first)
        let out = ns.ranges(of: word).filter { !whole || wordRange(at: $0.location) == $0 }
        selectionManager.setSelections(out.map { ($0, $0.location) })
    }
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
}
