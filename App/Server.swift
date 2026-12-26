import AppKit
import PlutoCore

/// A position the way servers count it: lines and UTF-16 units from 0.
struct Place: Equatable, Comparable {
    var line = 0, column = 0
    var json: [String: Any] { ["line": line, "character": column] }
    static func < (a: Place, b: Place) -> Bool { a.line != b.line ? a.line < b.line : a.column < b.column }
}
extension JSON {
    var place: Place { .init(line: self["line"].int ?? 0, column: self["character"].int ?? 0) }
}
extension Document {
    func place(_ offset: Int) -> Place {
        let o = min(offset, lines.length)
        let l = lines.line(at: o)
        return .init(line: l, column: o - lines.start(l))
    }
    func offset(_ p: Place) -> Int {
        p.line >= lines.count ? lines.length : lines.offset(line: p.line, column: p.column, in: text)
    }
    func range(_ j: JSON) -> NSRange {
        let a = offset(j.start.place)
        let b = offset(j.end.place)
        return .init(location: min(a, b), length: abs(b - a))
    }
    func json(_ r: NSRange) -> [String: Any] { ["start": place(r.location).json, "end": place(r.upperBound).json] }
}
extension URL {
    var uri: String { absoluteString }
    init?(uri: String) {
        guard let u = URL(string: uri), u.isFileURL else { return nil }
        self = u.standardizedFileURL.resolvingSymlinksInPath()
    }
}

/// A running language server, and the documents it follows. Used from the main thread.
final class Server {
    enum Phase { case starting, ready, gone }
    let kind: ServerKind, root: URL
    private(set) var phase = Phase.starting
    private(set) var capabilities = JSON(nil)
    weak var owner: Intelligence?
    /// Files whose changes on disk the server asked about.
    private(set) var watched: [String: Core.Globs] = [:]
    /// What it is busy with: title, details, percentage.
    private(set) var progress: [(token: String, title: String, percent: Int?)] = []
    private var handle: OpaquePointer?, next = 0, follows: [ObjectIdentifier: Follower] = [:]
    private let lock = NSLock()
    private var waiting: [Int: (JSON?) -> Void] = [:]  // called on the reading thread
    /// Questions it gave up because the text changed, while their answers are handled.
    private var dropped: Set<Int> = []

    private final class Link {
        weak var server: Server?
        init(_ s: Server) { server = s }
    }
    init?(_ k: ServerKind, command: [String], root r: URL, path: String, owner o: Intelligence) {
        kind = k.used
        let k = kind
        root = r
        owner = o
        CrashLog.step("server started", "\(k.id) in \(r.path)")
        let logs = State.logs
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let launch: [String: Any] = [
            "program": command[0], "args": Array(command.dropFirst()), "folder": r.path, "path": path,
            "log": logs.appending(path: k.id + ".log").path,
        ]
        let link = Unmanaged.passRetained(Link(self))
        var error: UnsafeMutablePointer<CChar>?
        handle = pluto_server_start(
            JSON.text(launch),
            { context, message in
                let link = Unmanaged<Link>.fromOpaque(context!)
                guard let message else {
                    let s = link.takeRetainedValue().server
                    DispatchQueue.main.async { s?.ended() }
                    return
                }
                autoreleasepool {
                    link.takeUnretainedValue().server?.receive(JSON(data: Data(bytes: message, count: strlen(message))))
                }
            }, link.toOpaque(), &error)
        guard handle != nil else {
            link.release()
            _ = Core.take(error)
            return nil
        }
        send([
            "id": 0, "method": "initialize",
            "params": [
                "processId": ProcessInfo.processInfo.processIdentifier, "clientInfo": ["name": "Pluto"],
                "rootUri": r.uri, "rootPath": r.path,
                "workspaceFolders": [["uri": r.uri, "name": r.lastPathComponent]], "capabilities": Self.abilities,
                "initializationOptions": k.options.isEmpty ? NSNull() : k.options as Any, "trace": "off",
            ],
        ])
        lock.withLock { waiting[0] = { [weak self] j in DispatchQueue.main.async { self?.initialized(j) } } }
    }
    private func initialized(_ j: JSON?) {
        guard phase == .starting else { return }
        guard let j else {
            stop()
            ended()
            return
        }
        capabilities = j.capabilities
        phase = .ready
        notify("initialized", [:])
        notify("workspace/didChangeConfiguration", ["settings": kind.settings])
        owner?.serverReady(self)
    }
    private func ended() {
        guard phase != .gone else { return }
        phase = .gone
        CrashLog.step("server ended", kind.id)
        progress = []
        free()
        let w = lock.withLock {
            let w = waiting
            waiting = [:]
            return w
        }
        w.values.forEach { $0(nil) }
        owner?.serverEnded(self)
    }
    private func free() {
        lock.withLock {
            if let h = handle { pluto_server_free(h) }
            handle = nil
        }
    }
    /// Asks it to leave. The core ends it if it does not.
    func stop() {
        guard phase != .gone else { return }
        owner = nil
        phase = .gone
        send(["id": -1, "method": "shutdown"])
        send(["method": "exit"])
        free()
        follows = [:]
        let w = lock.withLock {
            let w = waiting
            waiting = [:]
            return w
        }
        w.values.forEach { $0(nil) }
    }

    // MARK: Messages
    private func send(_ m: [String: Any]) {
        var m = m
        m["jsonrpc"] = "2.0"
        let s = JSON.text(m)
        lock.withLock { if let handle { pluto_server_send(handle, s) } }
    }
    func notify(_ method: String, _ params: [String: Any]) { send(["method": method, "params": params]) }
    /// `read` runs away from the main thread. Both get nil when the server fails or goes.
    @discardableResult func ask<T>(
        _ method: String, _ params: [String: Any], read: @escaping (JSON) -> T?, then: @escaping (T?) -> Void
    ) -> Int {
        guard phase == .ready else {
            DispatchQueue.main.async { then(nil) }
            return -1
        }
        next += 1
        let id = next
        lock.withLock {
            waiting[id] = { j in
                let v = j.flatMap(read)
                DispatchQueue.main.async { then(v) }
            }
        }
        send(["id": id, "method": method, "params": params])
        return id
    }
    @discardableResult func ask(_ method: String, _ params: [String: Any], then: @escaping (JSON?) -> Void) -> Int {
        ask(method, params, read: { $0 }, then: then)
    }
    /// For answers that only fit the text they were asked about. Asks again when the text changed meanwhile.
    /// `params` is nil once there is nothing left to ask.
    func askSteadily(
        _ method: String, tries: Int = 8, _ params: @escaping () -> [String: Any]?, then: @escaping (JSON?) -> Void
    ) {
        guard let p = params() else { return then(nil) }
        let before = versions
        var id = 0
        id = ask(method, p) { [weak self] j in
            guard let self else { return then(nil) }
            guard dropped.contains(id) || !isCurrent(before) else { return then(j) }
            guard tries > 1 else { return then(nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self.askSteadily(method, tries: tries - 1, params, then: then)
            }
        }
    }
    /// Which text the server has of each open document.
    var versions: [ObjectIdentifier: Int] { follows.mapValues(\.version) }
    /// Whether those documents are still the same. Closed ones are, because closing saves them.
    func isCurrent(_ v: [ObjectIdentifier: Int]) -> Bool {
        v.allSatisfy { id, n in follows[id].map { $0.version == n && $0.changes.isEmpty } ?? true }
    }
    /// Whether an edit was made for the text there is now, as far as it says.
    func fits(_ edit: JSON) -> Bool {
        (edit.documentChanges.array ?? []).allSatisfy { s in
            guard let v = s.textDocument.version.int, let u = s.textDocument.uri.string.flatMap({ URL(uri: $0) }),
                let f = follows.values.first(where: { $0.url == u })
            else { return true }
            return f.version == v && f.changes.isEmpty
        }
    }
    /// For when the answer is needed before anything else may happen, like closing a file.
    func wait(_ method: String, _ params: [String: Any], seconds: Double) -> JSON? {
        guard phase == .ready else { return nil }
        let done = DispatchSemaphore(value: 0)
        var answer: JSON?
        next += 1
        let id = next
        lock.withLock {
            waiting[id] = {
                answer = $0
                done.signal()
            }
        }
        send(["id": id, "method": method, "params": params])
        if done.wait(timeout: .now() + seconds) == .timedOut {
            cancel(id)
            return nil
        }
        return answer
    }
    func cancel(_ id: Int) {
        guard lock.withLock({ waiting.removeValue(forKey: id) }) != nil else { return }
        notify("$/cancelRequest", ["id": id])
    }

    /// On the reading thread.
    private func receive(_ m: JSON) {
        guard let method = m.method.string else {
            guard let id = m.id.int, let w = lock.withLock({ waiting.removeValue(forKey: id) }) else { return }
            guard m.error.code.int == -32801 else {
                w(m.error.exists ? nil : m.result)
                return
            }
            DispatchQueue.main.async { [weak self] in self?.dropped.insert(id) }
            w(nil)
            DispatchQueue.main.async { [weak self] in self?.dropped.remove(id) }
            return
        }
        guard let id = m.id.raw else {
            DispatchQueue.main.async { [weak self] in self?.told(method, m.params) }
            return
        }
        func answer(_ r: Any) { send(["id": id, "result": r]) }
        switch method {
        case "workspace/configuration":
            // Answered here, so a server that asks while the main thread waits for it is not stuck.
            answer(
                m.params.items.list.map { i -> Any in
                    guard let s = i.section.string, !s.isEmpty else { return kind.settings }
                    var v: Any = kind.settings
                    for k in s.split(separator: ".") {
                        guard let n = (v as? [String: Any])?[String(k)] else { return NSNull() }
                        v = n
                    }
                    return v
                })
        case "workspace/workspaceFolders": answer([["uri": root.uri, "name": root.lastPathComponent]])
        case "client/registerCapability", "client/unregisterCapability":
            answer(NSNull())
            DispatchQueue.main.async { [weak self] in
                self?.register(m.params, on: method.hasSuffix("/registerCapability"))
            }
        case "workspace/applyEdit":
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let done = fits(m.params.edit) && owner?.apply(m.params.edit) == true
                send(["id": id, "result": ["applied": done]])
            }
        case "workspace/semanticTokens/refresh", "workspace/inlayHint/refresh", "workspace/diagnostic/refresh":
            answer(NSNull())
            DispatchQueue.main.async { [weak self] in self?.owner?.refreshAll() }
        case "window/workDoneProgress/create", "window/showMessageRequest", "workspace/codeLens/refresh",
            "workspace/foldingRange/refresh":
            answer(NSNull())
        default: send(["id": id, "error": ["code": -32601, "message": "Not supported"]])
        }
    }
    private func told(_ method: String, _ p: JSON) {
        guard phase != .gone else { return }
        switch method {
        case "textDocument/publishDiagnostics":
            guard let u = p.uri.string.flatMap({ URL(uri: $0) }) else { return }
            // Problems found in an older version would land in the wrong places. Newer ones are on their way.
            if let v = p.version.int, let f = follows.values.first(where: { $0.url == u }),
                v < f.version || !f.changes.isEmpty
            {
                return
            }
            owner?.found(p.diagnostics.list, in: u, by: kind.id)
        case "$/progress":
            let t = "\(p.token.raw ?? "")"
            let v = p.value
            progress.removeAll { $0.token == t && v.kind.string != "report" }
            if v.kind.string == "begin" {
                progress.append((t, v.title.string ?? kind.id, v.percentage.int))
            } else if let i = progress.firstIndex(where: { $0.token == t }) {
                if let n = v.percentage.int { progress[i].percent = n }
            }
            owner?.statusChanged()
        default: break
        }
    }
    private func register(_ p: JSON, on: Bool) {
        for r in on ? p.registrations.list : p.unregisterations.list {
            guard let id = r.id.string else { continue }
            if r.method.string == "workspace/didChangeWatchedFiles" {
                watched[id] =
                    on
                    ? .init(
                        r.registerOptions.watchers.list.compactMap { w in
                            w.globPattern.string ?? w.globPattern.pattern.string
                        }) : nil
                continue
            }
            let keys = [
                "textDocument/diagnostic": "diagnosticProvider",
                "textDocument/formatting": "documentFormattingProvider",
                "textDocument/completion": "completionProvider", "textDocument/hover": "hoverProvider",
                "textDocument/codeAction": "codeActionProvider",
                "textDocument/semanticTokens": "semanticTokensProvider", "textDocument/inlayHint": "inlayHintProvider",
                "textDocument/definition": "definitionProvider", "textDocument/references": "referencesProvider",
                "textDocument/rename": "renameProvider", "textDocument/signatureHelp": "signatureHelpProvider",
                "textDocument/documentHighlight": "documentHighlightProvider",
            ]
            guard let k = keys[r.method.string ?? ""] else { continue }
            var all = capabilities.raw as? [String: Any] ?? [:]
            all[k] = on ? (r.registerOptions.raw as? [String: Any] ?? [:]) : nil
            capabilities = JSON(all)
            owner?.refreshAll()
        }
    }
    /// It was told about open files, or files on the disk changed.
    static let textSent = Notification.Name("PlutoServerTextSent"),
        filesSeen = Notification.Name("PlutoServerFilesSeen")
    func filesChanged(_ paths: [String]) {
        NotificationCenter.default.post(name: Self.filesSeen, object: self)
        guard phase == .ready, !watched.isEmpty else { return }
        let hits = paths.filter { p in watched.values.contains { $0.match(p) } }
        guard !hits.isEmpty else { return }
        notify(
            "workspace/didChangeWatchedFiles",
            [
                "changes": hits.prefix(2000).map { p -> [String: Any] in
                    let a = try? FileManager.default.attributesOfItem(atPath: p)
                    let new = (a?[.creationDate] as? Date).map { Date().timeIntervalSince($0) < 3 } ?? false
                    return ["uri": URL(filePath: p).uri, "type": a == nil ? 3 : new ? 1 : 2]
                }
            ])
    }

    // MARK: Documents
    /// Tells the server about every change to one document.
    private final class Follower: DocumentObserver {
        weak var document: Document?
        unowned let server: Server
        let url: URL, language: String
        var version = 1, changes: [[String: Any]] = [], dirty: Bool
        let whole: Bool
        init(_ d: Document, _ s: Server, _ l: String) {
            document = d
            server = s
            url = d.url!
            language = l
            dirty = d.isDirty
            let k = s.capabilities.textDocumentSync
            whole = (k.int ?? k.change.int ?? 1) != 2
            s.notify(
                "textDocument/didOpen",
                ["textDocument": ["uri": url.uri, "languageId": l, "version": 1, "text": d.text as String]])
            NotificationCenter.default.post(name: Server.textSent, object: s)
        }
        func document(_ d: Document, replaced r: NSRange, with s: NSString, from x: AnyObject?) {
            if whole {
                changes = [["": ""]]
                return
            }
            changes.append(["range": ["start": d.edited.start.json, "end": d.edited.end.json], "text": s as String])
        }
        func flush() {
            guard !changes.isEmpty, let d = document else { return }
            version += 1
            let c = whole ? [["text": d.text as String]] : changes
            changes = []
            server.notify(
                "textDocument/didChange", ["textDocument": ["uri": url.uri, "version": version], "contentChanges": c])
            NotificationCenter.default.post(name: Server.textSent, object: server)
        }
        func documentDidFinishEdit(_ d: Document) {
            if !changes.isEmpty {
                flush()
                server.owner?.edited(d)
            }
        }
        func documentStateDidChange(_ d: Document) {
            defer { dirty = d.isDirty }
            guard dirty, !d.isDirty, d.url == url else { return }
            flush()
            server.notify("textDocument/didSave", ["textDocument": ["uri": url.uri], "text": d.text as String])
        }
        func documentMarksDidChange(_ d: Document) {}
    }
    func follow(_ d: Document) {
        let id = ObjectIdentifier(d)
        guard phase == .ready, let u = d.url, let l = kind.languages[d.language?.id ?? ""] else {
            // It was in a language of this server before.
            if isFollowing(d) { close(id) }
            return
        }
        if let f = follows[id] {
            if f.document === d, f.url == u, f.language == l { return }
            close(id)
        }
        let f = Follower(d, self, l)
        follows[id] = f
        d.observe(f)
    }
    /// Lets go of everything not in `keep`.
    func unfollow(except keep: Set<ObjectIdentifier>) {
        for (id, f) in follows where !keep.contains(id) || f.document == nil { close(id) }
    }
    private func close(_ id: ObjectIdentifier) {
        guard let f = follows.removeValue(forKey: id) else { return }
        f.document?.unobserve(f)
        notify("textDocument/didClose", ["textDocument": ["uri": f.url.uri]])
    }
    func isFollowing(_ d: Document) -> Bool { follows[ObjectIdentifier(d)]?.document === d }
    /// Parameters naming a document, once the server knows its latest text.
    func about(_ d: Document, _ more: [String: Any] = [:]) -> [String: Any] {
        follow(d)
        follows[ObjectIdentifier(d)]?.flush()
        return more.merging(["textDocument": ["uri": d.url?.uri ?? ""]]) { a, _ in a }
    }
    func about(_ d: Document, at o: Int, _ more: [String: Any] = [:]) -> [String: Any] {
        about(d, more.merging(["position": d.place(o).json]) { a, _ in a })
    }

    private static let kinds = Array(1...25)
    private static let abilities: [String: Any] = [
        "general": ["positionEncodings": ["utf-16"]],
        "window": ["workDoneProgress": true],
        "workspace": [
            "applyEdit": true, "configuration": true, "workspaceFolders": true,
            "didChangeConfiguration": ["dynamicRegistration": false],
            "didChangeWatchedFiles": ["dynamicRegistration": true, "relativePatternSupport": false],
            "workspaceEdit": ["documentChanges": true, "resourceOperations": ["create", "rename", "delete"]],
            "semanticTokens": ["refreshSupport": true], "inlayHint": ["refreshSupport": true],
            "diagnostics": ["refreshSupport": true],
        ] as [String: Any],
        "textDocument": [
            "synchronization": ["didSave": true, "dynamicRegistration": false],
            "completion": [
                "contextSupport": true,
                "completionItem": [
                    "snippetSupport": true, "documentationFormat": ["markdown", "plaintext"],
                    "insertReplaceSupport": true, "labelDetailsSupport": true, "deprecatedSupport": true,
                    "tagSupport": ["valueSet": [1]],
                    "resolveSupport": ["properties": ["documentation", "detail", "additionalTextEdits"]],
                ] as [String: Any], "completionItemKind": ["valueSet": kinds],
                "completionList": ["itemDefaults": ["editRange", "insertTextFormat", "data"]],
            ] as [String: Any],
            "hover": ["contentFormat": ["markdown", "plaintext"]],
            "signatureHelp": [
                "signatureInformation": [
                    "documentationFormat": ["markdown", "plaintext"],
                    "parameterInformation": ["labelOffsetSupport": true], "activeParameterSupport": true,
                ] as [String: Any]
            ],
            "definition": ["linkSupport": true], "typeDefinition": ["linkSupport": true],
            "implementation": ["linkSupport": true], "references": [:] as [String: Any],
            "documentHighlight": [:] as [String: Any],
            "codeAction": [
                "codeActionLiteralSupport": [
                    "codeActionKind": [
                        "valueSet": [
                            "", "quickfix", "refactor", "refactor.extract", "refactor.inline", "refactor.rewrite",
                            "source", "source.organizeImports", "source.fixAll",
                        ]
                    ]
                ], "isPreferredSupport": true, "disabledSupport": true, "dataSupport": true,
                "resolveSupport": ["properties": ["edit", "command"]],
            ] as [String: Any],
            "rename": ["prepareSupport": true], "formatting": ["dynamicRegistration": true],
            "publishDiagnostics": [
                "versionSupport": true, "relatedInformation": true, "codeDescriptionSupport": true, "dataSupport": true,
                "tagSupport": ["valueSet": [1, 2]],
            ] as [String: Any], "diagnostic": ["dynamicRegistration": true, "relatedDocumentSupport": true],
            "inlayHint": ["resolveSupport": ["properties": [] as [String]]],
            "semanticTokens": [
                "requests": ["full": true, "range": false], "formats": ["relative"], "overlappingTokenSupport": false,
                "multilineTokenSupport": false, "augmentsSyntaxTokens": true, "tokenTypes": Array(Theme.semantic.keys),
                "tokenModifiers": [
                    "readonly", "defaultLibrary", "static", "declaration", "documentation", "deprecated",
                ],
            ] as [String: Any],
        ] as [String: Any],
    ]
}
