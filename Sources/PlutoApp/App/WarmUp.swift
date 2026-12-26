import AppKit
import TreeSitter

/// Does what is slow only the first time, in the background: reading fonts while Pluto opens, and the grammars and
/// queries that a project needs once its files are known.
enum WarmUp {
    static func start() {
        Grammars.load()
        let size = Settings.fontSize
        DispatchQueue.global(qos: .userInitiated).async {
            for f in [
                NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .systemFont(ofSize: size),
                .boldSystemFont(ofSize: size),
            ] {
                let s = NSMutableAttributedString(string: "Text שלום سلام", attributes: [.font: f])
                s.fixAttributes(in: .init(location: 0, length: s.length))
                CTFrameDraw(
                    CTFramesetterCreateFrame(
                        CTFramesetterCreateWithAttributedString(s), .init(),
                        CGPath(rect: .init(x: 0, y: 0, width: 400, height: 40), transform: nil), nil),
                    CGContext(
                        data: nil, width: 400, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!)
            }
        }
    }

    private static let queue = DispatchQueue(label: "grammars", qos: .userInitiated)
    private static var ready: Set<String> = []
    /// Gets the languages of a project ready, the most common first. Some take a tenth of a second and several
    /// megabytes, so others wait until they are needed. `kinds` has one file for each extension, and how many there
    /// are.
    static func prepare(_ kinds: [(file: String, count: Int)]) {
        var found: [String: (Language, Int)] = [:]
        for k in kinds { if let l = Language.of(URL(filePath: k.file)) { found[l.id, default: (l, 0)].1 += k.count } }
        for (l, _) in found.values.sorted(by: { $0.1 > $1.1 }) where ready.insert(l.id).inserted {
            queue.async { prepare(l) }
        }
    }
    static func kinds(of paths: [String]) -> [(file: String, count: Int)] {
        var out: [Substring: (file: String, count: Int)] = [:]
        for p in paths {
            let name = p.utf8.lastIndex(of: UInt8(ascii: "/")).map { p[p.index(after: $0)...] } ?? p[...]
            let end = name.utf8.lastIndex(of: UInt8(ascii: ".")).map { name[$0...] } ?? name
            out[end, default: (p, 0)].count += 1
        }
        return Array(out.values)
    }
    private static func prepare(_ l: Language) {
        guard let g = l.grammar, let p = ts_parser_new() else { return }
        defer { ts_parser_delete(p) }
        let s = Array((l.parts.first?.example ?? "").utf8CString)
        if ts_parser_set_language(p, g), let t = ts_parser_parse_string(p, nil, s, UInt32(s.count - 1)) {
            ts_tree_delete(t)
        }
        for k in LanguageFile.queryKinds { _ = Syntax.query(l, k) }
    }
}
