import AppKit

/// Math between its delimiters.
struct MathRange: Equatable { var range: NSRange, display: Bool }

/// Finds math in Markdown and LaTeX by reading the text, which still works while it is half typed.
enum MathScan {
    /// Every command that can be drawn, in order, without the backslash.
    private static let commands: [String] =
        (Resources.url("math/commands.txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "").split(
            separator: "\n"
        ).map(String.init)
    private static func first(_ p: String) -> Int {
        commands.firstSorted { !$0.utf8.lexicographicallyPrecedes(p.utf8) }
    }
    /// The command being typed before `at`, as `name`: whether it can still become a known one, and whether it was one until its last letter.
    static func command(_ s: NSString, at: Int) -> (name: String, grows: Bool, overshot: Bool)? {
        var i = at
        while i > 0, at - i < 40, let c = Unicode.Scalar(s.character(at: i - 1)), c.isASCII, c.properties.isAlphabetic {
            i -= 1
        }
        guard i > 0, at - i > 1, s.character(at: i - 1) == 92, i < 2 || s.character(at: i - 2) != 92 else { return nil }
        let n = s.substring(with: .init(location: i, length: at - i))
        let k = first(n)
        let grows = k < commands.count && commands[k].hasPrefix(n)
        let short = String(n.dropLast())
        let j = first(short)
        return (n, grows, !grows && j < commands.count && commands[j] == short)
    }
    private static let environments: Set<String> = [
        "equation", "align", "gather", "multline", "alignat", "flalign", "eqnarray", "math", "displaymath", "dmath",
    ]
    static func ranges(_ s: NSString, latex: Bool) -> [MathRange] {
        let n = s.length
        guard n < 500_000 else { return [] }
        var c = [unichar](repeating: 0, count: n)
        s.getCharacters(&c, range: .init(location: 0, length: n))
        var out: [MathRange] = []
        var i = 0
        var open: (at: Int, close: String)?
        var lineStart = true
        var fence: (unichar, Int)?
        func has(_ t: String, _ i: Int) -> Bool {
            var j = i
            for u in t.utf16 {
                guard j < n, c[j] == u else { return false }
                j += 1
            }
            return true
        }
        func name(_ i: Int) -> String {
            var j = i
            var t: [unichar] = []
            while j < n, c[j] != 125, c[j] != 10, j - i < 40 {
                t.append(c[j])
                j += 1
            }
            return String(utf16CodeUnits: t, count: t.count)
        }
        let dollar = "$".utf16.first!
        let back = "\\".utf16.first!
        let tick = "`".utf16.first!
        let tilde = "~".utf16.first!
        let space = " ".utf16.first!
        while i < n {
            if lineStart, !latex {
                lineStart = false
                var j = i
                while j < n, c[j] == space { j += 1 }
                let m = j < n ? c[j] : 0
                if m == tick || m == tilde {
                    var k = j
                    while k < n, c[k] == m { k += 1 }
                    if k - j >= 3, open == nil {
                        if let f = fence { if f.0 == m, k - j >= f.1 { fence = nil } } else { fence = (m, k - j) }
                        while i < n, c[i] != 10 { i += 1 }
                        continue
                    }
                }
            }
            if c[i] == 10 {
                lineStart = true
                var j = i + 1
                while j < n, c[j] == space || c[j] == 9 || c[j] == 13 { j += 1 }
                // A blank line ends inline math that was never closed.
                if j >= n || c[j] == 10, open?.close == "$" { open = nil }
                i += 1
                continue
            }
            if fence != nil {
                i += 1
                continue
            }
            if latex, c[i] == 37 {
                while i < n, c[i] != 10 { i += 1 }
                continue
            }
            if !latex, c[i] == tick, open == nil {
                var k = i
                while k < n, c[k] == tick { k += 1 }
                let w = k - i
                var j = k
                var end: Int?
                while j < n {
                    if c[j] == 10, j + 1 < n, c[j + 1] == 10 { break }
                    if c[j] == tick {
                        var e = j
                        while e < n, c[e] == tick { e += 1 }
                        if e - j == w {
                            end = e
                            break
                        }
                        j = e
                    } else {
                        j += 1
                    }
                }
                i = end ?? k
                continue
            }
            if let o = open {
                if o.close != "$" ? has(o.close, i) : c[i] == dollar {
                    out.append(
                        .init(
                            range: .init(location: o.at, length: i - o.at), display: o.close != "$" && o.close != "\\)")
                    )
                    i += o.close.utf16.count
                    open = nil
                    continue
                }
                i += c[i] == back && i + 1 < n && c[i + 1] != 10 && !has("\\end", i) ? 2 : 1
                continue
            }
            if c[i] == back {
                if latex, has("\\(", i) {
                    open = (i + 2, "\\)")
                    i += 2
                    continue
                }
                if latex, has("\\[", i) {
                    open = (i + 2, "\\]")
                    i += 2
                    continue
                }
                if latex, has("\\begin{", i) {
                    let e = name(i + 7)
                    if environments.contains(e.replacingOccurrences(of: "*", with: "")) {
                        open = (i + 8 + e.utf16.count, "\\end{\(e)}")
                        i += 8 + e.utf16.count
                        continue
                    }
                }
                i += 2
                continue
            }
            if c[i] == dollar {
                if i + 1 < n, c[i + 1] == dollar {
                    open = (i + 2, "$$")
                    i += 2
                    continue
                }
                // In prose, "$5 and $6" is money: math opens before a non-space and must close on a non-space.
                if latex {
                    open = (i + 1, "$")
                    i += 1
                    continue
                }
                var j = i + 1
                while j < n, c[j] != dollar || c[j - 1] == back {
                    if c[j] == 10, j + 1 >= n || c[j + 1] == 10 { break }
                    j += 1
                }
                let closes = j < n && c[j] == dollar
                let tight =
                    closes && (j == i + 1 || (c[i + 1] != space && c[j - 1] != space))
                    && !(j + 1 < n && c[j + 1] >= 48 && c[j + 1] <= 57)
                if tight {
                    out.append(.init(range: .init(location: i + 1, length: j - i - 1), display: false))
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
        if let o = open, o.close != "$" {
            out.append(.init(range: .init(location: o.at, length: n - o.at), display: true))
        }
        return out
    }
    /// What stands before the text of a line in a Markdown quote, such as `> > `. Empty outside of quotes.
    static func quote(_ s: NSString, at o: Int) -> String {
        var i = s.lineRange(for: .init(location: o, length: 0)).location
        let start = i
        while i < s.length, [9, 32, 62].contains(s.character(at: i)) { i += 1 }
        let lead = s.substring(with: .init(location: start, length: i - start))
        return lead.contains(">") ? lead : ""
    }
    /// A formula in Markdown without the `>` that its lines start with in a quote.
    static func tex(_ s: NSString, _ r: NSRange) -> String {
        let all = s.substring(with: r)
        let depth = quote(s, at: r.location).count { $0 == ">" }
        guard depth > 0 else { return all }
        let lines = all.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        return lines.enumerated().map { n, line in
            var line = line
            for _ in 0..<(n == 0 ? 0 : depth) {
                let t = line.drop { $0 == " " || $0 == "\t" }
                guard t.first == ">" else { break }
                line = t.dropFirst()
                if line.first == " " { line = line.dropFirst() }
            }
            return line
        }.joined(separator: "\n")
    }
    /// The math around a position, unless it is inside \text{…}.
    static func find(_ all: [MathRange], _ at: Int, _ s: NSString) -> MathRange? {
        guard let m = all.first(where: { $0.range.location <= at && at <= $0.range.upperBound }) else { return nil }
        let before = s.substring(with: .init(location: m.range.location, length: at - m.range.location)) as NSString
        for r in text.matches(in: before as String, range: .init(location: 0, length: before.length)) {
            var d = 1
            var i = r.range.upperBound
            while i < before.length, d > 0 {
                let c = before.character(at: i)
                if c == 123 { d += 1 } else if c == 125 { d -= 1 }
                i += 1
            }
            if d > 0 { return nil }
        }
        return m
    }
    private static let text = try! NSRegularExpression(
        pattern: #"\\(?:text(?:bf|it|rm|tt|sf|normal)?|mbox|tag|label|(?:eq)?ref)\{"#)
    static let matrices: Set<String> = [
        "pmatrix", "cases", "align", "align*", "gather", "gather*", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "array",
        "matrix", "smallmatrix", "aligned", "gathered", "split", "alignat", "alignat*",
    ]
    /// The matrix-like environment around a position, and where it ends.
    static func matrix(_ s: NSString, in m: MathRange, at: Int) -> (name: String, end: Int)? {
        let from = max(0, m.range.location - 30)
        let part = NSRange(location: from, length: at - from)
        var stack: [String] = []
        for r in ends.matches(in: s as String, range: part) {
            let n = s.substring(with: r.range(at: 2))
            if s.substring(with: r.range(at: 1)) == "begin" {
                stack.append(n)
            } else if stack.last == n {
                stack.removeLast()
            }
        }
        guard let n = stack.last, matrices.contains(n) else { return nil }
        let e = s.range(of: "\\end{\(n)}", options: .literal, range: .init(location: at, length: s.length - at))
        return (n, e.location == NSNotFound ? at : e.upperBound)
    }
    private static let ends = try! NSRegularExpression(pattern: #"\\(begin|end)\{([^}\n]*)\}"#)
    /// What "/" turns into a numerator: everything back to an operator, space or open bracket.
    static func numerator(_ s: NSString, in m: MathRange, at: Int) -> NSRange? {
        var i = at
        let close = [")": "(", "]": "[", "}": "{"]
        func ch(_ i: Int) -> String { s.substring(with: .init(location: i, length: 1)) }
        while i > m.range.location {
            let c = ch(i - 1)
            if let o = close[c] {
                var d = 0
                var j = i
                while j > m.range.location {
                    let x = ch(j - 1)
                    if x == c {
                        d += 1
                    } else if x == o {
                        d -= 1
                        if d == 0 { break }
                    }
                    j -= 1
                }
                if d != 0 { return nil }
                i = j - 1
                // \hat{x} and x_{1} belong together with what comes before their brackets.
                continue
            }
            if "([{+-=& \t\n\r,;<>|/".contains(c) || (c == "\\" && i > 1 && ch(i - 2) == "\\") { break }
            i -= 1
        }
        if i > m.range.location, ch(i - 1) == "{", i > 1, "^".contains(ch(i - 2)) { return nil }
        return i < at ? .init(location: i, length: at - i) : nil
    }
    static let closers = [
        "\\rbrack", "\\}", "\\rbrace", "\\rangle", "\\rvert", "\\rVert", "\\rfloor", "\\rceil", "\\urcorner", ")", "]",
        "}",
    ]
    /// Where Tab goes: behind the next closing bracket, or out of the math altogether.
    static func out(_ s: NSString, in m: MathRange, at: Int) -> Int {
        var i = at
        while i < m.range.upperBound {
            for c in closers
            where i + c.utf16.count <= m.range.upperBound
                && s.substring(with: .init(location: i, length: c.utf16.count)) == c
            { return i + c.utf16.count }
            i += s.character(at: i) == 92 ? 2 : 1
        }
        for c in ["$$", "$", "\\)", "\\]"]
        where m.range.upperBound + c.utf16.count <= s.length
            && s.substring(with: .init(location: m.range.upperBound, length: c.utf16.count)) == c
        { return m.range.upperBound + c.utf16.count }
        return at
    }
}

/// The formula being typed, drawn in a small panel at its edge that follows it when the text scrolls.
final class MathPreview {
    /// Starts at the top, so that a tall formula does too.
    private final class Picture: NSImageView {
        override var isFlipped: Bool { true }
    }
    static let shared = MathPreview()
    private let picture = Picture(), scroll = NSScrollView(), panel = FloatPanel()
    private var wanted: MathPictures.Key?, drawn: MathPictures.Picture?
    private static let inset: CGFloat = 8, gap: CGFloat = 4, bar: CGFloat = 14
    private(set) weak var owner: Assist?
    private var start = 0
    private init() {
        picture.imageScaling = .scaleNone
        picture.imageAlignment = .alignTopLeft
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = picture
    }
    /// `start` is where in the text the formula begins, and `at` how far into it the cursor is, from 0 to 1.
    func show(_ tex: String, display: Bool, start: Int, at: CGFloat, for a: Assist) {
        guard !tex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            hide(for: a)
            return
        }
        if owner !== a || start != self.start {
            drawn = nil
            wanted = nil
            owner = a
            self.start = start
        }
        let k = MathPictures.Key(
            tex: tex, display: display, size: Settings.fontSize + 3,
            dark: a.window?.effectiveAppearance.isDark ?? false)
        // While a formula is half-typed and cannot be drawn, the last picture stays.
        if k != wanted, let p = MathPictures.shared.picture(k) { drawn = p }
        wanted = k
        place()
        // Keeps what is being typed in the middle of a formula that is too tall to be seen whole.
        let whole = picture.frame.height, seen = scroll.contentView.bounds.size.height
        if panel.isVisible, whole > seen {
            scroll.contentView.scroll(
                to: .init(x: scroll.contentView.bounds.minX, y: max(0, min(whole - seen, whole * at - seen / 2))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
    /// The text of `a` scrolled, or was laid out differently.
    func follow(_ a: Assist) {
        if owner === a { place() }
    }
    private func place() {
        guard let drawn, let a = owner, let w = a.window else {
            panel.hide()
            return
        }
        guard let (block, area) = a.mathPlace() else {
            panel.hide()
            return
        }
        let widest = min(720, 2 * (area.width - 2 * (Self.inset + Self.gap)))
        // What doesn't fit can be scrolled to, with room for the scroll bar beside the formula.
        let size = NSSize(
            width: min(widest, drawn.size.width + (drawn.size.height > 400 ? Self.bar : 0)),
            height: min(400, drawn.size.height + (drawn.size.width > widest ? Self.bar : 0)))
        guard let (o, scale) = Self.spot(for: size, at: block, in: area, right: a.mathRight) else {
            panel.hide()
            return
        }
        let shown = NSSize(width: size.width * scale, height: size.height * scale)
        let whole = NSSize(width: drawn.size.width * scale, height: drawn.size.height * scale)
        if panel.isVisible, picture.image === image(whole), scroll.frame.size == shown {
            if panel.frame.origin != o { panel.setFrameOrigin(o) }
            return
        }
        picture.image = image(whole)
        picture.frame.size = whole
        panel.show(scroll, size: shown, inset: Self.inset, at: o, in: w)
        // Unless there is something to scroll, the text under it can still be scrolled and clicked.
        panel.ignoresMouseEvents = !canScroll
    }
    var canScroll: Bool {
        picture.frame.width > scroll.frame.width || picture.frame.height > scroll.frame.height
    }
    /// The last picture in the size it is shown in.
    private var sized: (from: NSImage, image: NSImage)?
    private func image(_ s: NSSize) -> NSImage? {
        guard let i = drawn?.image else { return nil }
        if s == i.size { return i }
        if let sized, sized.from === i, sized.image.size == s { return sized.image }
        let small = NSImage(size: s, flipped: false) {
            i.draw(in: $0)
            return true
        }
        sized = (i, small)
        return small
    }
    /// Above the formula, or else below or beside it, always inside the editor and never over the formula itself.
    /// Where there is too little room everywhere, the picture shrinks to as much as half its size.
    /// Nil when that isn't enough, or when the formula is out of sight. All in screen coordinates.
    static func spot(for size: NSSize, at block: NSRect, in area: NSRect, right: () -> CGFloat) -> (
        origin: NSPoint, scale: CGFloat
    )? {
        let top = min(block.maxY, area.maxY)
        guard top - max(block.minY, area.minY) >= 1 else { return nil }
        func scale(_ width: CGFloat, _ height: CGFloat) -> CGFloat {
            let around = 2 * (inset + gap)
            return min(1, (width - around) / size.width, (height - around) / size.height)
        }
        func outer(_ s: CGFloat) -> NSSize {
            .init(width: size.width * s + 2 * inset, height: size.height * s + 2 * inset)
        }
        func x(_ s: CGFloat) -> CGFloat {
            max(area.minX + gap, min(block.minX, area.maxX - outer(s).width - gap))
        }
        let above = scale(area.width, area.maxY - block.maxY)
        if above == 1 { return (.init(x: x(1), y: block.maxY + gap), 1) }
        let below = scale(area.width, block.minY - area.minY)
        if below == 1 { return (.init(x: x(1), y: block.minY - outer(1).height - gap), 1) }
        let edge = right() + 2 * gap
        let beside = scale(area.maxX - edge, area.height)
        let best = max(above, below, beside)
        guard best >= 0.5 else { return nil }
        let o = outer(best)
        if best == beside {
            return (
                .init(
                    x: edge + gap, y: max(area.minY + gap, min(top, area.maxY - gap) - o.height)), best
            )
        }
        return (.init(x: x(best), y: best == above ? block.maxY + gap : block.minY - o.height - gap), best)
    }
    func hide(for a: Assist) {
        if owner === a {
            owner = nil
            wanted = nil
            drawn = nil
            panel.hide()
        }
    }
    var isShown: Bool { panel.isVisible }
    /// Where it is on screen, while it is.
    var shownAt: NSRect? { panel.place }
    /// The part of the picture that shows, from its top, and how large all of it is.
    var seen: (part: NSRect, whole: NSSize) { (scroll.documentVisibleRect, picture.frame.size) }
    /// For tests: whether anything can be seen in the picture, against the panel behind it.
    var isVisible: Bool {
        guard isShown, let d = picture.image?.tiffRepresentation, let b = NSBitmapImageRep(data: d) else {
            return false
        }
        let light = !panel.effectiveAppearance.isDark
        return (0..<b.pixelsHigh).contains { y in
            (0..<b.pixelsWide).contains { x in
                b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB).map {
                    $0.alphaComponent > 0.6 && ($0.brightnessComponent < 0.5) == light
                } ?? false
            }
        }
    }
}
