import AppKit
import SwaTex
import SwaTexRender

/// Formulas as SwaTex draws them: pictures for the editor and SVG for the preview.
final class MathPictures {
    struct Key: Hashable { var tex: String, display: Bool, size: CGFloat, dark: Bool }
    struct Picture { var image: NSImage, size: NSSize, baseline: CGFloat }
    static let shared = MathPictures()
    /// How much larger than the text around them formulas are, as in KaTeX, so that their small letters are as high.
    static let scale = 1.21
    private var done: [Key: Picture?] = [:]
    private init() {}

    private static func list(_ tex: String, display: Bool, color: Color) throws(ParseError) -> DisplayList {
        // Only `\tag` numbers an equation: every environment that would count by itself becomes its starred form.
        let tex = tex.replacing(#/\\(begin|end)\s*\{(equation|align|alignat|gather)\}/#) { "\\\($0.1){\($0.2)*}" }
        let options = LayoutOptions(style: display ? .display : .text, color: color)
        return toDisplayList(layout(spaced(try parseLaTeX(tex)), options: options))
    }
    /// Keeps the number of a formula without lines as far from it as in `align`. SwaTex lets them touch.
    private static func spaced(_ nodes: [ParseNode]) -> [ParseNode] {
        nodes.flatMap { n in
            var n = n
            switch n.kind {
            case .tag: return [ParseNode(.kern(dimension: .init(number: 1, unit: "em")), mode: .math), n]
            case .styling(let style, let body): n.kind = .styling(style: style, body: spaced(body))
            default: break
            }
            return [n]
        }
    }

    /// The picture, or nil when the formula is wrong.
    func picture(_ k: Key) -> Picture? {
        if let p = done[k] { return p }
        if done.count > 2000 { done = [:] }
        let p = Self.draw(k)
        done[k] = .some(p)
        return p
    }
    private static func draw(_ k: Key) -> Picture? {
        let color = k.dark ? Color(r: 223 / 255, g: 223 / 255, b: 224 / 255) : .black
        guard let list = try? list(k.tex, display: k.display, color: color)
        else { return nil }
        let options = RenderOptions(fontSize: k.size * scale, padding: 2)
        let m = DisplayListRenderer.metrics(for: list, options: options)
        let size = NSSize(width: m.width, height: m.height)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            // SwaTex's strokes are always 1.5 pt, so it draws at the size where KaTeX's are as thick.
            let drawn = 1.5 / 0.046
            let scale = options.fontSize / drawn
            c.scaleBy(x: scale, y: scale)
            DisplayListRenderer.draw(
                list, in: c, options: RenderOptions(fontSize: drawn, padding: options.padding / scale))
            return true
        }
        return Picture(image: image, size: size, baseline: m.baseline)
    }

    /// A formula as SVG, sized in the page's own units, or what is wrong with it.
    static func svg(_ tex: String, display: Bool) -> Result<String, ParseError> {
        // Stands for the colour of the text, which only the page knows.
        let text = Color(r: 1 / 255, g: 2 / 255, b: 3 / 255)
        let list: DisplayList
        do { list = try Self.list(tex, display: display, color: text) } catch {
            return .failure(error)
        }
        let em = 40.0
        let all = SVGRenderer(options: .init(fontSize: em, padding: 0, strokeWidth: 0.046 * em)).render(list)
        let inside = all[(all.firstIndex(of: ">").map(all.index(after:)) ?? all.startIndex)...]
        return .success(
            "<svg viewBox=\"0 0 \(list.width * em) \(list.totalHeight * em)\" "
                + "style=\"width:\(list.width)em;height:\(list.totalHeight)em;vertical-align:\(-list.depth)em\">"
                + inside.replacingOccurrences(of: "rgba(1,2,3,1)", with: "currentColor"))
    }
}
