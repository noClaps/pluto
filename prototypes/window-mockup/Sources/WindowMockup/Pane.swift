import AppKit

let code = """
use crate::types::{Span, Token};

/// Turns source text into tokens, one at a time.
pub struct Lexer<'a> {
    source: &'a str,
    position: usize,
    line: u32,
}

impl<'a> Lexer<'a> {
    pub fn new(source: &'a str) -> Self {
        Self { source, position: 0, line: 1 }
    }

    pub fn next_token(&mut self) -> Option<Token> {
        self.skip_whitespace();
        let start = self.position;
        let token = match self.peek()? {
            '0'..='9' => self.number(start),
            '"' => self.string(start)?,
            'a'..='z' | 'A'..='Z' | '_' => self.identifier(start),
            other => return self.fail("unexpected character", othr),
        };
        // Spans are byte offsets, not characters.
        Some(token.with_span(Span::new(start, self.position)))
    }

    fn peek(&self) -> Option<char> {
        self.source[self.position..].chars().next()
    }

    fn skip_whitespace(&mut self) {
        while let Some(c) = self.peek() {
            if c == '\\n' {
                self.line += 1;
            }
            if !c.is_whitespace() {
                break;
            }
            self.position += c.len_utf8();
        }
    }
}
"""

/// Drawn code with a movable cursor, but no editing.
final class CodeView: NSView {
    override var isFlipped: Bool { true }
    let lines = code.components(separatedBy: "\n")
    let added = 15...16, changed = 21...21, errorLine = 21, deletedAfter = 7
    var line = 21, column = 66
    var current: Int { line }
    let caret = FillView(.controlAccentColor)
    var gutterHover = false { didSet { if gutterHover != oldValue { needsDisplay = true } } }
    private var blink: Timer?
    lazy var charWidth = ("m" as NSString).size(withAttributes: [.font: font]).width
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func viewDidMoveToWindow() {
        guard caret.superview == nil else { return }
        caret.translatesAutoresizingMaskIntoConstraints = true; addSubview(caret)
        column = (lines[line] as NSString).range(of: "othr").upperBound
        move(to: line, column, glide: false)
    }
    // MARK: Cursor motion
    // Single moves ease quickly towards the target. While a key repeats, the cursor travels at the
    // repeat rate instead, so successive characters join into one continuous motion.
    private var link: CADisplayLink?, last: CFTimeInterval = 0, target = NSPoint.zero, speed: CGFloat?
    private var anchor: (Int, Int)?, dragging = false, repeating = false

    func point(_ l: Int, _ c: Int) -> NSPoint { .init(x: Metrics.gutterWidth + CGFloat(c) * charWidth, y: 6 + CGFloat(l) * Metrics.lineHeight + 1) }
    func position(at p: NSPoint) -> (Int, Int) {
        let l = max(0, min(Int((p.y - 6) / Metrics.lineHeight), lines.count - 1))
        return (l, max(0, min(Int(((p.x - Metrics.gutterWidth) / charWidth).rounded()), lines[l].count)))
    }
    func move(to l: Int, _ c: Int, glide: Bool = true) {
        line = max(0, min(l, lines.count - 1)); column = max(0, min(c, lines[line].count)); needsDisplay = true
        caret.setFrameSize(.init(width: Metrics.caretWidth, height: Metrics.lineHeight - 2))
        target = point(line, column); steady()
        guard !dragging else { return }
        guard glide, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { caret.setFrameOrigin(target); return }
        let o = caret.frame.origin
        speed = repeating ? hypot(target.x - o.x, target.y - o.y) / CGFloat(NSEvent.keyRepeatInterval * 1.1) : nil
        if link == nil { last = 0; link = displayLink(target: self, selector: #selector(frame(_:))); link?.add(to: .main, forMode: .common) }
    }
    @objc private func frame(_ l: CADisplayLink) {
        let dt = last == 0 ? l.duration : l.timestamp - last; last = l.timestamp
        if step(dt) { link?.invalidate(); link = nil }
    }
    /// Advances the cursor and reports whether it has arrived.
    func step(_ dt: TimeInterval) -> Bool {
        let o = caret.frame.origin, dx = target.x - o.x, dy = target.y - o.y, d = hypot(dx, dy)
        let k = speed.map { d == 0 ? 1 : min(1, $0 * CGFloat(dt) / d) } ?? CGFloat(1 - exp(-dt / Metrics.caretGlide))
        if d * (1 - k) < 0.25 { caret.setFrameOrigin(target); return true }
        caret.setFrameOrigin(.init(x: o.x + dx * k, y: o.y + dy * k)); return false
    }
    /// Solid now, blinking once it has rested.
    private func steady() {
        blink?.invalidate(); caret.alphaValue = 1
        blink = Timer.scheduledTimer(withTimeInterval: Metrics.caretBlinkDelay, repeats: true) { [weak self] _ in
            guard let self, !dragging else { return }
            caret.alphaValue = caret.alphaValue > 0.5 ? 0 : 1
        }
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let (l, c) = position(at: convert(e.locationInWindow, from: nil))
        anchor = (l, c); repeating = false; move(to: l, c)
        super.mouseDown(with: e)
    }
    /// Held: the cursor stays on the pointer. The line and column keep tracking the nearest real position.
    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil), (l, c) = position(at: p)
        dragging = true; link?.invalidate(); link = nil
        move(to: l, c)
        caret.setFrameOrigin(.init(x: p.x - Metrics.caretWidth / 2, y: p.y - caret.frame.height / 2))
    }
    override func mouseUp(with e: NSEvent) { if dragging { dragging = false; move(to: line, column) } }
    /// One outline around stacked line rectangles, rounding both outer and inner corners.
    private func roundedOutline(_ rects: [NSRect]) -> NSBezierPath {
        var pts = rects.flatMap { [NSPoint(x: $0.maxX, y: $0.minY), .init(x: $0.maxX, y: $0.maxY)] }
        pts += rects.reversed().flatMap { [NSPoint(x: $0.minX, y: $0.maxY), .init(x: $0.minX, y: $0.minY)] }
        var again = true
        while again { // drop repeated points and points in the middle of a straight edge
            again = false
            for i in pts.indices {
                let a = pts[(i + pts.count - 1) % pts.count], b = pts[i], c = pts[(i + 1) % pts.count]
                if a == b || (a.x == b.x && b.x == c.x) || (a.y == b.y && b.y == c.y) { pts.remove(at: i); again = true; break }
            }
        }
        let path = NSBezierPath(), n = pts.count
        path.move(to: .init(x: (pts[n - 1].x + pts[0].x) / 2, y: (pts[n - 1].y + pts[0].y) / 2))
        for i in 0..<n {
            let a = pts[(i + n - 1) % n], b = pts[i], c = pts[(i + 1) % n]
            path.appendArc(from: b, to: c, radius: min(Metrics.selectionRadius, hypot(b.x - a.x, b.y - a.y) / 2, hypot(c.x - b.x, c.y - b.y) / 2))
        }
        path.close(); return path
    }
    func select(from a: (Int, Int), to b: (Int, Int)) { anchor = a; move(to: b.0, b.1, glide: false) }
    /// The selected columns on a line, if any.
    func selection(on l: Int) -> Range<Int>? {
        guard let a = anchor, a != (line, column) else { return nil }
        let (s, e) = a < (line, column) ? (a, (line, column)) : ((line, column), a)
        guard l >= s.0, l <= e.0 else { return nil }
        return (l == s.0 ? s.1 : 0)..<(l == e.0 ? e.1 : lines[l].count + 1)
    }
    func testMotion() {
        func run(_ name: String, repeats: Int) {
            link?.invalidate(); link = nil; repeating = false; move(to: 21, 10, glide: false)
            var steps: [CGFloat] = [], t = 0.0, next = 0.0, sent = 0
            repeating = repeats > 1
            while t < 1.5 {
                if sent < repeats, t >= next { move(to: 21, column + 1); link?.invalidate(); link = nil; sent += 1; next += NSEvent.keyRepeatInterval }
                let x = caret.frame.minX; let done = step(1.0 / 120); steps.append(caret.frame.minX - x); t += 1.0 / 120
                if done && sent == repeats { break }
            }
            let mid = steps.dropFirst(steps.count / 4).dropLast(steps.count / 4)
            print("key motion", name, "ms", Int(t * 1000), "stalled frames", mid.filter { $0 < 0.01 }.count, "step min/max", mid.min() ?? 0, mid.max() ?? 0)
        }
        run("single", repeats: 1); run("held", repeats: 12); repeating = false
        anchor = (3, 4); move(to: 5, 8, glide: false); print("key selection", selection(on: 3) as Any, selection(on: 4) as Any, selection(on: 5) as Any, selection(on: 6) as Any); anchor = nil
        move(to: 21, 66, glide: false)
    }
    override func keyDown(with e: NSEvent) { repeating = e.isARepeat; anchor = nil; interpretKeyEvents([e]) }
    override func insertText(_ s: Any) {}
    override func moveLeft(_ s: Any?) { column > 0 ? move(to: line, column - 1) : move(to: line - 1, .max) }
    override func moveRight(_ s: Any?) { column < lines[line].count ? move(to: line, column + 1) : move(to: line + 1, 0) }
    override func moveUp(_ s: Any?) { move(to: line - 1, column) }
    override func moveDown(_ s: Any?) { move(to: line + 1, column) }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(.init(rect: .init(x: 0, y: 0, width: Metrics.gutterWidth, height: bounds.height), options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { gutterHover = true }
    override func mouseExited(with e: NSEvent) { gutterHover = false }
    let font = NSFont.monospacedSystemFont(ofSize: Metrics.codeSize, weight: .regular)
    func styled(_ s: String) -> NSAttributedString {
        let a = NSMutableAttributedString(string: s, attributes: [.font: font, .foregroundColor: Theme.plain])
        func mark(_ p: String, _ c: NSColor) {
            for m in try! NSRegularExpression(pattern: p).matches(in: s, range: NSRange(location: 0, length: s.utf16.count)) {
                a.addAttribute(.foregroundColor, value: c, range: m.range)
            }
        }
        mark(#"\b[a-z_]\w*(?=\()"#, Theme.function)
        mark(#"\b[A-Z]\w*|\b(usize|u32|str|char)\b"#, Theme.type)
        mark(#"\b(use|crate|pub|struct|impl|fn|let|match|return|while|if|break|mut|self|Self|other(?= =>))\b"#, Theme.keyword)
        mark(#"\b\d+\b"#, Theme.number)
        mark(#"'[^' ]{1,2}'|"[^"]*""#, Theme.string)
        mark(#"//.*"#, Theme.comment)
        return a
    }
    override func draw(_ dirty: NSRect) {
        Theme.background.setFill(); bounds.fill()
        let h = Metrics.lineHeight, g = Metrics.gutterWidth, w = ("m" as NSString).size(withAttributes: [.font: font]).width
        if let a = anchor, a != (line, column) {
            NSColor.selectedTextBackgroundColor.setFill()
            let rects = lines.indices.compactMap { i in selection(on: i).map { NSRect(x: g + CGFloat($0.lowerBound) * w, y: 6 + CGFloat(i) * h, width: CGFloat($0.count) * w, height: h) } }.filter { $0.width > 0 }
            var group: [NSRect] = []
            for r in rects {
                if let p = group.last, p.minX >= r.maxX { roundedOutline(group).fill(); group = [] }
                group.append(r)
            }
            if !group.isEmpty { roundedOutline(group).fill() }
        }
        for (i, l) in lines.enumerated() {
            let y = 6 + CGFloat(i) * h
            if i == current && anchor.map({ $0 == (line, column) }) ?? true { Theme.currentLine.setFill(); NSRect(x: 0, y: y, width: bounds.width, height: h).fill() }
            let num = NSAttributedString(string: "\(i + 1)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: i == current ? NSColor.labelColor : NSColor.tertiaryLabelColor])
            num.draw(at: .init(x: g - 22 - num.size().width, y: y + (h - num.size().height) / 2))
            if added.contains(i) || changed.contains(i) {
                (added.contains(i) ? NSColor.systemGreen : NSColor.systemOrange).setFill()
                NSRect(x: 4, y: y, width: 3, height: h).fill()
            }
            if i == deletedAfter {
                let p = NSBezierPath(); p.move(to: .init(x: 4, y: y + h - 4)); p.line(to: .init(x: 10, y: y + h)); p.line(to: .init(x: 4, y: y + h + 4)); p.close()
                NSColor.systemRed.setFill(); p.fill()
            }
            if gutterHover && l.hasSuffix("{") {
                let p = NSBezierPath(), m = NSPoint(x: g - 12, y: y + h / 2); p.move(to: .init(x: m.x - 3.5, y: m.y - 2)); p.line(to: .init(x: m.x, y: m.y + 1.5)); p.line(to: .init(x: m.x + 3.5, y: m.y - 2))
                NSColor.secondaryLabelColor.setStroke(); p.lineWidth = 1.3; p.stroke()
            }
            let t = styled(l); t.draw(at: .init(x: g, y: y + (h - t.size().height) / 2))
            if i == errorLine, let r = l.range(of: "othr") {
                let x = g + CGFloat(l.distance(from: l.startIndex, to: r.lowerBound)) * w
                let p = NSBezierPath(); p.move(to: .init(x: x, y: y + h - 2))
                for k in 1...Int(4 * w / 2) { p.line(to: .init(x: x + CGFloat(k) * 2, y: y + h - (k % 2 == 0 ? 2 : 4))) }
                NSColor.systemRed.setStroke(); p.lineWidth = 1; p.stroke()
            }
        }
    }
}

final class PaneView: NSView {
    let strip: TabStrip, crumbs = FillView(Theme.background), scroll = NSScrollView()
    let codeView = CodeView(), isPreview: Bool
    init(_ t: [TabItem], active: Int = 0, preview: Bool = false) {
        strip = TabStrip(t, active: active, newName: "Untitled", history: true); isPreview = preview; super.init(frame: .zero)
        let fill = FillView(Theme.background)
        for v in [fill, strip, crumbs, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v)
            v.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true; v.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        }
        scroll.hasVerticalScroller = true; scroll.drawsBackground = false; scroll.automaticallyAdjustsContentInsets = false
        if preview { scroll.documentView = previewText() } else {
            codeView.frame = .init(x: 0, y: 0, width: 760, height: CGFloat(codeView.lines.count) * Metrics.lineHeight + 200)
            codeView.autoresizingMask = [.width]; scroll.documentView = codeView
        }
        NSLayoutConstraint.activate([
            fill.topAnchor.constraint(equalTo: topAnchor), fill.bottomAnchor.constraint(equalTo: bottomAnchor),
            strip.topAnchor.constraint(equalTo: topAnchor),
            crumbs.topAnchor.constraint(equalTo: strip.bottomAnchor), crumbs.heightAnchor.constraint(equalToConstant: Metrics.breadcrumbHeight),
            scroll.topAnchor.constraint(equalTo: crumbs.bottomAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        strip.changed = { [weak self] in self?.reload() }
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    func previewText() -> NSTextView {
        let v = NSTextView(frame: .init(x: 0, y: 0, width: 400, height: 500)); v.isEditable = false; v.drawsBackground = false
        v.autoresizingMask = [.width]; v.textContainerInset = .init(width: 24, height: 16)
        let a = NSMutableAttributedString()
        func add(_ s: String, _ f: NSFont) {
            let p = NSMutableParagraphStyle(); p.paragraphSpacing = 10; p.lineSpacing = 3
            a.append(.init(string: s + "\n", attributes: [.font: f, .foregroundColor: NSColor.labelColor, .paragraphStyle: p]))
        }
        add("Lexer notes", .systemFont(ofSize: 26, weight: .bold))
        add("Tokens are produced lazily. For a file of n bytes, the cost is", .systemFont(ofSize: 14))
        add("T(n) = O(n) + k · log n", NSFont(name: "STIXTwoText-Italic", size: 18) ?? .systemFont(ofSize: 18))
        add("Open questions", .systemFont(ofSize: 19, weight: .semibold))
        add("•  Should spans count bytes or characters?\n•  Where do comments go?", .systemFont(ofSize: 14))
        v.textStorage?.setAttributedString(a)
        return v
    }
    func open(_ n: String, keep: Bool) {
        if let i = strip.tabs.firstIndex(where: { $0.name == n }) { if keep { strip.tabs[i].temporary = false }; strip.active = i }
        else if let i = strip.tabs.firstIndex(where: \.temporary) { strip.tabs[i] = TabItem(name: n, temporary: !keep); strip.active = i }
        else { strip.tabs.append(TabItem(name: n, temporary: !keep)); strip.active = strip.tabs.count - 1 }
        strip.focus(); strip.reload()
    }
    func reload() {
        let tabs = strip.tabs
        crumbs.subviews.forEach { $0.removeFromSuperview() }
        scroll.isHidden = tabs.isEmpty; crumbs.isHidden = tabs.isEmpty
        guard !tabs.isEmpty else { return }
        var parts: [NSView] = []
        let n = tabs[strip.active].name
        for (i, p) in (isPreview ? ["ncc", n] : ["ncc", "src", n, "Lexer", "next_token"]).enumerated() {
            if i > 0 { parts.append(symbol("chevron.compact.right", size: 9, color: .tertiaryLabelColor)) }
            if p == n { parts.append(NSImageView(image: fileIcon(n, side: 13))) }
            if p == "Lexer" { parts.append(symbol("s.square.fill", size: 11, color: .systemPurple)) }
            if p == "next_token" { parts.append(symbol("m.square.fill", size: 11, color: .systemBlue)) }
            parts.append(label(p, size: 11))
        }
        let s = hstack(parts, spacing: 4); crumbs.addSubview(s)
        s.leadingAnchor.constraint(equalTo: crumbs.leadingAnchor, constant: 14).isActive = true
        s.centerYAnchor.constraint(equalTo: crumbs.centerYAnchor).isActive = true
    }
}
