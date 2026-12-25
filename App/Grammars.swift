import AppKit
import CryptoKit
import PlutoCore
import TreeSitter

/// The grammars and queries that Pluto downloaded. None comes with Pluto: it asks about a language when a file first needs it, and
/// the core downloads and compiles what `languages.json` names. Once a day Pluto reads the newest version of that file, and asks
/// again about a language that changed.
enum Grammars {
    static let languages = Language.all.filter { !$0.name.isEmpty }.map(\.id), prefix = "grammar-"
    static func kind(_ id: String) -> ServerKind { .init(id: prefix + id, own: ["parser"]) }
    static func installed(_ id: String) -> URL? { Toolbox.shared.installed(kind(id)) }
    private static func title(_ id: String) -> String { Language.all.first { $0.id == id }?.name ?? id }
    /// How the status bar calls it.
    static func name(_ kind: String) -> String? {
        kind.hasPrefix(prefix) ? "highlighting for " + title(String(kind.dropFirst(prefix.count))) : nil
    }

    // MARK: Using
    private static let lock = NSLock()
    private static var grammars: [String: OpaquePointer] = [:]
    /// The folders in use, by grammar.
    private static var folders: [String: URL] = [:]
    /// Whether Pluto quit unexpectedly twice with these, so that none is used.
    private(set) static var setAside = false
    private static let atStart: Void = {
        let found = languages.compactMap { id in installed(id).map { (id, $0) } }
        guard !found.isEmpty else { return }
        guard !countsStarts || mayUse(found.map { "\($0.0) \($0.1.lastPathComponent)" }.joined(separator: ", ")) else {
            setAside = true
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { settled() }
        for (id, f) in found { use(id, f) }
    }()
    /// Reads what was downloaded before. On the main thread, before anything else asks.
    static func load() { _ = atStart }
    static func grammar(_ id: String) -> OpaquePointer? {
        lock.withLock { grammars[id] }
    }
    static func folder(_ id: String) -> URL? { lock.withLock { folders[id] } }
    /// All of a language's grammars or none. Never replaces one, because open files hold on to it.
    @discardableResult private static func use(_ id: String, _ f: URL) -> Bool {
        let ids = (Language.all.first { $0.id == id }?.parts ?? []).map(\.id)
        let g = ids.compactMap { p in grammar(p) == nil ? load(f, p).map { (p, $0) } : nil }
        guard !ids.isEmpty, g.count == ids.count else { return false }
        lock.withLock {
            for (p, g) in g {
                grammars[p] = g
                folders[p] = f.appending(path: p)
            }
        }
        return true
    }
    private struct About: Decodable { let function: String, example: String }
    private static func about(_ f: URL, _ id: String) -> About? {
        try? JSONDecoder().decode(About.self, from: Data(contentsOf: f.appending(path: "\(id)/part.json")))
    }
    static func load(_ f: URL, _ id: String) -> OpaquePointer? {
        guard let name = about(f, id)?.function,
            let h = dlopen(f.appending(path: "\(id)/parser.dylib").path, RTLD_NOW | RTLD_LOCAL),
            let s = dlsym(h, name),
            let g = unsafeBitCast(s, to: (@convention(c) () -> OpaquePointer?).self)(),
            Int(TREE_SITTER_MIN_COMPATIBLE_LANGUAGE_VERSION)...Int(TREE_SITTER_LANGUAGE_VERSION)
                ~= Int(ts_language_abi_version(g))
        else { return nil }
        return g
    }

    /// Tests turn this off, since they never quit the way the app does.
    static var countsStarts = true
    private static let trying = Toolbox.folder.appending(path: "trying-grammars.json")
    /// Counts starts that did not end well. After two in a row the grammars are set aside until one of them changes or the user wants
    /// them back, so that a bad one cannot keep Pluto from opening.
    static func mayUse(_ versions: String) -> Bool {
        let j = (try? Data(contentsOf: trying)).map(JSON.init(data:))
        let n = j?.versions.string == versions ? j?.starts.int ?? 0 : 0
        guard n < 2 else { return false }
        try? Data(JSON.text(["versions": versions, "starts": n + 1]).utf8).write(to: trying)
        return true
    }
    /// Pluto quit normally or ran for a minute.
    static func settled() { if !setAside { try? FileManager.default.removeItem(at: trying) } }
    private static func useAgain() {
        setAside = false
        settled()
        for id in languages { if let f = installed(id) { use(id, f) } }
        arrived()
    }
    /// For tests.
    static func forget(_ id: String) {
        lock.withLock {
            for p in Language.all.first(where: { $0.id == id })?.parts ?? [] {
                grammars[p.id] = nil
                folders[p.id] = nil
            }
        }
        Syntax.forgetQueries(all: true)
        Document.grammarsChanged()
    }
    static func forgetNewest() { newest = [:] }
    /// Shows a new grammar everywhere at once.
    private static func arrived() {
        Syntax.forgetQueries()
        Core.addLanguages()
        Document.grammarsChanged()
        Toolbox.shared.announce()
    }

    // MARK: Looking for newer ones
    static let ownAddress = URL(string: "https://raw.githubusercontent.com/noClaps/pluto/main/languages.json")!
    static var address = ownAddress
    /// The newest list, as it was read from GitHub. A Pluto that was built with a changed list starts from that one instead.
    private struct Newest: Codable { let builtWith: String, list: String }
    private static let file = Toolbox.folder.appending(path: "languages.json")
    private static let builtWith = SHA256.hash(data: Data(languagesFile.utf8)).map { String(format: "%02x", $0) }
        .joined()
    private static var newest: [String: Language] = {
        guard let n = try? JSONDecoder().decode(Newest.self, from: Data(contentsOf: file)), n.builtWith == builtWith
        else { return [:] }
        return (try? read(Data(n.list.utf8))) ?? [:]
    }()
    private static func read(_ d: Data) throws -> [String: Language] {
        let l = try LanguageFile(d, lenient: true, local: address.isFileURL).languages
        return .init(l.map { ($0.id, $0) }) { a, _ in a }
    }
    /// What to download for a language now.
    static func wanted(_ id: String) -> Language? { newest[id] ?? Language.all.first { $0.id == id } }
    /// Whether the list has something else than what was downloaded.
    static func hasUpdate(_ id: String) -> Bool {
        guard let now = installed(id), let w = wanted(id) else { return false }
        return now.lastPathComponent != "v-" + w.version
    }
    static func start() {
        checkDaily()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in checkDaily() }
    }
    private static func checkDaily() {
        guard Settings.updateGrammars,
            Date().timeIntervalSince(UserDefaults.standard.object(forKey: "checked.grammars") as? Date ?? .distantPast)
                > 86400
        else { return }
        check { if $0 == nil { UserDefaults.standard.set(Date(), forKey: "checked.grammars") } }
    }
    /// Only reads the list. Nothing in it is downloaded before the user agrees.
    static func check(_ done: @escaping (String?) -> Void = { _ in }) {
        var r = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        r.setValue("Pluto", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: r) { data, response, error in
            var found: [String: Language]?
            var why = error?.localizedDescription
            if let data, (response as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? true {
                do { found = try read(data) } catch { why = "\(error)" }
            }
            DispatchQueue.main.async {
                guard let found, let data else {
                    done(why ?? "GitHub gave no answer.")
                    return
                }
                newest = found
                try? FileManager.default.createDirectory(at: Toolbox.folder, withIntermediateDirectories: true)
                try? JSONEncoder().encode(Newest(builtWith: builtWith, list: String(decoding: data, as: UTF8.self)))
                    .write(
                        to: file)
                Toolbox.shared.announce()
                done(nil)
            }
        }.resume()
    }

    // MARK: Asking
    /// Not Now for a first download holds until the settings are used. For an update it is about that version.
    private static func question(for id: String) -> String {
        prefix + id + (installed(id) == nil ? "" : "@" + (wanted(id)?.version ?? ""))
    }
    /// The languages a file is missing: its own, or the ones embedded in it that were on screen.
    private static func missing(_ d: Document) -> [String] {
        guard let l = d.language else { return [] }
        let all = l.grammar == nil ? [l.id] : d.missingLanguages
        return all.filter {
            grammar($0) == nil && (installed($0) == nil || Toolbox.shared.failures[prefix + $0] != nil)
        }
    }
    static func offer(_ d: Document?) -> Intelligence.Offer? {
        guard let d, let own = d.language?.id else { return nil }
        let box = Toolbox.shared
        var ids = missing(d)
        if ids.isEmpty, Settings.updateGrammars, hasUpdate(own) { ids = [own] }
        ids.removeAll { State.shared.declined(question(for: $0)) || box.installing[prefix + $0] != nil }
        if let f = ids.first(where: { box.failures[prefix + $0] != nil }) {
            return .failed([prefix + f], box.failures[prefix + f]!)
        }
        // The program is a question of its own.
        let generated = ids.filter(needGenerator.contains)
        if !generated.isEmpty { ids = generated }
        return ids.isEmpty ? nil : .install(ids.map { prefix + $0 })
    }
    /// Languages whose grammar turned out to come without its parser while there is no tree-sitter program to make it.
    private(set) static var needGenerator: Set<String> = []
    /// True when the user has to be asked about that program instead of being told of a failure.
    static func asksForGenerator(_ kind: String, _ error: String) -> Bool {
        guard kind.hasPrefix(prefix), error == "The tree-sitter program is missing.",
            Toolbox.shared.availability(.treeSitter) == .missing
        else { return false }
        needGenerator.insert(String(kind.dropFirst(prefix.count)))
        return true
    }
    /// What the button of a question says.
    static func verb(_ kinds: [String]) -> String {
        kinds.contains { needGenerator.contains(String($0.dropFirst(prefix.count))) }
            ? "Install" : isUpdate(kinds[0]) ? "Update" : "Download"
    }
    static func isUpdate(_ kind: String) -> Bool { installed(String(kind.dropFirst(prefix.count))) != nil }
    static func question(_ kinds: [String]) -> String {
        let ids = kinds.map { String($0.dropFirst(prefix.count)) }
        if ids.contains(where: needGenerator.contains) {
            let all = ids.map(title).formatted(.list(type: .and).locale(.init(identifier: "en_GB")))
            return "Install tree-sitter too? The grammar for \(all) comes without its parser, which tree-sitter makes."
        }
        return
            "\(isUpdate(kinds[0]) ? "Update" : "Download") highlighting for \(ids.map(title).formatted(.list(type: .and).locale(.init(identifier: "en_GB"))))? Pluto gets the source from GitHub and compiles it on this Mac."
    }
    /// The user agreed to these.
    static func install(_ ids: [String]) {
        ids.forEach { State.shared.accept(question(for: $0)) }
        Toolbox.shared.forget(failure: ids.map { prefix + $0 })
        let all = ids.compactMap(wanted)
        Toolbox.shared.whenReady { _ in
            let generator =
                all.contains { needGenerator.contains($0.id) } && Toolbox.shared.availability(.treeSitter) == .missing
            Toolbox.shared.install(
                (generator ? [.treeSitter] : [])
                    + all.map { l in
                        var k = kind(l.id)
                        k.source = source(l)
                        return k
                    })
        }
    }
    static func source(_ l: Language) -> [String: Any] {
        [
            "kind": "grammars", "version": l.version, "checker": checker?.path ?? "/nonexistent",
            // What Pluto was built with is known to work with it.
            "compare": l.version != Language.all.first { $0.id == l.id }?.version,
            "parts": l.parts.map { $0.source.merging(["example": $0.example]) { a, _ in a } },
        ]
    }
    static func decline(_ ids: [String]) {
        State.shared.decline(ids.map(question(for:)))
        Toolbox.shared.forget(failure: ids.map { prefix + $0 })
    }
    /// A first download is used at once. An update waits for the next start.
    static func updated(_ kind: String) {
        guard kind.hasPrefix(prefix) else { return }
        let id = String(kind.dropFirst(prefix.count))
        needGenerator.remove(id)
        guard !setAside else { return }
        if grammar(id) == nil, let f = installed(id), use(id, f) { arrived() }
    }
    /// What the settings say about a language, and what their button does.
    static func state(_ id: String) -> (text: String, button: String?, action: () -> Void) {
        let box = Toolbox.shared
        let now = installed(id)
        let verb = now == nil ? "Download" : "Update"
        if let p = box.installing[prefix + id] {
            return ("\(verb.dropLast(verb == "Update" ? 1 : 0))ing… \(Int(p * 100))%", nil, {})
        }
        let get = { install([id]) }
        if let f = box.failures[prefix + id] {
            return ("\(verb.dropLast(verb == "Update" ? 1 : 0))ing failed: \(f)", verb, get)
        }
        if needGenerator.contains(id) { return ("Needs tree-sitter", "Install", get) }
        if now == nil { return ("Not downloaded", verb, get) }
        if hasUpdate(id) { return ("Update available", verb, get) }
        if setAside { return ("Off, because Pluto quit unexpectedly twice", "Turn On", useAgain) }
        return (
            folder(id)?.deletingLastPathComponent().lastPathComponent == now?.lastPathComponent
                ? "Downloaded" : "Updated. Used from Pluto’s next start.", nil, {}
        )
    }

    // MARK: Checking
    /// The program that tries a new grammar out, so that a bad one can only crash that.
    static let checker: URL? = [
        Bundle.main.executableURL, Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "Pluto"),
        Bundle(for: Toolbox.self).bundleURL.deletingLastPathComponent().appending(path: "Pluto"),
    ]
    .compactMap { $0 }.first {
        $0.lastPathComponent == "Pluto" && FileManager.default.isExecutableFile(atPath: $0.path)
    }
    /// What is wrong with a new grammar, if anything.
    /// With the folder of the one in use, it also has to know the same names, since Pluto looks for some parts of a file by them.
    static func problem(_ f: URL, _ id: String, inUse: URL? = nil) -> String? {
        guard let new = load(f, id), let text = about(f, id)?.example, let parser = ts_parser_new() else {
            return "The grammar could not be loaded."
        }
        defer { ts_parser_delete(parser) }
        var queries: [String: Query] = [:]
        for k in LanguageFile.queryKinds {
            let text = Query.read(f.appending(path: id), k)
            if text.isEmpty { continue }
            guard let q = Query(id, k, text, new) else { return "Its \(k) query does not fit the grammar." }
            if let u = q.unknown.sorted().first { return "Its \(k) query uses #\(u), which Pluto does not know." }
            queries[k] = q
        }
        guard let colours = queries["highlights"] else { return "It has no highlights query." }
        func tree(_ g: OpaquePointer, _ s: String) -> OpaquePointer? {
            ts_parser_set_language(parser, g)
                ? ts_parser_parse_string_encoding(
                    parser, nil, Array(s.utf16).withUnsafeBytes { Array($0.bindMemory(to: CChar.self)) },
                    UInt32(s.utf16.count * 2), TSInputEncodingUTF16LE) : nil
        }
        func names(_ n: TSNode) -> Set<String> { n.namedChildren.reduce([n.type]) { $0.union(names($1)) } }
        guard let b = tree(new, text) else { return "It does not parse." }
        defer { ts_tree_delete(b) }
        let root = ts_tree_root_node(b)
        if ts_node_has_error(root) { return "It finds mistakes where there are none." }
        if let now = inUse.flatMap({ load($0, id) }), let a = tree(now, text) {
            defer { ts_tree_delete(a) }
            if let gone = names(ts_tree_root_node(a)).subtracting(names(root)).sorted().first {
                return "It no longer has \(gone)."
            }
        }
        if colours.matches(root, in: .init(location: 0, length: text.utf16.count), of: text as NSString).isEmpty {
            return "It gives no colours."
        }
        // Files are often half typed, which must not crash or hang either.
        for n in stride(from: 0, to: text.count, by: max(1, text.count / 200)) {
            if let t = tree(new, String(text.prefix(n))) { ts_tree_delete(t) }
        }
        return nil
    }
}
/// What the program does when Pluto asks it to try out a new grammar.
public func checkGrammar(_ folder: String, _ id: String, inUse: String?) -> Never {
    if let p = Grammars.problem(URL(filePath: folder), id, inUse: inUse.map { URL(filePath: $0) }) {
        FileHandle.standardError.write(Data((p + "\n").utf8))
        exit(1)
    }
    exit(0)
}
/// Downloads and compiles every language of a list into a folder, for the tests and the weekly update. Several at a time, and only what
/// changed. Prints a line for each one that failed.
public func installGrammars(_ list: String, _ folder: String) -> Never {
    setvbuf(stdout, nil, _IOLBF, 0)
    let all: [Language]
    do { all = try LanguageFile(Data(contentsOf: URL(filePath: list))).languages.filter { !$0.parts.isEmpty } } catch {
        print(error)
        exit(1)
    }
    let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    let generator =
        path.split(separator: ":").map { "\($0)/tree-sitter" }.first(where: FileManager.default.isExecutableFile) ?? ""
    let lock = NSLock()
    var failed = false
    DispatchQueue.concurrentPerform(iterations: all.count) { i in
        let source = Grammars.source(all[i]).merging(["generator": generator]) { $1 }
        let error = Core.take(
            pluto_install(
                JSON.text(source), URL(filePath: folder).appending(path: Grammars.prefix + all[i].id).path, path,
                { _, _ in }, nil))
        if let error {
            lock.withLock { failed = true }
            print("\(all[i].id): \(error)")
        }
    }
    exit(failed ? 1 : 0)
}
