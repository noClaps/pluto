import AppKit
import TreeSitter

/// Does what is slow only the first time, in the background while Pluto opens: reading fonts, grammars and queries.
enum WarmUp {
    static func start() {
        _ = Grammars.loaded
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
        DispatchQueue.global(qos: .userInitiated).async {
            for l in Language.all {
                guard let p = ts_parser_new() else { return }
                defer { ts_parser_delete(p) }
                let s = Array((Grammars.samples[l.id] ?? "").utf8CString)
                if ts_parser_set_language(p, l.grammar), let t = ts_parser_parse_string(p, nil, s, UInt32(s.count - 1))
                {
                    ts_tree_delete(t)
                }
                for k in ["highlights", "injections", "folds", "locals", "symbols"] { _ = Syntax.query(l, k) }
            }
        }
    }
}
