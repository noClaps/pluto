import Foundation

struct Indentation: Equatable {
    var tabs = false, width = 4
    var unit: String { tabs ? "\t" : String(repeating: " ", count: width) }
    var title: String { tabs ? "Tabs: \(width)" : "Spaces: \(width)" }

    /// What the file already uses, else its `.editorconfig`, else 4 spaces or what was used `before`.
    /// Languages that only work with tabs always get them.
    static func detect(
        _ text: NSString, url: URL?, language: Language? = nil, before: Indentation = .init()
    ) -> (Indentation, EditorConfig) {
        let config = url.map(EditorConfig.init) ?? .init()
        var out = Indentation(
            tabs: config.tabs ?? before.tabs, width: config.width ?? before.width)
        if language?.tabs ?? false {
            out.tabs = true
            return (out, config)
        }
        guard config.tabs == nil else { return (out, config) }
        var tabs = 0
        var spaces = 0
        var steps: [Int: Int] = [:]
        var last = 0
        var c = [unichar](repeating: 0, count: min(text.length, 40000))
        var at = 0
        text.getCharacters(&c, range: .init(location: 0, length: c.count))
        func isEnd(_ u: unichar) -> Bool { u == 10 || u == 13 || u == 0x85 || u == 0x2028 || u == 0x2029 }
        while at < c.count {
            let start = at
            while at < c.count, c[at] == 32 { at += 1 }
            let n = at - start
            let first = at < c.count ? c[at] : 10
            while at < c.count, !isEnd(c[at]) { at += 1 }
            at += 1
            if n == 0, first == 9 {
                tabs += 1
                continue
            }
            guard !isEnd(first) else { continue }
            if n > 0 { spaces += 1 }
            let d = abs(n - last)
            if d > 1 && d <= 8 { steps[d, default: 0] += 1 }
            last = n
        }
        if tabs > spaces {
            out.tabs = true
        } else if spaces > 0 {
            out.tabs = false
            if let best = steps.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) }), [2, 3, 4, 8].contains(best.key)
            {
                out.width = best.key
            }
        }
        return (out, config)
    }
}

/// The parts of `.editorconfig` Pluto follows.
struct EditorConfig {
    var tabs: Bool?, width: Int?, trim: Bool?, finalNewline: Bool?
    init() {}
    init(_ file: URL) {
        var folder = file.deletingLastPathComponent().standardizedFileURL
        var found: [(URL, String)] = []
        for _ in 0..<40 {
            if let s = try? String(contentsOf: folder.appending(path: ".editorconfig"), encoding: .utf8) {
                found.append((folder, s))
                if s.range(of: #"(?mi)^\s*root\s*=\s*true"#, options: .regularExpression) != nil { break }
            }
            if folder.path == "/" { break }
            folder.deleteLastPathComponent()
        }
        var values: [String: String] = [:]
        for (folder, text) in found.reversed() {
            var applies = false
            let path = String(file.standardizedFileURL.path.dropFirst(folder.path == "/" ? 0 : folder.path.count))
            for raw in text.components(separatedBy: .newlines) {
                let l = raw.trimmingCharacters(in: .whitespaces)
                if l.isEmpty || l.hasPrefix("#") || l.hasPrefix(";") { continue }
                if l.hasPrefix("["), let e = l.lastIndex(of: "]") {
                    applies = Self.matches(String(l[l.index(after: l.startIndex)..<e]), path)
                    continue
                }
                let kv = l.split(separator: "=", maxSplits: 1).map {
                    $0.trimmingCharacters(in: .whitespaces).lowercased()
                }
                if applies, kv.count == 2 { values[kv[0]] = kv[1] }
            }
        }
        tabs = ["tab": true, "space": false][values["indent_style"] ?? ""]
        width = Int(values["indent_size"] ?? "") ?? Int(values["tab_width"] ?? "")
        trim = Bool(values["trim_trailing_whitespace"] ?? "")
        finalNewline = Bool(values["insert_final_newline"] ?? "")
    }
    static func matches(_ pattern: String, _ path: String) -> Bool {
        let c = Array(pattern.hasPrefix("/") ? pattern.dropFirst() : pattern[...])
        var out = ""
        /// For each open brace, whether it holds alternatives. `{one}` stands for itself.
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
                let isWhole = i < 2 || c[i - 2] == "/"
                i += 1
                // Any folders, or none.
                if isWhole, i < c.count, c[i] == "/" {
                    out += "(?:.*/)?"
                    i += 1
                } else {
                    out += ".*"
                }
            case "*": out += "[^/]*"
            case "?": out += "[^/]"
            case "[" where c[i...].contains("]"):
                out += "["
                if c[i] == "!" {
                    out += "^/"
                    i += 1
                }
            case "]": out += "]"
            case "{":
                let (end, isList) = brace(c[i...])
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
            case "}": out += open.popLast() == true ? ")" : #"\}"#
            case "," where open.last == true: out += "|"
            default: literal(x)
            }
        }
        let prefix = pattern.contains("/") ? "^/" : "(?:^|/)"
        return path.range(of: prefix + out + "$", options: .regularExpression) != nil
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
