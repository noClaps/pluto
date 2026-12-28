import AppKit

enum SearchMode: String, CaseIterable {
    case text, regex, symbol, pattern
    var title: String { rawValue.capitalized }

    /// What a query clearly asks for. Anything else is plain text.
    static func guess(_ q: String) -> SearchMode {
        if q.range(of: #"\$(\$\$)?[A-Z_][A-Z0-9_]*\b|\$\$\$"#, options: .regularExpression) != nil { return .pattern }
        if q.count > 2, q.hasPrefix("/"), q.hasSuffix("/"), !q.dropFirst().dropLast().hasSuffix("\\") { return .regex }
        return declaration(q) == nil ? .text : .symbol
    }
    private static let words = [
        "fn": "function", "func": "function", "function": "function", "struct": "type", "class": "type", "enum": "type",
        "trait": "type", "interface": "type", "protocol": "type",
    ]
    /// `fn parse` asks for a function named "parse".
    static func declaration(_ q: String) -> (kind: String, name: String)? {
        let p = q.split(separator: " ", omittingEmptySubsequences: false)
        guard p.count == 2, let kind = words[String(p[0])],
            p[1].range(of: #"^[\p{L}_][\p{L}\p{N}_]*$"#, options: .regularExpression) != nil
        else { return nil }
        return (kind, String(p[1]))
    }
}

/// The mode, and the choices that go with it, for the find bar and project search.
final class SearchControls: NSObject {
    var changed: () -> Void = {}
    let modes = NSSegmentedControl(
        labels: SearchMode.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    let kind = NSPopUpButton(), scope = NSPopUpButton()
    private(set) lazy var matchCase = toggle("Aa", "Match Case", self, #selector(touched))
    private(set) lazy var word = toggle("ab|", "Whole Words", self, #selector(touched))
    /// Only for symbols.
    private(set) lazy var options = hstack([kind, scope], spacing: 6)
    /// Set once the user picks a mode, until the field is empty again.
    private(set) var chosen: SearchMode?
    private var picked = false
    private static let kinds = ["", "function", "type", "variable"], scopes = ["", "definitions", "uses"]
    override init() {
        super.init()
        modes.controlSize = .small
        modes.font = .systemFont(ofSize: 11)
        modes.selectedSegment = 0
        modes.target = self
        modes.action = #selector(pickMode)
        modes.refusesFirstResponder = true
        for (i, t) in [
            "Find exactly this text", "Find a regular expression, also written /like this/",
            "Find names in code, also written fn parse or struct Lexer",
            "Find code with this shape, such as foo($A, $B)",
        ].enumerated() { modes.setToolTip(t, forSegment: i) }
        for (p, titles, l) in [
            (kind, ["Any Kind", "Functions", "Types", "Variables"], "Kind"),
            (scope, ["Definitions and Uses", "Definitions", "Uses"], "Definitions or Uses"),
        ] {
            p.addItems(withTitles: titles)
            p.controlSize = .small
            p.font = .systemFont(ofSize: 11)
            p.target = self
            p.action = #selector(pickOption)
            p.setAccessibilityLabel(l)
        }
        options.isHidden = true
    }
    @objc private func touched() { changed() }
    @objc private func pickMode() {
        chosen = SearchMode.allCases[modes.selectedSegment]
        changed()
    }
    @objc private func pickOption() {
        chosen = .symbol
        picked = true
        changed()
    }
    func choose(_ m: SearchMode?) { chosen = m }

    /// The request for a query, after showing what it was taken to mean.
    func request(_ text: String) -> Core.Request {
        if text.isEmpty {
            chosen = nil
            picked = false
        }
        let mode = chosen ?? SearchMode.guess(text)
        var q = Core.Request(
            query: text, mode: mode.rawValue, caseSensitive: matchCase.state == .on, word: word.state == .on)
        modes.selectedSegment = SearchMode.allCases.firstIndex(of: mode)!
        options.isHidden = mode != .symbol
        matchCase.isEnabled = mode != .pattern
        word.isEnabled = mode != .pattern
        switch mode {
        case .regex: if chosen == nil { q.query = String(text.dropFirst().dropLast()) }
        case .symbol:
            let d = SearchMode.declaration(text)
            if let d { q.query = d.name }
            if !picked {
                kind.selectItem(at: Self.kinds.firstIndex(of: d?.kind ?? "")!)
                scope.selectItem(at: d == nil ? 0 : 1)
            }
            q.kind = Self.kinds[kind.indexOfSelectedItem]
            q.scope = Self.scopes[scope.indexOfSelectedItem]
        default: break
        }
        return q
    }
}

extension Core.Request {
    var isCode: Bool { mode == "symbol" || mode == "pattern" }
    /// For text and regular expressions.
    func expression() throws -> NSRegularExpression? {
        guard !query.isEmpty, !isCode else { return nil }
        var p = mode == "regex" ? query : NSRegularExpression.escapedPattern(for: query)
        if word { p = "\\b(?:\(p))\\b" }
        return try NSRegularExpression(
            pattern: p, options: caseSensitive ? [.anchorsMatchLines] : [.anchorsMatchLines, .caseInsensitive])
    }
}
extension Core.Match {
    func range(_ l: LineIndex) -> NSRange {
        let a = min(l.start(line) + start, l.length)
        let b = min(l.start(endLine ?? line) + end, l.length)
        return .init(location: a, length: max(0, b - a))
    }
}

/// Works out what matches turn into.
struct Replacer {
    let request: Core.Request, with: String
    private let expression: NSRegularExpression?
    private var patterns: [ObjectIdentifier: [NSRange: String]] = [:]
    init(_ q: Core.Request, with w: String) {
        request = q
        with = w
        expression = q.mode == "regex" ? try? q.expression() : nil
    }
    /// `r` is a match in `text`, and `source` is the same place in its own file.
    mutating func text(for r: NSRange, in text: NSString, source: (Document, Int)?) -> String? {
        switch request.mode {
        case "regex":
            guard
                let m = expression?.match(
                    in: text as String, options: .anchored,
                    range: .init(location: r.location, length: text.length - r.location)),
                m.range == r
            else { return nil }
            return expression!.replacementString(for: m, in: text as String, offset: 0, template: with)
        case "pattern":
            guard let (d, at) = source, let l = d.language else { return nil }
            let id = ObjectIdentifier(d)
            if patterns[id] == nil {
                var q = request
                q.replacement = with
                patterns[id] = Dictionary(
                    Core.search(text: d.text as String, l, q).matches.compactMap { m in
                        m.replacement.map { (m.range(d.lines), $0) }
                    }, uniquingKeysWith: { a, _ in a })
            }
            return patterns[id]![.init(location: at, length: r.length)]
        default: return with
        }
    }
}
