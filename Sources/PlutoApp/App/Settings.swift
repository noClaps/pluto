import AppKit

/// What the user can change, kept in `~/.config/pluto/settings.json`. Everything else is set in the source.
enum Settings {
    enum Appearance: String, CaseIterable { case system, light, dark }
    struct ForLanguage: Equatable { var extensions: [String]?, formatOnSave = true }
    struct ForServer: Equatable {
        var enabled = true, path: String?
        /// A JSON object handed to the server, as text so two of them can be compared.
        var options: String?
        var values: [String: Any] { options.flatMap { JSON(data: Data($0.utf8)).raw as? [String: Any] } ?? [:] }
    }
    /// A snippet of the user's, or what is different about one that Pluto brings.
    struct ForSnippet: Equatable {
        /// Fields as in `.pluto/snippets.json`, as text so two of them can be compared.
        var enabled = true, fields: String?
        var values: [String: Any] { fields.flatMap { JSON(data: Data($0.utf8)).raw as? [String: Any] } ?? [:] }
    }
    struct Values: Equatable {
        var theme = Appearance.system, fontSize: CGFloat = 14, inlayHints = false, updateGrammars = true,
            languages: [String: ForLanguage] = [:], servers: [String: ForServer] = [:], builtInSnippets = true,
            snippets: [String: ForSnippet] = [:]
    }
    struct Mistake: Error, Equatable { let text: String }

    static let changed = Notification.Name("PlutoSettingsChanged"), fontChanged = Notification.Name("PlutoFontChanged")
    /// Follows a link, so a file kept elsewhere stays where it is.
    static let url =
        (ProcessInfo.processInfo.environment["PLUTO_STATE"].map { URL(filePath: $0) }
        ?? .homeDirectory.appending(path: ".config/pluto")).appending(path: "settings.json").resolvingSymlinksInPath()
    /// The last settings without a mistake.
    private(set) static var values = Values()
    /// What is wrong with the file, if anything.
    private(set) static var mistake: String?
    private static var watcher: Watcher?, seen: Data?

    static var fontSize: CGFloat {
        get { values.fontSize }
        set { change { $0.fontSize = min(40, max(8, newValue)) } }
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
    static func language(_ id: String) -> ForLanguage { values.languages[id] ?? .init() }
    static func server(_ id: String) -> ForServer { values.servers[id] ?? .init() }

    // MARK: File
    static func start() {
        load()
        watcher = Watcher(url.deletingLastPathComponent()) {
            if $0.contains(where: { $0.hasSuffix("/" + url.lastPathComponent) }) { load() }
        }
    }
    static func load() {
        let d = try? Data(contentsOf: url)
        guard d != seen else { return }
        seen = d
        do {
            let v = try d.map(read) ?? .init()
            mistake = nil
            use(v)
        } catch {
            mistake = (error as? Mistake)?.text ?? error.localizedDescription
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }
    /// Changes the settings and the file. A file with a mistake is left alone, because writing it would lose what the user typed.
    static func change(_ f: (inout Values) -> Void) {
        var v = values
        f(&v)
        guard v != values else { return }
        if mistake == nil {
            let d = write(v)
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try d.write(to: url, options: .atomic)
                seen = d
            } catch { NSApp.presentError(error) }
        }
        use(v)
    }
    private static func use(_ v: Values) {
        let old = values
        values = v
        NSApp?.appearance = v.theme == .system ? nil : NSAppearance(named: v.theme == .dark ? .darkAqua : .aqua)
        if old.fontSize != v.fontSize { NotificationCenter.default.post(name: fontChanged, object: nil) }
        if old.languages.mapValues(\.extensions) != v.languages.mapValues(\.extensions) {
            Core.addLanguages()
            Document.all.forEach { $0.extensionsChanged() }
        }
        if old.servers != v.servers { Toolbox.shared.settingsChanged() }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func read(_ d: Data) throws -> Values {
        let raw: Any
        do { raw = try JSONSerialization.jsonObject(with: d) } catch {
            let e = error as NSError
            throw Mistake(text: (e.userInfo[NSDebugDescriptionErrorKey] as? String ?? e.localizedDescription))
        }
        func object(_ v: Any, _ at: String, _ keys: [String]? = nil) throws -> [String: Any] {
            guard let o = v as? [String: Any] else {
                throw Mistake(text: "\(at.isEmpty ? "The file" : at) must be an object in { }.")
            }
            if let keys, let k = o.keys.sorted().first(where: { !keys.contains($0) }) {
                throw Mistake(text: "\(at.isEmpty ? "" : at + ".")\(k) is not a setting.")
            }
            return o
        }
        func bool(_ v: Any?, _ at: String, _ or: Bool) throws -> Bool {
            guard let v else { return or }
            guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                throw Mistake(text: "\(at) must be true or false.")
            }
            return n.boolValue
        }
        let o = try object(
            raw, "",
            [
                "theme", "fontSize", "inlayHints", "updateGrammars", "languages", "servers", "builtInSnippets",
                "snippets",
            ])
        var v = Values()
        if let t = o["theme"] {
            guard let a = (t as? String).flatMap(Appearance.init) else {
                throw Mistake(text: "theme must be “system”, “light” or “dark”.")
            }
            v.theme = a
        }
        if let s = o["fontSize"] {
            guard let n = s as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), 8...40 ~= n.doubleValue else {
                throw Mistake(text: "fontSize must be a number from 8 to 40.")
            }
            v.fontSize = n.doubleValue
        }
        v.inlayHints = try bool(o["inlayHints"], "inlayHints", false)
        v.updateGrammars = try bool(o["updateGrammars"], "updateGrammars", true)
        for (id, l) in try o["languages"].map({ try object($0, "languages") }) ?? [:] {
            guard Language.all.contains(where: { $0.id == id && !$0.name.isEmpty }) else {
                throw Mistake(text: "languages.\(id) is not a language Pluto knows.")
            }
            let l = try object(l, "languages." + id, ["extensions", "formatOnSave"])
            var x = ForLanguage()
            x.formatOnSave = try bool(l["formatOnSave"], "languages.\(id).formatOnSave", true)
            if let e = l["extensions"] {
                guard let e = e as? [String] else {
                    throw Mistake(text: "languages.\(id).extensions must be a list of texts.")
                }
                x.extensions = clean(e)
            }
            v.languages[id] = x
        }
        for (id, s) in try o["servers"].map({ try object($0, "servers") }) ?? [:] {
            guard ServerKind.all.contains(where: { $0.id == id }) else {
                throw Mistake(text: "servers.\(id) is not a server Pluto knows.")
            }
            let s = try object(s, "servers." + id, ["enabled", "path", "options"])
            var x = ForServer()
            x.enabled = try bool(s["enabled"], "servers.\(id).enabled", true)
            if let p = s["path"] {
                guard let p = p as? String else { throw Mistake(text: "servers.\(id).path must be a text.") }
                x.path = p.isEmpty ? nil : p
            }
            if let p = s["options"] {
                let o = try object(p, "servers.\(id).options")
                x.options = o.isEmpty ? nil : pretty(o)
            }
            v.servers[id] = x
        }
        v.builtInSnippets = try bool(o["builtInSnippets"], "builtInSnippets", true)
        for (name, s) in try o["snippets"].map({ try object($0, "snippets") }) ?? [:] {
            let at = "snippets." + name
            var s = try object(s, at, ["enabled"] + UserSnippet.fields)
            var x = ForSnippet()
            x.enabled = try bool(s.removeValue(forKey: "enabled"), at + ".enabled", true)
            x.fields = s.isEmpty ? nil : pretty(s)
            guard UserSnippet.builtIn[name] != nil || UserSnippet(name, JSON(s)) != nil else {
                throw Mistake(text: "\(at) needs a “prefix” and a “body” that work.")
            }
            v.snippets[name] = x
        }
        return v
    }
    static func write(_ v: Values) -> Data {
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
        return Data((pretty(o) + "\n").utf8)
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
