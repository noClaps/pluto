import AppKit

/// Reads a file piece by piece, so size does not matter and a file that shrinks meanwhile is harmless.
private final class ByteFile: @unchecked Sendable {
    private let handle: Int32
    private(set) var size = 0
    init(_ u: URL) {
        handle = Darwin.open(u.path, O_RDONLY | O_CLOEXEC)
        measure()
    }
    deinit { if handle >= 0 { close(handle) } }
    func measure() {
        var s = stat()
        size = handle >= 0 && fstat(handle, &s) == 0 ? Int(s.st_size) : 0
    }
    func read(_ at: Int, _ count: Int) -> [UInt8] {
        guard handle >= 0, count > 0 else { return [] }
        return [UInt8](unsafeUninitializedCapacity: count) { b, n in
            n = max(0, pread(handle, b.baseAddress, count, off_t(at)))
        }
    }
}

/// Every byte of a file as hexadecimal and text, laid out and coloured like hexyl. Read-only.
final class HexView: FillView, NSSearchFieldDelegate {
    private var file: ByteFile
    private let bytes = HexBytes(), scroll = NSScrollView(), bar = FillView(Theme.background)
    private let field = NSSearchField(),
        kinds = NSSegmentedControl(labels: ["Text", "Bytes"], trackingMode: .selectOne, target: nil, action: nil),
        count = label("", size: 11)
    /// `moving` lasts until a search has shown its first match, even if the file is reloaded meanwhile.
    private var chosen = false, moving = false, generation = 0, barHeight: NSLayoutConstraint!
    private static let limit = 10_000
    var moved: () -> Void = {}
    private var fontObserver: Any?
    deinit { if let fontObserver { NotificationCenter.default.removeObserver(fontObserver) } }
    init(_ url: URL) {
        self.url = url
        file = ByteFile(url)
        super.init(Theme.background)
        fontObserver = NotificationCenter.default.addObserver(forName: Settings.fontChanged, object: nil, queue: .main)
        { [weak self] _ in self?.applyFont() }
        bytes.file = file
        bytes.moved = { [weak self] in
            self?.showCount()
            self?.moved()
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = bytes
        field.placeholderString = "Find Text or Bytes, e.g. 7f 45 4c"
        field.font = .systemFont(ofSize: 12)
        field.delegate = self
        field.preferWidth(300)
        kinds.controlSize = .small
        kinds.font = .systemFont(ofSize: 11)
        kinds.selectedSegment = 0
        kinds.target = self
        kinds.action = #selector(pickKind)
        kinds.refusesFirstResponder = true
        let row = hstack(
            [
                field, kinds,
                flatButton("", "chevron.up", tip: "Previous Match", target: self, action: #selector(previous)),
                flatButton("", "chevron.down", tip: "Next Match", target: self, action: #selector(next)), count,
            ], spacing: 4)
        let done = flatButton("", "xmark", tip: "Close", target: self, action: #selector(hideFind))
        done.translatesAutoresizingMaskIntoConstraints = false
        bar.bottomLine = true
        bar.clipsToBounds = true
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)
        bar.addSubview(done)
        for v in [bar, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor),
                v.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        barHeight = bar.heightAnchor.constraint(equalToConstant: 0)
        bar.isHidden = true
        NSLayoutConstraint.activate([
            barHeight, bar.topAnchor.constraint(equalTo: topAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            row.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            done.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            done.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        bytes.resize(in: scroll.contentSize)
    }
    var textView: NSView { bytes }
    /// What the status bar says.
    var place: String {
        guard let s = bytes.selection else { return "\(file.size.formatted()) byte\(file.size == 1 ? "" : "s")" }
        return String(format: "0x%llx", s.lowerBound) + (s.count > 1 ? " (\(s.count.formatted()) bytes selected)" : "")
    }
    /// Shows the file as it is on disk now.
    var url: URL { didSet { reload() } }
    func reload() {
        let f = ByteFile(url)
        file = f
        bytes.file = f
        bytes.resize(in: scroll.contentSize)
        if !bar.isHidden { search(move: moving) }
        moved()
    }
    var selection: ClosedRange<Int>? {
        get { bytes.selection }
        set { bytes.selection = newValue }
    }
    var matches: [Range<Int>] { bytes.matches }
    func applyFont() {
        bytes.measure()
        bytes.resize(in: scroll.contentSize)
    }

    // MARK: Finding
    func showFind() {
        bar.isHidden = false
        barHeight.constant = 34
        window?.makeFirstResponder(field)
        field.selectText(nil)
        search(move: false)
    }
    @objc private func hideFind() {
        generation += 1
        bar.isHidden = true
        barHeight.constant = 0
        bytes.matches = []
        window?.makeFirstResponder(bytes)
    }
    @objc private func pickKind() {
        chosen = true
        search(move: true)
    }
    @objc private func next() { step(1) }
    @objc private func previous() { step(-1) }
    func controlTextDidChange(_ n: Notification) { search(move: true) }
    func find(_ s: String) {
        field.stringValue = s
        bar.isHidden = false
        barHeight.constant = 34
        search(move: true)
    }
    static func parse(_ s: String) -> [UInt8]? {
        let t = s.replacingOccurrences(of: "0x", with: " ", options: .caseInsensitive).split(whereSeparator: {
            " ,".contains($0)
        })
        var out: [UInt8] = []
        for w in t {
            guard w.count % 2 == 0 else { return nil }
            var i = w.startIndex
            while i < w.endIndex {
                let j = w.index(i, offsetBy: 2)
                guard let b = UInt8(w[i..<j], radix: 16) else { return nil }
                out.append(b)
                i = j
            }
        }
        return out.isEmpty ? nil : out
    }
    private func search(move: Bool) {
        generation += 1
        moving = move
        let g = generation
        let q = field.stringValue
        if q.isEmpty { chosen = false }
        // Pairs with spaces between them, or 0x, clearly mean bytes.
        if !chosen {
            kinds.selectedSegment =
                q.range(
                    of: #"^\s*(0[xX][0-9a-fA-F]{2}|[0-9a-fA-F]{2}\s+[0-9a-fA-F]{2}\b)"#, options: .regularExpression)
                    != nil && Self.parse(q) != nil ? 1 : 0
        }
        let isBytes = kinds.selectedSegment == 1
        let needle = isBytes ? Self.parse(q) ?? [] : Array(q.utf8)
        field.textColor = isBytes && needle.isEmpty && !q.isEmpty ? .systemRed : .labelColor
        guard !needle.isEmpty else {
            moving = false
            bytes.matches = []
            count.stringValue = ""
            return
        }
        let f = file
        count.stringValue = "Searching…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = Self.find(needle, in: f, ignoringCase: !isBytes) { [weak self] in self?.generation == g }
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == g else { return }
                bytes.matches = found
                moving = false
                if move,
                    let m = found.first(where: { $0.lowerBound >= self.bytes.selection?.lowerBound ?? 0 })
                        ?? found.first
                {
                    bytes.show(m)
                }
                showCount()
            }
        }
    }
    private static func find(_ needle: [UInt8], in f: ByteFile, ignoringCase: Bool, while going: () -> Bool) -> [Range<
        Int
    >] {
        func low(_ b: UInt8) -> UInt8 { ignoringCase && b >= 65 && b <= 90 ? b + 32 : b }
        let n = needle.map(low)
        let first = n[0]
        let other = ignoringCase && first >= 97 && first <= 122 ? first - 32 : first
        let step = 1 << 20
        var out: [Range<Int>] = []
        var at = 0
        var free = 0
        while at < f.size, going(), out.count < limit {
            let b = f.read(at, step + n.count - 1)
            guard b.count >= n.count else { break }
            b.withUnsafeBufferPointer { b in
                var i = 0
                let end = min(step, b.count - n.count + 1)
                while i < end {
                    if b[i] == first || b[i] == other, at + i >= free, n.indices.allSatisfy({ low(b[i + $0]) == n[$0] })
                    {
                        out.append(at + i..<at + i + n.count)
                        free = at + i + n.count
                        if out.count >= limit { return }
                    }
                    i += 1
                }
            }
            at += step
        }
        return out
    }
    private func showCount() {
        guard !bar.isHidden, !field.stringValue.isEmpty else { return }
        let m = bytes.matches
        let i = bytes.selection.flatMap { s in m.firstIndex { $0.lowerBound == s.lowerBound && $0.count == s.count } }
        let total = "\(m.count >= Self.limit ? "first " : "")\(m.count.formatted())"
        count.stringValue = m.isEmpty ? "No matches" : i.map { "\($0 + 1) of \(total)" } ?? "\(total) matches"
    }
    func step(_ d: Int) {
        if bar.isHidden {
            showFind()
            return
        }
        let m = bytes.matches
        guard !m.isEmpty else {
            NSSound.beep()
            return
        }
        let at = bytes.selection?.lowerBound ?? -1
        bytes.show(d > 0 ? m.first { $0.lowerBound > at } ?? m[0] : m.last { $0.lowerBound < at } ?? m[m.count - 1])
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if s == #selector(insertNewline(_:)) {
            step(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false ? -1 : 1)
            return true
        }
        if s == #selector(cancelOperation(_:)) {
            hideFind()
            return true
        }
        return false
    }
}

private final class HexBytes: NSView, NSMenuItemValidation {
    var file: ByteFile! {
        didSet {
            if let s = selection, s.upperBound >= file.size { selection = nil }
            needsDisplay = true
        }
    }
    var matches: [Range<Int>] = [] { didSet { needsDisplay = true } }
    var moved: () -> Void = {}
    private var anchor = 0, head = 0, inText = false, dragging = false
    var selection: ClosedRange<Int>? {
        didSet {
            needsDisplay = true
            if selection != oldValue { moved() }
        }
    }
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), cw: CGFloat = 8, rh: CGFloat = 19,
        pairs: [NSAttributedString] = [], signs: [NSAttributedString] = []
    override init(frame: NSRect) {
        super.init(frame: frame)
        measure()
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Bytes")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private static let printable = dyn(0x0B6E8A, 0x5DD8FF), space = dyn(0x2E7D32, 0x67D27A),
        high = dyn(0x8A5A00, 0xE3B341)
    func measure() {
        font = .monospacedSystemFont(ofSize: Settings.fontSize, weight: .regular)
        cw = "0".size(withAttributes: [.font: font]).width
        rh = (Settings.fontSize * Metrics.lineHeight).rounded()
        func colour(_ b: UInt8) -> NSColor {
            b == 0 ? .tertiaryLabelColor : b > 127 ? Self.high : b > 32 && b < 127 ? Self.printable : Self.space
        }
        // hexyl's signs: ⋄ for zero, _ for white space, • for other control characters, × for everything beyond ASCII.
        func sign(_ b: UInt8) -> String {
            b == 0
                ? "⋄"
                : b == 32
                    ? " "
                    : (9...13).contains(b) ? "_" : b > 127 ? "×" : b < 32 || b == 127 ? "•" : String(UnicodeScalar(b))
        }
        pairs = (0...255).map {
            .init(string: String(format: "%02x", $0), attributes: [.font: font, .foregroundColor: colour(UInt8($0))])
        }
        signs = (0...255).map {
            .init(string: sign(UInt8($0)), attributes: [.font: font, .foregroundColor: colour(UInt8($0))])
        }
    }
    private let left: CGFloat = 14, top: CGFloat = 6
    private var digits: Int { max(8, String(file.size, radix: 16).count) }
    private var line1: CGFloat { left + CGFloat(digits + 1) * cw }
    private func hexX(_ i: Int) -> CGFloat { line1 + cw + CGFloat(i * 3 + (i > 7 ? 2 : 0)) * cw }
    private var line2: CGFloat { hexX(15) + 3 * cw }
    private func textX(_ i: Int) -> CGFloat { line2 + cw + CGFloat(i + (i > 7 ? 2 : 0)) * cw }
    private func y(_ row: Int) -> CGFloat { top + CGFloat(row) * rh }
    private var rows: Int { (file.size + 15) / 16 }
    func resize(in s: NSSize) {
        let n = NSSize(width: max(s.width, textX(15) + cw + left), height: max(s.height, y(rows) + top))
        if frame.size != n {
            setFrameSize(n)
            needsDisplay = true
        }
    }

    override func draw(_ dirty: NSRect) {
        let a = max(0, Int((dirty.minY - top) / rh))
        let b = min(rows, Int((dirty.maxY - top) / rh) + 1)
        Theme.guide.setFill()
        for x in [line1, line2] { NSRect(x: x.rounded(), y: dirty.minY, width: 1, height: dirty.height).fill() }
        guard a < b else { return }
        let from = a * 16
        let data = file.read(from, (b - a) * 16)
        let to = from + data.count
        func mark(_ r: Range<Int>, _ c: NSColor) {
            let r = r.clamped(to: from..<to)
            guard !r.isEmpty else { return }
            c.setFill()
            for row in r.lowerBound / 16...(r.upperBound - 1) / 16 {
                let i = max(r.lowerBound, row * 16) - row * 16
                let j = min(r.upperBound, row * 16 + 16) - row * 16 - 1
                NSBezierPath(
                    roundedRect: .init(x: hexX(i) - cw / 2, y: y(row), width: hexX(j) - hexX(i) + 3 * cw, height: rh),
                    xRadius: 4, yRadius: 4
                ).fill()
                NSBezierPath(
                    roundedRect: .init(x: textX(i), y: y(row), width: textX(j) - textX(i) + cw, height: rh), xRadius: 4,
                    yRadius: 4
                ).fill()
            }
        }
        var lo = 0
        var hi = matches.count
        while lo < hi {
            let m = (lo + hi) / 2
            if matches[m].upperBound <= from { lo = m + 1 } else { hi = m }
        }
        while lo < matches.count, matches[lo].lowerBound < to {
            mark(matches[lo], Theme.match)
            lo += 1
        }
        if let s = selection {
            mark(
                s.lowerBound..<s.upperBound + 1,
                window?.firstResponder === self
                    ? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor)
        }
        let lift = ((rh - (font.ascender - font.descender)) / 2).rounded()
        let grey: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
        for row in a..<b {
            let o = String(row * 16, radix: 16)
            (String(repeating: "0", count: digits - o.count) + o as NSString).draw(
                at: .init(x: left, y: y(row) + lift), withAttributes: grey)
            for i in 0..<16 {
                let k = row * 16 + i - from
                guard k < data.count else { break }
                let v = Int(data[k])
                pairs[v].draw(at: .init(x: hexX(i), y: y(row) + lift))
                signs[v].draw(at: .init(x: textX(i), y: y(row) + lift))
            }
        }
        // The dotted line between the two groups of eight.
        let p = NSBezierPath()
        p.setLineDash([2, 3], count: 2, phase: 0)
        Theme.guide.setStroke()
        for x in [hexX(7) + 3 * cw, textX(7) + 2 * cw] {
            p.move(to: .init(x: x.rounded() + 0.5, y: y(a)))
            p.line(to: .init(x: x.rounded() + 0.5, y: y(b)))
        }
        p.stroke()
    }

    // MARK: Selecting
    func show(_ r: Range<Int>) {
        anchor = r.lowerBound
        head = r.upperBound - 1
        selection = anchor...head
        reveal(anchor)
    }
    private func reveal(_ i: Int) {
        let r = NSRect(x: hexX(i % 16), y: y(i / 16), width: cw * 2, height: rh)
        if !visibleRect.contains(r) { scrollToVisible(r.insetBy(dx: 0, dy: -rh * 3)) }
    }
    private func index(_ p: NSPoint, text: Bool) -> Int {
        let row = max(0, min(rows - 1, Int(floor((p.y - top) / rh))))
        let i = (0..<16).last { p.x >= (text ? textX($0) : hexX($0) - cw / 2) } ?? 0
        return max(0, min(file.size - 1, row * 16 + i))
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard file.size > 0 else { return }
        let p = convert(e.locationInWindow, from: nil)
        guard p.x > line1 else {
            selection = nil
            return
        }
        inText = p.x > line2
        dragging = true
        let i = index(p, text: inText)
        if !(e.modifierFlags.contains(.shift) && selection != nil) { anchor = i }
        head = i
        selection = min(anchor, head)...max(anchor, head)
    }
    override func mouseDragged(with e: NSEvent) {
        guard dragging else { return }
        autoscroll(with: e)
        head = index(convert(e.locationInWindow, from: nil), text: inText)
        selection = min(anchor, head)...max(anchor, head)
    }
    override func mouseUp(with e: NSEvent) { dragging = false }
    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }
    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }
    override func keyDown(with e: NSEvent) { interpretKeyEvents([e]) }
    private func move(_ d: Int, extend: Bool = false) { go(selection == nil ? 0 : head + d, extend: extend) }
    private func go(_ i: Int, extend: Bool = false) {
        guard file.size > 0 else { return }
        let i = max(0, min(file.size - 1, i))
        head = i
        if !extend { anchor = i }
        selection = min(anchor, head)...max(anchor, head)
        reveal(i)
    }
    private var page: Int { max(1, Int(visibleRect.height / rh) - 2) * 16 }
    override func moveLeft(_ s: Any?) { move(-1) }
    override func moveRight(_ s: Any?) { move(1) }
    override func moveUp(_ s: Any?) { move(-16) }
    override func moveDown(_ s: Any?) { move(16) }
    override func moveLeftAndModifySelection(_ s: Any?) { move(-1, extend: true) }
    override func moveRightAndModifySelection(_ s: Any?) { move(1, extend: true) }
    override func moveUpAndModifySelection(_ s: Any?) { move(-16, extend: true) }
    override func moveDownAndModifySelection(_ s: Any?) { move(16, extend: true) }
    override func moveToLeftEndOfLine(_ s: Any?) { go(head / 16 * 16) }
    override func moveToRightEndOfLine(_ s: Any?) { go(head / 16 * 16 + 15) }
    override func moveToBeginningOfDocument(_ s: Any?) { go(0) }
    override func moveToEndOfDocument(_ s: Any?) { go(file.size - 1) }
    override func pageUp(_ s: Any?) { move(-page) }
    override func pageDown(_ s: Any?) { move(page) }
    override func scrollPageUp(_ s: Any?) { move(-page) }
    override func scrollPageDown(_ s: Any?) { move(page) }
    override func selectAll(_ s: Any?) {
        guard file.size > 0 else { return }
        anchor = 0
        head = file.size - 1
        selection = 0...head
    }
    override func cancelOperation(_ s: Any?) { selection = nil }

    // MARK: Copying
    /// Copies what the selection was made in: hexadecimal on the left, text on the right.
    @objc func copy(_ s: Any?) { inText ? copyText(s) : copyHex(s) }
    private func put(_ f: ([UInt8]) -> String) {
        // More than this is not worth having on the clipboard.
        guard let s = selection, s.count <= 16_000_000 else {
            NSSound.beep()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(f(file.read(s.lowerBound, s.count)), forType: .string)
    }
    @objc func copyHex(_ s: Any?) {
        put { b in
            let d = Array("0123456789abcdef".utf8)
            var o: [UInt8] = []
            o.reserveCapacity(b.count * 3)
            for x in b {
                if !o.isEmpty { o.append(32) }
                o.append(d[Int(x >> 4)])
                o.append(d[Int(x & 15)])
            }
            return String(decoding: o, as: UTF8.self)
        }
    }
    @objc func copyText(_ s: Any?) { put { String(decoding: $0, as: UTF8.self) } }
    override func menu(for e: NSEvent) -> NSMenu? {
        guard selection != nil else { return nil }
        let m = NSMenu()
        for (t, a) in [("Copy as Hexadecimal", #selector(copyHex(_:))), ("Copy as Text", #selector(copyText(_:)))] {
            m.addItem(withTitle: t, action: a, keyEquivalent: "").target = self
        }
        return m
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { i.action == #selector(selectAll(_:)) || selection != nil }
}
