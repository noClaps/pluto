import AppKit
import CodeEditTextView

extension LiveMarkdown {
    func mark(at p: NSPoint) -> (mark: LiveMark, range: NSRange, at: NSPoint)? {
        guard isOn, let l = view.layoutManager.textLineForPosition(p.y) else { return nil }
        for a in view.layoutManager.attachments.getAttachmentsStartingIn(l.range) {
            guard let m = a.attachment as? LiveMark, m.width > 0,
                let q = view.layoutManager.rectForOffset(a.range.location), p.x >= q.minX - 2, p.x <= q.minX + m.width
            else { continue }
            if m is LiveHTML || p.y >= q.minY && p.y <= q.maxY {
                return (m, a.range, .init(x: p.x - q.minX, y: p.y - l.textY))
            }
        }
        return nil
    }
    /// Ticks a box or folds details. False when neither is there.
    func click(at p: NSPoint) -> Bool {
        guard let m = mark(at: p) else { return false }
        if let b = m.mark as? LiveBullet, case .box(let on) = b.shape, b.isBox(at: m.at) {
            let i = doc.text.range(of: "[", options: [], range: m.range).location
            guard i != NSNotFound, view.isEditable else { return false }
            view.apply(
                [(.init(location: i + 1, length: 1), on ? " " : "x")],
                selections: view.selectionManager.textSelections.map { ($0.range, $0.pivot) })
            return true
        }
        if let h = m.mark as? LiveHTML, let s = h.summary(at: m.at) {
            let at = m.range.location + s
            if closed.remove(at) == nil { closed.insert(at) }
            let text = doc.text
            let all = folded(text) + bodiesOpen(m.range, text)
            // The cursor would be lost inside.
            if closed.contains(at), let f = all.first(where: { $0.head == m.range }),
                cursors.contains(where: { $0.location > f.body.location && $0.location < f.body.upperBound })
            {
                view.selectionManager.setSelectedRange(.init(location: f.body.upperBound, length: 0))
            }
            update(all.reduce(m.range) { $1.head == m.range ? $0.union($1.body) : $0 })
            return true
        }
        return false
    }
    /// Where details that were just opened reach to.
    private func bodiesOpen(_ head: NSRange, _ text: NSString) -> [(head: NSRange, body: NSRange)] {
        view.layoutManager.attachments.getAttachmentsStartingIn(
            .init(location: head.upperBound, length: min(1, text.length - head.upperBound))
        ).filter { ($0.attachment as? LiveMark)?.key == "folded" }.map { (head, $0.range) }
    }
    /// Shows what is folded around a place, before the cursor goes there.
    func unfold(_ o: Int) {
        guard let f = folded(doc.text).first(where: { $0.body.location < o && o < $0.body.upperBound }) else { return }
        read(f.head, doc.text)?.open.forEach { closed.remove(f.head.location + $0) }
        update(f.head.union(f.body))
    }
    /// The other end of the footnote at a place: its text, or where it is mentioned.
    func note(at o: Int) -> Int? {
        guard isWanted, let t = doc.tree else { return nil }
        let notes = t.notes(doc.text, exact: true)
        guard !notes.texts.isEmpty else { return nil }
        for i in t.live(in: doc.lines.full(doc.lines.line(at: min(o, doc.storage.length))), doc.text, doc.lines).items {
            if case .note(let l, let isText) = i.kind, o >= i.range.location, o < i.range.upperBound {
                return isText ? notes.mentions[l] : notes.texts[l]
            }
        }
        return nil
    }

    /// Where a link like `#some-title` goes, with headings named as on GitHub, or one like `#^some-name`.
    func target(_ link: String) -> Int? {
        guard link.hasPrefix("#"), let t = doc.tree else { return nil }
        let name = String(link.dropFirst()).removingPercentEncoding?.lowercased() ?? ""
        if name.hasPrefix("^") { return t.block(named: String(name.dropFirst()), doc.text) }
        var seen: [String: Int] = [:]
        for s in t.symbols(in: doc.text) {
            var n = s.name.lowercased().replacing(#/\]\([^)]*\)/#, with: "")
            n.removeAll { !($0.isLetter || $0.isNumber || " -_".contains($0)) }
            n = n.replacing(" ", with: "-")
            let k = seen[n, default: 0]
            seen[n] = k + 1
            if (k == 0 ? n : "\(n)-\(k)") == name { return s.nameRange.location }
        }
        return nil
    }
}
