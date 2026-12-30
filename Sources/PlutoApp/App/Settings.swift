import AppKit

/// What the user can change, kept in macOS's preferences for Pluto. Everything else is set in the source.
enum Settings {
    enum Appearance: String, CaseIterable { case system, light, dark }
    struct ForLanguage: Equatable { var extensions: [String]?, formatOnSave = true }
    struct ForServer: Equatable {
        var enabled = true, path: String?
        /// A JSON object handed to the server, as text so two of them can be compared.
        var options: String?
        var values: [String: Any] { Settings.object(options) }
    }
    /// A snippet of the user's, or what is different about one that Pluto brings.
    struct ForSnippet: Equatable {
        /// Fields as in `.pluto/snippets.json`, as text so two of them can be compared.
        var enabled = true, fields: String?
        var values: [String: Any] { Settings.object(fields) }
    }
    struct Values: Equatable {
        var theme = Appearance.system, fontSize: CGFloat = 14, inlayHints = false, updateGrammars = true,
            languages: [String: ForLanguage] = [:], servers: [String: ForServer] = [:], builtInSnippets = true,
            snippets: [String: ForSnippet] = [:]
        subscript(language id: String) -> ForLanguage {
            get { languages[id] ?? .init() }
            set { languages[id] = newValue }
        }
        subscript(server id: String) -> ForServer {
            get { servers[id] ?? .init() }
            set { servers[id] = newValue }
        }
    }
    private static func object(_ s: String?) -> [String: Any] {
        s.flatMap { JSON(data: Data($0.utf8)).raw as? [String: Any] } ?? [:]
    }
    private static func clamp(size n: CGFloat) -> CGFloat { min(40, max(8, n)) }

    static let changed = Notification.Name("PlutoSettingsChanged"), fontChanged = Notification.Name("PlutoFontChanged")
    /// Tests have their own.
    private static let store =
        ProcessInfo.processInfo.environment["PLUTO_STATE"].flatMap { UserDefaults(suiteName: $0 + "/settings") }
        ?? .standard
    private static let key = "settings"
    private(set) static var values = Values()

    static var fontSize: CGFloat {
        get { values.fontSize }
        set { change { $0.fontSize = clamp(size: newValue) } }
    }
    /// Types and parameter names between the code. Off unless asked for.
    static var inlayHints: Bool {
        get { values.inlayHints }
        set { change { $0.inlayHints = newValue } }
    }
    /// Whether Pluto looks for newer grammars.
    static var updateGrammars: Bool {
        get { values.updateGrammars }
        set { change { $0.updateGrammars = newValue } }
    }
    static func language(_ id: String) -> ForLanguage { values[language: id] }
    static func server(_ id: String) -> ForServer { values[server: id] }

    // MARK: Keeping them
    static func load() { use(read(store.string(forKey: key) ?? "")) }
    static func change(_ f: (inout Values) -> Void) {
        var v = values
        f(&v)
        guard v != values else { return }
        store.set(write(v), forKey: key)
        use(v)
    }
    /// Back to how Pluto comes.
    static func forget() {
        store.removeObject(forKey: key)
        load()
    }
    private static func use(_ v: Values) {
        let old = values
        values = v
        NSApp?.appearance = v.theme == .system ? nil : NSAppearance(named: v.theme == .dark ? .darkAqua : .aqua)
        if old.fontSize != v.fontSize { NotificationCenter.default.post(name: fontChanged, object: nil) }
        if old.languages.mapValues(\.extensions) != v.languages.mapValues(\.extensions) {
            Core.addLanguages()
            Document.all.forEach { $0.detectLanguage() }
        }
        if old.servers != v.servers { Toolbox.shared.settingsChanged() }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// As JSON. What this version of Pluto doesn't know is left out, and the rest still counts.
    static func read(_ s: String) -> Values {
        let o = JSON(data: Data(s.utf8))
        var v = Values()
        v.theme = o.theme.string.flatMap(Appearance.init) ?? v.theme
        if let n = o.fontSize.raw as? Double { v.fontSize = clamp(size: n) }
        v.inlayHints = o.inlayHints.raw as? Bool ?? v.inlayHints
        v.updateGrammars = o.updateGrammars.raw as? Bool ?? v.updateGrammars
        v.builtInSnippets = o.builtInSnippets.raw as? Bool ?? v.builtInSnippets
        func all(_ j: JSON) -> [String: [String: Any]] {
            (j.raw as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
        }
        for (id, l) in all(o.languages) where Language.all.contains(where: { $0.id == id && !$0.name.isEmpty }) {
            v.languages[id] = .init(
                extensions: (l["extensions"] as? [String]).map(clean), formatOnSave: l["formatOnSave"] as? Bool ?? true)
        }
        for (id, s) in all(o.servers) where ServerKind.all.contains(where: { $0.id == id }) {
            let options = s["options"] as? [String: Any] ?? [:]
            v.servers[id] = .init(
                enabled: s["enabled"] as? Bool ?? true, path: s["path"] as? String,
                options: options.isEmpty ? nil : pretty(options))
        }
        for (name, s) in all(o.snippets) {
            let fields = s.filter { $0.key != "enabled" }
            v.snippets[name] = .init(
                enabled: s["enabled"] as? Bool ?? true, fields: fields.isEmpty ? nil : pretty(fields))
        }
        return v
    }
    static func write(_ v: Values) -> String {
        var o: [String: Any] = [
            "theme": v.theme.rawValue,
            "fontSize": v.fontSize == v.fontSize.rounded() ? Int(v.fontSize) as Any : Double(v.fontSize),
            "inlayHints": v.inlayHints,
        ]
        let l = v.languages.filter { $0.value != .init() }.mapValues { l in
            var o: [String: Any] = [:]
            if let e = l.extensions { o["extensions"] = e }
            if !l.formatOnSave { o["formatOnSave"] = false }
            return o
        }
        let s = v.servers.filter { $0.value != .init() }.mapValues { s in
            var o: [String: Any] = [:]
            if !s.enabled { o["enabled"] = false }
            if let p = s.path { o["path"] = p }
            if s.options != nil { o["options"] = s.values }
            return o
        }
        if !v.updateGrammars { o["updateGrammars"] = false }
        if !l.isEmpty { o["languages"] = l }
        if !s.isEmpty { o["servers"] = s }
        if !v.builtInSnippets { o["builtInSnippets"] = false }
        let n = v.snippets.filter { $0.value != .init() }.mapValues { s in
            s.enabled ? s.values : s.values.merging(["enabled": false]) { $1 }
        }
        if !n.isEmpty { o["snippets"] = n }
        return pretty(o)
    }
    static func pretty(_ o: [String: Any]) -> String {
        (try? JSONSerialization.data(
            withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])).map {
                String(decoding: $0, as: UTF8.self)
            } ?? "{}"
    }
    /// Extensions without dots, spaces or repeats.
    static func clean(_ e: [String]) -> [String] {
        var seen: Set<String> = []
        return e.map { $0.trimmingCharacters(in: .init(charactersIn: ". \t")).lowercased() }.filter {
            !$0.isEmpty && seen.insert($0).inserted
        }
    }
}

extension [String: Any] {
    /// Everything in `o` on top of this, object by object.
    func merged(with o: [String: Any]) -> [String: Any] {
        merging(o) { a, b in
            if let a = a as? [String: Any], let b = b as? [String: Any] { a.merged(with: b) } else { b }
        }
    }
}
