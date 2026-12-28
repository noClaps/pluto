import AppKit
import TreeSitter

/// Reads the text in chunks, so parsing never copies the whole file.
private final class Reader {
    let text: NSString
    var buffer = [unichar](repeating: 0, count: 4096)
    init(_ t: NSString) { text = t }
    /// When to give up, or 0 to go on to the end.
    private var deadline = 0.0
    func parse(_ parser: OpaquePointer, old: OpaquePointer? = nil, within limit: Double? = nil) -> OpaquePointer? {
        deadline = limit.map { CACurrentMediaTime() + $0 } ?? 0
        return withExtendedLifetime(self) {
            var input = TSInput()
            input.payload = Unmanaged.passUnretained(self).toOpaque()
            input.encoding = TSInputEncodingUTF16LE
            input.read = { payload, byte, _, read in
                let r = Unmanaged<Reader>.fromOpaque(payload!).takeUnretainedValue()
                let at = Int(byte) / 2
                let n = max(0, min(r.buffer.count, r.text.length - at))
                read!.pointee = UInt32(n * 2)
                return r.buffer.withUnsafeMutableBufferPointer { b in
                    if n > 0 { r.text.getCharacters(b.baseAddress!, range: .init(location: at, length: n)) }
                    return UnsafeRawPointer(b.baseAddress!).assumingMemoryBound(to: CChar.self)
                }
            }
            guard limit != nil else { return ts_parser_parse(parser, old, input) }
            let options = TSParseOptions(payload: input.payload) {
                CACurrentMediaTime() > Unmanaged<Reader>.fromOpaque($0!.pointee.payload!).takeUnretainedValue().deadline
            }
            guard let tree = ts_parser_parse_with_options(parser, old, input, options) else {
                ts_parser_reset(parser)
                return nil
            }
            return tree
        }
    }
}

extension TSNode {
    var range: NSRange {
        let a = Int(ts_node_start_byte(self)) / 2
        return .init(location: a, length: Int(ts_node_end_byte(self)) / 2 - a)
    }
    var type: String { String(cString: ts_node_type(self)) }
    var isNull: Bool { ts_node_is_null(self) }
    /// Whether this or something around it is one of these.
    func isInside(_ types: [String]) -> Bool { !isNull && outwards.contains { types.contains($0.type) } }
    /// This node and everything around it, from the inside out.
    /// Tree-sitter finds each parent from the root down, so going up one by one takes ages in code nested thousands deep.
    var outwards: [TSNode] {
        var n = ts_tree_root_node(tree)
        var out: [TSNode] = []
        while !n.isNull, n.id != id {
            out.append(n)
            n = ts_node_child_with_descendant(n, self)
        }
        return [self] + out.reversed()
    }
    /// For a single step. To go further, use `outwards`.
    var parent: TSNode? {
        let p = ts_node_parent(self)
        return p.isNull ? nil : p
    }
    var children: [TSNode] {
        var out: [TSNode] = []
        eachChild {
            out.append($0)
            return true
        }
        return out
    }
    var namedChildren: [TSNode] { children.filter { ts_node_is_named($0) } }
    /// Goes through the children until told to stop. Asking for them by number counts from the first one each time.
    func eachChild(_ next: (TSNode) -> Bool) {
        var c = ts_tree_cursor_new(self)
        defer { ts_tree_cursor_delete(&c) }
        guard ts_tree_cursor_goto_first_child(&c) else { return }
        while next(ts_tree_cursor_current_node(&c)), ts_tree_cursor_goto_next_sibling(&c) {}
    }
    /// The named children that reach into a range, found without going through all of them one by one.
    func namedChildren(in range: NSRange) -> [TSNode] {
        var out: [TSNode] = []
        eachNamedChild(from: range.location) { n, r in
            if r.location > range.upperBound { return false }
            out.append(n)
            return true
        }
        return out
    }
    /// Goes through the named children that end at a place or after it, until told to stop.
    func eachNamedChild(from start: Int, _ next: (TSNode, NSRange) -> Bool) {
        var c = ts_tree_cursor_new(self)
        defer { ts_tree_cursor_delete(&c) }
        // The jump fails where only plain text follows the child before, so it starts further back until it works.
        var from = max(0, start - 1)
        var back = 64
        while ts_tree_cursor_goto_first_child_for_byte(&c, UInt32(from * 2)) < 0 {
            if from == 0 { return }
            from = max(0, from - back)
            back *= 4
        }
        repeat {
            let n = ts_tree_cursor_current_node(&c)
            let r = n.range
            if r.upperBound >= start, ts_node_is_named(n), !next(n, r) { return }
        } while ts_tree_cursor_goto_next_sibling(&c)
    }
    func field(_ name: String) -> TSNode? {
        let n = ts_node_child_by_field_name(self, name, UInt32(name.utf8.count))
        return n.isNull ? nil : n
    }
}

/// One of Neovim's query files, with the rules plain tree-sitter leaves to the editor.
final class Query {
    private enum Arg {
        case capture(UInt32)
        case string(String)
    }
    /// A condition of a rule, on every node with one capture.
    private struct Test {
        enum Kind {
            case equals(String?), sameAs(Int), oneOf(Set<String>), contains([String])
            case fits(String, lua: Bool)
            case within([[CChar]], directly: Bool)
        }
        let capture: Int, kind: Kind, not: Bool
    }
    /// What a pattern's rules come to: conditions on the text, and settings that are the same for all of its matches.
    private struct Pattern {
        var tests: [Test] = [], meta: [String: String] = [:], offsets: [Int: [Int]] = [:]
    }
    struct Match {
        let pattern: Int, captures: [(name: Int, node: TSNode)], meta: [String: String], offsets: [Int: [Int]]
    }
    let names: [String]
    /// The colour of each capture, if it has one.
    let colours: [NSColor?]
    private let query: OpaquePointer, patterns: [Pattern]
    private var expressions: [String: NSRegularExpression] = [:]
    private let lock = NSLock()  // colours are also made in the background
    static let known: Set<String> = [
        "eq?", "any-of?", "lua-match?", "match?", "vim-match?", "contains?", "has-ancestor?", "has-parent?",
    ]
    static let directives: Set<String> = ["set!", "offset!", "gsub!", "trim!"]
    let unknown: Set<String>

    static func read(_ folder: URL, _ kind: String) -> String {
        (try? String(contentsOf: folder.appending(path: "\(kind).scm"), encoding: .utf8)) ?? ""
    }
    convenience init?(_ language: Language, _ kind: String) {
        guard let g = language.grammar, let f = Grammars.folder(language.id) else { return nil }
        self.init(language.id, kind, Self.read(f, kind), g)
    }
    init?(_ id: String, _ kind: String, _ text: String, _ grammar: OpaquePointer) {
        guard !text.isEmpty else { return nil }
        var offset: UInt32 = 0
        var error = TSQueryErrorNone
        guard let q = ts_query_new(grammar, text, UInt32(text.utf8.count), &offset, &error) else {
            NSLog(
                "Pluto: \(id) \(kind) query failed near: %@",
                String(decoding: Array(text.utf8)[Int(offset)...].prefix(80), as: UTF8.self))
            return nil
        }
        query = q
        func string(_ i: UInt32) -> String {
            var n: UInt32 = 0
            return String(cString: ts_query_string_value_for_id(q, i, &n))
        }
        names = (0..<ts_query_capture_count(q)).map {
            var n: UInt32 = 0
            return String(cString: ts_query_capture_name_for_id(q, $0, &n))
        }
        colours = names.map { $0.hasPrefix("_") ? nil : Theme.colour(for: $0) }
        var unknown: Set<String> = []
        patterns = (0..<ts_query_pattern_count(q)).map { p in
            var n: UInt32 = 0
            var out = Pattern()
            var current: [Arg] = []
            guard let steps = ts_query_predicates_for_pattern(q, p, &n) else { return out }
            for i in 0..<Int(n) {
                switch steps[i].type {
                case TSQueryPredicateStepTypeCapture: current.append(.capture(steps[i].value_id))
                case TSQueryPredicateStepTypeString: current.append(.string(string(steps[i].value_id)))
                default:
                    if case .string(let name)? = current.first {
                        Self.add(name, Array(current.dropFirst()), to: &out, &unknown)
                    }
                    current = []
                }
            }
            return out
        }
        self.unknown = unknown
    }
    private static func add(_ rule: String, _ args: [Arg], to p: inout Pattern, _ unknown: inout Set<String>) {
        let not = rule.hasPrefix("not-")
        let name = not ? String(rule.dropFirst(4)) : rule
        if !known.contains(name) && !directives.contains(name) { unknown.insert(rule) }
        var capture = -1
        if case .capture(let i)? = args.first { capture = Int(i) }
        let strings = args.compactMap { if case .string(let s) = $0 { s } else { nil } }
        func test(_ k: Test.Kind) { p.tests.append(.init(capture: capture, kind: k, not: not)) }
        switch name {
        case "eq?":
            if args.count > 1, case .capture(let j) = args[1] {
                test(.sameAs(Int(j)))
            } else {
                test(.equals(strings.first))
            }
        case "any-of?": test(.oneOf(Set(strings)))
        case "lua-match?": test(.fits(strings.first ?? "", lua: true))
        case "match?", "vim-match?": test(.fits(strings.first ?? "", lua: false))
        case "contains?": test(.contains(strings))
        case "has-ancestor?": test(.within(strings.map { Array($0.utf8CString) }, directly: false))
        case "has-parent?": test(.within(strings.map { Array($0.utf8CString) }, directly: true))
        case "set!": if let k = strings.first { p.meta[k] = strings.count > 1 ? strings[1] : "" }
        case "offset!": p.offsets[capture] = strings.compactMap(Int.init)
        default: break
        }
    }
    deinit { ts_query_delete(query) }

    /// Lua patterns as regular expressions.
    private static func translate(_ lua: String) -> String {
        let classes: [Character: String] = [
            "a": "a-zA-Z", "d": "0-9", "l": "a-z", "u": "A-Z", "w": "a-zA-Z0-9", "s": "\\s", "x": "0-9a-fA-F",
            "p": "!-/:-@\\[-`{-~",
        ]
        var out = ""
        var set = false
        var it = lua.makeIterator()
        while let c = it.next() {
            if c == "%", let n = it.next() {
                if let k = classes[n] { out += set ? k : "[\(k)]" } else { out += "\\\(n)" }
            } else if c == "[" {
                set = true
                out += "["
            } else if c == "]" {
                set = false
                out += "]"
            } else if c == "-" && !set {
                out += "*?"
            } else if "\\{}|".contains(c) {
                out += "\\\(c)"
            } else {
                out.append(c)
            }
        }
        return out
    }
    private func regex(_ p: String, lua: Bool) -> NSRegularExpression? {
        lock.lock()
        defer { lock.unlock() }
        if let hit = expressions[p] { return hit }
        let r = try? NSRegularExpression(
            pattern: lua ? Self.translate(p) : p.replacingOccurrences(of: "\\c", with: "(?i)"))
        expressions[p] = r
        return r
    }

    /// All matches, or on the main thread those that were found in time.
    func matches(
        _ root: TSNode, in range: NSRange, of text: NSString, _ limit: TimeLimit? = .here()
    ) -> [Match] {
        guard let cursor = ts_query_cursor_new() else { return [] }
        defer { ts_query_cursor_delete(cursor) }
        ts_query_cursor_set_match_limit(cursor, 4096)
        _ = ts_query_cursor_set_byte_range(cursor, UInt32(range.location * 2), UInt32(range.upperBound * 2))
        // Deep in nested code, each step takes as long as the nesting is deep.
        var options = TSQueryCursorOptions(payload: limit.map { Unmanaged.passUnretained($0).toOpaque() }) {
            Unmanaged<TimeLimit>.fromOpaque($0!.pointee.payload!).takeUnretainedValue().check()
        }
        return withExtendedLifetime(limit) {
            withUnsafePointer(to: &options) {
                if limit == nil {
                    ts_query_cursor_exec(cursor, query, root)
                } else {
                    ts_query_cursor_exec_with_options(cursor, query, root, $0)
                }
                return read(cursor, text, limit)
            }
        }
    }
    private func read(_ cursor: OpaquePointer, _ text: NSString, _ limit: TimeLimit?) -> [Match] {
        var m = TSQueryMatch()
        var out: [Match] = []
        while limit?.check() != true, ts_query_cursor_next_match(cursor, &m) {
            let p = patterns[Int(m.pattern_index)]
            let found = UnsafeBufferPointer(start: m.captures, count: Int(m.capture_count))
            guard p.tests.allSatisfy({ holds($0, found, text) }) else { continue }
            out.append(
                .init(
                    pattern: Int(m.pattern_index), captures: found.map { (Int($0.index), $0.node) }, meta: p.meta,
                    offsets: p.offsets))
        }
        return out
    }
    private static func word(_ n: TSNode, _ text: NSString) -> String {
        let r = n.range
        if r.length > 4096 || r.upperBound > text.length { return "" }
        return withUnsafeTemporaryAllocation(of: unichar.self, capacity: max(1, r.length)) { b in
            text.getCharacters(b.baseAddress!, range: r)
            let letters = b[..<r.length]
            // Swift's own way round is ten times slower for a short name.
            if letters.allSatisfy({ $0 < 128 }) {
                return String(unsafeUninitializedCapacity: r.length) { out in
                    for i in 0..<r.length { out[i] = UInt8(truncatingIfNeeded: letters[i]) }
                    return r.length
                }
            }
            return String(decoding: UnsafeBufferPointer(rebasing: b[..<r.length]), as: UTF16.self)
        }
    }
    private func holds(_ t: Test, _ captures: UnsafeBufferPointer<TSQueryCapture>, _ text: NSString) -> Bool {
        func all(_ test: (String) -> Bool) -> Bool {
            captures.allSatisfy { Int($0.index) != t.capture || test(Self.word($0.node, text)) != t.not }
        }
        switch t.kind {
        case .equals(let s): return all { $0 == s }
        case .sameAs(let j):
            let o = captures.first { Int($0.index) == j }.map { Self.word($0.node, text) }
            return all { $0 == o }
        case .oneOf(let s): return all { s.contains($0) }
        case .contains(let s): return all { w in s.contains { w.contains($0) } }
        case .fits(let p, let lua):
            let r = regex(p, lua: lua)
            return all { r?.firstMatch(in: $0, range: .init(location: 0, length: $0.utf16.count)) != nil }
        case .within(let types, let directly):
            let found = captures.contains {
                guard Int($0.index) == t.capture else { return false }
                let around = directly ? $0.node.parent.map { [$0] } ?? [] : Array($0.node.outwards.dropFirst())
                return around.contains { n in
                    let type = ts_node_type(n)!
                    return types.contains { strcmp($0, type) == 0 }
                }
            }
            return found != t.not
        }
    }
}

/// A file's syntax tree and what is derived from it.
final class Syntax {
    let language: Language
    private let grammar: OpaquePointer, parser: OpaquePointer
    private(set) var tree: OpaquePointer?
    /// Each has a lock of its own, since reading one can take a tenth of a second and must not hold up another.
    private final class Slot {
        private let lock = NSLock()
        private var made: Query??
        func get(_ make: () -> Query?) -> Query? {
            lock.withLock {
                if let made { return made }
                let q = make()
                made = .some(q)
                return q
            }
        }
        /// Looked up, but not there. One that is still being read may turn out that way.
        var isMissing: Bool {
            guard lock.try() else { return true }
            defer { lock.unlock() }
            return made.map { $0 == nil } ?? false
        }
    }
    private static var queries: [String: Slot] = [:]
    private static let lock = NSLock()
    static func query(_ l: Language, _ kind: String) -> Query? {
        let key = l.id + "/" + kind
        let slot = lock.withLock {
            if let s = queries[key] { return s }
            let s = Slot()
            queries[key] = s
            return s
        }
        return slot.get { Query(l, kind) }
    }
    /// When a language arrives, what was looked up without it is out of date.
    static func forgetQueries(all: Bool = false) {
        lock.withLock { queries = all ? [:] : queries.filter { !$0.value.isMissing } }
    }
    /// Nil when the language's grammar was not downloaded.
    init?(_ l: Language) {
        guard let g = l.grammar else { return nil }
        language = l
        grammar = g
        parser = ts_parser_new()
        ts_parser_set_language(parser, g)
    }
    deinit {
        (old + inners.map(\.tree)).forEach { ts_tree_delete($0) }
        if let tree { ts_tree_delete(tree) }
        ts_parser_delete(parser)
    }
    var root: TSNode? { tree.map { ts_tree_root_node($0) } }

    static func point(_ offset: Int, _ lines: LineIndex) -> TSPoint {
        let l = lines.line(at: offset)
        return .init(row: UInt32(l), column: UInt32((offset - lines.start(l)) * 2))
    }

    /// Tells the tree about a change. The places are its start and end before it, and its end now.
    func edit(_ range: NSRange, newLength: Int, from: Place, to: Place, now: Place) {
        guard let tree else { return }
        func point(_ p: Place) -> TSPoint { .init(row: UInt32(p.line), column: UInt32(p.column * 2)) }
        var e = TSInputEdit(
            start_byte: UInt32(range.location * 2), old_end_byte: UInt32(range.upperBound * 2),
            new_end_byte: UInt32((range.location + newLength) * 2),
            start_point: point(from), old_end_point: point(to), new_end_point: point(now))
        ts_tree_edit(tree, &e)
        edits += 1
        emphases = [:]
        for i in inners.indices where range.location <= inners[i].ranges.last!.upperBound {
            ts_tree_edit(inners[i].tree, &e)
            if range.upperBound >= inners[i].ranges[0].location { inners[i].isStale = true }
            for k in inners[i].ranges.indices {
                let r = inners[i].ranges[k]
                func moved(_ p: Int) -> Int {
                    p >= range.upperBound ? p + newLength - range.length : min(p, range.location)
                }
                let a = r.location <= range.location ? r.location : moved(r.location)
                inners[i].ranges[k] = .init(location: a, length: max(0, moved(r.upperBound) - a))
            }
        }
    }
    /// Brings the tree up to date. False if that would take longer than `limit`, and then nothing changed.
    @discardableResult func parse(_ text: NSString, within limit: Double? = nil) -> Bool {
        guard let new = Reader(text).parse(parser, old: tree, within: limit) else { return false }
        install(new)
        return true
    }

    func hasOldNotes(_ t: NSString) -> Bool { noted.map { $0.edits != edits || $0.length != t.length } ?? false }
    private var noted: (edits: Int, length: Int, notes: LiveNotes)?
    /// The footnotes and link addresses of a Markdown document.
    /// In a large one they may be those from before the last edits, unless it has to be `exact`.
    func notes(_ t: NSString, exact: Bool = false) -> LiveNotes {
        if let noted, !exact && t.length > 100_000 || noted.edits == edits && noted.length == t.length {
            return noted.notes
        }
        let new = LiveNotes(t, root)
        noted = (edits, t.length, new)
        return new
    }

    /// Languages of embedded code that were not downloaded. Copies made for the background share it.
    final class Missing {
        private let lock = NSLock()
        private var ids: Set<String> = []
        var all: [String] { lock.withLock { ids.sorted() } }
        func add(_ id: String) {
            if lock.withLock({ ids.insert(id).inserted }) { DispatchQueue.main.async { Toolbox.shared.announce() } }
        }
    }
    private(set) var missing = Missing()

    // MARK: Embedded code
    /// Trees of embedded code, such as the inline text of each Markdown paragraph. An edit only parses what it touched.
    private struct Inner {
        let language: Language
        var ranges: [NSRange], tree: OpaquePointer, isStale = false
    }
    /// Called once embedded code that takes long was parsed in the background. Without it, everything is parsed at once.
    var embeddedCodeArrived: (() -> Void)?
    static let longEmbedded = 8000
    /// How many seconds embedded code may take in the background. Without that, a strange paragraph could go on for hours.
    private static let longest = 10.0
    /// The edit after which some embedded code took too long, so that it isn't tried again until the next one.
    private var hopeless = -1
    private var edits = 0
    private(set) var parsingInner = false
    /// What was found in the trees of paragraphs, for as long as they stay the same.
    var emphases: [OpaquePointer: [Emphasis]] = [:]
    private var inners: [Inner] = [], old: [OpaquePointer] = []
    /// Lets go of what is no longer needed. Not while a tree is being walked.
    func tidy() {
        if inners.count > 300 {
            old += inners.prefix(inners.count - 200).map(\.tree)
            inners.removeFirst(inners.count - 200)
        }
        for t in old {
            emphases[t] = nil
            ts_tree_delete(t)
        }
        old = []
    }
    private func place(of i: Injection) -> Int? {
        inners.lastIndex { $0.ranges[0].location == i.ranges[0].location && $0.language.id == i.language.id }
    }
    /// The tree of some embedded code. It stays valid until the next call of `colours` or `live`.
    func inner(_ i: Injection, _ text: NSString, _ lines: LineIndex) -> OpaquePointer? {
        let k = place(of: i)
        let isHere = Thread.isMainThread && Document.patience < 1
        if let k, !inners[k].isStale, inners[k].ranges == i.ranges { return inners[k].tree }
        // Until a long paragraph is parsed again, what was known of it moves along with the edits.
        // One that was just opened shows plain for a moment instead.
        let isLong =
            embeddedCodeArrived != nil && (k != nil || isHere)
            && i.ranges.reduce(0, { $0 + $1.length }) > Self.longEmbedded
        let new =
            isLong
            ? nil
            : Self.parse(
                i.ranges, i.language, text, lines, old: k.map { inners[$0].tree },
                within: isHere ? limit?.left ?? TimeLimit.atOnce : Self.longest)
        if new == nil, let embeddedCodeArrived, isLong || isHere {
            let shown = k.map { inners[$0].tree }
            guard !parsingInner, hopeless != edits else { return shown }
            parsingInner = true
            let start = edits
            let copy = text.copy() as! NSString
            inDepth { [weak self] in
                let new = Self.parse(i.ranges, i.language, copy, lines, within: Self.longest)
                DispatchQueue.main.async { [weak self] in
                    guard let new else {
                        self?.parsingInner = false
                        self?.hopeless = start
                        return
                    }
                    guard let self else {
                        ts_tree_delete(new)
                        return
                    }
                    parsingInner = false
                    if edits == start, let k = place(of: i) {
                        old.append(inners[k].tree)
                        inners[k] = .init(language: i.language, ranges: i.ranges, tree: new)
                    } else if edits == start {
                        inners.append(.init(language: i.language, ranges: i.ranges, tree: new))
                    } else {
                        ts_tree_delete(new)
                    }
                    embeddedCodeArrived()
                }
            }
            return shown
        }
        guard let new else { return nil }
        if let k {
            old.append(inners[k].tree)
            inners.remove(at: k)
        }
        inners.append(.init(language: i.language, ranges: i.ranges, tree: new))
        return new
    }

    /// Parses a copy of the text on any thread, starting from this tree. Hand the result to `install`.
    func parsing(_ copy: NSString) -> () -> OpaquePointer? {
        let old = tree.flatMap { ts_tree_copy($0) }
        let grammar = grammar
        return {
            guard let p = ts_parser_new() else { return nil }
            defer {
                ts_parser_delete(p)
                if let old { ts_tree_delete(old) }
            }
            ts_parser_set_language(p, grammar)
            return Reader(copy).parse(p, old: old)
        }
    }
    func install(_ new: OpaquePointer) {
        if let tree { ts_tree_delete(tree) }
        tree = new
    }

    /// Its own copy of the tree, for another thread.
    private func twin() -> Syntax {
        let t = Syntax(language)!
        t.tree = tree.flatMap { ts_tree_copy($0) }
        return t
    }
    /// Finds the colours for some ranges on any thread, from copies of the tree and the text.
    func colouring(_ ranges: [NSRange], of copy: NSString, lines: LineIndex) -> () -> [[(NSRange, NSColor)]] {
        let twin = twin()
        twin.missing = missing
        twin.inners = inners.map {
            var i = $0
            i.tree = ts_tree_copy($0.tree)
            return i
        }
        return { ranges.map { twin.colours(in: $0, of: copy, lines: lines) } }
    }

    /// What all the steps of colouring share on the main thread.
    private var limit: TimeLimit?
    /// Whether the last colours are incomplete, because the main thread could not wait for the rest.
    private(set) var ranOut = false
    /// The colours for a range, as runs in order. Gaps are plain.
    func colours(
        in range: NSRange, of text: NSString, lines: LineIndex, within seconds: Double = TimeLimit.atOnce
    ) -> [(NSRange, NSColor)] {
        tidy()
        guard let root, range.length > 0 else { return [] }
        var palette: [NSColor] = []
        var ids: [ObjectIdentifier: UInt8] = [:]
        var cells = [UInt8](repeating: 0, count: range.length)
        func paint(_ r: NSRange, _ c: NSColor) {
            let id =
                ids[ObjectIdentifier(c)]
                ?? {
                    palette.append(c)
                    let i = UInt8(palette.count)
                    ids[ObjectIdentifier(c)] = i
                    return i
                }()
            let a = max(r.location, range.location) - range.location
            let b = min(r.upperBound, range.upperBound) - range.location
            if a < b { for i in a..<b { cells[i] = id } }
        }
        limit = .here(seconds)
        highlight(root, language, in: range, text, lines, depth: 0, paint)
        ranOut = limit?.isOver ?? false
        limit = nil
        var out: [(NSRange, NSColor)] = []
        var i = 0
        while i < cells.count {
            var j = i + 1
            while j < cells.count && cells[j] == cells[i] { j += 1 }
            if cells[i] > 0 {
                out.append((.init(location: range.location + i, length: j - i), palette[Int(cells[i]) - 1]))
            }
            i = j
        }
        return out
    }
    private func highlight(
        _ root: TSNode, _ language: Language, in range: NSRange, _ text: NSString, _ lines: LineIndex, depth: Int,
        _ paint: (NSRange, NSColor) -> Void
    ) {
        if let q = Self.query(language, "highlights") {
            // Markdown reads as prose: only its links are coloured, and the code, formulas and metadata inside it in their own way.
            let isProse = ["markdown", "markdown_inline"].contains(language.id)
            var hits: [(priority: Int, start: Int, length: Int, pattern: Int, colour: NSColor)] = []
            for m in q.matches(root, in: range, of: text, limit ?? .here()) {
                let priority = m.meta["priority"].flatMap(Int.init) ?? 100
                for c in m.captures {
                    guard let colour = q.colours[c.name], !isProse || q.names[c.name].hasPrefix("markup.link")
                    else { continue }
                    let r = c.node.range
                    hits.append((priority, r.location, r.length, m.pattern, colour))
                }
            }
            // Inner nodes beat outer ones, and later rules beat earlier ones, as in Neovim.
            hits.sort {
                ($0.priority, $0.start, -$0.length, $0.pattern) < ($1.priority, $1.start, -$1.length, $1.pattern)
            }
            for h in hits { paint(.init(location: h.start, length: h.length), h.colour) }
            if isProse, let q = Self.query(language, "symbols") {
                for m in q.matches(root, in: range, of: text, limit ?? .here()) {
                    for c in m.captures {
                        if c.node.type == "emphasis_delimiter", c.node.parent?.type != "strikethrough" { continue }
                        var r = c.node.range
                        if q.names[c.name] == "symbol.first" { r.length = 1 }
                        paint(r, Theme.symbol)
                    }
                }
            }
            if language.id == "markdown_inline" {
                for e in emphasis(root, text) { e.marks.forEach { paint($0, Theme.symbol) } }
            }
        }
        guard depth < 3 else { return }
        for i in injections(root, language, in: range, text, lines) {
            guard let tree = inner(i, text, lines) else { continue }
            highlight(ts_tree_root_node(tree), i.language, in: range, text, lines, depth: depth + 1, paint)
        }
    }

    struct Injection {
        let language: Language
        var ranges: [NSRange]
    }
    /// Embedded code, such as a Markdown code block or its inline text.
    func injections(_ root: TSNode, _ language: Language, in range: NSRange, _ text: NSString, _ lines: LineIndex)
        -> [Injection]
    {
        guard let q = Self.query(language, "injections") else { return [] }
        var out: [Injection] = []
        var combined: [Int: Int] = [:]
        var seen: Set<String> = []
        for m in q.matches(root, in: range, of: text, limit ?? .here()) {
            var name = m.meta["injection.language"]
            if let c = m.captures.first(where: { q.names[$0.name] == "injection.language" }) {
                name = text.substring(with: c.node.range)
            }
            if m.meta["injection.self"] != nil { name = language.id }
            guard let name, let inner = Language.named(name.trimmingCharacters(in: .whitespaces)) else { continue }
            guard inner.grammar != nil else {
                missing.add(inner.id)
                continue
            }
            var ranges: [NSRange] = []
            for c in m.captures where q.names[c.name] == "injection.content" {
                var r = c.node.range
                if let o = m.offsets[c.name], o.count == 4 {
                    func shift(_ at: Int, _ row: Int, _ col: Int) -> Int {
                        let l = lines.line(at: at)
                        return row == 0
                            ? at + col : max(0, min(lines.length, lines.start(l + row) + (at - lines.start(l)) + col))
                    }
                    let a = shift(r.location, o[0], o[1])
                    let b = shift(r.upperBound, o[2], o[3])
                    r = .init(location: a, length: max(0, b - a))
                }
                if m.meta["injection.include-children"] != nil {
                    ranges.append(r)
                    continue
                }
                var at = r.location
                for k in c.node.namedChildren {
                    let k = k.range
                    if k.location > at { ranges.append(.init(location: at, length: k.location - at)) }
                    at = max(at, k.upperBound)
                }
                if at < r.upperBound { ranges.append(.init(location: at, length: r.upperBound - at)) }
            }
            ranges.removeAll { $0.length == 0 || $0.upperBound > text.length }
            // "$5 and $6" is money: math touches its dollar signs.
            if inner.id == "latex", language.id == "markdown_inline", let f = ranges.first, let l = ranges.last,
                f.length > 2
            {
                func blank(_ i: Int) -> Bool { [9, 10, 13, 32].contains(text.character(at: i)) }
                if text.character(at: f.location) == 36, text.character(at: f.location + 1) != 36,
                    blank(f.location + 1) || blank(l.upperBound - 2)
                {
                    continue
                }
            }
            guard let f = ranges.first, seen.insert("\(inner.id)\(f.location)-\(ranges.last!.upperBound)").inserted
            else { continue }
            if inner.id == language.id && ranges == [root.range] { continue }
            if m.meta["injection.combined"] != nil {
                if let k = combined[m.pattern] {
                    out[k].ranges += ranges
                } else {
                    combined[m.pattern] = out.count
                    out.append(.init(language: inner, ranges: ranges))
                }
            } else {
                out.append(.init(language: inner, ranges: ranges))
            }
        }
        let missed = language.id == "markdown_inline" ? missedTags(root, in: range, text) : []
        if !missed.isEmpty, let html = Language.named("html"), html.grammar != nil {
            if let k = out.firstIndex(where: { $0.language.id == "html" }) {
                out[k].ranges = (out[k].ranges + missed).sorted { $0.location < $1.location }
            } else {
                out.append(.init(language: html, ranges: missed))
            }
        }
        return out
    }
    /// Tags that Markdown's grammar takes for text, since one of their attributes has no value: `<video controls>`.
    func missedTags(_ root: TSNode, in range: NSRange, _ text: NSString) -> [NSRange] {
        var r = NSIntersectionRange(root.range, range)
        guard r.length > 0 else { return [] }
        r = NSIntersectionRange(root.range, text.paragraphRange(for: r))
        guard text.range(of: "<", options: .literal, range: r).location != NSNotFound else { return [] }
        return (HTMLTag.pattern.matches(in: text as String, range: r, TimeLimit()) ?? []).map(\.range).filter { t in
            !ts_node_descendant_for_byte_range(root, UInt32(t.location * 2), UInt32((t.location + 1) * 2)).isInside([
                "html_tag", "code_span", "latex_block", "uri_autolink", "backslash_escape",
            ])
        }
    }
    static func parse(
        _ ranges: [NSRange], _ l: Language, _ text: NSString, _ lines: LineIndex, old: OpaquePointer? = nil,
        within limit: Double? = nil
    ) -> OpaquePointer? {
        guard let g = l.grammar, let p = ts_parser_new() else { return nil }
        defer { ts_parser_delete(p) }
        ts_parser_set_language(p, g)
        let r = ranges.sorted { $0.location < $1.location }.map {
            TSRange(
                start_point: point($0.location, lines), end_point: point($0.upperBound, lines),
                start_byte: UInt32($0.location * 2), end_byte: UInt32($0.upperBound * 2))
        }
        guard ts_parser_set_included_ranges(p, r, UInt32(r.count)) else { return nil }
        return Reader(text).parse(p, old: old, within: limit)
    }

    /// The language at a position, looking inside embedded code.
    func language(at offset: Int, _ text: NSString, _ lines: LineIndex) -> Language {
        guard let root else { return language }
        for i in injections(root, language, in: .init(location: offset, length: 1), text, lines)
        where i.language.id != "markdown_inline" {
            if i.ranges.contains(where: { $0.location <= offset && offset <= $0.upperBound }) { return i.language }
        }
        return language
    }
    func node(at offset: Int, length: Int = 0) -> TSNode? {
        guard let root else { return nil }
        let n = ts_node_descendant_for_byte_range(root, UInt32(offset * 2), UInt32((offset + length) * 2))
        return n.isNull ? nil : n
    }
    /// The trees around a range: the file's own, then those of the code embedded there.
    private func around(_ range: NSRange, _ text: NSString, _ lines: LineIndex, _ use: (TSNode) -> Void) {
        let all = NSRange(location: 0, length: text.length)
        let near = NSIntersectionRange(.init(location: max(0, range.location - 1), length: range.length + 2), all)
        func go(_ root: TSNode, _ language: Language, _ depth: Int) {
            use(root)
            guard depth < 3 else { return }
            for i in injections(root, language, in: near, text, lines) {
                guard let a = i.ranges.first?.location, let b = i.ranges.last?.upperBound, a <= range.location,
                    range.upperBound <= b, let tree = inner(i, text, lines)
                else { continue }
                go(ts_tree_root_node(tree), i.language, depth + 1)
            }
        }
        if let root { go(root, language, 0) }
    }
    /// The smallest node that holds a range. Next to a cursor, a named one wins, and then the one after it.
    private static func holding(_ range: NSRange, _ root: TSNode) -> TSNode? {
        func find(_ a: Int, _ b: Int) -> TSNode? {
            let n = ts_node_descendant_for_byte_range(root, UInt32(a * 2), UInt32(b * 2))
            return n.isNull || n.range.location > range.location || n.range.upperBound < range.upperBound ? nil : n
        }
        guard range.isEmpty else { return find(range.location, range.upperBound) }
        let at = range.location
        let before = at > 0 ? find(at - 1, at) : nil
        guard let after = find(at, at + 1) else { return before }
        guard let before else { return after }
        if before.range.upperBound == at, after.range.location == at {
            return ts_node_is_named(after) || !ts_node_is_named(before) ? after : before
        }
        return before.range.length < after.range.length ? before : after
    }
    /// The next larger piece of syntax around a range, and its type.
    func larger(than range: NSRange, _ text: NSString, _ lines: LineIndex) -> (range: NSRange, type: String)? {
        var range = range
        while true {
            var best: TSNode?
            around(range, text, lines) { root in
                let n = Self.holding(range, root)?.outwards.first { $0.range.length > range.length }
                if let n, n.range.length <= best?.range.length ?? .max { best = n }
            }
            guard let best else { return nil }
            if ts_node_is_named(best) { return (best.range, best.type) }
            range = best.range
        }
    }
    /// The piece of syntax after or before the one that holds a range, or else after or before what that is in.
    func sibling(of range: NSRange, next: Bool, _ text: NSString, _ lines: LineIndex) -> NSRange? {
        var best: NSRange?
        around(range, text, lines) { root in
            guard let n = Self.holding(range, root) else { return }
            // A cursor remembers its way down, so going back up takes no time.
            var c = ts_tree_cursor_new(root)
            defer { ts_tree_cursor_delete(&c) }
            while ts_tree_cursor_current_node(&c).id != n.id,
                ts_tree_cursor_goto_first_child_for_byte(&c, ts_node_start_byte(n)) >= 0
            {}
            while !(next ? ts_tree_cursor_goto_next_sibling(&c) : ts_tree_cursor_goto_previous_sibling(&c)) {
                if !ts_tree_cursor_goto_parent(&c) { return }
            }
            let r = ts_tree_cursor_current_node(&c).range
            if best.map({ next ? r.location <= $0.location : r.upperBound >= $0.upperBound }) ?? true { best = r }
        }
        return best
    }
    /// Whether typing here would be inside a comment or string.
    func isText(at offset: Int) -> Bool {
        for c in node(at: max(0, offset - 1), length: 1)?.outwards ?? [] {
            let t = c.type
            if t.contains("comment") || t.contains("string") || t.contains("char_literal") {
                let r = c.range
                return offset > r.location && (offset < r.upperBound || t.contains("line_comment") || t == "comment")
            }
        }
        return false
    }
    /// The bracket that belongs to the one at `offset`.
    func partner(of offset: Int) -> Int? {
        let pairs = ["(": ")", "[": "]", "{": "}"]
        let back = [")": "(", "]": "[", "}": "{"]
        guard let n = node(at: offset, length: 1), n.range.length == 1, let p = n.parent else { return nil }
        func place(_ k: TSNode?) -> Int? { k.flatMap { $0.range.length == 1 ? $0.range.location : nil } }
        let t = n.type
        if let close = pairs[t] {
            // First at the end where it should be, since a list can have a hundred thousand items.
            let count = ts_node_child_count(p)
            for i in 1...max(1, min(3, count)) where count > 0 {
                let k = ts_node_child(p, count - i)
                if k.range.location <= offset { return nil }
                if k.type == close { return place(k) }
            }
            return place(p.children.last { $0.type == close && $0.range.location > offset })
        }
        if let open = back[t] {
            var found: TSNode?
            p.eachChild {
                if $0.range.location >= offset { return false }
                if $0.type == open { found = $0 }
                return found == nil
            }
            return place(found)
        }
        return nil
    }
    /// Foldable lines starting in a range: first line, last line.
    func folds(in range: NSRange, _ text: NSString, _ lines: LineIndex) -> [Int: Int] {
        guard let root, let q = Self.query(language, "folds") else { return [:] }
        var out: [Int: Int] = [:]
        for m in q.matches(root, in: range, of: text, limit ?? .here()) {
            for c in m.captures where q.names[c.name] == "fold" {
                let r = c.node.range
                guard r.length > 0 else { continue }
                let a = lines.line(at: r.location)
                let b = lines.line(at: r.upperBound - 1)
                if b > a { out[a] = max(out[a] ?? 0, b) }
            }
        }
        return out
    }

    struct Symbol { let name: String, kind: String, range: NSRange, nameRange: NSRange, depth: Int }
    private static let kinds: [(String, String)] = [
        ("function", "f"), ("method", "m"), ("struct", "s"), ("class", "c"), ("enum", "e"), ("trait", "t"),
        ("interface", "i"), ("protocol", "p"), ("impl", "i"), ("mod_item", "n"), ("module", "n"), ("namespace", "n"),
        ("type_alias", "t"), ("type_item", "t"), ("type_spec", "t"), ("const_item", "k"), ("static_item", "k"),
        ("macro_definition", "m"), ("section", "h"),
    ]
    /// Lists the symbols on any thread, from copies of the tree and the text.
    func listing(of copy: NSString) -> () -> [Symbol] {
        let twin = twin()
        return { twin.symbols(in: copy) }
    }
    /// Named declarations, outermost first.
    func symbols(in text: NSString) -> [Symbol] {
        guard let root else { return [] }
        var out: [Symbol] = []
        func name(_ n: TSNode) -> TSNode? {
            if n.type == "impl_item" { return n.field("type") }
            if language.id == "markdown" {
                return n.namedChildren.first { $0.type == "atx_heading" }?.field("heading_content")
                    ?? n.namedChildren.first { $0.type == "atx_heading" }
            }
            if let x = n.field("name") { return x }
            var d = n.field("declarator")
            while let x = d { if let y = x.field("declarator") { d = y } else { return x } }
            return nil
        }
        func walk(_ n: TSNode, _ depth: Int, _ level: Int) {
            guard level < 60, out.count < 5000 else { return }
            var next = depth
            let t = n.type
            let isDeclaration =
                t.hasSuffix("_item") || t.hasSuffix("_declaration") || t.hasSuffix("_definition")
                || t.hasSuffix("_spec") || t.hasSuffix("_specifier") || t == "section" || t == "enum_item"
            let isArrow =
                t == "variable_declarator"
                && ["arrow_function", "function_expression"].contains(n.field("value")?.type ?? "")
            if isArrow || isDeclaration, let kind = isArrow ? "f" : Self.kinds.first(where: { t.contains($0.0) })?.1,
                let x = name(n), x.range.length > 0, x.range.upperBound <= text.length
            {
                let s = text.substring(with: x.range).trimmingCharacters(in: .whitespacesAndNewlines)
                if !(t.hasSuffix("_specifier") && n.field("body") == nil) {
                    out.append(.init(name: s, kind: kind, range: n.range, nameRange: x.range, depth: depth))
                    next += 1
                }
            }
            for k in n.namedChildren { walk(k, next, level + 1) }
        }
        walk(root, 0, 0)
        return out
    }
}
