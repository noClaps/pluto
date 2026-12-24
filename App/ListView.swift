import AppKit

/// Editable excerpts around a list of places: definitions, references, or everything wrong in the project.
final class ListView: FillView {
    let excerpts: Excerpts, editor: EditorView, title: String, isProblems: Bool
    var changed: () -> Void = {}
    private unowned let owner: ProjectWindow
    private let status = label("", size: 12)
    init(_ w: ProjectWindow, places: [Location]? = nil, title t: String) {
        owner = w
        title = t
        isProblems = places == nil
        excerpts = Excerpts(name: t, root: w.root)
        editor = EditorView(excerpts.document, excerpts: excerpts)
        super.init(Theme.background)
        translatesAutoresizingMaskIntoConstraints = true
        let top = FillView(Theme.background)
        top.bottomLine = true
        status.translatesAutoresizingMaskIntoConstraints = false
        top.addSubview(status)
        for v in [top, editor] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor),
                v.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor), top.heightAnchor.constraint(equalToConstant: 30),
            status.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: 14),
            status.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            editor.topAnchor.constraint(equalTo: top.bottomAnchor),
            editor.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        excerpts.context = w.intelligence
        if let places {
            fill(Dictionary(grouping: places, by: \.url).mapValues { $0.map { ($0.start, $0.end) } })
            let n = excerpts.parts.reduce(0) { $0 + $1.matches.count }
            let f = excerpts.sources.count
            status.stringValue = "\(t): \(n) in \(f) file\(f == 1 ? "" : "s")"
            editor.textView.matches = excerpts.allMatches
        } else {
            excerpts.note = { d, hits in
                var seen: Set<String> = []
                var m = d.problems
                return m.list().filter { p in p.value.severity <= 2 && hits.contains { $0.location == p.range.location }
                }.compactMap { p in
                    let s = p.value.message.split(separator: "\n").first.map(String.init) ?? ""
                    return seen.insert(s).inserted ? s : nil
                }.joined(separator: "  ·  ")
            }
            refresh()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func fill(_ files: [URL: [(Place, Place)]]) {
        excerpts.set(
            files.sorted { $0.key.path.localizedStandardCompare($1.key.path) == .orderedAscending }.compactMap {
                u, all in
                guard let d = try? Document.at(u) else { return nil }
                owner.intelligence?.attach(d)
                return (
                    d,
                    all.sorted { $0.0 < $1.0 }.map { a, b in
                        .init(line: a.line, start: a.column, end: b.column, endLine: b.line == a.line ? nil : b.line)
                    }
                )
            })
    }
    private var shown: [URL: [Place]]?
    /// Rebuilds the problems list, unless it is being edited right now.
    func refresh() {
        guard isProblems, let i = owner.intelligence else { return }
        let c = i.counts
        let all = i.problems.mapValues { $0.map(\.start) }
        status.stringValue =
            c.errors + c.warnings == 0
            ? "No problems"
            : [(c.errors, "error"), (c.warnings, "warning")].filter { $0.0 > 0 }.map {
                "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")"
            }.joined(separator: ", ")
        guard all != shown, !excerpts.isDirty else { return }
        shown = all
        let at = editor.document.storage.length > 0 ? excerpts.source(of: editor.cursor) : nil
        let scroll = editor.scroll.contentView.bounds.origin
        fill(i.problems.mapValues { $0.map { ($0.start, $0.end) } })
        if let (d, o) = at, let r = excerpts.buffer(of: d, .init(location: o, length: 0)) {
            editor.textView.selectionManager.setSelectedRange(r)
            editor.layoutSubtreeIfNeeded()
            editor.textView.scroll(scroll)
        } else {
            editor.textView.scroll(.init(x: 0, y: -Metrics.textTop))
            if let m = excerpts.allMatches.first {
                editor.textView.selectionManager.setSelectedRange(.init(location: m.location, length: 0))
            }
        }
        editor.recolour()
        changed()
    }
    func shutDown() { changed = {} }
}
