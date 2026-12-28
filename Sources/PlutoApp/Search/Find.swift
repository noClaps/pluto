import AppKit
import CodeEditTextView

/// A small on/off button such as "Match Case".
func toggle(_ title: String, _ tip: String, _ target: AnyObject, _ action: Selector) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    b.setButtonType(.pushOnPushOff)
    b.bezelStyle = .accessoryBarAction
    b.showsBorderOnlyWhileMouseInside = true
    b.controlSize = .small
    b.font = .systemFont(ofSize: 11, weight: .medium)
    b.toolTip = tip
    b.setAccessibilityLabel(tip)
    b.refusesFirstResponder = true
    return b
}
/// Find and replace within the current tab, under the breadcrumbs.
final class FindBar: FillView, NSSearchFieldDelegate {
    private unowned let pane: PaneView
    private weak var editor: EditorView?
    private let field = NSSearchField(), with = NSTextField(), count = label("", size: 11), second: NSStackView
    private let controls = SearchControls()
    private var origin = 0, request = Core.Request(), note: String?, generation = 0, pending = false, closed = false,
        slow: TimeLimit?
    init(_ p: PaneView) {
        pane = p
        second = hstack([], spacing: 6)
        super.init(Theme.background)
        bottomLine = true
        for f in [field, with] as [NSTextField] {
            f.controlSize = .regular
            f.font = .systemFont(ofSize: 12)
            f.delegate = self
            f.preferWidth(300)
        }
        field.placeholderString = "Find"
        with.placeholderString = "Replace"
        with.bezelStyle = .roundedBezel
        let more = flatButton(
            "", "arrow.2.squarepath", tip: "Replace (⌥⌘F)", target: self, action: #selector(toggleReplace))
        let first = hstack(
            [
                field, controls.matchCase, controls.word, controls.modes,
                flatButton("", "chevron.up", tip: "Previous Match", target: self, action: #selector(previous)),
                flatButton("", "chevron.down", tip: "Next Match", target: self, action: #selector(next)), more, count,
            ], spacing: 4)
        for v in [
            with, flatButton("Replace", nil, target: self, action: #selector(replaceOne)),
            flatButton("Replace All", nil, target: self, action: #selector(replaceAll)),
        ] { second.addArrangedSubview(v) }
        second.isHidden = true
        let done = flatButton("", "xmark", tip: "Close", target: self, action: #selector(hide))
        done.translatesAutoresizingMaskIntoConstraints = false
        let rows = NSStackView(views: [first, controls.options, second])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 6
        fillRow(rows, bottom: 6, right: 40)
        addSubview(done)
        controls.changed = { [weak self] in self?.search(move: true) }
        NSLayoutConstraint.activate([
            done.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            done.centerYAnchor.constraint(equalTo: first.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    var isShown: Bool { superview != nil }
    func attach(_ e: EditorView?) {
        if isShown {
            clear()
            if e == nil || e?.excerpts != nil { pane.hide(bar: self) }
        }
        editor = e
        if isShown { search(move: false) }
    }
    /// Takes the highlights away. Project search keeps its own.
    private func clear() { editor?.textView.matches = editor?.excerpts?.allMatches ?? [] }
    func shutDown() {
        closed = true
        slow?.stop()
    }
    func show(replace: Bool) {
        guard let editor else { return }
        if let r = editor.textView.selectionManager.textSelections.last?.range {
            origin = r.location
            if r.length > 0, r.length < 200, case let s = editor.document.text.substring(with: r), !s.contains("\n") {
                field.stringValue = s
            }
        }
        second.isHidden = !replace
        pane.show(bar: self)
        window?.makeFirstResponder(field)
        field.selectText(nil)
        search(move: false)
    }
    @objc func hide() {
        guard isShown else { return }
        pane.hide(bar: self)
        clear()
        window?.makeFirstResponder(editor?.textView)
    }
    @objc private func toggleReplace() {
        second.isHidden.toggle()
        if !second.isHidden { window?.makeFirstResponder(with) }
    }
    func controlTextDidChange(_ n: Notification) { if n.object as? NSTextField === field { search(move: true) } }
    /// Edits settle before searching again, so typing stays fast in large files.
    func textChanged() {
        guard isShown, !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, !closed else { return }
            pending = false
            search(move: false)
        }
    }
    private func search(move: Bool) {
        guard isShown, let editor else { return }
        generation += 1
        slow?.stop()
        slow = nil
        request = controls.request(field.stringValue)
        note = nil
        field.textColor = .labelColor
        let d = editor.document
        let text = d.text
        guard request.isCode else {
            let e: NSRegularExpression?
            do { e = try request.expression() } catch {
                field.textColor = .systemRed
                e = nil
            }
            let s = text as String
            if let found = e.map({ $0.matches(in: s, TimeLimit()) }) ?? [] {
                show(found.map(\.range), move: move)
            } else if let e {
                search(e, in: String(text), move: move)
            }
            return
        }
        guard let l = d.language, !l.prose else {
            note = "Not available in \(editor.excerpts != nil ? "search results" : d.language?.name ?? "plain text")"
            show([], move: false)
            return
        }
        let g = generation
        let q = request
        func finish(_ r: (matches: [Core.Match], error: String?)) {
            if r.error != nil {
                field.textColor = .systemRed
                note = r.error
            }
            show(r.matches.map { $0.range(d.lines) }, move: move)
        }
        let copy = String(text)
        let version = d.version
        let done = DispatchSemaphore(value: 0)
        var found: (matches: [Core.Match], error: String?)?
        inDepth { [weak self] in
            let r = Core.search(text: copy, l, q)
            found = r
            done.signal()
            DispatchQueue.main.async { [weak self] in
                guard let self, !closed, g == generation, version == d.version, self.editor === editor else { return }
                // Not if it was in time below.
                if slow != nil {
                    slow = nil
                    finish(r)
                }
            }
        }
        // Nearly always it is done at once. Large or deeply nested code takes long enough to notice.
        if text.length < 200_000, done.wait(timeout: .now() + TimeLimit.atOnce) == .success, let found {
            finish(found)
        } else {
            slow = TimeLimit()
        }
    }
    /// Finds in the background what would hold up the app, and gives up after a while.
    private func search(_ e: NSRegularExpression, in copy: String, move: Bool) {
        guard let editor else { return }
        let limit = TimeLimit(Self.longest)
        let version = editor.document.version
        slow = limit
        count.stringValue = "Searching…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak editor] in
            let found = e.matches(in: copy, limit)?.map(\.range)
            DispatchQueue.main.async { [weak self] in
                guard let self, !closed, slow === limit, let editor, self.editor === editor,
                    version == editor.document.version
                else { return }
                slow = nil
                if found == nil { note = "This takes too long to find" }
                show(found ?? [], move: move)
            }
        }
    }
    /// How many seconds an expression may take.
    static var longest = 10.0
    private func show(_ found: [NSRange], move: Bool) {
        guard let editor else { return }
        editor.textView.matches = found.filter { $0.length > 0 && (editor.excerpts?.mayEdit($0) ?? true) }
        if move,
            let m = editor.textView.matches.first(where: { $0.location >= origin }) ?? editor.textView.matches.first
        {
            editor.reveal(m, focus: false)
        }
        showCount()
    }
    private func showCount() {
        guard let v = editor?.textView else { return }
        if field.stringValue.isEmpty {
            count.stringValue = ""
            return
        }
        if let note {
            count.stringValue = note
            return
        }
        let at = v.selectionManager.textSelections.last?.range
        let i = v.matches.firstIndex { $0 == at }
        count.stringValue =
            v.matches.isEmpty
            ? "No matches" : i.map { "\($0 + 1) of \(v.matches.count)" } ?? "\(v.matches.count) matches"
    }
    func step(_ d: Int) {
        guard let editor else { return }
        if !isShown {
            if field.stringValue.isEmpty {
                show(replace: false)
                return
            }
            pane.show(bar: self)
            search(move: false)
        }
        let all = editor.textView.matches
        guard !all.isEmpty else {
            NSSound.beep()
            return
        }
        let r = editor.textView.selectionManager.textSelections.last?.range ?? .init()
        let i =
            d > 0
            ? all.firstIndex { $0.location >= (all.contains(r) ? r.upperBound : r.location) } ?? 0
            : all.lastIndex { $0.location < r.location } ?? all.count - 1
        origin = all[i].location
        editor.reveal(all[i], focus: false)
        showCount()
    }
    @objc private func next() { step(1) }
    @objc private func previous() { step(-1) }
    /// Edits for these matches. The search is brought up to date first.
    private func edits(_ all: Bool) -> [(NSRange, String)] {
        guard let editor else { return [] }
        if pending { search(move: false) }
        var r = Replacer(request, with: with.stringValue)
        let t = editor.document.text
        let at = editor.textView.selectionManager.textSelections.last?.range
        return editor.textView.matches.filter { all || $0 == at }.compactMap { m in
            r.text(for: m, in: t, source: editor.excerpts?.source(of: m.location) ?? (editor.document, m.location)).map
            { (m, $0) }
        }
    }
    @objc func replaceOne() {
        guard let editor else { return }
        guard let (r, s) = edits(false).first else {
            step(1)
            return
        }
        editor.textView.apply([(r, s)], selections: [(.init(location: r.location + s.utf16.count, length: 0), nil)])
        search(move: false)
        step(1)
    }
    @objc func replaceAll() {
        guard let editor else { return }
        let e = edits(true)
        editor.textView.apply(e)
        search(move: false)
        if !e.isEmpty { count.stringValue = "Replaced \(e.count)" }
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(insertNewline(_:)):
            c === with ? replaceOne() : step(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false ? -1 : 1)
        case #selector(cancelOperation(_:)): hide()
        default: return false
        }
        return true
    }
}

/// Searches a project, showing editable excerpts.
final class SearchView: FillView, NSSearchFieldDelegate {
    static let limit = 3000
    let root: URL, excerpts: Excerpts, editor: EditorView
    weak var pane: PaneView?
    var changed: () -> Void = {}
    let field = NSSearchField(), with = NSTextField(), controls = SearchControls()
    private let include = NSTextField(), exclude = NSTextField(), status = label("", size: 11)
    private lazy var replaceRow = hstack(
        [
            with, flatButton("Replace", nil, target: self, action: #selector(replaceOne)),
            flatButton("Replace All", nil, target: self, action: #selector(replaceAll)),
        ], spacing: 6)
    private var request = Core.Request(), generation = 0, pending: DispatchWorkItem?
    private(set) var isSearching = false
    var title: String { field.stringValue.isEmpty ? "Search" : field.stringValue }
    init(root r: URL, query: String = "", mode: SearchMode? = nil) {
        root = r
        excerpts = Excerpts(name: "Search", root: r)
        editor = EditorView(excerpts.document, excerpts: excerpts)
        super.init(Theme.background)
        translatesAutoresizingMaskIntoConstraints = true
        for (f, p, w) in [
            (field, "Search Project", 340), (include, "Include, e.g. src, *.rs", 160), (exclude, "Exclude", 160),
            (with, "Replace", 340),
        ] as [(NSTextField, String, CGFloat)] {
            f.placeholderString = p
            f.delegate = self
            f.font = .systemFont(ofSize: 12)
            f.bezelStyle = .roundedBezel
            f.preferWidth(w)
        }
        let a = hstack(
            [
                field, controls.matchCase, controls.word, controls.modes,
                flatButton(
                    "", "arrow.2.squarepath", tip: "Replace (⌥⌘F)", target: self, action: #selector(toggleReplace)),
                status,
            ], spacing: 4)
        let b = hstack([include, exclude, controls.options], spacing: 6)
        let top = FillView(Theme.background)
        top.bottomLine = true
        let rows = NSStackView(views: [a, replaceRow, b])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 6
        top.fillRow(rows, bottom: 8, right: 14)
        replaceRow.isHidden = true
        for v in [top, editor] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor),
                v.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor), editor.topAnchor.constraint(equalTo: top.bottomAnchor),
            editor.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        controls.changed = { [weak self] in self?.search() }
        field.stringValue = query
        controls.choose(mode)
        if !query.isEmpty { search() }
    }
    required init?(coder: NSCoder) { fatalError() }
    func controlTextDidChange(_ n: Notification) {
        guard n.object as? NSTextField !== with else { return }
        // Reading code takes longer than reading text, so it waits for a longer pause.
        let wait = controls.request(field.stringValue).isCode ? 0.25 : 0.12
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.search() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if c === with, s == #selector(insertNewline(_:)) {
            replaceOne()
            return true
        }
        if s == #selector(insertNewline(_:)) || s == #selector(moveDown(_:)) || s == #selector(cancelOperation(_:)) {
            window?.makeFirstResponder(editor.textView)
            if let m = excerpts.allMatches.first, s != #selector(cancelOperation(_:)) { editor.reveal(m) }
            return true
        }
        return false
    }
    func shutDown() {
        generation += 1
        pending?.cancel()
        changed = {}
    }
    @objc private func toggleReplace() { showReplace(replaceRow.isHidden) }
    func showReplace(_ on: Bool) {
        replaceRow.isHidden = !on
        window?.makeFirstResponder(on ? with : field)
    }
    private func replace(_ matches: [NSRange]) -> Int {
        var r = Replacer(request, with: with.stringValue)
        let t = excerpts.document.text
        let e = matches.compactMap { m in r.text(for: m, in: t, source: excerpts.source(of: m.location)).map { (m, $0) }
        }
        editor.textView.apply(
            e,
            selections: e.count == 1 ? [(.init(location: e[0].0.location + e[0].1.utf16.count, length: 0), nil)] : nil)
        editor.textView.matches = excerpts.allMatches
        return e.count
    }
    @objc func replaceOne() {
        guard !isSearching else { return }
        let at = editor.textView.selectionManager.textSelections.last?.range ?? .init()
        if excerpts.allMatches.contains(at) { _ = replace([at]) }
        let from = editor.textView.selectionManager.textSelections.last?.range.location ?? 0
        if let m = excerpts.allMatches.first(where: { $0.location >= from }) ?? excerpts.allMatches.first {
            editor.reveal(m, focus: false)
        } else {
            NSSound.beep()
        }
    }
    /// Changes every match shown. The files stay unsaved until the tab is left or saved.
    @objc func replaceAll() {
        guard !isSearching else { return }
        let n = replace(excerpts.allMatches)
        status.stringValue = "Replaced \(n)"
    }
    @objc func search() {
        generation += 1
        let g = generation
        let root = root
        isSearching = true
        changed()
        // Edits made here are saved before the results they sit in are replaced.
        try? excerpts.save()
        request = controls.request(field.stringValue)
        var q = request
        q.include = include.stringValue
        q.exclude = exclude.stringValue
        for d in Document.all where d.isDirty {
            if let u = d.url, u.path.hasPrefix(root.path + "/") {
                q.unsaved[u.path(relativeTo: root)] = d.text as String
            }
        }
        let current = { [weak self] in self?.generation == g }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let lock = NSLock()
            var files: [Core.FileMatches] = []
            var total = 0
            let error = Core.search(root: root, q) { f in
                lock.withLock {
                    files.append(f)
                    total += f.matches.count
                    return total < Self.limit
                }
            }
            files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            DispatchQueue.main.async { [weak self] in
                guard let self, current() else { return }
                isSearching = false
                field.textColor = error == nil ? .labelColor : .systemRed
                excerpts.collapse(false)
                excerpts.set(
                    files.compactMap { f in (try? Document.at(root.appending(path: f.path))).map { ($0, f.matches) } })
                editor.textView.matches = excerpts.allMatches
                editor.colour()
                editor.textView.scroll(.init(x: 0, y: -Metrics.textTop))
                status.stringValue =
                    error != nil
                    ? q.mode == "pattern" ? error! : "Not a valid expression"
                    : q.query.isEmpty
                        ? ""
                        : total == 0
                            ? "No results"
                            : "\(total >= Self.limit ? "First \(total)" : "\(total)") in \(files.count) file\(files.count == 1 ? "" : "s")"
                changed()
            }
        }
    }
}
