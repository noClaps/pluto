import AppKit
import CodeEditTextView

extension LiveMarkdown {
    var owner: ProjectWindow? { editor.projectWindow }
    func address(_ s: String) -> URL? {
        if let u = URL(string: s), let scheme = u.scheme?.lowercased() {
            return ["http", "https"].contains(scheme) && owner?.intelligence?.trusted == true
                ? URL(string: "https" + s.dropFirst(scheme.count)) : nil
        }
        let p = s.removingPercentEncoding ?? s
        guard !p.isEmpty, let base = doc.url?.deletingLastPathComponent() ?? owner?.root else { return nil }
        return
            (p.hasPrefix("/") && owner?.root != nil
            ? owner!.root!.appending(path: String(p.dropFirst())) : URL(filePath: p, relativeTo: base))
            .standardizedFileURL
    }
    /// The picture at an address. Nil while it is loading, after which the text at `r` is drawn again.
    func picture(_ s: String, for r: NSRange) -> NSImage? {
        guard let u = address(s) else { return nil }
        let p = LivePictures.shared.picture(u, for: self)
        if p == nil { waiting.insert(integersIn: Range(r)!) }
        return p
    }
    private func captionMath(_ s: String, _ size: CGFloat) -> [(MathRange, MathPictures.Key)] {
        let t = s as NSString
        return MathScan.ranges(t, latex: false).filter { !$0.display && $0.range.upperBound < t.length }.map {
            ($0, .init(tex: t.substring(with: $0.range), display: false, size: size, dark: dark))
        }
    }
    func caption(_ s: String) -> NSAttributedString? {
        guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let out = inline(s, Settings.fontSize - 1)
        let c = NSMutableParagraphStyle()
        c.alignment = .center
        let all = NSRange(location: 0, length: out.length)
        out.addAttribute(.paragraphStyle, value: c, range: all)
        out.enumerateAttribute(.liveLink, in: all) { to, r, _ in
            if to == nil { out.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r) }
        }
        return out
    }
    /// Markdown without blocks, as it reads: a caption or a cell of a table.
    func inline(_ s: String, _ size: CGFloat, bold: Bool = false) -> NSMutableAttributedString {
        var unused = ""
        return inline(s, size, bold: bold, in: nil, &unused)
    }
    /// With pictures as well, when it is known which text to draw again once they are loaded.
    func inline(_ s: String, _ size: CGFloat, bold: Bool = false, in whole: NSRange?, _ key: inout String)
        -> NSMutableAttributedString
    {
        let t = s as NSString
        let out = NSMutableAttributedString()
        var at = 0
        var tags = HTMLStyle()
        func words(_ x: String) {
            guard
                let a = try? AttributedString(
                    markdown: x, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            else {
                out.append(
                    .init(
                        string: x, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: Theme.plain]))
                return
            }
            for run in a.runs {
                let i = run.inlinePresentationIntent ?? []
                func picture(_ p: HTMLPage.Picture) -> Bool {
                    guard let whole, let a = cellPicture(p, whole, &key) else { return false }
                    let s = NSMutableAttributedString(attachment: a)
                    if let l = run.link {
                        s.addAttribute(.liveLink, value: l.relativeString, range: .init(location: 0, length: s.length))
                    }
                    out.append(s)
                    return true
                }
                if let u = run.imageURL,
                    picture(.init(source: u.relativeString, alt: "", width: nil, height: nil))
                {
                    continue
                }
                if i.contains(.inlineHTML), let g = HTMLTag(String(a[run.range].characters)) {
                    if g.name == "br" {
                        out.append(.init(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: size)]))
                        continue
                    }
                    if tags.take(g) { continue }
                    if let p = HTMLPage.Picture(g), picture(p) { continue }
                }
                var f =
                    i.contains(.code)
                    ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular)
                    : NSFont.systemFont(
                        ofSize: size, weight: bold || i.contains(.stronglyEmphasized) ? .semibold : .regular)
                if i.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                var all: [NSAttributedString.Key: Any] = [
                    .font: f, .strikethroughStyle: i.contains(.strikethrough) ? 1 : 0, .foregroundColor: Theme.plain,
                ]
                if let l = run.link {
                    all[.liveLink] = l.relativeString
                    all[.foregroundColor] = Theme.link
                    all[.underlineStyle] = 1
                }
                if !tags.isEmpty {
                    all.merge(
                        tags.attributes(
                            size, bold: bold || i.contains(.stronglyEmphasized), italic: i.contains(.emphasized),
                            mono: i.contains(.code))
                    ) { $1 }
                }
                out.append(.init(string: String(a[run.range].characters), attributes: all))
            }
        }
        for (m, k) in captionMath(s, size) {
            words(t.substring(with: .init(location: at, length: m.range.location - 1 - at)))
            at = m.range.upperBound + 1
            if let p = MathPictures.shared.picture(k) {
                let a = NSTextAttachment()
                a.image = p.image
                a.bounds = .init(x: 0, y: p.baseline - p.size.height, width: p.size.width, height: p.size.height)
                out.append(.init(attachment: a))
            } else {
                out.append(
                    .init(
                        string: "$" + k.tex + "$",
                        attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: Theme.plain]))
            }
        }
        words(t.substring(from: at))
        return out
    }
    /// The drawn table at a point of the text, with where the point is in it.
    private func table(at p: NSPoint) -> (mark: LiveTable, start: Int, at: NSPoint)? {
        guard isOn, let l = view.layoutManager.textLineForPosition(p.y) else { return nil }
        for a in view.layoutManager.attachments.getAttachmentsStartingIn(l.range) {
            if let t = a.attachment as? LiveTable, let q = view.layoutManager.rectForOffset(a.range.location) {
                return (t, a.range.location, .init(x: p.x - q.minX, y: p.y - l.textY))
            }
        }
        return nil
    }
    /// Where the source of the clicked cell starts.
    func cell(at p: NSPoint) -> Int? {
        table(at: p).flatMap { t in t.mark.cell(at: t.at).map { t.start + t.mark.cells[$0.row][$0.column].start } }
    }
    func drawnLink(at p: NSPoint) -> String? {
        if let t = table(at: p) { return t.mark.link(at: t.at) }
        guard let m = mark(at: p) else { return nil }
        return (m.mark as? LiveHTML)?.link(at: m.at) ?? (m.mark as? LiveBlock)?.link(at: m.at)
    }
    /// The address of the link at a position.
    func link(at o: Int) -> (range: NSRange, to: String)? {
        guard editor.isMarkdown, let t = doc.tree else { return nil }
        let l = doc.lines.full(at: min(o, doc.storage.length))
        for i in t.live(in: l, doc.text, doc.lines).items {
            if case .link(let to) = i.kind, o >= i.range.location, o < i.range.upperBound { return (i.inside!, to) }
        }
        return nil
    }
}
