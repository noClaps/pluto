import Foundation
import JavaScriptCore

/// Turns the snippets of Obsidian's Latex Suite plugin into Pluto's format.
struct LatexSuite {
    /// They are written as JavaScript. This runs it alone, without files, network or anything else of this program.
    private struct Snippet: Decodable {
        let trigger: String, isPattern: Bool, options: String
        /// Nil when it is written as code.
        let replacement: String?
        let priority: Double?, description: String?
    }
    private struct Variable: Decodable { let name: String, value: String }
    private struct Source: Decodable { let snippets: [Snippet], variables: [Variable] }

    private let source: Source
    private(set) var result: [String: [String: Any]] = [:]
    /// The names of those that Pluto cannot have.
    private(set) var left: [String] = []

    /// `data` is the plugin's `data.json`.
    init(_ data: Data) throws {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any], let s = o["snippets"] as? String,
            let context = JSContext()
        else { throw Update.Failure("this is not the data.json of Latex Suite.") }
        context.setObject(s, forKeyedSubscript: "snippets" as NSString)
        context.setObject(o["snippetVariables"] ?? [:], forKeyedSubscript: "variables" as NSString)
        let json = context.evaluateScript(
            #"""
            const start = /export\s+default/
            const run = s => (0, eval)(start.test(s)
                ? s.replace(start, "globalThis.result =") + "\n;result" : "(" + s.trim().replace(/;$/, "") + "\n)")
            JSON.stringify({
                snippets: run(snippets).map(s => ({
                    trigger: typeof s.trigger === "string" ? s.trigger : s.trigger.source,
                    isPattern: typeof s.trigger !== "string" || s.options.includes("r"),
                    options: s.options,
                    replacement: typeof s.replacement === "string" ? s.replacement : null,
                    priority: s.priority,
                    description: s.description,
                })),
                variables: Object.entries(typeof variables === "string" ? run(variables) : variables)
                    .map(([name, value]) => ({ name, value })),
            })
            """#)
        if let e = context.exception { throw Update.Failure("the snippets do not run: \(e)") }
        source = try JSONDecoder().decode(Source.self, from: Data((json?.toString() ?? "").utf8))
        source.snippets.forEach { convert($0) }
    }
    func write(to file: String) throws {
        let d = try JSONSerialization.data(
            withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try (d + Data("\n".utf8)).write(to: URL(filePath: file), options: .atomic)
    }

    private func fill(_ s: String) -> String {
        source.variables.reduce(s) {
            $0.replacing($1.name.hasPrefix("$") ? $1.name : "${\($1.name)}", with: "(?:\($1.value))")
        }
    }
    /// $0 is their first stop and Pluto's last, so numbers move up by one. An empty last stop becomes the end.
    private func body(_ s: String) -> String {
        func escape(_ t: Substring) -> String { String(t.replacing(#/[\\$]/#) { "\\\($0.0)" }) }
        let stops = s.matches(of: #/\$(\d+)|\$\{(\d+):/#).compactMap { Int($0.1 ?? $0.2!) }
        let last = stops.max()
        let hasEnd = stops.count { $0 == last } == 1 && s.contains("$\(last!)")
        var out = ""
        var at = s.startIndex
        for m in s.matches(of: #/\[\[(\d+)\]\]|\$\{VISUAL\}|\$(\d+)|\$\{(\d+):([^}]*)\}/#) {
            out += escape(s[at..<m.range.lowerBound])
            at = m.range.upperBound
            if let n = m.1.flatMap({ Int($0) }) {
                out += "${MATCH_\(n + 1)}"
            } else if let n = m.2.flatMap({ Int($0) }) {
                out += hasEnd && n == last ? "$0" : "${\(n + 1)}"
            } else if let n = m.3.flatMap({ Int($0) }) {
                out += "${\(n + 1):\(escape(m.4!))}"
            } else {
                out += "$TM_SELECTED_TEXT"
            }
        }
        return out + escape(s[at...])
    }
    /// JavaScript lets braces stand for themselves, macOS does not.
    private func escapingBraces(_ s: String) -> String {
        var out = ""
        for i in s.indices {
            if !out.hasSuffix("\\") {
                if s[i] == "{", s[i...].prefixMatch(of: #/\{\d+(,\d*)?\}/#) == nil { out += "\\" }
                if s[i] == "}", out.firstMatch(of: #/\{\d+(,\d*)?$/#) == nil { out += "\\" }
            }
            out.append(s[i])
        }
        return out
    }

    private mutating func add(_ name: String, _ s: [String: Any]) {
        var n = name
        var i = 2
        while result[n] != nil {
            n = "\(name) \(i)"
            i += 1
        }
        result[n] = s
    }
    private mutating func convert(_ s: Snippet) {
        guard let replacement = s.replacement else {
            if !addByHand(s.description ?? "") { left.append(s.description ?? (s.isPattern ? "Snippet" : s.trigger)) }
            return
        }
        let has = { s.options.contains($0 as Character) }
        guard !has("T") else {
            left.append("\(s.trigger) (for places Pluto has no word for)")
            return
        }
        var o: [String: Any] = [:]
        var prefix = s.trigger
        var text = replacement
        if has("m") {
            o["math"] = true
        } else if has("n") {
            o["math"] = "inline"
        } else if has("M") {
            o["math"] = "display"
        } else if has("t") {
            o["math"] = false
        }
        if s.isPattern {
            o["regex"] = true
            prefix = escapingBraces(fill(prefix))
            // Pluto looks at one line at a time, so a line's start is ^.
            if prefix == #"(\n|^)[ \t]*(?:> ?)*[ \t]*dm"# { prefix = #"^([ \t]*(?:> ?)*[ \t]*)dm"# }
            if prefix.hasPrefix(#"\n"#) {
                prefix = "^" + prefix.dropFirst(2)
                if text.hasPrefix("\n") { text.removeFirst() }
                o["math"] = "display"
            }
        }
        o["prefix"] = prefix
        o["body"] = body(text)
        if has("A") || has("v") { o["auto"] = true }
        if has("w") { o["word"] = true }
        if let p = s.priority, p != 0 { o["priority"] = p }
        if let d = s.description, !d.isEmpty { o["description"] = d }
        let firstLine = replacement.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0 != "\n" }
        add(s.description ?? (s.isPattern ? String(firstLine) : s.trigger), o)
    }
    /// The ones written as code, said without it.
    private mutating func addByHand(_ description: String) -> Bool {
        let pattern: [String: Any] = ["auto": true, "math": true, "regex": true]
        func with(_ o: [String: Any]) -> [String: Any] { pattern.merging(o) { $1 } }
        switch description {
        case "Auto letter subscript for variables and greek letters, add space after other macros":
            add(
                "Subscript",
                with(["prefix": #"(?<![A-Za-z\\])([A-Za-z]+)(\d)"#, "body": "${MATCH_1}_{${MATCH_2}}", "priority": -1]))
            add(
                "Subscript of a Greek letter",
                with(["prefix": fill(#"\\(${GREEK})(\d)"#), "body": #"\\${MATCH_1}_{${MATCH_2}}"#, "priority": -1]))
            add(
                "Space between command and number",
                with(["prefix": #"\\([A-Za-z]+)(\d)"#, "body": #"\\${MATCH_1} ${MATCH_2}"#, "priority": -2]))
        case "N x N identity matrix":
            for n in 1..<10 {
                let rows = (0..<n).map { j in (0..<n).map { $0 == j ? "1" : "0" }.joined(separator: " & ") }
                    .joined(separator: " \\\\\\\\\n")
                add(
                    "iden\(n)",
                    [
                        "prefix": "iden\(n)", "body": "\\\\begin{pmatrix}\n\(rows)\n\\\\end{pmatrix}", "auto": true,
                        "math": true, "description": "\(n) × \(n) identity matrix",
                    ])
            }
        case "Display math when in a list":
            let indent = "${MATCH_2/./ /g}${MATCH_3}"
            add(
                "Display math in a list",
                with([
                    "prefix": #"^([ \t]*>*)(\d+[.)]|[-*+])([ \t]+)(.*)dm"#,
                    "body": "${MATCH_1}${MATCH_2}${MATCH_3}${MATCH_4}\n\(indent)\\$\\$\n\(indent)$0\n\(indent)\\$\\$",
                    "math": false, "priority": 2,
                ]))
        // Pluto does these itself.
        case "Disable snippets while typing macros", "Insert space after macros if not part of another macro": break
        default: return false
        }
        return true
    }
}
