import AppKit
import CodeEditTextView

/// Portions of many files edited in one place. Its buffer mirrors the files' own documents in both directions.
final class Excerpts: DocumentObserver {
    struct Part {
        let source: Document
        var range: NSRange, buffer: NSRange, header: NSRange, matches: [NSRange]
        /// How long the file's name in the header is. A gap within a file has none.
        let name: Int
    }
    let document: Document, root: URL?
    private(set) var parts: [Part] = []
    /// Files of which only the name is shown.
    private(set) var collapsed: Set<URL> = []
    private var touched: Set<ObjectIdentifier> = [], observed: [ObjectIdentifier: Document] = [:], busy = false
    /// Text for an excerpt's header line, given what it was made for.
    var note: ((Document, [NSRange]) -> String?)?
    init(name: String, root r: URL?) {
        document = Document(name: name)
        root = r
    }

    private typealias Group = (lines: ClosedRange<Int>, hits: [NSRange])
    /// Adds lines to a file's groups, joined to the last one if they touch it.
    private static func add(_ l: ClosedRange<Int>, _ hits: [NSRange], to groups: inout [Group]) {
        if let g = groups.last, l.lowerBound <= g.lines.upperBound + 1 {
            groups[groups.count - 1] = (g.lines.lowerBound...max(g.lines.upperBound, l.upperBound), g.hits + hits)
        } else {
            groups.append((l, hits))
        }
    }
    /// Shows these lines of each file and two on either side. Lines count from 0.
    func set(_ files: [(Document, [Core.Match])]) {
        build(
            files.map { d, matches in
                var groups: [Group] = []
                let last = d.lines.count - 1
                for m in matches where m.line <= last {
                    let l = max(0, m.line - 2)...min(last, (m.endLine ?? m.line) + 2)
                    Self.add(l, [m.range(d.lines)], to: &groups)
                }
                return (d, groups)
            })
    }
    private func build(_ files: [(Document, [Group])]) {
        observed.values.forEach { $0.unobserve(self) }
        observed = [:]
        parts = []
        let out = NSMutableString()
        for (d, groups) in files where !groups.isEmpty {
            let text = d.text
            d.observe(self)
            observed[ObjectIdentifier(d)] = d
            for (i, g) in groups.enumerated() {
                let header = NSRange(location: out.length, length: 0)
                let name = i == 0 ? title(d) : ""
                out.append(
                    (i == 0 ? name : "⋯") + (note?(d, g.1).map { $0.isEmpty ? "" : "   " + $0 } ?? "") + "\n")
                let range = d.lines.content(g.0, in: text)
                let at = out.length
                out.append(text.substring(with: range))
                out.append("\n")
                parts.append(
                    .init(
                        source: d, range: range, buffer: .init(location: at, length: range.length),
                        header: .init(location: header.location, length: at - header.location),
                        matches: g.1.map { .init(location: $0.location - range.location + at, length: $0.length) },
                        name: name.utf16.count))
            }
        }
        busy = true
        document.replace(.init(location: 0, length: document.storage.length), with: out as String, from: nil)
        document.finish()
        busy = false
        document.undo.clearStack()
        refold()
    }

    // MARK: Collapsing
    func isCollapsed(_ line: Int) -> Bool {
        header(line).flatMap { parts[$0].source.url }.map(collapsed.contains) ?? false
    }
    /// Collapses or opens the file that this position is in, or all of them.
    func collapse(_ on: Bool, at offset: Int? = nil) {
        let urls = offset.map { [source(of: $0)?.0.url] } ?? sources.map(\.url)
        if on { collapsed.formUnion(urls.compactMap(\.self)) } else { collapsed.subtract(urls.compactMap(\.self)) }
        refold()
    }
    /// What is hidden: from the end of a collapsed file's name to the end of its last part.
    var folds: [NSRange] {
        var out: [NSRange] = []
        for (i, p) in parts.enumerated() where p.source.url.map(collapsed.contains) ?? false {
            if p.name > 0 {
                out.append(.init(location: p.header.upperBound - 1, length: p.buffer.upperBound - p.header.upperBound + 1))
            } else if i > 0, parts[i - 1].source === p.source, let l = out.last {
                out[out.count - 1].length = p.buffer.upperBound - l.location
            }
        }
        return out
    }
    /// An edit opens the fold that it is in, so they are put back.
    private func refold() { document.editors.forEach { $0.textView.foldExcerpts() } }

    /// The part whose header is on this line.
    private func header(_ line: Int) -> Int? {
        let o = document.lines.start(line)
        let i = parts.firstSorted { $0.header.upperBound > o }
        return i < parts.count && parts[i].header.contains(o) ? i : nil
    }
    /// The file's name on this line, if it is there.
    func name(on line: Int) -> NSRange? {
        header(line).flatMap {
            parts[$0].name > 0 ? .init(location: parts[$0].header.location, length: parts[$0].name) : nil
        }
    }
    /// Which way more of the file can be shown from this line: both in a gap, up from a file's first line and down from
    /// its last.
    func more(_ line: Int) -> (up: Bool, down: Bool) {
        if let i = header(line) { return parts[i].name > 0 ? (false, false) : (true, true) }
        guard let i = part(.init(location: document.lines.start(line), length: 0)) else { return (false, false) }
        let p = parts[i], l = p.source.lines
        return (
            (i == 0 || parts[i - 1].source !== p.source) && document.lines.line(at: p.buffer.location) == line
                && l.line(at: p.range.location) > 0,
            (i == parts.count - 1 || parts[i + 1].source !== p.source)
                && document.lines.line(at: p.buffer.upperBound) == line
                && l.line(at: p.range.upperBound) < l.count - 1
        )
    }
    /// Shows ten more lines each way that there are more from this line. Undo in this buffer starts afresh, because its
    /// positions change.
    func expand(_ line: Int) -> Bool {
        let m = more(line)
        guard m.up || m.down else { return false }
        if let i = header(line) {
            expand(above: i, below: i > 0 && parts[i - 1].source === parts[i].source ? i - 1 : nil)
        } else {
            let i = part(.init(location: document.lines.start(line), length: 0))
            expand(above: m.up ? i : nil, below: m.down ? i : nil)
        }
        return true
    }
    private func expand(above: Int?, below: Int?) {
        var files: [(Document, [Group])] = []
        for (i, p) in parts.enumerated() {
            let d = p.source
            let last = d.lines.count - 1
            let a = d.lines.line(at: p.range.location) - (i == above ? 10 : 0)
            let b = d.lines.line(at: p.range.upperBound) + (i == below ? 10 : 0)
            let l = max(0, a)...min(last, b)
            let hits = p.matches.map {
                NSRange(location: $0.location - p.buffer.location + p.range.location, length: $0.length)
            }
            if files.last?.0 !== d { files.append((d, [])) }
            Self.add(l, hits, to: &files[files.count - 1].1)
        }
        build(files)
    }
    private func title(_ d: Document) -> String {
        guard let u = d.url else { return d.name }
        return root.map { u.path(relativeTo: $0) } ?? u.path
    }

    /// The part whose text contains all of `r`.
    private func part(_ r: NSRange) -> Int? {
        let i = parts.firstSorted { $0.buffer.location > r.location } - 1
        return i >= 0 && r.upperBound <= parts[i].buffer.upperBound ? i : nil
    }
    func mayEdit(_ r: NSRange) -> Bool { busy || part(r) != nil }
    func isHeader(_ line: Int) -> Bool {
        let o = document.lines.start(line)
        return part(.init(location: o, length: 0)) == nil && o < document.storage.length
    }
    func sourceLine(_ line: Int) -> Int? {
        let o = document.lines.start(line)
        guard let i = part(.init(location: o, length: 0)) else { return nil }
        return parts[i].source.lines.line(at: parts[i].range.location + o - parts[i].buffer.location)
    }
    /// The file and position behind a position in the buffer.
    func source(of offset: Int) -> (Document, Int)? {
        if let i = part(.init(location: offset, length: 0)) {
            return (parts[i].source, parts[i].range.location + offset - parts[i].buffer.location)
        }
        return parts.first { $0.header.contains(offset) }.map { ($0.source, $0.range.location) }
    }
    /// Where a range of a file is shown, if one excerpt holds all of it.
    func buffer(of d: Document, _ r: NSRange) -> NSRange? {
        parts.first { $0.source === d && $0.range.location <= r.location && r.upperBound <= $0.range.upperBound }.map {
            .init(location: r.location - $0.range.location + $0.buffer.location, length: r.length)
        }
    }
    /// Where the cursor goes for a position in a file: beside its name when it is collapsed.
    func cursor(for d: Document, _ offset: Int) -> NSRange? {
        guard let r = buffer(of: d, .init(location: offset, length: 0)) else { return nil }
        return folds.first { $0.location < r.location && r.location <= $0.upperBound }.map {
            .init(location: $0.location, length: 0)
        } ?? r
    }
    func problems(in range: NSRange) -> [(range: NSRange, value: Problem)] {
        parts.filter { $0.buffer.location < range.upperBound && $0.buffer.upperBound > range.location }.flatMap { p in
            p.source.problems.list().compactMap { m in
                m.range.location >= p.range.location && m.range.upperBound <= p.range.upperBound
                    ? (
                        .init(
                            location: m.range.location - p.range.location + p.buffer.location, length: m.range.length),
                        m.value
                    ) : nil
            }
        }
    }
    var allMatches: [NSRange] { parts.flatMap(\.matches) }

    private func shift(after i: Int, by d: Int) {
        for j in parts.indices.dropFirst(i + 1) {
            parts[j].buffer.location += d
            parts[j].header.location += d
            for k in parts[j].matches.indices { parts[j].matches[k].location += d }
        }
    }
    // The buffer changed: change the file.
    func bufferReplaced(_ r: NSRange, with s: NSString) {
        guard !busy, let i = part(r) else { return }
        let d = s.length - r.length
        let p = parts[i]
        let at = NSRange(location: p.range.location + r.location - p.buffer.location, length: r.length)
        parts[i].range.length += d
        parts[i].buffer.length += d
        parts[i].matches.follow(r, by: d)
        shift(after: i, by: d)
        for j in parts.indices where j != i && parts[j].source === p.source && parts[j].range.location > at.location {
            parts[j].range.location += d
        }
        p.source.replace(at, with: s as String, from: self)
        touched.insert(ObjectIdentifier(p.source))
    }
    func finishSources() {
        let t = touched
        touched = []
        for id in t { observed[id]?.finish() }
        refold()
    }
    // A file changed elsewhere: change the buffer.
    func document(_ d: Document, replaced r: NSRange, with s: NSString, from source: AnyObject?) {
        guard source !== self else { return }
        let delta = s.length - r.length
        for i in parts.indices.reversed() where parts[i].source === d {
            let p = parts[i]
            if r.location >= p.range.location, r.upperBound <= p.range.upperBound {
                let at = NSRange(location: p.buffer.location + r.location - p.range.location, length: r.length)
                busy = true
                document.replace(at, with: s as String, from: nil)
                busy = false
                parts[i].range.length += delta
                parts[i].buffer.length += delta
                parts[i].matches.follow(at, by: delta)
                shift(after: i, by: delta)
            } else if r.location < p.range.upperBound, r.upperBound > p.range.location {  // straddles an edge: this part can no longer be trusted
                let gone = NSRange(location: p.header.location, length: p.header.length + p.buffer.length + 1)
                busy = true
                document.replace(gone, with: "", from: nil)
                busy = false
                shift(after: i, by: -gone.length)
                parts.remove(at: i)
                document.undo.clearStack()
            } else if r.upperBound <= p.range.location {
                parts[i].range.location += delta
            }
        }
    }
    func documentDidFinishEdit(_ d: Document) {
        guard touched.isEmpty else { return }
        document.finish()
        refold()
    }
    func documentStateDidChange(_ d: Document) { document.editors.first?.edited() }
    func documentMarksDidChange(_ d: Document) {
        document.editors.forEach {
            $0.recolour()
            $0.textView.needsDisplay = true
        }
    }
    var isDirty: Bool { observed.values.contains(where: \.isDirty) }
    /// Files that changed on disk meanwhile are left unsaved.
    func save() throws { for d in observed.values { try d.autosave() } }
    var sources: [Document] { Array(observed.values) }

    func colours(in range: NSRange) -> [(NSRange, NSColor)] {
        var out: [(NSRange, NSColor)] = []
        for p in parts {
            if p.header.location >= range.upperBound { break }
            if let h = p.header.intersection(range), h.length > 0 { out.append((h, .labelColor)) }
            guard let b = p.buffer.intersection(range), b.length > 0 else { continue }
            let shift = p.buffer.location - p.range.location
            out += (p.source.colours(in: .init(location: b.location - shift, length: b.length)) ?? []).map {
                (.init(location: $0.location + shift, length: $0.length), $1)
            }
        }
        return out
    }
    func drawHeaders(in view: CodeTextView) {
        guard let v = view.visibleTextRange else { return }
        Theme.guide.setFill()
        for p in parts where p.header.location < v.upperBound && p.header.upperBound > v.location {
            if p.name == 0, p.source.url.map(collapsed.contains) ?? false { continue }
            if let r = view.layoutManager.rectForOffset(p.header.location) {
                NSRect(x: 0, y: r.minY, width: view.bounds.width, height: r.height).fill()
            }
        }
    }
}
extension Document { convenience init(name: String) { self.init(untitled: "", name: name) } }
extension URL {
    /// The path below `root`, or the whole path when it is elsewhere.
    func path(relativeTo root: URL) -> String {
        let r = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return path.hasPrefix(r) ? String(path.dropFirst(r.count)) : path
    }
}
