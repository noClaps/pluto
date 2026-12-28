import AppKit

/// A small panel beside the text that never takes the keyboard.
final class FloatPanel: NSPanel {
    private let back = NSVisualEffectView()
    var left: () -> Void = {}
    private(set) var pointerInside = false
    /// Where it is on screen, while it is.
    var place: NSRect? { isVisible ? frame : nil }
    init() {
        super.init(
            contentRect: .init(x: 0, y: 0, width: 100, height: 40), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        animationBehavior = .none
        back.material = .popover
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 9
        back.layer?.cornerCurve = .continuous
        back.layer?.masksToBounds = true
        back.layer?.borderWidth = 0.5
        contentView = back
        back.addTrackingArea(
            .init(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override var canBecomeKey: Bool { false }
    override func mouseEntered(with e: NSEvent) { pointerInside = true }
    override func mouseExited(with e: NSEvent) {
        pointerInside = false
        left()
    }
    /// Beside `r`, given in screen coordinates: below it, or above when asked or when there is no room.
    func show(_ v: NSView, size: NSSize, inset i: CGFloat = 0, at r: NSRect, in w: NSWindow, above: Bool = false) {
        let s = NSSize(width: size.width + 2 * i, height: size.height + 2 * i)
        show(v, size: size, inset: i, at: Self.spot(s, at: r, in: w, above: above), in: w)
    }
    /// Along with the text it is about, which is at `r` on screen by now.
    func move(to r: NSRect, above: Bool = false) {
        guard isVisible, let w = parent else { return }
        let o = Self.spot(frame.size, at: r, in: w, above: above)
        if o != frame.origin { setFrameOrigin(o) }
    }
    private static func spot(_ s: NSSize, at r: NSRect, in w: NSWindow, above: Bool) -> NSPoint {
        let screen = (w.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        var o = NSPoint(x: min(r.minX, screen.maxX - s.width - 4), y: above ? r.maxY + 4 : r.minY - s.height - 4)
        if above, o.y + s.height > screen.maxY {
            o.y = r.minY - s.height - 4
        } else if !above, o.y < screen.minY {
            o.y = r.maxY + 4
        }
        return .init(x: max(screen.minX + 4, o.x), y: o.y)
    }
    /// With its lower left corner at `o` on screen.
    func show(_ v: NSView, size: NSSize, inset i: CGFloat = 0, at o: NSPoint, in w: NSWindow) {
        // Nothing would ever hide it again.
        guard w.isVisible else { return hide() }
        if v.superview !== back {
            back.subviews.forEach { $0.removeFromSuperview() }
            back.addSubview(v)
        }
        let s = NSSize(width: size.width + 2 * i, height: size.height + 2 * i)
        setFrame(.init(origin: o, size: s), display: false)
        v.frame = .init(x: i, y: i, width: size.width, height: size.height)
        back.effectiveAppearance.performAsCurrentDrawingAppearance {
            back.layer?.borderColor = NSColor.separatorColor.cgColor
        }
        appearance = w.effectiveAppearance
        if parent !== w {
            parent?.removeChildWindow(self)
            w.addChildWindow(self, ordered: .above)
        }
        orderFront(nil)
        invalidateShadow()
    }
    func hide() {
        guard isVisible else { return }
        pointerInside = false
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}

/// Scrolling, selectable text as wide as it needs to be.
final class ProseView: NSScrollView {
    private let text = NSTextView(frame: .zero)
    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = .init(width: 6, height: 8)
        text.isVerticallyResizable = true
        text.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        documentView = text
    }
    required init?(coder: NSCoder) { fatalError() }
    var string: String { text.string }
    func set(_ s: NSAttributedString, width: CGFloat, height: CGFloat) -> NSSize {
        text.textStorage?.setAttributedString(s)
        let b = s.boundingRect(
            with: .init(width: width - 22, height: 10000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let w = min(width, ceil(b.width) + 24)
        text.frame = .init(x: 0, y: 0, width: w, height: 10)
        text.textContainer?.size = .init(width: w - 12, height: 1e6)
        text.layoutManager?.ensureLayout(for: text.textContainer!)
        let h = ceil(text.layoutManager?.usedRect(for: text.textContainer!).height ?? b.height) + 16
        text.frame.size.height = h
        contentView.scroll(.zero)
        return .init(width: w, height: min(height, h))
    }
}

/// Documentation from servers, drawn like the rest of Pluto.
enum Markup {
    private static let small = NSFont.systemFont(ofSize: 12)
    private static func code(_ s: String, _ l: Language?) -> NSAttributedString {
        let out = NSMutableAttributedString(
            string: s,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: Settings.fontSize - 1, weight: .regular),
                .foregroundColor: Theme.plain,
            ])
        if let x = l.flatMap(Syntax.init), s.utf16.count < 20_000 {
            let t = s as NSString
            x.parse(t, within: TimeLimit.once)
            for (r, c) in x.colours(in: .init(location: 0, length: t.length), of: t, lines: LineIndex(t)) {
                out.addAttribute(.foregroundColor, value: c, range: r)
            }
        }
        return out
    }
    static func plain(_ s: String, colour: NSColor = .labelColor) -> NSAttributedString {
        .init(string: s, attributes: [.font: small, .foregroundColor: colour])
    }
    /// Everything a server may call documentation: text, {kind, value}, {language, value}, or several.
    static func render(_ j: JSON, language: Language? = nil) -> NSAttributedString {
        if let a = j.array {
            let out = NSMutableAttributedString()
            for x in a {
                let r = render(x, language: language)
                if r.length > 0 {
                    if out.length > 0 { out.append(plain("\n")) }
                    out.append(r)
                }
            }
            return out
        }
        if let l = j.language.string {
            return code((j.value.string ?? "").trimmingCharacters(in: .newlines), Language.named(l) ?? language)
        }
        if j.kind.string == "plaintext" { return plain(j.value.string ?? "") }
        return markdown(j.value.string ?? j.string ?? "", language)
    }
    /// Lines of one paragraph or list item run together, as Markdown means them to, unless they end in a hard break.
    private static func joined(_ all: [String]) -> [String] {
        var out: [String] = []
        var code = false
        var open = false
        for l in all {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                code.toggle()
                open = false
                out.append(l)
                continue
            }
            if code {
                out.append(l)
                continue
            }
            let starts =
                t.isEmpty || "#|>".contains(t.first!) || ["- ", "* ", "+ ", "---", "***"].contains { t.hasPrefix($0) }
                || t.range(of: #"^\d+[.)] "#, options: .regularExpression) != nil
            if open, !starts { out[out.count - 1] += " " + t } else { out.append(t) }
            open = !t.isEmpty && !"#|".contains(t.first!) && !l.hasSuffix("  ") && !l.hasSuffix("\\")
        }
        return out
    }
    /// A picture written into the documentation itself. Any other would have to be loaded, so its alt text stays.
    private static func picture(_ u: URL, _ alt: String) -> NSTextAttachment? {
        guard u.scheme == "data", let d = try? Data(contentsOf: u), let i = NSImage(data: d), i.isValid,
            i.size.width > 0, i.size.height > 0
        else { return nil }
        let scale = min(1, 340 / i.size.width, 200 / i.size.height)
        let size = NSSize(width: i.size.width * scale, height: i.size.height * scale)
        i.accessibilityDescription = alt
        let a = NSTextAttachment()
        a.image = i
        // In the middle of the capital letters beside it.
        a.bounds = .init(origin: .init(x: 0, y: (small.capHeight - size.height) / 2), size: size)
        return a
    }
    static func markdown(_ s: String, _ language: Language? = nil) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var block: (Language?, [String])?
        var gap = false
        func add(_ a: NSAttributedString) {
            if out.length > 0 {
                let n = NSMutableAttributedString(
                    string: gap ? "\n\n" : "\n", attributes: [.font: gap ? NSFont.systemFont(ofSize: 5) : small])
                out.append(n)
            }
            gap = false
            out.append(a)
        }
        for line in joined(s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if let b = block {
                if t.hasPrefix("```") {
                    add(code(b.1.joined(separator: "\n"), b.0))
                    block = nil
                    gap = true
                } else {
                    block!.1.append(line)
                }
                continue
            }
            if t.hasPrefix("```") {
                let n = t.dropFirst(3).split { !$0.isLetter }.first.map(String.init) ?? ""
                block = (n.isEmpty ? language : Language.named(n), [])
                continue
            }
            if t.isEmpty || t == "---" || t == "***" {
                gap = true
                continue
            }
            let heading = t.prefix { $0 == "#" }.count
            let isHeading = heading > 0 && heading < 7 && t.dropFirst(heading).hasPrefix(" ")
            let bullet = t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("+ ")
            let body = isHeading ? String(t.dropFirst(heading + 1)) : bullet ? "•  " + t.dropFirst(2) : t
            let a =
                (try? AttributedString(
                    markdown: body,
                    options: .init(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(body)
            let r = NSMutableAttributedString()
            for run in a.runs {
                let i = run.inlinePresentationIntent ?? []
                var f =
                    isHeading || i.contains(.stronglyEmphasized)
                    ? NSFont.systemFont(ofSize: 12, weight: .semibold) : small
                if i.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                if i.contains(.code) { f = .monospacedSystemFont(ofSize: 11.5, weight: .regular) }
                var x: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: NSColor.labelColor]
                if let l = run.link, ["https", "http"].contains(l.scheme ?? "") { x[.link] = l }
                if let u = run.imageURL, let p = picture(u, String(a[run.range].characters)) {
                    x[.attachment] = p
                    r.append(.init(string: "\u{FFFC}", attributes: x))
                    continue
                }
                r.append(.init(string: String(a[run.range].characters), attributes: x))
            }
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 1.5
            if bullet { p.headIndent = 13 }
            r.addAttribute(.paragraphStyle, value: p, range: .init(location: 0, length: r.length))
            add(r)
        }
        if let b = block { add(code(b.1.joined(separator: "\n"), b.0)) }
        return out
    }
}
