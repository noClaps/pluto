import AppKit
import CodeEditTextView

/// Something drawn in place of Markdown's own characters.
class LiveMark: TextAttachment {
    let key: String
    var isSelected = false
    /// How far from the edge of the text it starts.
    var inset: CGFloat = 0
    init(_ k: String) { key = k }
    var width: CGFloat { 0 }
    var height: CGFloat? { nil }
    var descent: CGFloat? { nil }
    var isAtomic: Bool { false }
    var endsLine: Bool { false }
    func attachmentAction() -> TextAttachmentAction { .none }
    func draw(in c: CGContext, rect: NSRect) {}
    func flipped(_ c: CGContext, _ f: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        f()
        NSGraphicsContext.restoreGraphicsState()
    }
    func tint(_ r: NSRect) {
        if isSelected {
            NSColor.selectedTextBackgroundColor.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        }
    }
}
/// A formula on the text's baseline.
final class LiveMath: LiveMark {
    let p: MathPictures.Picture
    init(_ k: String, _ p: MathPictures.Picture) {
        self.p = p
        super.init(k)
    }
    override var width: CGFloat { p.size.width }
    override var height: CGFloat? { p.size.height }
    override var descent: CGFloat? { p.size.height - p.baseline }
    override func draw(in c: CGContext, rect r: NSRect) {
        flipped(c) {
            p.image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
/// A formula or picture that has its lines to itself, with a caption under a picture.
final class LiveBlock: LiveMark {
    static let widest: CGFloat = 720, gap: CGFloat = 6
    unowned let view: NSView
    let image: NSImage, natural: NSSize, caption: NSAttributedString?
    var isRight = false
    init(_ k: String, _ i: NSImage, _ s: NSSize, caption c: NSAttributedString?, in v: NSView) {
        image = i
        natural = s
        caption = c
        view = v
        super.init(k)
    }
    override var width: CGFloat {
        max(80, min(Self.widest, (view.enclosingScrollView?.contentSize.width ?? 600) - Metrics.liveMargin - inset))
    }
    private var size: NSSize {
        let k = min(1, (width - 8) / natural.width, 600 / natural.height)
        return .init(width: natural.width * k, height: natural.height * k)
    }
    private var captionHeight: CGFloat {
        caption.map {
            ceil(
                $0.boundingRect(with: .init(width: width - 40, height: 400), options: [.usesLineFragmentOrigin]).height)
                + Self.gap
        } ?? 0
    }
    override var height: CGFloat? { ceil(size.height + captionHeight + 2 * Self.gap) }
    /// Where the caption goes under a picture that starts at `y`.
    private func captionBox(_ y: CGFloat) -> NSRect {
        .init(x: 20, y: y + size.height + Self.gap, width: width - 40, height: captionHeight)
    }
    func link(at p: NSPoint) -> String? {
        let b = captionBox(((height ?? 0) - size.height - captionHeight) / 2)
        guard let caption, b.contains(p) else { return nil }
        return Self.link(in: caption, width: b.width, at: .init(x: p.x - b.minX, y: p.y - b.minY))
    }
    override func draw(in c: CGContext, rect r: NSRect) {
        flipped(c) {
            let s = size
            let all = s.height + captionHeight
            let at = NSRect(
                x: r.minX + (width - s.width) * (isRight ? 1 : 0.5), y: r.midY - all / 2, width: s.width,
                height: s.height)
            image.draw(
                in: at, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high.rawValue])
            tint(at)
            caption?.draw(
                with: captionBox(at.minY).offsetBy(dx: r.minX, dy: 0),
                options: [.usesLineFragmentOrigin])
        }
    }
}
/// A picture between words.
final class LivePicture: LiveMark {
    let image: NSImage, natural: NSSize
    unowned let view: NSView
    init(_ k: String, _ i: NSImage, size s: NSSize? = nil, in v: NSView) {
        image = i
        natural = s ?? i.size
        view = v
        super.init(k)
    }
    private var size: NSSize {
        let s = natural
        let w = max(80, (view.enclosingScrollView?.contentSize.width ?? 600) - Metrics.liveMargin - inset)
        let f = min(1, w / s.width, 600 / s.height)
        return .init(width: s.width * f, height: s.height * f)
    }
    override var width: CGFloat { size.width }
    override var height: CGFloat? { size.height }
    override var descent: CGFloat? { 3 }
    override func draw(in c: CGContext, rect at: NSRect) {
        flipped(c) {
            image.draw(in: at, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            tint(at)
        }
    }
}
