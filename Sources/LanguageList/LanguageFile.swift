import Foundation

/// What `languages.json` says. Reading it finds every mistake and names the entry and the field.
public struct LanguageFile {
    public private(set) var languages: [Language] = []
    /// Logos of files that are not in a language of their own come first, so that `Cargo.toml` can look different from other TOML.
    public private(set) var logos: [FileLogo] = []

    public struct Mistakes: Error, CustomStringConvertible {
        public let all: [String]
        public var description: String { all.joined(separator: "\n") }
    }
    public static let queryKinds = ["highlights", "injections", "folds", "locals", "symbols"]
    private static let hosts = ["https://github.com/", "https://gitlab.com/", "https://codeberg.org/"]

    /// A list from a newer Pluto can have fields this one does not know. With `lenient` they are left out instead of being mistakes.
    /// Only tests may name sources that are on this Mac.
    public init(_ data: Data, lenient: Bool = false, local: Bool = false) throws {
        let r = Reader(lenient: lenient, local: local)
        let json: Any
        do { json = try JSONSerialization.jsonObject(with: data) } catch {
            throw Mistakes(all: [
                "it is not valid JSON: \((error as NSError).userInfo[NSDebugDescriptionErrorKey] ?? error.localizedDescription)"
            ])
        }
        let top = Fields(json, "", r)
        let entries = top.object("languages")
        for id in entries.keys.sorted() { read(id, Fields(entries[id]!, "languages.\(id)", r)) }
        let icons = top.object("icons", optional: true)
        var others: [FileLogo] = []
        for id in icons.keys.sorted() {
            let f = Fields(icons[id]!, "icons.\(id)", r)
            var l = Self.logo(id, f)
            l.extensions = f.words("extensions", optional: true)
            l.filenames = f.words("filenames", optional: true)
            if l.extensions.isEmpty, l.filenames.isEmpty {
                f.wrong("extensions", "or filenames has to say which files it is for")
            }
            f.done()
            others.append(l)
        }
        top.done()
        logos = others + logos
        compare(r, others)
        if !r.mistakes.isEmpty { throw Mistakes(all: r.mistakes) }
    }

    private mutating func read(_ id: String, _ f: Fields) {
        if !Self.plain(id) { f.wrong("", "can only have a-z, 0-9 and _ in its id") }
        var l = Language(id: id)
        l.name = f.string("name")
        l.extensions = f.words("extensions")
        l.filenames = f.words("filenames", optional: true)
        l.aliases = f.words("aliases", optional: true)
        l.interpreters = f.words("interpreters", optional: true)
        if l.interpreters.contains(where: { $0.contains("/") || ($0.last?.isNumber ?? true) }) {
            f.wrong("interpreters", "must be names without a folder or a version")
        }
        if l.extensions.contains(where: { $0.hasPrefix(".") || $0 != $0.lowercased() }) {
            f.wrong("extensions", "must be lowercase and without the dot")
        }
        if let c = f.fields("comment", optional: true) {
            l.lineComment = c.has("line") ? c.string("line") : nil
            let b = c.words("block", optional: true)
            if b.count == 2 {
                l.blockComment = (b[0], b[1])
            } else if !b.isEmpty {
                c.wrong("block", "must be the start and the end")
            }
            if l.lineComment == nil, b.isEmpty { c.wrong("line", "or block is missing") }
            c.done()
        }
        let pairs = f.words("pairs")
        if pairs.contains(where: { $0.utf16.count != 2 }) {
            f.wrong("pairs", "must be texts of two characters, such as “()”")
        }
        l.pairs = pairs.joined()
        l.prose = f.bool("prose")
        l.closesTags = f.bool("closesTags")
        l.tabs = f.bool("tabs")
        l.spaces = f.bool("spaces")
        var logo: FileLogo?
        if f.isText("icon") {
            logo = FileLogo(name: id)
            logo?.url = Self.picture("icon", f)
        } else if let i = f.fields("icon") {
            logo = Self.logo(id, i)
            i.done()
        }
        if var logo {
            logo.extensions = l.extensions
            logo.filenames = l.filenames
            logos.append(logo)
        }
        l.parts = [Self.part(id, f)]
        let more = f.object("parts", optional: true)
        for p in more.keys.sorted() {
            let g = Fields(more[p]!, f.path + ".parts.\(p)", f.reader)
            if !Self.plain(p) { g.wrong("", "can only have a-z, 0-9 and _ in its id") }
            l.parts.append(Self.part(p, g))
            g.done()
        }
        for (i, s) in f.list("servers", optional: true).enumerated() {
            l.servers.append(Self.server(Fields(s, f.path + ".servers[\(i)]", f.reader), id))
        }
        f.done()
        languages.append(l)
        for p in l.parts.dropFirst() {
            var inner = Language(id: p.id)
            inner.pairs = l.pairs
            languages.append(inner)
        }
    }
    private static func plain(_ s: String) -> Bool { s.wholeMatch(of: #/[a-z0-9_]+/#) != nil }
    /// Stays inside the folder it is looked up in, and is not an option of a program.
    private static func isInside(_ s: String) -> Bool {
        s.wholeMatch(of: #/[A-Za-z0-9._\-\/]+/#) != nil && !s.hasPrefix("-") && !s.hasPrefix("/")
            && !s.split(separator: "/").contains("..")
    }

    private static func part(_ id: String, _ f: Fields) -> Part {
        var p = Part(id: id)
        if let g = f.fields("grammar") {
            p.url = g.string("url")
            let host =
                hosts.first { p.url.hasPrefix($0) }
                ?? (f.reader.local && p.url.hasPrefix("file:///") ? "file:///" : nil)
            if !p.url.isEmpty, host.map({ isInside(String(p.url.dropFirst($0.count))) }) != true {
                g.wrong("url", "must be a repository on GitHub, GitLab or Codeberg")
            }
            p.revision = g.string("revision")
            if !p.revision.isEmpty, p.revision.wholeMatch(of: #/[0-9a-f]{40}/#) == nil {
                g.wrong("revision", "must be a whole commit, which has 40 characters")
            }
            // Only for looking for newer commits.
            if g.has("branch"), !isInside(g.string("branch")) {
                g.wrong("branch", "must be a branch of the repository")
            }
            p.folder = g.has("folder") ? g.string("folder") : "."
            if !isInside(p.folder) { g.wrong("folder", "must be a folder of the repository") }
            g.done()
        }
        if let q = f.fields("queries") {
            for k in queryKinds {
                p.queries[k] = q.has(k) || k == "highlights" ? q.oneOrMore(k) : nil
                for a in p.queries[k] ?? [] where a.contains("://") && !a.contains(" ") && !address(a, f.reader) {
                    q.wrong(k, "has an address that is not https: \(a)")
                }
            }
            q.done()
        }
        p.example = f.words("example").map { $0 + "\n" }.joined()
        return p
    }
    private static func address(_ s: String, _ r: Reader) -> Bool {
        s.wholeMatch(of: #/https:\/\/[^\s"\\\[\]{}]+/#) != nil || r.local && s.hasPrefix("file:///")
    }
    private static func picture(_ k: String, _ f: Fields) -> String {
        let s = f.string(k)
        if !s.isEmpty, !address(s, f.reader) || !s.hasSuffix(".svg") {
            f.wrong(k, "must be the https address of an SVG")
        }
        return s
    }
    private static func logo(_ name: String, _ f: Fields) -> FileLogo {
        var l = FileLogo(name: name)
        if !isInside(name) || name.contains("/") { f.wrong("", "cannot be the name of a file") }
        if f.has("symbol") {
            l.symbol = f.string("symbol")
            return l
        }
        l.url = picture("url", f)
        func colour(_ k: String) -> FileLogo.Colour? {
            guard f.has(k) else { return nil }
            let s = f.string(k)
            if s == "text" { return .text }
            if s.wholeMatch(of: #/#[0-9A-Fa-f]{6}/#) != nil { return .rgb(Int(s.dropFirst(), radix: 16)!) }
            f.wrong(k, "must be “text” or a colour like “#1D63ED”")
            return nil
        }
        l.light = colour("light")
        l.dark = colour("dark")
        return l
    }
    /// Where something comes from, or nil after noting what is wrong.
    private static func install(_ i: Fields) -> LanguageServer.Install? {
        let program = i.string("program")
        if !program.isEmpty, !isInside(program) { i.wrong("program", "must be inside the download") }
        let from = i.string("from")
        if let m = from.wholeMatch(of: #/github:([\w.\-]+\/[\w.\-]+)\/([\w.+*\-]+)/#) {
            return .github(repository: String(m.1), file: String(m.2), program: program)
        } else if let m = from.wholeMatch(of: #/npm:((?:@[\w.\-]+\/)?[\w.\-]+)/#) {
            return .npm(package: String(m.1), program: program)
        } else if let m = from.wholeMatch(of: #/go:([\w.\-]+(?:\/[\w.\-]+)+)/#) {
            return .go(package: String(m.1), program: program)
        } else if !from.isEmpty {
            i.wrong("from", "must be “github:<user>/<repository>/<file>”, “npm:<package>” or “go:<package>”")
        }
        return nil
    }
    private static func server(_ f: Fields, _ id: String) -> LanguageServer {
        var s = LanguageServer(name: f.string("name"))
        if !s.name.isEmpty, !isInside(s.name) || s.name.contains("/") {
            f.wrong("name", "cannot be the name of a folder")
        }
        s.languageId = f.has("languageId") ? f.string("languageId") : id
        s.command = f.words("command")
        if f.has("command"), s.command.first?.isEmpty != false { f.wrong("command", "must start with a program") }
        switch f.take("minimumVersion") {
        case nil: break
        case let n as NSNumber where !Reader.isBool(n) && n.intValue > 0 && Double(n.intValue) == n.doubleValue:
            s.minimumVersion = n.intValue
        default: f.wrong("minimumVersion", "must be a whole number, such as 7")
        }
        if let i = f.fields("install", optional: true) {
            s.install = install(i)
            i.done()
        }
        for (k, h) in f.list("helpers", optional: true).enumerated() {
            guard let h = h as? [String: Any] else {
                f.wrong("helpers", "must be objects")
                continue
            }
            let i = Fields(h, f.path + ".helpers[\(k)]", f.reader)
            switch install(i) {
            case .github(_, _, let program)? where program.contains("/"):
                i.wrong("program", "must be a name without a folder")
            case let one?:
                if case .github = one { s.helpers.append(one) } else { i.wrong("from", "must be on GitHub") }
            case nil: break
            }
            i.done()
        }
        if let n = f.fields("needs", optional: true) {
            s.needs = (n.string("program"), n.string("advice"))
            n.done()
        }
        s.formats = f.bool("formats")
        s.ownHome = f.bool("ownHome")
        s.settings = f.object("settings", optional: true)
        s.options = f.object("options", optional: true)
        s.section = f.has("section") ? f.string("section") : nil
        f.done()
        return s
    }

    /// What only shows when entries are compared.
    private func compare(_ r: Reader, _ others: [FileLogo]) {
        func once(_ what: String, _ all: [(String, String)]) {
            var seen: [String: String] = [:]
            for (value, id) in all {
                if let first = seen[value] {
                    r.mistakes.append("\(id): \(what) “\(value)” is already used by \(first)")
                } else {
                    seen[value] = id
                }
            }
        }
        let named = languages.filter { !$0.name.isEmpty }
        once("the id", languages.map { ($0.id, "languages.\($0.id)") } + others.map { ($0.name, "icons.\($0.name)") })
        once("the extension", named.flatMap { l in l.extensions.map { ($0, "languages.\(l.id)") } })
        once("the file name", named.flatMap { l in l.filenames.map { ($0, "languages.\(l.id)") } })
        once("the interpreter", named.flatMap { l in l.interpreters.map { ($0, "languages.\(l.id)") } })
        once("the extension", others.flatMap { l in l.extensions.map { ($0, "icons.\(l.name)") } })
        once("the file name", others.flatMap { l in l.filenames.map { ($0, "icons.\(l.name)") } })
        var servers: [String: (String, String)] = [:]
        for l in named {
            for s in l.servers {
                if let first = servers[s.name], first.1 != s.shared {
                    r.mistakes.append(
                        "languages.\(l.id).servers: \(s.name) is described differently in languages.\(first.0), but one copy of it serves both"
                    )
                } else if servers[s.name] == nil {
                    servers[s.name] = (l.id, s.shared)
                }
            }
        }
    }
}

final class Reader {
    let lenient: Bool, local: Bool
    var mistakes: [String] = []
    init(lenient: Bool, local: Bool) {
        self.lenient = lenient
        self.local = local
    }
    static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
}
/// One object of the file. Each field is taken out once, and `done` complains about the ones nobody asked for.
final class Fields {
    let path: String, reader: Reader
    private let all: [String: Any]
    private var taken: Set<String> = []
    init(_ v: Any, _ p: String, _ r: Reader) {
        path = p
        reader = r
        all = v as? [String: Any] ?? [:]
        if !(v is [String: Any]) { wrong("", "must be an object") }
    }
    private func name(_ k: String) -> String { path.isEmpty ? k : k.isEmpty ? path : path + "." + k }
    func wrong(_ k: String, _ why: String) { reader.mistakes.append(name(k) + " " + why) }
    func missing(_ k: String) { wrong(k, "is missing") }
    func has(_ k: String) -> Bool { all[k] != nil }
    func isText(_ k: String) -> Bool { all[k] is String }
    func take(_ k: String) -> Any? {
        taken.insert(k)
        return all[k]
    }
    private func take<T>(_ k: String, _ what: String, optional: Bool) -> T? {
        guard let v = take(k) else {
            if !optional { missing(k) }
            return nil
        }
        guard let t = v as? T else {
            wrong(k, "must be \(what)")
            return nil
        }
        return t
    }
    func string(_ k: String) -> String {
        guard let s: String = take(k, "a text", optional: false) else { return "" }
        if s.isEmpty { wrong(k, "is empty") }
        return s
    }
    func words(_ k: String, optional: Bool = false) -> [String] { take(k, "a list of texts", optional: optional) ?? [] }
    /// A text on its own, or a list of them.
    func oneOrMore(_ k: String) -> [String] {
        if isText(k) { return [string(k)] }
        return take(k, "a text or a list of texts", optional: false) ?? []
    }
    func list(_ k: String, optional: Bool = false) -> [Any] { take(k, "a list", optional: optional) ?? [] }
    func object(_ k: String, optional: Bool = false) -> [String: Any] {
        take(k, "an object", optional: optional) ?? [:]
    }
    func fields(_ k: String, optional: Bool = false) -> Fields? {
        guard let v = take(k) else {
            if !optional { missing(k) }
            return nil
        }
        return Fields(v, name(k), reader)
    }
    /// False when it is left out.
    func bool(_ k: String) -> Bool {
        guard let v = take(k) else { return false }
        guard let n = v as? NSNumber, Reader.isBool(n) else {
            wrong(k, "must be true or false")
            return false
        }
        return n.boolValue
    }
    func done() {
        if !reader.lenient {
            for k in all.keys.sorted() where !taken.contains(k) { wrong(k, "is not a field Pluto knows") }
        }
    }
}
