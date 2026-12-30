import AppKit
import JavaScriptCore

/// One suggestion. `before` and `after` are how much around the cursor it replaces, as it was when asked for.
struct Suggestion {
    enum Origin {
        case server(Server, JSON)
        case snippet(UserSnippet)
        case emmet, choice, path
    }
    let label: String
    var detail = ""
    let kind: Int, filter: String
    var sort = ""
    let text: String
    var isSnippet = false
    var before: Int, after = 0
    let origin: Origin
    var deprecated = false
    var score = 0, hits: [Int] = []
}

/// A letter of a name. Bytes will do for most names and are much faster to go through.
private protocol Letter: Equatable {
    var isInWord: Bool { get }
    var isCapital: Bool { get }
    func isSame(as other: Self) -> Bool
}
extension Character: Letter {
    var isInWord: Bool { isLetter || isNumber }
    var isCapital: Bool { isUppercase }
    func isSame(as other: Self) -> Bool { self == other || lowercased() == other.lowercased() }
}
extension UInt8: Letter {
    private var small: UInt8 { isCapital ? self + 32 : self }
    var isInWord: Bool { 48...57 ~= self || 97...122 ~= small }
    var isCapital: Bool { 65...90 ~= self }
    func isSame(as other: Self) -> Bool { small == other.small }
}

/// How well typed letters fit a name: exact starts first, then starts of words, then letters in order.
enum Fuzzy {
    static func match(_ typed: String, _ name: String) -> (score: Int, hits: [Int])? {
        if typed.isEmpty { return (0, []) }
        // A return and a new line count as one letter.
        func isPlain(_ s: String) -> Bool { s.utf8.allSatisfy { $0 < 128 && $0 != 13 } }
        return isPlain(typed) && isPlain(name)
            ? match(Array(typed.utf8), Array(name.utf8)) : match(Array(typed), Array(name))
    }
    private static func match<L: Letter>(_ t: [L], _ n: [L]) -> (score: Int, hits: [Int])? {
        guard t.count <= n.count else { return nil }
        if zip(t, n).allSatisfy({ $0.isSame(as: $1) }) {
            return (1000 + (zip(t, n).allSatisfy(==) ? 100 : 0) + (t.count == n.count ? 200 : 0), Array(0..<t.count))
        }
        func starts(_ i: Int) -> Bool {
            i == 0 || !n[i - 1].isInWord || (n[i].isCapital && !n[i - 1].isCapital)
        }
        var hits: [Int] = []
        var at = 0
        var score = 500
        for (k, c) in t.enumerated() {
            var found: Int?
            if let l = hits.last, l + 1 < n.count, c.isSame(as: n[l + 1]) { found = l + 1 }
            if found == nil {
                found =
                    (at..<n.count).first { c.isSame(as: n[$0]) && starts($0) }
                    ?? (at..<n.count).first { c.isSame(as: n[$0]) }
            }
            guard let f = found else { return nil }
            // The first letter has to begin a word, or almost everything would match.
            if k == 0, !starts(f) { return nil }
            if !starts(f), hits.last != f - 1 { score -= 40 }
            if f > at { score -= min(30, f - at) }
            hits.append(f)
            at = f + 1
        }
        return (max(1, score - n.count / 4), hits)
    }
}

/// The scrolling list of suggestions with documentation beside it.
final class Completion: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let rowHeight: CGFloat = 22, rows = 8
    private unowned let assist: Assist
    private let panel = FloatPanel(), side = FloatPanel(), table = NSTableView(), scroll = NSScrollView(),
        prose = ProseView()
    private var all: [Suggestion] = [], origin = 0, docs: DispatchWorkItem?
    /// What the list was last narrowed to, since each key asks for it twice.
    private var narrowed: (cursor: Int, version: Int)?
    private(set) var shown: [Suggestion] = [], incomplete = false
    var isOpen: Bool { panel.isVisible }
    var selected: Suggestion? { shown.indices.contains(table.selectedRow) ? shown[table.selectedRow] : nil }
    var documentation: String { side.isVisible ? prose.string : "" }

    init(_ a: Assist) {
        assist = a
        super.init()
        let c = NSTableColumn()
        c.resizingMask = .autoresizingMask
        table.addTableColumn(c)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.target = self
        table.doubleAction = #selector(clicked)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.contentInsets = .init(top: 4, left: 0, bottom: 4, right: 0)
        scroll.automaticallyAdjustsContentInsets = false
    }
    @objc private func clicked() { accept() }

    /// Starts a new list. `at` is the cursor the suggestions were made for.
    func open(_ s: [Suggestion], at o: Int, incomplete i: Bool) {
        all = s
        origin = o
        incomplete = i
        narrowed = nil
        filter()
    }
    func close() {
        docs?.cancel()
        all = []
        if !shown.isEmpty {
            shown = []
            table.reloadData()
        }
        panel.hide()
        side.hide()
    }
    /// Follows what was typed since.
    func filter() {
        guard !all.isEmpty else {
            close()
            return
        }
        let e = assist.editor
        let at = e.cursor
        if let narrowed, narrowed == (at, e.document.version) { return follow() }
        narrowed = (at, e.document.version)
        let moved = at - origin
        let text = e.document.text
        // Without a letter left of the word it was about, it would list everything.
        guard at == origin || at > origin - (all.map(\.before).max() ?? 0), moved < 200 else {
            close()
            return
        }
        var typed: [Int: String] = [:]
        shown = all.compactMap { s in
            let n = s.before + moved
            guard n >= 0, at - n >= 0 else { return nil }
            let t = typed[n] ?? text.substring(with: .init(location: at - n, length: n))
            typed[n] = t
            if t.contains("\n") { return nil }
            if case .emmet = s.origin { return moved == 0 ? s : nil }
            if case .choice = s.origin, moved == 0 { return s }
            guard let m = Fuzzy.match(t, s.filter) else { return nil }
            var s = s
            s.score = m.score
            s.hits = s.filter == s.label ? m.hits : Fuzzy.match(t, s.label)?.hits ?? []
            return s
        }
        func rank(_ s: Suggestion) -> Int {
            if case .emmet = s.origin { return 10000 }
            if case .choice = s.origin { return 5000 }
            return s.score
        }
        shown = shown.enumerated().sorted {
            let a = rank($0.1)
            let b = rank($1.1)
            return a != b ? a > b : $0.1.sort != $1.1.sort ? $0.1.sort < $1.1.sort : $0.0 < $1.0
        }.map(\.1)
        table.reloadData()
        guard !shown.isEmpty else {
            panel.hide()
            side.hide()
            return
        }
        table.selectRowIndexes([0], byExtendingSelection: false)
        table.scrollRowToVisible(0)
        place()
        document()
    }
    private var size = NSSize.zero
    private func place() {
        guard let w = assist.window, let s = shown.first else { return }
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let char = ("0" as NSString).size(withAttributes: [.font: mono]).width
        let wide =
            shown.prefix(200).map { CGFloat($0.label.count) * char + CGFloat(min($0.detail.count, 40)) * 6.2 }.max()
            ?? 0
        size = .init(
            width: min(560, max(240, wide + 70)), height: CGFloat(min(Self.rows, shown.count)) * Self.rowHeight + 8)
        // Lined up so the names sit under what is being typed.
        var r = assist.rect(max(0, origin - s.before))
        r.origin.x -= 31
        panel.show(scroll, size: size, at: r, in: w)
        table.tableColumns[0].width = size.width
    }

    /// Stays with the text when that scrolls.
    func follow() {
        guard isOpen else { return }
        let was = panel.frame.origin
        place()
        guard side.isVisible, panel.frame.origin != was else { return }
        side.setFrameOrigin(
            .init(x: side.frame.minX + panel.frame.minX - was.x, y: side.frame.minY + panel.frame.minY - was.y))
    }

    // MARK: Documentation
    private func document() {
        docs?.cancel()
        guard let s = selected else {
            side.hide()
            return
        }
        switch s.origin {
        case .snippet(let u): show(Markup.plain(u.about.isEmpty ? u.body : u.about + "\n\n" + u.body))
        case .emmet:
            show(
                Markup.markdown(
                    "```html\n"
                        + s.text.replacingOccurrences(
                            of: #"\$\{\d+(?::([^}]*))?\}"#, with: "$1", options: .regularExpression
                        ).replacingOccurrences(of: "\t", with: "    ") + "\n```", assist.editor.document.language))
        case .choice, .path: side.hide()
        case .server(let server, let j):
            let have = j.documentation.exists
            if have { show(server: j) } else { side.hide() }
            guard !have, server.capabilities.completionProvider.resolveProvider.isOn else { return }
            let label = s.label
            let w = DispatchWorkItem { [weak self] in
                server.ask("completionItem/resolve", j.raw as? [String: Any] ?? [:]) { r in
                    guard let self, let r, self.selected?.label == label, self.isOpen else { return }
                    self.show(server: r)
                }
            }
            docs = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: w)
        }
    }
    private func show(server j: JSON) {
        let l = assist.editor.document.language
        let out = NSMutableAttributedString()
        if let d = j.detail.string, !d.isEmpty, d.count > 20 || !j.documentation.exists {
            out.append(Markup.markdown("```\(l?.id ?? "")\n\(d)\n```", l))
        }
        let t = Markup.render(j.documentation, language: l)
        if t.length > 0 {
            if out.length > 0 { out.append(Markup.plain("\n\n")) }
            out.append(t)
        }
        show(out)
    }
    private func show(_ s: NSAttributedString) {
        guard s.length > 0, let w = assist.window, panel.isVisible else {
            side.hide()
            return
        }
        let z = prose.set(s, width: 380, height: 260)
        let p = panel.frame
        let right = p.maxX + 4 + z.width < (w.screen?.visibleFrame.maxX ?? 0)
        side.show(
            prose, size: z, at: .init(x: right ? p.maxX + 4 : p.minX - 4 - z.width, y: p.maxY + 4, width: 1, height: 0),
            in: w)
        side.setFrameTopLeftPoint(.init(x: right ? p.maxX + 4 : max(4, p.minX - 4 - z.width), y: p.maxY))
    }

    // MARK: Keys
    func handle(_ s: Selector) -> Bool {
        guard isOpen else { return false }
        func move(_ d: Int, wraps: Bool = false) {
            let n = shown.count
            let i = table.selectedRow + d
            let k = wraps ? (i + n) % n : min(max(0, i), n - 1)
            table.selectRowIndexes([k], byExtendingSelection: false)
            table.scrollRowToVisible(k)
            document()
        }
        switch s {
        case #selector(NSResponder.moveDown(_:)): move(1, wraps: true)
        case #selector(NSResponder.moveUp(_:)): move(-1, wraps: true)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): move(Self.rows)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): move(-Self.rows)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): return accept()
        case #selector(NSResponder.cancelOperation(_:)): assist.dismissCompletion()
        default: return false
        }
        return true
    }
    /// False when it would change nothing, so the key can do its usual job.
    @discardableResult func accept() -> Bool {
        guard let s = selected else { return false }
        let moved = assist.editor.cursor - origin
        assist.dismissCompletion()
        return assist.insert(s, moved: moved)
    }

    // MARK: Rows
    func numberOfRows(in t: NSTableView) -> Int { shown.count }
    func tableView(_ t: NSTableView, rowViewForRow r: Int) -> NSTableRowView? { Row() }
    private final class Row: NSTableRowView {
        override var isEmphasized: Bool {
            get { true }
            set {}
        }
        override func drawSelection(in r: NSRect) {
            NSColor.selectedContentBackgroundColor.setFill()
            bounds.insetBy(dx: 4, dy: 0).fill(round: 5)
        }
    }
    private final class Cell: NSTableCellView {
        let name = NSTextField(labelWithString: ""), detail = label("", size: 11), plain: NSAttributedString
        init(_ s: Suggestion) {
            let a = NSMutableAttributedString(
                string: s.label, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)])
            let chars = Array(s.label)
            var at = 0
            let hits = Set(s.hits)
            for (i, c) in chars.enumerated() {
                let n = String(c).utf16.count
                if hits.contains(i) {
                    a.addAttribute(
                        .font, value: NSFont.monospacedSystemFont(ofSize: 12, weight: .bold),
                        range: .init(location: at, length: n))
                }
                at += n
            }
            if s.deprecated {
                a.addAttribute(
                    .strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                    range: .init(location: 0, length: a.length))
            }
            plain = a
            super.init(frame: .zero)
            textField = name
            detail.stringValue = s.detail
            name.lineBreakMode = .byTruncatingTail
            name.maximumNumberOfLines = 1
            name.setContentCompressionResistancePriority(.init(600), for: .horizontal)
            detail.setContentCompressionResistancePriority(.init(400), for: .horizontal)
            detail.alignment = .right
            let gap = NSView()
            gap.setContentHuggingPriority(.init(1), for: .horizontal)
            let icon = Completion.icon(s)
            icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
            let h = hstack([icon, name, gap, detail], spacing: 5)
            addSubview(h)
            NSLayoutConstraint.activate([
                h.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                h.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                h.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            colour()
        }
        required init?(coder: NSCoder) { fatalError() }
        override var backgroundStyle: NSView.BackgroundStyle { didSet { colour() } }
        private func colour() {
            let on = backgroundStyle == .emphasized
            let a = NSMutableAttributedString(attributedString: plain)
            a.addAttribute(
                .foregroundColor, value: on ? NSColor.white : .labelColor, range: .init(location: 0, length: a.length))
            name.attributedStringValue = a
            detail.textColor = on ? NSColor.white.withAlphaComponent(0.8) : .secondaryLabelColor
        }
    }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? { Cell(shown[row]) }
    func tableViewSelectionDidChange(_ n: Notification) {
        if NSApp.currentEvent?.type == .leftMouseUp || NSApp.currentEvent?.type == .leftMouseDown { document() }
    }
    static func icon(_ s: Suggestion) -> NSImageView {
        if case .emmet = s.origin {
            return symbol("chevron.left.forwardslash.chevron.right", size: 10, color: .systemOrange)
        }
        if case .path = s.origin, s.kind == 17 {
            let v = NSImageView(image: FileIcon.image(s.label, side: 14))
            v.translatesAutoresizingMaskIntoConstraints = false
            return v
        }
        // By the protocol's numbers: method, function, constructor, field, variable, class, interface, module, property…
        let letters = [
            2: "m", 3: "f", 4: "f", 5: "p", 6: "v", 7: "c", 8: "i", 9: "n", 10: "p", 12: "k", 13: "e", 20: "e", 21: "k",
            22: "s", 23: "e", 25: "t",
        ]
        let others = [
            14: "key", 15: "curlybraces", 17: "doc", 19: "folder", 16: "paintpalette", 18: "link",
            24: "plus.forwardslash.minus",
        ]
        return letters[s.kind].map(PaneView.icon) ?? symbol(others[s.kind] ?? "textformat", size: 11)
    }
}

/// Emmet's own code, run by the JavaScript engine that comes with macOS.
enum Emmet {
    private static let js: JSContext? = {
        guard let c = JSContext(), let u = Resources.url("emmet.js"),
            let s = try? String(contentsOf: u, encoding: .utf8)
        else { return nil }
        c.evaluateScript(s)
        return c
    }()
    static let languages = ["html", "css", "scss", "tsx", "javascript"]
    private static let tags = Set(
        "a abbr address area article aside audio b base blockquote body br btn button canvas caption cite code col colgroup data datalist dd del details dfn dialog div dl dt em embed fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 head header hgroup hr html i iframe img input ins kbd label legend li link main map mark math menu meta meter nav noscript object ol optgroup option output p picture pre progress q rp rt ruby s samp script search section select slot small source span strong style sub summary sup svg table tbody td template textarea tfoot th thead time title tr track u ul var video wbr"
            .split(separator: " ").map(String.init))
    /// The expansion of the abbreviation before the cursor, where one makes sense.
    static func suggest(_ d: Document, at: Int) -> Suggestion? {
        guard let l = d.tree?.language(at: at, d.text, d.lines) ?? d.language,
            languages.contains(l.id)
        else { return nil }
        let css = ["css", "scss"].contains(l.id)
        let a = d.lines.start(at: at)
        let line = d.text.substring(with: .init(location: a, length: at - a))
        guard let last = line.last, !last.isWhitespace,
            let r = js?.objectForKeyedSubscript("emmetExtract").call(withArguments: [
                line, line.utf16.count, css ? "stylesheet" : "markup",
            ]).toArray(), r.count == 3, let abbr = r[0] as? String, let from = r[1] as? Int, !abbr.isEmpty
        else { return nil }
        let start = a + from
        if css {
            // Only where a property would start.
            guard
                line.prefix(from).allSatisfy(\.isWhitespace)
                    || ";{".contains(line.prefix(from).last { !$0.isWhitespace } ?? " "),
                inside(
                    d, start,
                    l.id == d.language?.id ? ["block", "declaration_list", "ERROR", "declaration"] : ["raw_text"]),
                abbr.count > 1 || abbr.contains(where: \.isNumber)
            else { return nil }
        } else {
            // Plain words are far more often words than tags, and in TSX `a.b` is code unless it stands between tags.
            let name = String(abbr.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == ":" })
            let plain = name == abbr
            guard
                name.isEmpty
                    ? abbr.count > 1 && ".#[(".contains(abbr.first!)
                    : tags.contains(name) || name.contains("-") || abbr == "!" || (!plain && name.first!.isUppercase)
            else { return nil }
            if l.id == "html" {
                if inside(d, start, ["start_tag", "end_tag", "self_closing_tag", "attribute", "raw_text", "comment"]) {
                    return nil
                }
            } else if !betweenTags(d, start) {
                return nil
            }
        }
        guard
            let out = js?.objectForKeyedSubscript("emmetExpand").call(withArguments: [
                abbr, css ? "stylesheet" : "markup", css ? l.id : l.id == "html" ? "html" : "jsx",
            ]).toString(), out != "undefined", !out.isEmpty, out != abbr, !css || !out.hasPrefix(abbr + ":")
        else { return nil }
        return .init(
            label: abbr, detail: "Emmet", kind: 15, filter: abbr, text: out, isSnippet: true, before: at - start,
            origin: .emmet)
    }
    private static func inside(_ d: Document, _ at: Int, _ types: [String]) -> Bool {
        d.tree?.node(at: at, length: 1)?.isInside(types) ?? false
    }
    private static func betweenTags(_ d: Document, _ at: Int) -> Bool {
        for x in d.tree?.node(at: at, length: 1)?.outwards ?? [] {
            let t = x.type
            if ["jsx_element", "jsx_text", "jsx_fragment"].contains(t) { return true }
            if [
                "jsx_expression", "jsx_opening_element", "jsx_closing_element", "jsx_self_closing_element",
                "statement_block", "arguments", "string",
            ].contains(t) {
                return false
            }
        }
        return false
    }
}
