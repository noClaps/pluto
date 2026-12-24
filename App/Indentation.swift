import Foundation

struct Indentation: Equatable {
    var tabs = false, width = 4
    var unit: String { tabs ? "\t" : String(repeating: " ", count: width) }
    var title: String { tabs ? "Tabs: \(width)" : "Spaces: \(width)" }

    /// What the file already uses, else its `.editorconfig`, else the language's usual style.
    static func detect(_ text: NSString, url: URL?, language: Language?) -> (Indentation, EditorConfig) {
        let config = url.map(EditorConfig.init) ?? .init()
        var out = Indentation(
            tabs: config.tabs ?? language?.tabs ?? false, width: config.width ?? language?.indent ?? 4)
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
        let glob = pattern.hasPrefix("/") ? String(pattern.dropFirst()) : pattern
        var out = ""
        var depth = 0
        var i = glob.startIndex
        while i < glob.endIndex {
            let c = glob[i]
            let n = glob.index(after: i)
            switch c {
            case "*":
                if n < glob.endIndex, glob[n] == "*" {
                    out += ".*"
                    i = n
                } else {
                    out += "[^/]*"
                }
            case "?": out += "[^/]"
            case "{":
                depth += 1
                out += "(?:"
            case "}" where depth > 0:
                depth -= 1
                out += ")"
            case "," where depth > 0: out += "|"
            case "[", "]": out.append(c)
            case "!" where out.hasSuffix("["): out += "^"
            default: out += NSRegularExpression.escapedPattern(for: String(c))
            }
            i = glob.index(after: i)
        }
        let prefix = pattern.contains("/") ? "^/?" : "(?:^|/)"
        return path.range(of: prefix + out + "$", options: .regularExpression) != nil
    }
}
