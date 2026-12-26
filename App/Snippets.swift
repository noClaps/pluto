import AppKit

/// A template in the syntax VS Code and language servers share: $1, ${1:text}, ${1|a,b|}, ${1/regex/format/flags}, $NAME.
struct Snippet {
    struct Transform {
        let regex: NSRegularExpression, format: [Piece], all: Bool
        enum Piece {
            case text(String)
            case group(Int, String, String, String)
        }
    }
    indirect enum Part {
        case text(String)
        case stop(Int, [Part], [String], Transform?)
        case variable(String, [Part], Transform?)
    }
    struct Stop { var index: Int, range: NSRange, choices: [String] = [], transform: Transform? = nil }
    let parts: [Part]
    init(_ s: String) {
        var p = Parser(s: Array(s))
        parts = p.parts(until: nil)
    }

    private struct Parser {
        let s: [Character]
        var i = 0
        var now: Character? { i < s.count ? s[i] : nil }
        mutating func parts(until end: Character?) -> [Part] {
            var out: [Part] = []
            var text = ""
            func flush() {
                if !text.isEmpty {
                    out.append(.text(text))
                    text = ""
                }
            }
            while let c = now, c != end {
                if c == "\\", i + 1 < s.count, "$}\\".contains(s[i + 1]) {
                    text.append(s[i + 1])
                    i += 2
                    continue
                }
                if c == "$" {
                    let from = i
                    if let p = placeholder() {
                        flush()
                        out.append(p)
                        continue
                    }
                    i = from
                }
                text.append(c)
                i += 1
            }
            flush()
            return out
        }
        private mutating func take(_ ok: (Character) -> Bool) -> String {
            var t = ""
            while let c = now, ok(c) {
                t.append(c)
                i += 1
            }
            return t
        }
        private mutating func placeholder() -> Part? {
            i += 1
            let braced = now == "{"
            if braced { i += 1 }
            let digits = take { $0.isASCII && $0.isNumber }
            let name = digits.isEmpty ? take { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) } : ""
            guard !digits.isEmpty || !name.isEmpty else { return nil }
            func make(_ p: [Part], _ c: [String] = [], _ t: Transform? = nil) -> Part {
                Int(digits).map { .stop($0, p, c, t) } ?? .variable(name, p, t)
            }
            guard braced else { return make([]) }
            switch now {
            case "}":
                i += 1
                return make([])
            case ":":
                i += 1
                let p = parts(until: "}")
                guard now == "}" else { return nil }
                i += 1
                return make(p)
            case "|":
                i += 1
                var all: [String] = []
                var t = ""
                while let c = now, c != "|" {
                    if c == "\\", i + 1 < s.count {
                        t.append(s[i + 1])
                        i += 2
                    } else if c == "," {
                        all.append(t)
                        t = ""
                        i += 1
                    } else {
                        t.append(c)
                        i += 1
                    }
                }
                all.append(t)
                i += 1
                guard now == "}" else { return nil }
                i += 1
                return make([.text(all[0])], all)
            case "/":
                i += 1
                guard let r = until("/"), let f = until("/"), let o = until("}"),
                    let re = try? NSRegularExpression(pattern: r, options: o.contains("i") ? .caseInsensitive : [])
                else { return nil }
                return make([], [], .init(regex: re, format: Self.format(f), all: o.contains("g")))
            default: return nil
            }
        }
        private mutating func until(_ end: Character) -> String? {
            var t = ""
            var deep = 0
            while let c = now {
                if c == "\\", i + 1 < s.count {
                    if s[i + 1] == "/" {
                        t.append("/")
                    } else {
                        t.append(c)
                        t.append(s[i + 1])
                    }
                    i += 2
                    continue
                }
                if end == "/", c == "{" { deep += 1 } else if end == "/", c == "}" { deep -= 1 }
                if c == end, deep <= 0 {
                    i += 1
                    return t
                }
                t.append(c)
                i += 1
            }
            return nil
        }
        static func format(_ f: String) -> [Transform.Piece] {
            let re = try! NSRegularExpression(
                pattern: #"\$(\d+)|\$\{(\d+)(?::/(\w+)|:\+([^}]*)|:\?([^:}]*):([^}]*)|:-?([^}]*))?\}"#)
            let n = f as NSString
            var out: [Transform.Piece] = []
            var at = 0
            for m in re.matches(in: f, range: .init(location: 0, length: n.length)) {
                func g(_ i: Int) -> String? {
                    let r = m.range(at: i)
                    return r.location == NSNotFound ? nil : n.substring(with: r)
                }
                if m.range.location > at {
                    out.append(.text(n.substring(with: .init(location: at, length: m.range.location - at))))
                }
                at = m.range.upperBound
                out.append(.group(Int(g(1) ?? g(2)!)!, g(3) ?? "", g(4) ?? g(5) ?? "\0", g(6) ?? g(7) ?? ""))
            }
            if at < n.length { out.append(.text(n.substring(from: at))) }
            return out
        }
    }
    static func transform(_ s: String, _ t: Transform) -> String {
        let n = s as NSString
        let found = t.regex.matches(in: s, range: .init(location: 0, length: n.length))
        var out = ""
        var at = 0
        for m in t.all ? found : Array(found.prefix(1)) {
            out += n.substring(with: .init(location: at, length: m.range.location - at))
            at = m.range.upperBound
            for p in t.format {
                switch p {
                case .text(let x): out += x
                case .group(let i, let how, let yes, let no):
                    let r = i < m.numberOfRanges ? m.range(at: i) : .init(location: NSNotFound, length: 0)
                    let v = r.location == NSNotFound ? "" : n.substring(with: r)
                    if yes != "\0" {
                        out += v.isEmpty ? no : yes
                        continue
                    }
                    if v.isEmpty {
                        out += no
                        continue
                    }
                    let words = {
                        v.split { !$0.isLetter && !$0.isNumber }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
                            .joined()
                    }
                    switch how {
                    case "upcase": out += v.uppercased()
                    case "downcase": out += v.lowercased()
                    case "capitalize": out += v.prefix(1).uppercased() + v.dropFirst()
                    case "pascalcase": out += words()
                    case "camelcase":
                        let w = words()
                        out += w.prefix(1).lowercased() + w.dropFirst()
                    default: out += v
                    }
                }
            }
        }
        return out + n.substring(from: at)
    }
    /// The text to insert and its stops. `variable` answers names it knows.
    func expand(_ variable: (String) -> String?, indent: String = "", newline: String = "\n", unit: String = "\t") -> (
        text: String, stops: [Stop]
    ) {
        var defaults: [Int: [Part]] = [:]
        func gather(_ p: [Part]) {
            for x in p {
                switch x {
                case .stop(let i, let q, _, _):
                    if !q.isEmpty, defaults[i] == nil { defaults[i] = q }
                    gather(q)
                case .variable(_, let q, _): gather(q)
                case .text: break
                }
            }
        }
        gather(parts)
        let out = NSMutableString()
        var stops: [Stop] = []
        func text(_ s: String, raw: Bool = false) {
            out.append(
                raw
                    ? s
                    : s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: unit)
                        .replacingOccurrences(of: "\n", with: newline + indent))
        }
        func add(_ p: [Part], _ depth: Int) {
            for x in p {
                switch x {
                case .text(let s): text(s)
                case .stop(let i, let q, let c, let t):
                    let a = out.length
                    let k = stops.count
                    stops.append(.init(index: i, range: .init(), choices: c, transform: t))
                    if depth < 8, t == nil { add(q.isEmpty ? defaults[i] ?? [] : q, depth + 1) }
                    stops[k].range = .init(location: a, length: out.length - a)
                case .variable(let n, let q, let t):
                    if let v = variable(n), !v.isEmpty {
                        text(t.map { Self.transform(v, $0) } ?? v, raw: true)
                    } else if depth < 8 {
                        add(q, depth + 1)
                    }
                }
            }
        }
        add(parts, 0)
        if !stops.contains(where: { $0.index == 0 }) {
            stops.append(.init(index: 0, range: .init(location: out.length, length: 0)))
        }
        return (out as String, stops)
    }
}

/// An inserted snippet whose stops are still being filled in.
struct SnippetSession {
    var stops: [Snippet.Stop], current: Int
    var ranges: [NSRange] { stops.filter { $0.index == current && $0.transform == nil }.map(\.range) }
    var order: [Int] {
        let i = Set(stops.map(\.index))
        return i.subtracting([0]).sorted() + [0]
    }
    init(_ s: [Snippet.Stop]) {
        stops = s
        current = 0
        current = order[0]
    }
    mutating func edit(_ r: NSRange, _ n: Int) {
        let d = n - r.length
        let active = ranges.filter { r.location >= $0.location && r.upperBound <= $0.upperBound }
        for i in stops.indices {
            let s = stops[i].range
            let inside = r.location >= s.location && r.upperBound <= s.upperBound
            if inside,
                stops[i].index == current
                    || active.contains(where: { $0.location >= s.location && $0.upperBound <= s.upperBound && s != $0 })
                    || (r.location > s.location && r.upperBound < s.upperBound)
            {
                stops[i].range.length += d
            } else if r.upperBound <= s.location {
                stops[i].range.location += d
            } else if r.location < s.upperBound, !inside {
                stops[i].range = .init(location: min(s.location, r.location + n), length: 0)
            }
        }
    }
}

/// One entry of `.pluto/snippets.json`, the settings or Pluto's own: VS Code's fields, plus `auto`, `math`, `regex`,
/// `word` and `priority`.
struct UserSnippet {
    let name: String, prefixes: [String], body: String, about: String, scopes: Set<String>, auto: Bool,
        regex: [NSRegularExpression], word: Bool, priority: Int
    enum Where { case anywhere, math, display, inline, text }
    let place: Where
    static let fields = ["prefix", "body", "description", "scope", "auto", "math", "regex", "word", "priority"]
    /// Who made it: Pluto, the settings or the project. A later one goes before an earlier one.
    enum Source: Int { case pluto, settings, project }
    let source: Source
    var usesSelection: Bool { body.contains("TM_SELECTED_TEXT") }
    init?(_ n: String, _ j: JSON, _ s: Source = .project) {
        name = n
        source = s
        prefixes = j.prefix.string.map { [$0] } ?? j.prefix.strings
        body = j.body.string ?? j.body.strings.joined(separator: "\n")
        guard !prefixes.isEmpty, !body.isEmpty else { return nil }
        about = j["description"].string ?? ""
        scopes = Set(
            (j.scope.string ?? "").split(separator: ",").compactMap {
                Language.named($0.trimmingCharacters(in: .whitespaces))?.id ?? String($0)
            })
        auto = j.auto.isOn
        word = j.word.isOn
        priority = j.priority.int ?? 0
        regex = j.regex.isOn ? prefixes.compactMap { try? NSRegularExpression(pattern: "(?:" + $0 + ")$") } : []
        if j.regex.isOn, regex.isEmpty { return nil }
        place =
            j.math.string == "display"
            ? .display
            : j.math.string == "inline"
                ? .inline : !j.math.exists || j.math.string == "anywhere" ? .anywhere : j.math.isOn ? .math : .text
    }
    func fits(_ language: String?, _ m: MathRange?) -> Bool {
        guard scopes.isEmpty || scopes.contains(language ?? "") else { return false }
        switch place {
        case .anywhere: return true
        case .math: return m != nil
        case .display: return m?.display == true
        case .inline: return m?.display == false
        case .text: return m == nil
        }
    }
    /// How much before the cursor triggers this, and what its regex captured.
    func match(_ before: String) -> (length: Int, captures: [String])? {
        let n = before as NSString
        func edge(_ at: Int) -> Bool {
            !word || at == 0
                || !(n.substring(with: n.rangeOfComposedCharacterSequence(at: at - 1)).first.map {
                    $0.isLetter || $0.isNumber
                } ?? false)
        }
        for r in regex {
            if let m = r.firstMatch(in: before, range: .init(location: 0, length: n.length)), m.range.length > 0,
                edge(m.range.location)
            {
                return (
                    m.range.length,
                    (0..<m.numberOfRanges).map {
                        m.range(at: $0).location == NSNotFound ? "" : n.substring(with: m.range(at: $0))
                    }
                )
            }
        }
        if regex.isEmpty,
            let p = prefixes.filter({ before.hasSuffix($0) && edge(n.length - $0.utf16.count) }).max(by: {
                $0.count < $1.count
            })
        {
            return (p.utf16.count, [p])
        }
        return nil
    }

    /// Whether this answers wherever another one would.
    private func covers(_ o: UserSnippet) -> Bool {
        prefixes == o.prefixes && regex.isEmpty == o.regex.isEmpty && usesSelection == o.usesSelection
            && (place == o.place || place == .anywhere || place == .math && [.display, .inline].contains(o.place))
            && (scopes.isEmpty || !o.scopes.isEmpty && scopes.isSuperset(of: o.scopes))
    }

    /// The snippets that Pluto brings, mostly from Obsidian's Latex Suite.
    static let builtIn: [String: [String: Any]] =
        Resources.url("math/snippets.json").flatMap { try? Data(contentsOf: $0) }.flatMap {
            JSON(data: $0).raw as? [String: [String: Any]]
        } ?? [:]
    private static var ours: (settings: Settings.Values, all: [UserSnippet])?
    /// Pluto's snippets with what the settings change about them, and those of the settings.
    private static func global() -> [UserSnippet] {
        let v = Settings.values
        if let ours, ours.settings.builtInSnippets == v.builtInSnippets, ours.settings.snippets == v.snippets {
            return ours.all
        }
        var all: [UserSnippet] = []
        for (n, f) in v.builtInSnippets ? builtIn : [:] {
            let mine = v.snippets[n] ?? .init()
            guard mine.enabled else { continue }
            UserSnippet(n, JSON(f.merging(mine.values) { $1 }), mine.fields == nil ? .pluto : .settings).map {
                all.append($0)
            }
        }
        for (n, s) in v.snippets where s.enabled && builtIn[n] == nil {
            UserSnippet(n, JSON(s.values), .settings).map { all.append($0) }
        }
        ours = (v, all)
        merged = nil
        return all
    }
    private static var merged: (file: URL?, date: Date?, all: [UserSnippet])?
    /// All snippets, the one to try first in front. Of two with the same name or trigger, only the closer one stays.
    static func all(for file: URL?, project: URL?) -> [UserSnippet] {
        let global = global()
        let (u, own) = local(for: file, project: project)
        let date = u.flatMap { cache[$0]?.0 }
        if let merged, merged.file == u, merged.date == date { return merged.all }
        var all = own
        for s in [UserSnippet.Source.settings, .pluto] {
            let closer = Dictionary(grouping: all, by: \.prefixes)
            let names = Set(all.map(\.name))
            all += global.filter { o in
                o.source == s && !names.contains(o.name) && !(closer[o.prefixes] ?? []).contains { $0.covers(o) }
            }
        }
        all.sort {
            ($0.priority, $0.prefixes[0].count, $0.source.rawValue, $1.name)
                > ($1.priority, $1.prefixes[0].count, $1.source.rawValue, $0.name)
        }
        merged = (u, date, all)
        return all
    }

    private static var cache: [URL: (Date, [UserSnippet])] = [:]
    /// The project's snippets. Without a project, those of the nearest folder that has some.
    private static func local(for file: URL?, project: URL?) -> (URL?, [UserSnippet]) {
        let part = ".pluto/snippets.json"
        if let project {
            let u = project.appending(path: part)
            return (u, load(u))
        }
        guard var u = file?.deletingLastPathComponent() else { return (nil, []) }
        while u.path != "/" {
            let f = u.appending(path: part)
            let s = load(f)
            if !s.isEmpty { return (f, s) }
            u = u.deletingLastPathComponent()
        }
        return (nil, [])
    }
    private static func load(_ u: URL) -> [UserSnippet] {
        guard let d = u.modified else {
            cache[u] = nil
            return []
        }
        if let c = cache[u], c.0 == d { return c.1 }
        let j = (try? Data(contentsOf: u)).map(JSON.init(data:)) ?? JSON(nil)
        // While the file is half-typed, the last working snippets stay.
        guard j.raw is [String: Any] else {
            cache[u] = (d, cache[u]?.1 ?? [])
            return cache[u]!.1
        }
        let s = j.object.compactMap { UserSnippet($0.key, $0.value) }
        cache[u] = (d, s)
        return s
    }
}
