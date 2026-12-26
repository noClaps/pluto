import Foundation

/// Patterns for paths, like `**/*.{ts,js}`.
struct Globs {
    /// Who wrote a pattern. They mean slightly different things.
    enum Style { case editorConfig, server }

    /// By what a path has to start with. Most of a server's patterns are for one folder, and trying them all is slow.
    private var all: [(start: String, expression: NSRegularExpression)] = []
    /// Patterns that make no sense match nothing.
    init(_ patterns: [String], _ style: Style) {
        for (start, some) in Dictionary(grouping: patterns, by: { Self.start($0, style) }) {
            let fine = some.compactMap { Self.expression($0, style) }.filter { Self.compile($0) != nil }
            if !fine.isEmpty, let e = Self.compile(fine.joined(separator: "|")) { all.append((start, e)) }
        }
    }
    /// For a whole path, starting with `/`.
    func match(_ path: String) -> Bool {
        all.contains {
            path.hasPrefix($0.start)
                && $0.expression.firstMatch(
                    in: path, options: .anchored, range: .init(location: 0, length: path.utf16.count)) != nil
        }
    }
    private static func compile(_ s: String) -> NSRegularExpression? {
        try? .init(pattern: "(?:\(s))\\z", options: .dotMatchesLineSeparators)
    }
    private static func start(_ pattern: String, _ style: Style) -> String {
        style == .server && pattern.hasPrefix("/") ? String(pattern.prefix { !#"\*?[]{}"#.contains($0) }) : ""
    }

    private static func expression(_ pattern: String, _ style: Style) -> String? {
        let isServer = style == .server
        let c = Array(pattern.hasPrefix("/") ? pattern.dropFirst() : pattern[...])
        // Those of servers may match anywhere unless they start with `/`, and those of `.editorconfig` without any.
        // A server's can also have whole paths in braces.
        var out = pattern.hasPrefix("/") ? "/" : isServer ? "(?:.*/)?" : pattern.contains("/") ? "/" : "/(?:.*/)?"
        /// For each open brace, whether it holds alternatives. In `.editorconfig`, `{one}` stands for itself.
        var open: [Bool] = []
        var i = 0
        func literal(_ x: Character) { out += NSRegularExpression.escapedPattern(for: String(x)) }
        while i < c.count {
            let x = c[i]
            i += 1
            switch x {
            case "\\" where i < c.count:
                literal(c[i])
                i += 1
            case "*" where i < c.count && c[i] == "*":
                var isWhole = i < 2 || c[i - 2] == "/"
                i += 1
                if isServer {
                    isWhole = (i < 3 || "/{,".contains(c[i - 3])) && (i == c.count || "/},".contains(c[i]))
                }
                // Any folders, or none.
                if isWhole, i < c.count, c[i] == "/" {
                    // Twice in a row means the same and takes far longer.
                    if !out.hasSuffix("(?:.*/)?") { out += "(?:.*/)?" }
                    i += 1
                } else {
                    out += isServer && !isWhole ? "[^/]*" : ".*"
                }
            case "*": out += "[^/]*"
            case "?": out += "[^/]"
            case "[" where c[i...].contains("]"):
                out += "["
                if c[i] == "!" || isServer && c[i] == "^" {
                    out += "^/"
                    i += 1
                }
            case "]": out += "]"
            case "[" where isServer: return nil
            case "{":
                let (end, isList) = brace(c[i...])
                guard !isServer else {
                    if end == nil { return nil }
                    open.append(true)
                    out += "(?:"
                    continue
                }
                let numbers = end.flatMap { String(c[i..<$0]).wholeMatch(of: #/([+-]?\d{1,9})\.\.([+-]?\d{1,9})/#) }
                if let end, let m = numbers, let a = Int(m.1), let b = Int(m.2) {
                    // Many are too long to write out.
                    let all = min(a, b)...max(a, b)
                    out += all.count > 1000 ? #"[+-]?\d+"# : "(?:\(all.map(String.init).joined(separator: "|")))"
                    i = end + 1
                    continue
                }
                if end != nil { open.append(isList) }
                out += isList ? "(?:" : #"\{"#
            case "}":
                if isServer, open.isEmpty { return nil }
                out += open.popLast() == true ? ")" : #"\}"#
            case "," where open.last == true: out += "|"
            default: literal(x)
            }
        }
        return out
    }
    /// Where the brace that opened before this ends, and whether there is a comma of its own in it.
    private static func brace(_ c: ArraySlice<Character>) -> (end: Int?, isList: Bool) {
        var depth = 0
        var isList = false
        var i = c.startIndex
        while i < c.endIndex {
            switch c[i] {
            case "\\": i += 1
            case "{": depth += 1
            case "}" where depth == 0: return (i, isList)
            case "}": depth -= 1
            case "," where depth == 0: isList = true
            default: break
            }
            i += 1
        }
        return (nil, false)
    }
}
