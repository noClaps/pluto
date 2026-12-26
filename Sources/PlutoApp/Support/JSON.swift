import Foundation

/// Loosely shaped JSON, as language servers send it. Missing parts read as nil.
@dynamicMemberLookup
struct JSON {
    let raw: Any?
    init(_ r: Any?) { raw = r is NSNull ? nil : r }
    init(data: Data) {
        self.init(try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed, .json5Allowed]))
    }
    subscript(dynamicMember k: String) -> JSON { JSON((raw as? [String: Any])?[k]) }
    subscript(k: String) -> JSON { JSON((raw as? [String: Any])?[k]) }
    subscript(i: Int) -> JSON {
        let a = raw as? [Any] ?? []
        return JSON(a.indices.contains(i) ? a[i] : nil)
    }
    /// The file that an address names.
    var file: URL? { string.flatMap { URL(uri: $0) } }
    var exists: Bool { raw != nil }
    var string: String? { raw as? String }
    var int: Int? { (raw as? NSNumber)?.intValue }
    /// True for `true` and for an options object, which is how servers say they can do something.
    var isOn: Bool { raw is [String: Any] || (raw as? NSNumber)?.boolValue ?? false }
    var array: [JSON]? { (raw as? [Any])?.map { JSON($0) } }
    var list: [JSON] { array ?? [] }
    var strings: [String] { raw as? [String] ?? [] }
    var object: [String: JSON] { (raw as? [String: Any])?.mapValues { JSON($0) } ?? [:] }
    static func data(_ v: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
            ?? Data("null".utf8)
    }
    static func text(_ v: Any) -> String { String(decoding: data(v), as: UTF8.self) }
}

/// Values on ranges of a text that move with its edits. Edits gather until someone looks.
struct Marks<T> {
    private var all: [(range: NSRange, value: T)] = [], edits: [(range: NSRange, delta: Int, grows: Bool)] = []
    init(_ a: [(range: NSRange, value: T)] = []) { all = a.sorted { $0.range.location < $1.range.location } }
    var isEmpty: Bool { all.isEmpty }
    mutating func edit(_ r: NSRange, _ s: NSString) {
        guard !all.isEmpty else { return }
        // One edit's replacements arrive from the end backwards, so they can all be applied in one pass.
        if let e = edits.last, r.upperBound > e.range.location { settle() }
        let c = s.length > 0 ? s.character(at: 0) : 0
        edits.append((r, s.length - r.length, c == 95 || CharacterSet.alphanumerics.contains(Unicode.Scalar(c) ?? " ")))
    }
    private mutating func settle() {
        guard !edits.isEmpty else { return }
        let e = Array(edits.reversed())
        edits = []
        var first = 0
        var before = 0
        var out: [(range: NSRange, value: T)] = []
        out.reserveCapacity(all.count)
        for m in all {
            while first < e.count, e[first].range.upperBound <= m.range.location {
                before += e[first].delta
                first += 1
            }
            var r = m.range
            var i = first
            var fine = true
            while i < e.count, e[i].range.location <= m.range.upperBound {
                let x = e[i]
                i += 1
                if x.range.location == m.range.upperBound {
                    if x.grows && x.range.length == 0 { r.length += x.delta }
                    continue
                }
                if x.range.location >= m.range.location, x.range.upperBound <= m.range.upperBound {
                    r.length += x.delta
                } else {
                    fine = false
                    break
                }
            }
            r.location += before
            if fine, r.length > 0 || m.range.length == 0 { out.append((r, m.value)) }
        }
        all = out
    }
    mutating func list() -> [(range: NSRange, value: T)] {
        settle()
        return all
    }
    /// Those touching a range. Only for marks that do not overlap much, like words.
    mutating func within(_ r: NSRange) -> ArraySlice<(range: NSRange, value: T)> {
        settle()
        let a = all.firstSorted { $0.range.upperBound >= r.location }
        let b = all.firstSorted { $0.range.location > r.upperBound }
        return a < b ? all[a..<b] : []
    }
}
