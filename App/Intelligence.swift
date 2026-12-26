import AppKit
import CodeEditTextView

/// Something a server found wrong. Severity 1 is an error, 2 a warning, 3 information, 4 a hint.
struct Problem {
    let start: Place, end: Place, severity: Int, message: String, source: String?, code: String?, by: String, raw: JSON
    init(_ j: JSON, by b: String) {
        start = j.range.start.place
        end = j.range.end.place
        severity = j.severity.int ?? 1
        message = j.message.string ?? j.message.value.string ?? ""
        source = j.source.string
        code = j.code.string ?? j.code.int.map(String.init) ?? j.code.value.string
        by = b
        raw = j
    }
    var colour: NSColor { severity == 1 ? .systemRed : severity == 2 ? .systemYellow : .systemBlue }
}

/// A place in a file, as servers answer "where".
struct Location {
    let url: URL, start: Place, end: Place
    static func all(_ j: JSON?) -> [Location] {
        guard let j else { return [] }
        return (j.array ?? [j]).compactMap { l in
            guard let u = (l.uri.string ?? l.targetUri.string).flatMap({ URL(uri: $0) }) else { return nil }
            let r = l.range.exists ? l.range : l.targetSelectionRange
            return .init(url: u, start: r.start.place, end: r.end.place)
        }
    }
}

/// A project's language servers and what they know. Used from the main thread.
final class Intelligence {
    unowned let window: ProjectWindow
    let root: URL
    private(set) var servers: [String: Server] = [:]
    /// The helpers each server was started with.
    private var helpers: [String: Set<String>] = [:]
    private var crashes: [String: [Date]] = [:], store: [URL: [String: [Problem]]] = [:], observers: [Any] = [],
        settings = Settings.values
    init(_ w: ProjectWindow, root r: URL) {
        window = w
        root = r
        observers.append(
            NotificationCenter.default.addObserver(forName: Settings.changed, object: nil, queue: nil) {
                [weak self] _ in self?.settingsChanged()
            })
        observers.append(
            NotificationCenter.default.addObserver(forName: Toolbox.changed, object: nil, queue: nil) { [weak self] _ in
                self?.update()
                self?.window.serversChanged()
            })
        observers.append(
            NotificationCenter.default.addObserver(forName: Document.languageChanged, object: nil, queue: nil) {
                [weak self] _ in
                self?.update()
                self?.window.serversChanged()
            })
        if trusted == true { Toolbox.shared.prepare() }
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: Trust
    /// Nil until the user has decided. Applies to exactly this folder.
    var trusted: Bool? { State.shared.isTrusted(root) }
    func trust(_ on: Bool) {
        State.shared.trust(root, on)
        if on {
            Toolbox.shared.prepare()
            update()
        } else {
            stop()
        }
        window.serversChanged()
    }
    func stop() {
        servers.values.forEach { $0.stop() }
        servers = [:]
        pending.values.forEach { $0.cancel() }
        pending = [:]
        store = [:]
        window.allPanes.flatMap(\.tabs).compactMap(\.document).forEach { $0.clearMarks() }
    }
    func restart() {
        stop()
        crashes = [:]
        update()
        window.serversChanged()
    }

    private func letGo(_ id: String, _ s: Server) {
        s.stop()
        servers[id] = nil
        helpers[id] = nil
        crashes[id] = nil
        for (u, all) in store {
            store[u] = all.filter { $0.key != id && $0.key != id + "#" }
            Document.loaded(u).map(attach)
        }
        for d in documents {
            d.tokens = Marks()
            d.marksChanged(colours: true)
            refresh(d, after: 0)
        }
    }
    /// Restarts what now runs differently, and lets go of what is turned off.
    func settingsChanged() {
        let old = settings
        settings = Settings.values
        guard old != settings else { return }
        for (id, s) in servers where (old.servers[id] ?? .init()) != Settings.server(id) {
            letGo(id, s)
        }
        for id in Set(old.servers.keys).union(Settings.values.servers.keys)
        where old.servers[id] != Settings.values.servers[id] { crashes[id] = nil }
        if old.inlayHints != Settings.inlayHints { documents.forEach(hint) }
        problemsChanged()
        update()
        window.serversChanged()
    }

    // MARK: Starting
    private var documents: [Document] {
        window.allPanes.flatMap(\.tabs).compactMap { $0.document ?? ($0.view as? PreviewView)?.document }.reduce(
            into: []) {
                let d = $1
                if !$0.contains(where: { $0 === d }) { $0.append($1) }
            }.filter { $0.url != nil && $0.language != nil && $0.storage.length <= Document.plainTextLimit }
    }
    /// Starts what the open files need, and tells servers which files are open.
    func update() {
        let box = Toolbox.shared
        guard trusted == true, box.path != nil else { return }
        let docs = documents
        // A server only looks for its helpers when it starts.
        for (id, s) in servers {
            if let now = box.helpers(of: s.kind), let then = helpers[id], !now.isSubset(of: then) { letGo(id, s) }
        }
        for id in Set(docs.map { $0.language!.id }) {
            for k in ServerKind.all(for: id) where servers[k.id] == nil && recentCrashes(k.id) < 4 {
                guard case .command(let c) = Toolbox.shared.availability(k) else { continue }
                if let s = Server(k, command: c, root: root, path: box.path(for: k), owner: self) {
                    servers[k.id] = s
                    helpers[k.id] = box.helpers(of: k) ?? []
                } else {
                    crashes[k.id] = Array(repeating: Date(), count: 4)
                }
            }
        }
        let excerpts = window.allPanes.flatMap(\.tabs).compactMap { $0.editor?.excerpts }.flatMap(\.sources)
        for s in servers.values {
            docs.forEach(s.follow)
            s.unfollow(except: Set((docs + excerpts.filter(s.isFollowing)).map(ObjectIdentifier.init)))
        }
        docs.forEach {
            if !attached.contains($0) {
                attach($0)
                refresh($0, after: 0)
            }
        }
        // Problems that were asked for belong to open files only.
        let open = Set((docs + excerpts).compactMap(\.url))
        for (u, all) in store where !open.contains(u) && all.keys.contains(where: { $0.hasSuffix("#") }) {
            store[u] = all.filter { !$0.key.hasSuffix("#") }
            problemsChanged()
        }
    }
    private var attached: NSHashTable<Document> = .weakObjects()
    private func recentCrashes(_ id: String) -> Int {
        (crashes[id] ?? []).filter { Date().timeIntervalSince($0) < 180 }.count
    }
    func serverReady(_ s: Server) {
        update()
        if s.kind.id == "tinymist", State.shared.typstMain(root) != nil { pinTypst() }
        documents.forEach { refresh($0, after: 0) }
        window.serversChanged()
    }
    func serverEnded(_ s: Server) {
        servers[s.kind.id] = nil
        crashes[s.kind.id, default: []].append(Date())
        for (u, all) in store {
            store[u] = all.filter { !$0.key.hasPrefix(s.kind.id) }
            Document.loaded(u).map(attach)
        }
        problemsChanged()
        let n = recentCrashes(s.kind.id)
        if n < 4 { DispatchQueue.main.asyncAfter(deadline: .now() + Double(n)) { [weak self] in self?.update() } }
        window.serversChanged()
    }
    /// Servers that kept stopping, so were given up on.
    var broken: [String] { crashes.keys.filter { servers[$0] == nil && recentCrashes($0) >= 4 }.sorted() }
    func statusChanged() { window.serversChanged() }
    /// The first server that can do something for a document.
    func server(_ d: Document, _ ability: String) -> Server? {
        ServerKind.all(for: d.language?.id ?? "").lazy.compactMap { self.servers[$0.id] }.first {
            $0.phase == .ready && $0.capabilities[ability].isOn
        }
    }
    func all(_ d: Document, _ ability: String) -> [Server] {
        ServerKind.all(for: d.language?.id ?? "").compactMap { servers[$0.id] }.filter {
            $0.phase == .ready && $0.capabilities[ability].isOn
        }
    }

    /// What Pluto could install for a document, or why it cannot.
    enum Offer: Equatable {
        case install([String])
        case advice(String)
        case failed([String], String)
    }
    func offer(_ d: Document?) -> Offer? {
        guard trusted == true, Toolbox.shared.path != nil, let d, d.url != nil, let l = d.language else { return nil }
        let box = Toolbox.shared
        // The helpers of a server that is not wanted, or cannot run, are of no use.
        let kinds = ServerKind.all(for: l.id).flatMap { k in
            if case .needs = box.availability(k) { return [k] }
            return [k] + (box.availability(k) == .missing && State.shared.declined(k.id) ? [] : k.helpers)
        }
        if let k = kinds.first(where: { box.failures[$0.id] != nil })
            ?? (box.failures["bun"] != nil && kinds.contains { $0.own.first == "bun" } ? .bun : nil)
        {
            return .failed(kinds.map(\.id) + ["bun"], box.failures[k.id]!)
        }
        for k in kinds where !State.shared.declined(k.id) {
            if case .needs(let s) = box.availability(k) { return .advice(s) }
        }
        let missing = kinds.filter {
            box.availability($0) == .missing && $0.source != nil && box.installing[$0.id] == nil
                && !State.shared.declined($0.id)
        }
        return missing.isEmpty ? nil : .install(missing.map(\.id))
    }

    // MARK: Following edits
    private var pending: [ObjectIdentifier: DispatchWorkItem] = [:]
    func edited(_ d: Document) { refresh(d, after: 0.2) }
    func refreshAll() { documents.forEach { refresh($0, after: 0.05) } }
    /// Asks again for everything drawn over the text, after a short pause.
    private func refresh(_ d: Document, after t: Double, tries: Int = 0) {
        let id = ObjectIdentifier(d)
        pending[id]?.cancel()
        let w = DispatchWorkItem { [weak self, weak d] in
            guard let self, let d else { return }
            pending[id] = nil
            pull(d)
            colour(d, tries)
            hint(d)
        }
        pending[id] = w
        DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: w)
    }
    private func pull(_ d: Document) {
        for s in all(d, "diagnosticProvider") {
            let v = d.version
            let u = d.url!
            let key = s.kind.id + "#"
            var p = s.about(d)
            p["identifier"] = s.capabilities.diagnosticProvider.identifier.raw
            s.ask("textDocument/diagnostic", p) { [weak self, weak d] j in
                guard let self, let d, d.version == v, d.url == u, let j, j.kind.string != "unchanged" else { return }
                found(j.items.list, in: u, by: key)
                for (o, r) in j.relatedDocuments.object where r.kind.string == "full" {
                    if let o = URL(uri: o) { found(r.items.list, in: o, by: key) }
                }
            }
        }
    }
    private func colour(_ d: Document, _ tries: Int) {
        guard let s = server(d, "semanticTokensProvider"), s.capabilities.semanticTokensProvider.full.isOn,
            d.storage.length < 2_000_000
        else { return }
        let v = d.version
        let lines = d.lines
        let names = s.capabilities.semanticTokensProvider.legend.tokenTypes.strings
        let colours = names.map { Theme.semantic[$0] }
        s.ask(
            "textDocument/semanticTokens/full", s.about(d),
            read: { j -> Marks<NSColor>? in
                guard let n = j.data.raw as? [NSNumber] else { return nil }
                var line = 0
                var column = 0
                var out: [(range: NSRange, value: NSColor)] = []
                out.reserveCapacity(n.count / 5)
                for i in stride(from: 0, to: n.count - 4, by: 5) {
                    let dl = n[i].intValue
                    line += dl
                    column = dl == 0 ? column + n[i + 1].intValue : n[i + 1].intValue
                    let t = n[i + 3].intValue
                    if t < colours.count, let c = colours[t], line < lines.count {
                        out.append((.init(location: lines.start(line) + column, length: n[i + 2].intValue), c))
                    }
                }
                return Marks(out)
            }
        ) { [weak self, weak d] t in
            guard let self, let d else { return }
            guard let t, d.version == v else {
                if t == nil, tries < 5 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak d] in
                        if let self, let d, d.version == v { colour(d, tries + 1) }
                    }
                }
                return
            }
            d.tokens = t
            d.marksChanged(colours: true)
        }
    }
    func hint(_ d: Document) {
        guard Settings.inlayHints, let s = server(d, "inlayHintProvider"), d.storage.length < 1_000_000 else {
            d.show(hints: [])
            return
        }
        let v = d.version
        s.ask("textDocument/inlayHint", s.about(d, ["range": d.json(.init(location: 0, length: d.storage.length))])) {
            [weak d] j in
            guard let d, d.version == v, let j else { return }
            d.show(
                hints: j.list.map { h in
                    var t = h.label.string ?? h.label.list.compactMap(\.value.string).joined()
                    if t.count > 30 { t = t.prefix(29) + "…" }
                    return (
                        d.offset(h.position.place),
                        (h.paddingLeft.isOn ? " " : "") + t.trimmingCharacters(in: .whitespaces)
                            + (h.paddingRight.isOn ? " " : "")
                    )
                })
        }
    }

    // MARK: Problems
    func found(_ list: [JSON], in u: URL, by key: String) {
        let p = list.map { Problem($0, by: key) }
        if p.isEmpty, store[u]?[key]?.isEmpty ?? true { return }
        store[u, default: [:]][key] = p
        if store[u]!.values.allSatisfy(\.isEmpty) { store[u] = nil }
        if let d = Document.loaded(u) {
            for (k, p) in Self.unique(store[u] ?? [:]) where k == key || k.hasPrefix(key) || key.hasPrefix(k) {
                d.set(problems: p, by: k)
            }
            if store[u]?[key] == nil { d.set(problems: [], by: key) }
        }
        problemsChanged()
    }
    /// Rust's compiler and its language server often report the same mistake. One is enough.
    private static func unique(_ all: [String: [Problem]]) -> [String: [Problem]] {
        var seen: Set<String> = []
        var out: [String: [Problem]] = [:]
        for (k, p) in all.sorted(by: { $0.key < $1.key }) {
            out[k] = p.filter {
                $0.code == nil || seen.insert("\($0.start.line):\($0.start.column) \($0.severity) \($0.code!)").inserted
            }
        }
        return out
    }
    /// Gives a newly opened document what is already known about it.
    func attach(_ d: Document) {
        attached.add(d)
        if let u = d.url {
            d.clearProblems()
            for (k, p) in Self.unique(store[u] ?? [:]) { d.set(problems: p, by: k) }
        }
    }
    private var telling = false
    private func problemsChanged() {
        guard !telling else { return }
        telling = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            telling = false
            window.problemsChanged()
        }
    }
    var problems: [URL: [Problem]] {
        store.filter { $0.key.path.hasPrefix(root.path + "/") }.mapValues {
            Self.unique($0).values.flatMap { $0 }.filter { $0.severity <= 2 }.sorted { $0.start < $1.start }
        }.filter { !$0.value.isEmpty }
    }
    var counts: (errors: Int, warnings: Int) {
        let all = problems.values.joined()
        let e = all.count { $0.severity == 1 }
        return (e, all.count - e)
    }

    // MARK: Asking
    /// What a server is asked when the cursor is somewhere, translated from excerpts to the file they show.
    func place(_ e: EditorView, _ offset: Int? = nil) -> (d: Document, at: Int)? {
        let o = offset ?? e.cursor
        return e.excerpts.map { $0.source(of: o) } ?? (e.document, o)
    }
    func go(
        _ method: String, _ ability: String, from e: EditorView, at offset: Int? = nil, title: String,
        always: Bool = false
    ) {
        guard let (d, at) = place(e, offset), let s = server(d, ability) else {
            NSSound.beep()
            return
        }
        let word = e.textView.word(at: offset ?? e.cursor) ?? title
        s.ask(
            "textDocument/" + method,
            s.about(d, at: at, method == "references" ? ["context": ["includeDeclaration": true]] : [:])
        ) { [weak self] j in
            guard let self else { return }
            var seen: Set<String> = []
            let all = Location.all(j).filter {
                seen.insert("\($0.url.path):\($0.start.line):\($0.start.column)").inserted
            }
            guard let first = all.first else {
                NSSound.beep()
                return
            }
            if all.count == 1, !always {
                window.show(first)
            } else {
                window.show(list: ListView(window, places: all, title: "\(title) “\(word)”"))
            }
        }
    }

    // MARK: Changing files
    /// Applies edits to any number of files. Files without a tab are always saved, because nothing else would.
    @discardableResult func apply(_ edit: JSON, save: Bool = false) -> Bool {
        var steps = edit.documentChanges.array ?? []
        if steps.isEmpty {
            steps = edit.changes.object.map { JSON(["textDocument": ["uri": $0.key], "edits": $0.value.raw ?? []]) }
        }
        guard !steps.isEmpty else { return false }
        // A file that another program changed is read first. The edit was made for what was there before.
        for s in steps {
            guard let u = s.textDocument.uri.string.flatMap({ URL(uri: $0) }), let d = Document.loaded(u), !d.isDirty
            else { continue }
            let v = d.version
            d.checkDisk()
            if d.version != v { return false }
        }
        var touched: [Document] = []
        let fm = FileManager.default
        do {
            for s in steps {
                switch s.kind.string {
                case "create":
                    if let u = s.uri.string.flatMap({ URL(uri: $0) }), !fm.fileExists(atPath: u.path) {
                        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try Data().write(to: u)
                    }
                case "rename":
                    if let a = s.oldUri.string.flatMap({ URL(uri: $0) }),
                        let b = s.newUri.string.flatMap({ URL(uri: $0) })
                    {
                        try fm.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fm.moveItem(at: a, to: b)
                        State.shared.moved(a, to: b)
                        Document.loaded(a)?.moved(to: b)
                    }
                case "delete":
                    if let u = s.uri.string.flatMap({ URL(uri: $0) }) { try fm.trashItem(at: u, resultingItemURL: nil) }
                default:
                    guard let u = s.textDocument.uri.string.flatMap({ URL(uri: $0) }) else { continue }
                    let d = try Document.at(u)
                    d.apply(s.edits.list.map { (d.range($0.range), $0.newText.string ?? "") })
                    if !touched.contains(where: { $0 === d }) { touched.append(d) }
                }
            }
            for d in touched where save || d.editors.isEmpty { try d.autosave() }
        } catch {
            window.report(error)
            return false
        }
        return true
    }

    // MARK: Formatting
    private func formatter(_ d: Document) -> Server? {
        guard let l = d.language?.id, d.storage.length <= Document.plainTextLimit else { return nil }
        if let k = ServerKind.all(for: l).first(where: { $0.formats.contains(l) }) {
            return servers[k.id].flatMap {
                $0.phase == .ready && $0.capabilities.documentFormattingProvider.isOn ? $0 : nil
            }
        }
        return server(d, "documentFormattingProvider")
    }
    private func request(_ s: Server, _ d: Document) -> [String: Any] {
        s.about(
            d,
            [
                "options": [
                    "tabSize": d.indentation.width, "insertSpaces": !d.indentation.tabs, "trimTrailingWhitespace": true,
                    "insertFinalNewline": true,
                ]
            ])
    }
    func canFormat(_ d: Document) -> Bool { formatter(d) != nil }
    private func formatsOnSave(_ d: Document) -> Bool {
        d.language.map { Settings.language($0.id).formatOnSave } ?? false
    }
    /// Formats, then calls back with whether it could. When `asked` for, it does so even where saving does not, and may take longer. Gives up quietly when the server cannot, takes too long, or the text changed meanwhile.
    func format(_ d: Document, asked: Bool = false, then done: @escaping (Bool) -> Void) {
        guard asked || formatsOnSave(d), let s = formatter(d) else {
            done(false)
            return
        }
        let v = d.version
        var finished = false
        var id = 0
        func finish(_ did: Bool) {
            if !finished {
                finished = true
                done(did)
            }
        }
        id = s.ask("textDocument/formatting", request(s, d)) { j in
            let same = d.version == v
            if !finished, same { Self.format(d, j) }
            finish(same)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (asked ? 10 : 2)) {
            if !finished {
                s.cancel(id)
                finish(false)
            }
        }
    }
    func formatNow(_ d: Document) {
        if formatsOnSave(d), let s = formatter(d) {
            Self.format(d, s.wait("textDocument/formatting", request(s, d), seconds: 1))
        }
    }
    private static func format(_ d: Document, _ j: JSON?) {
        guard let e = j?.array else { return }
        defer { d.followIndentation() }
        guard !e.isEmpty else { return }
        let out = NSMutableString(string: d.text)
        for (r, s) in e.map({ (d.range($0.range), $0.newText.string ?? "") }).enumerated().sorted(by: {
            ($0.1.0.location, $0.0) > ($1.1.0.location, $1.0)
        }).map(\.1) { out.replaceCharacters(in: r, with: s) }
        d.apply(changes(from: d.text, to: out))
    }
    /// The smallest edits by line, so cursors, folds and undo stay where they were even when a server resends the whole file.
    static func changes(from a: NSString, to b: NSString) -> [(range: NSRange, string: String)] {
        if a.isEqual(to: b as String) { return [] }
        let la = LineIndex(a)
        let lb = LineIndex(b)
        return Core.diff(a as String, b as String).map { h in
            var x = NSRange(
                location: la.start(h.oldStart), length: la.start(h.oldStart + h.oldCount) - la.start(h.oldStart))
            var y = NSRange(location: lb.start(h.start), length: lb.start(h.start + h.count) - lb.start(h.start))
            while x.length > 0, y.length > 0, a.character(at: x.location) == b.character(at: y.location),
                !UTF16.isLeadSurrogate(a.character(at: x.location))
            {
                x.location += 1
                x.length -= 1
                y.location += 1
                y.length -= 1
            }
            while x.length > 0, y.length > 0, a.character(at: x.upperBound - 1) == b.character(at: y.upperBound - 1),
                !UTF16.isTrailSurrogate(a.character(at: x.upperBound - 1))
            {
                x.length -= 1
                y.length -= 1
            }
            return (x, b.substring(with: y))
        }
    }
}

extension NSAttributedString.Key { static let hint = NSAttributedString.Key("PlutoHint") }
extension Document {
    func set(problems p: [Problem], by key: String) {
        // Those of other servers stay on the text they were found in.
        problems = Marks(problems.list().filter { $0.value.by != key } + p.map { (range($0.start, $0.end), $0) })
        marksChanged(colours: false)
    }
    private func range(_ a: Place, _ b: Place) -> NSRange {
        let x = offset(a)
        let y = offset(b)
        return .init(location: min(x, y), length: abs(y - x))
    }
    func clearProblems() { problems = Marks() }
    func clearMarks() {
        problems = Marks()
        tokens = Marks()
        show(hints: [])
        marksChanged(colours: true)
    }
    /// Changes the text through its own view when it has one, which keeps undo and cursors.
    func apply(_ e: [(range: NSRange, string: String)]) {
        guard !e.isEmpty else { return }
        if let v = editors.first(where: { $0.document === self }) {
            v.textView.apply(e)
        } else {
            for x in e.enumerated().sorted(by: { ($0.1.range.location, $0.0) > ($1.1.range.location, $1.0) }).map(\.1) {
                replace(x.range, with: x.string, from: nil)
            }
            finish()
        }
    }
    /// The parser's colours with the servers' on top.
    func colours(in r: NSRange) -> [(NSRange, NSColor)]? {
        tree.map { addServers(to: $0.colours(in: r, of: text, lines: lines), in: r) }
    }
    func addServers(to base: [(NSRange, NSColor)], in r: NSRange) -> [(NSRange, NSColor)] {
        let top = tokens.within(r)
        guard !top.isEmpty else { return base }
        var out: [(NSRange, NSColor)] = []
        var i = base.startIndex
        var at = r.location
        func under(to end: Int) {  // the parser's colours between two tokens
            while i < base.endIndex {
                let b = base[i].0
                if b.upperBound <= at {
                    i += 1
                    continue
                }
                if b.location >= end { break }
                let a = max(at, b.location)
                let z = min(end, b.upperBound)
                if z > a { out.append((.init(location: a, length: z - a), base[i].1)) }
                if b.upperBound > end { break }
                i += 1
            }
            at = max(at, end)
        }
        for t in top {
            guard let x = t.range.intersection(r), x.length > 0, x.location >= at else { continue }
            under(to: x.location)
            out.append((x, t.value))
            at = x.upperBound
        }
        under(to: r.upperBound)
        return out
    }
    /// Makes room after the character before each hint, where the view then draws it.
    func show(hints: [(Int, String)]) {
        var want: [Int: String] = [:]
        for (o, s) in hints where o > 0 && o <= text.length && text.character(at: o - 1) != 10 {
            want[o - 1, default: ""] += s
        }
        var old: [Int: String] = [:]
        storage.enumerateAttribute(.hint, in: .init(location: 0, length: storage.length)) { v, r, _ in
            if let s = v as? String { for i in r.location..<r.upperBound { old[i] = s } }
        }
        guard want != old else { return }
        storage.beginEditing()
        for (i, s) in old where want[i] != s {
            storage.removeAttribute(.hint, range: .init(location: i, length: 1))
            storage.removeAttribute(.kern, range: .init(location: i, length: 1))
            storage.removeAttribute(.caretAfterGap, range: .init(location: i, length: 1))
        }
        for (i, s) in want where old[i] != s {
            storage.addAttributes(
                [.hint: s, .kern: CodeTextView.hintText(s).size().width + 4], range: .init(location: i, length: 1))
            if CodeTextView.leads(s) {
                storage.addAttribute(.caretAfterGap, value: true, range: .init(location: i, length: 1))
            }
        }
        storage.endEditing()
        marksChanged(colours: false)
    }
}
