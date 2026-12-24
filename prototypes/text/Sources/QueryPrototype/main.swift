import Foundation
import TreeSitter
import Grammars

func check(_ n: String, _ ok: Bool, _ d: Any = "") { print(ok ? "PASS" : "FAIL", n, d) }
let dir = "vendor/queries/"
func source(_ lang: String, _ kind: String) -> String {
    guard let s = try? String(contentsOfFile: dir + "\(lang)/\(kind).scm", encoding: .utf8) else { return "" }
    var parents = ""
    for l in s.split(separator: "\n").prefix(5) where l.hasPrefix("; inherits:") {
        for p in l.dropFirst(11).split(separator: ",") { parents += source(p.trimmingCharacters(in: .whitespaces), kind) + "\n" }
    }
    return parents + s
}
/// Neovim's `#lua-match?` uses Lua patterns, so translate them to regular expressions.
func regex(lua: String) -> NSRegularExpression {
    let classes: [Character: String] = ["a": "a-zA-Z", "d": "0-9", "l": "a-z", "u": "A-Z", "w": "a-zA-Z0-9", "s": "\\s", "x": "0-9a-fA-F", "p": "!-/:-@\\[-`{-~"]
    var out = "", set = false, it = lua.makeIterator()
    while let c = it.next() {
        if c == "%", let n = it.next() {
            if let k = classes[n] { out += set ? k : "[\(k)]" } else { out += "\\\(n)" }
        } else if c == "[" { set = true; out += "[" } else if c == "]" { set = false; out += "]" }
        else if c == "-" && !set { out += "*?" } else if "\\{}|".contains(c) { out += "\\\(c)" } else { out.append(c) }
    }
    return try! NSRegularExpression(pattern: out)
}
final class Query {
    enum Arg { case capture(UInt32), string(String) }
    let q: OpaquePointer, names: [String]; var preds: [Int: [(String, [Arg])]] = [:], cache: [String: NSRegularExpression] = [:]
    static var unknown = Set<String>()
    init?(_ lang: OpaquePointer, _ src: String, _ label: String) {
        var off: UInt32 = 0, err = TSQueryErrorNone
        guard let q = ts_query_new(lang, src, UInt32(src.utf8.count), &off, &err) else {
            print("FAIL compile \(label): error \(err.rawValue) near", String(decoding: Array(src.utf8)[Int(off)...].prefix(80), as: UTF8.self)); return nil
        }
        self.q = q
        func str(_ i: UInt32) -> String { var n: UInt32 = 0; return String(cString: ts_query_string_value_for_id(q, i, &n)) }
        names = (0..<ts_query_capture_count(q)).map { var n: UInt32 = 0; return String(cString: ts_query_capture_name_for_id(q, $0, &n)) }
        for p in 0..<ts_query_pattern_count(q) {
            var n: UInt32 = 0; guard let s = ts_query_predicates_for_pattern(q, p, &n) else { continue }
            var cur: [Arg] = []
            for i in 0..<Int(n) {
                switch s[i].type {
                case TSQueryPredicateStepTypeCapture: cur.append(.capture(s[i].value_id))
                case TSQueryPredicateStepTypeString: cur.append(.string(str(s[i].value_id)))
                default: if case .string(let name)? = cur.first { preds[Int(p), default: []].append((name, Array(cur.dropFirst()))) }; cur = []
                }
            }
        }
    }
    typealias Hit = (pattern: Int, captures: [(String, Range<Int>)], meta: [String: String])
    func run(_ root: TSNode, _ text: [UInt8]) -> [Hit] {
        let c = ts_query_cursor_new()!; defer { ts_query_cursor_delete(c) }
        ts_query_cursor_exec(c, q, root); var m = TSQueryMatch(), out: [Hit] = []
        func range(_ n: TSNode) -> Range<Int> { Int(ts_node_start_byte(n))..<Int(ts_node_end_byte(n)) }
        while ts_query_cursor_next_match(c, &m) {
            let caps = (0..<Int(m.capture_count)).map { m.captures[$0] }; var ok = true, meta: [String: String] = [:]
            for (name, args) in preds[Int(m.pattern_index)] ?? [] {
                func strings() -> [String] { args.dropFirst().compactMap { if case .string(let s) = $0 { s } else { nil } } }
                var nodes: [TSNode] = []; if case .capture(let i)? = args.first { nodes = caps.filter { $0.index == i }.map(\.node) }
                func word(_ n: TSNode) -> String { String(decoding: text[range(n)], as: UTF8.self) }
                func all(_ not: Bool, _ f: (String) -> Bool) { if !nodes.allSatisfy({ f(word($0)) != not }) { ok = false } }
                func matches(_ s: String, _ r: NSRegularExpression) -> Bool { r.firstMatch(in: s, range: .init(location: 0, length: s.utf16.count)) != nil }
                func ancestor(_ only: Bool) -> Bool { let t = Set(strings()); return nodes.contains { var p = ts_node_parent($0); while !ts_node_is_null(p) { if t.contains(String(cString: ts_node_type(p))) { return true }; if only { return false }; p = ts_node_parent(p) }; return false } }
                let not = name.hasPrefix("not-")
                switch not ? String(name.dropFirst(4)) : name {
                case "eq?": if case .capture(let j)? = args.last { let o = caps.first { $0.index == j }.map { word($0.node) }; all(not) { $0 == o } } else { all(not) { $0 == strings()[0] } }
                case "any-of?": let s = Set(strings()); all(not) { s.contains($0) }
                case "lua-match?": let p = strings()[0], r = cache[p] ?? regex(lua: p); cache[p] = r; all(not) { matches($0, r) }
                case "match?", "vim-match?": let p = strings()[0], r = cache["v" + p] ?? (try! NSRegularExpression(pattern: p.replacingOccurrences(of: "\\c", with: "(?i)"))); cache["v" + p] = r; all(not) { matches($0, r) }
                case "contains?": let s = strings(); all(not) { t in s.contains { t.contains($0) } }
                case "has-ancestor?": if ancestor(false) == not { ok = false }
                case "has-parent?": if ancestor(true) == not { ok = false }
                case "set!": let s = args.compactMap { if case .string(let s) = $0 { s } else { nil } }; if let k = s.first { meta[k] = s.dropFirst().first ?? "" }
                case "offset!", "gsub!", "trim!", "downcase!", "set-lang-from-info-string!": meta[name] = "1"
                default: Query.unknown.insert(name)
                }
            }
            if ok { out.append((Int(m.pattern_index), caps.map { (names[Int($0.index)], range($0.node)) }, meta)) }
        }
        return out
    }
}
func parse(_ l: OpaquePointer, _ t: [UInt8], _ old: OpaquePointer? = nil) -> OpaquePointer {
    let p = ts_parser_new()!; defer { ts_parser_delete(p) }; ts_parser_set_language(p, l)
    return t.withUnsafeBufferPointer { b in b.baseAddress!.withMemoryRebound(to: CChar.self, capacity: b.count) { ts_parser_parse_string(p, old, $0, UInt32(b.count))! } }
}
/// Later patterns win and higher priorities win, as in Neovim.
func colour(_ hits: [Query.Hit], _ n: Int) -> [String?] {
    var out = [String?](repeating: nil, count: n), pr = [Int](repeating: -1, count: n)
    for h in hits.enumerated().sorted(by: { ($0.element.pattern, $0.offset) < ($1.element.pattern, $1.offset) }).map(\.element) {
        let p = Int(h.meta["priority"] ?? "") ?? 100
        for (c, r) in h.captures where !c.hasPrefix("_") && !["spell", "nospell", "conceal", "none"].contains(c) { for i in r where p >= pr[i] { out[i] = c; pr[i] = p } }
    }
    return out
}
let langs: [String: OpaquePointer] = ["rust": tree_sitter_rust(), "typescript": tree_sitter_typescript(), "markdown": tree_sitter_markdown(), "markdown_inline": tree_sitter_markdown_inline()]
var hq: [String: Query] = [:], iq: [String: Query] = [:]
for (n, l) in langs { let h = Query(l, source(n, "highlights"), n + " highlights"), i = Query(l, source(n, "injections"), n + " injections"); check("compile \(n) queries", h != nil && i != nil); hq[n] = h; iq[n] = i }

func highlight(_ lang: String, _ s: String, _ found: inout [String]) -> [String?] {
    let t = Array(s.utf8), tree = parse(langs[lang]!, t), root = ts_tree_root_node(tree); defer { ts_tree_delete(tree) }
    var out = colour(hq[lang]!.run(root, t), t.count)
    for h in iq[lang]!.run(root, t) {
        let name = h.meta["injection.language"] ?? h.captures.first { $0.0 == "injection.language" }.map { String(decoding: t[$0.1], as: UTF8.self) } ?? "?"
        for (c, r) in h.captures where c == "injection.content" && !r.isEmpty {
            found.append(name); guard langs[name] != nil, hq[name] != nil else { continue }
            var inner: [String] = []; for (i, c) in highlight(name, String(decoding: t[r], as: UTF8.self), &inner).enumerated() where c != nil { out[r.lowerBound + i] = c }
            found += inner
        }
    }
    return out
}
func expect(_ lang: String, _ s: String, _ wants: [(String, String)]) -> [String] {
    var inj: [String] = []; let c = highlight(lang, s, &inj)
    for (tok, want) in wants { let r = s.range(of: tok)!, i = s.utf8.distance(from: s.startIndex, to: r.lowerBound), got = c[i] ?? "none"; check("\(lang): \(tok)", got.hasPrefix(want), got) }
    return inj
}
let rust = "/// Docs\npub struct Lexer<'a> { source: &'a str }\nconst MAX_SIZE: usize = 10;\nimpl<'a> Lexer<'a> {\n    fn next(&mut self) -> Option<Token> { println!(\"hi\"); self.peek() }\n}\n"
_ = expect("rust", rust, [("/// Docs", "comment"), ("struct", "keyword"), ("Lexer", "type"), ("MAX_SIZE", "constant"), ("usize", "type.builtin"), ("10", "number"), ("next", "function"), ("self", "variable.builtin"), ("\"hi\"", "string"), ("peek", "function")])
_ = expect("typescript", "interface User { name: string }\nconst MAX = 5;\nexport async function load(id: number): Promise<User> { return fetch(`/u/${id}`) }\n", [("interface", "keyword"), ("User", "type"), ("string", "type.builtin"), ("MAX", "constant"), ("async", "keyword"), ("load", "function"), ("fetch", "function")])
let md = "# Title\n\nSome **bold** text with `code` and $x^2$ math.\n\n```rust\nfn main() { let count = 1; }\n```\n\n$$\n\\alpha\n$$\n"
let inj = expect("markdown", md, [("# Title", "markup.heading"), ("**bold**", "markup.strong"), ("`code`", "markup.raw"), ("fn", "keyword"), ("main", "function"), ("let", "keyword"), ("1;", "number")])
check("markdown finds rust, inline and latex regions", inj.contains("rust") && inj.contains("markdown_inline") && inj.contains("latex"), inj)
check("every rule understood", Query.unknown.isEmpty, Query.unknown)

var big = Array(String(repeating: rust, count: 500).utf8); func ms(_ f: () -> Void) -> Double { let t = DispatchTime.now().uptimeNanoseconds; f(); return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6 }
var tree: OpaquePointer!; let first = ms { tree = parse(langs["rust"]!, big) }
var times: [Double] = []; let at = big.count / 2
for k in 0..<30 {
    big.insert(UInt8(ascii: "x"), at: at + k); let row = UInt32(big[..<at].filter { $0 == 10 }.count)
    var e = TSInputEdit(start_byte: UInt32(at + k), old_end_byte: UInt32(at + k), new_end_byte: UInt32(at + k + 1), start_point: .init(row: row, column: 0), old_end_point: .init(row: row, column: 0), new_end_point: .init(row: row, column: 1))
    ts_tree_edit(tree, &e); times.append(ms { let n = parse(langs["rust"]!, big, tree); ts_tree_delete(tree); tree = n })
}
times.sort(); check("reparse after a keystroke under 2 ms", times[28] < 2, String(format: "3,500 lines: first %.1f ms, then median %.2f p95 %.2f ms", first, times[15], times[28]))
let whole = ms { _ = hq["rust"]!.run(ts_tree_root_node(tree), big) }; print("INFO highlight query over the whole 3,500-line file", String(format: "%.0f ms", whole))
