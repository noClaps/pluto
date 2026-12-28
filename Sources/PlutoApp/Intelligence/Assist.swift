import AppKit
import CodeEditTextView

/// Help at the cursor of one editor: completion, snippets, signatures, hover, renaming, fixes and math.
final class Assist: NSObject, NSTextFieldDelegate {
    unowned let editor: EditorView
    private(set) lazy var completion = Completion(self)
    private(set) var sessions: [SnippetSession] = [], fixes: Set<Int> = [], uses: [NSRange]?
    private let hover = FloatPanel(), signature = FloatPanel(), hoverText = ProseView(), signatureText = ProseView()
    private var asking = 0, hoverAt: NSRange?, hoverTimer: DispatchWorkItem?, idle: DispatchWorkItem?,
        hoverNext: NSRange?, hoverEnd: DispatchWorkItem?, hoverDistance = CGFloat.infinity,
        field: NSTextField?, renaming: Spot?
    /// Goes up whenever the text loses the keyboard, so that what was asked for before then no longer shows.
    private var visits = 0, wasMath = false, lastCursor = 0, following = false, hoverFromKeys = false
    init(_ e: EditorView) {
        editor = e
        super.init()
        hover.left = { [weak self] in
            self?.endHover()
        }
    }
    var window: NSWindow? { editor.window }
    private var text: CodeTextView { editor.textView }
    private var ns: NSString { editor.document.text }
    private var ranges: [NSRange] { text.selectionManager.textSelections.map(\.range) }
    private var intelligence: Intelligence? { (window?.delegate as? ProjectWindow)?.intelligence }
    private var project: URL? { (window?.delegate as? ProjectWindow)?.root }
    /// A character's place on screen.
    func rect(_ o: Int) -> NSRect {
        text.layoutSubtreeIfNeeded()
        return place(o)
    }
    private func place(_ o: Int) -> NSRect {
        let r = text.layoutManager.rectForOffset(min(o, ns.length)) ?? .zero
        guard let window else { return r }
        return window.convertToScreen(text.convert(r, to: nil))
    }
    /// The keyboard is somewhere else now, or the text is out of sight.
    func leave() {
        visits += 1
        makeRoom()
        hideSignature()
        wasMath = wasMath || MathPreview.shared.owner === self
        MathPreview.shared.hide(for: self)
    }
    func cameBack() {
        if wasMath { previewMath() }
        wasMath = false
    }
    /// For a menu at the pointer.
    func makeRoom() {
        dismissCompletion()
        hideHover()
    }
    /// The text scrolled or was laid out differently, so what is shown beside it has to move too.
    func follow() {
        MathPreview.shared.follow(self)
        guard !following, hover.isVisible || signature.isVisible || completion.isOpen else { return }
        following = true
        // Not before the layout is done and what is being typed was scrolled to.
        DispatchQueue.main.async { [weak self] in
            self?.following = false
            self?.placePopups()
        }
    }
    private func placePopups() {
        guard let window else { return }
        let clip = editor.scroll.contentView
        let area = window.convertToScreen(clip.convert(clip.bounds, to: nil))
        func inSight(_ r: NSRect) -> Bool { r.maxY > area.minY + 1 && r.minY < area.maxY - 1 }
        let at = place(editor.cursor)
        if signature.isVisible { inSight(at) ? signature.move(to: at, above: true) : hideSignature() }
        if completion.isOpen { inSight(at) ? completion.follow() : dismissCompletion() }
        if hover.isVisible, let r = hoverAt {
            let at = place(r.location)
            guard inSight(at) else { return hideHover() }
            let was = hover.frame.origin
            hover.move(to: at)
            if !hoverFromKeys, hover.frame.origin != was { endHover() }
        }
    }
    func close() {
        leave()
        sessions = []
        idle?.cancel()
        field?.removeFromSuperview()
        field = nil
    }

    // MARK: Following the text
    func edited(_ r: NSRange, _ n: Int) {
        for i in sessions.indices { sessions[i].edit(r, n) }
        if editor.document.undo.isUndoing || editor.document.undo.isRedoing { sessions = [] }
        uses = nil
        if !fixes.isEmpty { fixes = [] }
    }
    func textChanged() {
        hideHover()
        if completion.isOpen || !completion.shown.isEmpty { completion.filter() }
        previewMath()
        settle()
    }
    func moved() {
        if lastCursor != editor.cursor { hideHover() }
        lastCursor = editor.cursor
        while let s = sessions.last,
            !ranges.allSatisfy({ r in s.ranges.contains { $0.location <= r.location && r.upperBound <= $0.upperBound } }
            )
        { sessions.removeLast() }
        if completion.isOpen { completion.filter() }
        if let u = uses, !u.contains(where: { $0.location <= editor.cursor && editor.cursor <= $0.upperBound }) {
            uses = nil
        }
        previewMath()
        settle()
        guard signature.isVisible else { return }
        // While typing, the syntax tree is only current afterwards.
        DispatchQueue.main.async { [weak self] in
            if let self, signature.isVisible { askSignature() }
        }
    }
    /// Once the cursor rests: other uses of the name, and whether its line has a fix.
    private func settle() {
        idle?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.rested() }
        idle = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
    }
    var hasUses: Bool {
        intelligence.flatMap { i in i.place(editor).map { i.server($0.d, "documentHighlightProvider") != nil } }
            ?? false
    }
    private func rested() {
        guard let i = intelligence, let (d, at) = i.place(editor) else { return }
        let v = d.version
        let here = editor.cursor
        if ranges.count == 1, ranges[0].isEmpty, let s = i.server(d, "documentHighlightProvider"),
            text.word(at: here) != nil
        {
            s.ask("textDocument/documentHighlight", s.about(d, at: at)) { [weak self] j in
                guard let self, d.version == v, editor.cursor == here else { return }
                uses = (j?.list ?? []).map { d.range($0.range) }.compactMap { r in
                    self.editor.excerpts.map { $0.buffer(of: d, r) } ?? r
                }
                text.needsDisplay = true
            }
        } else if uses != nil {
            uses = nil
            text.needsDisplay = true
        }
        let line = editor.position.line
        let row = d.lines.line(at: at)
        let near = d.problems.list().filter {
            d.lines.line(at: $0.range.location) <= row && row <= d.lines.line(at: $0.range.upperBound)
        }
        guard !near.isEmpty else {
            if !fixes.isEmpty {
                fixes = []
                editor.gutter.needsDisplay = true
            }
            return
        }
        actions(d, d.lines.content(row, in: d.text), only: ["quickfix"]) { [weak self] found in
            guard let self, d.version == v, editor.position.line == line else { return }
            let new: Set<Int> = found.isEmpty ? [] : [line]
            if new != fixes {
                fixes = new
                editor.gutter.needsDisplay = true
            }
        }
    }

    // MARK: Keys
    func handle(_ s: Selector) -> Bool {
        if completion.handle(s) { return true }
        let shift = NSApp.currentEvent?.type == .keyDown && NSApp.currentEvent!.modifierFlags.contains(.shift)
        switch s {
        case #selector(NSResponder.insertTab(_:)):
            if expandTyped() { return true }
            if step(1) { return true }
            return mathTab()
        case #selector(NSResponder.insertBacktab(_:)): return step(-1)
        case #selector(NSResponder.insertNewline(_:)): return mathReturn(exit: shift)
        case #selector(NSResponder.cancelOperation(_:)):
            asking += 1  // what is still on its way
            if hover.isVisible {
                hideHover()
                return true
            }
            let wasVisible = signature.isVisible
            hideSignature()
            if wasVisible { return true }
            if !sessions.isEmpty {
                sessions.removeLast()
                let r = ranges[0]
                text.selectionManager.setSelectedRange(.init(location: r.upperBound, length: 0))
                return true
            }
            return false
        default: return false
        }
    }
    /// Before a character goes in. True when something else happened instead.
    func willType(_ s: String) -> Bool {
        lengthBefore = ns.length
        hideHover()
        guard s.count == 1, let m = mathHere() else { return false }
        let rs = ranges
        if rs.allSatisfy({ !$0.isEmpty }) {
            if s == "/" { return expand(Snippet("\\\\frac{$TM_SELECTED_TEXT}{$1}$0"), rs) }
            if let u = snippets().first(where: {
                $0.auto && $0.usesSelection && $0.prefixes.contains(s) && $0.fits(language, m)
            }) {
                return expand(Snippet(u.body), rs)
            }
        }
        if s == "/", rs.count == 1, rs[0].isEmpty, let n = MathScan.numerator(ns, in: m, at: rs[0].location) {
            var t = ns.substring(with: n)
            if t.hasPrefix("("), t.hasSuffix(")"),
                MathScan.numerator(
                    ns, in: .init(range: .init(location: n.location, length: n.length), display: false),
                    at: n.upperBound) == n, closesOnce(t)
            {
                t = String(t.dropFirst().dropLast())
            }
            return expand(Snippet("\\\\frac{$NUMERATOR}{$1}$0"), [n], ["NUMERATOR": t])
        }
        return false
    }
    private var lengthBefore = 0
    private func closesOnce(_ t: String) -> Bool {
        var d = 0
        for (i, c) in t.enumerated() {
            if c == "(" { d += 1 } else if c == ")" { d -= 1 }
            if d == 0, i < t.count - 1 { return false }
        }
        return true
    }
    /// After a character went in.
    func typed(_ s: String) {
        if autoExpand() { return }
        let i = intelligence
        let here = i?.place(editor)
        let server = here.flatMap { i!.server($0.d, "completionProvider") }
        if let (d, _) = here, let v = i!.server(d, "signatureHelpProvider") {
            if signature.isVisible || v.capabilities.signatureHelpProvider.triggerCharacters.strings.contains(s) {
                askSignature()
            }
        }
        if pathHere() != nil, CodeTextView.isWord(s) || "./-+@%".contains(s) {
            // The list narrows by itself until the next folder.
            if s == "/" || !completion.isOpen { complete(trigger: CodeTextView.isWord(s) ? nil : s) }
            return
        }
        let word = CodeTextView.isWord(s) || s == "-" && ["css", "scss"].contains(language ?? "")
        if word, completion.isOpen, !completion.incomplete { return }
        if word, editor.document.tree?.isText(at: editor.cursor) ?? false, !["json", "jsonc"].contains(language ?? "") {
            if !completion.isOpen { return }
        }
        if word || server?.capabilities.completionProvider.triggerCharacters.strings.contains(s) ?? false
            || Emmet.languages.contains(language ?? "") && ".#>+*]})!".contains(s)
        {
            complete(trigger: word ? nil : s)
        } else {
            dismissCompletion()
        }
    }
    private var language: String? {
        editor.document.language?.id ?? editor.excerpts.flatMap { $0.source(of: editor.cursor)?.0.language?.id }
    }

    // MARK: Completion
    private func pathHere() -> TypedPath? {
        guard ranges.allSatisfy(\.isEmpty) else { return nil }
        let at = editor.cursor
        let a = max(editor.document.lines.start(editor.document.lines.line(at: at)), at - 500)
        let p = TypedPath(endOf: ns.substring(with: .init(location: a, length: at - a)))
        return p == nil || mathHere() != nil ? nil : p
    }
    /// The files that a path being typed can go on with, from the file's folder, or the project's before it has one.
    private func files(_ p: TypedPath) -> [Suggestion] {
        let d = editor.excerpts.map { $0.source(of: editor.cursor)?.0 } ?? editor.document
        guard let base = d?.url?.deletingLastPathComponent() ?? project else { return [] }
        return p.suggestions(from: base, escaped: language == "markdown")
    }
    func dismissCompletion() {
        asking += 1
        completion.close()
    }
    func complete(asked: Bool = false, trigger: String? = nil) {
        guard ranges.allSatisfy(\.isEmpty) else { return }
        asking += 1
        let turn = asking
        let at = editor.cursor
        let prose = editor.document.language?.prose ?? false
        let before = text.wordStart(at: at)
        let local = localSuggestions(at, before)
        let path = pathHere()
        func offerFiles() {
            let all = path.map(files) ?? []
            all.isEmpty ? completion.close() : completion.open(all, at: at, incomplete: false)
        }
        guard let i = intelligence, let (d, o) = i.place(editor), let s = i.server(d, "completionProvider"),
            // Servers that know paths want to be asked at a slash. Others would list every name they have.
            path == nil || s.capabilities.completionProvider.triggerCharacters.strings.contains("/"),
            // Prose is left alone, except for a name that follows something like Typst's # or a link's [.
            !prose || trigger != nil || asked || language == "latex"
                || (before > 0
                    && s.capabilities.completionProvider.triggerCharacters.strings.contains(
                        ns.substring(with: .init(location: before - 1, length: 1))))
        else {
            if path != nil { return offerFiles() }
            local.isEmpty ? completion.close() : completion.open(local, at: at, incomplete: true)
            return
        }
        let context: [String: Any] =
            trigger.map { t in
                s.capabilities.completionProvider.triggerCharacters.strings.contains(t)
                    ? ["triggerKind": 2, "triggerCharacter": t] : ["triggerKind": 1]
            } ?? ["triggerKind": completion.isOpen && completion.incomplete ? 3 : 1]
        let places = (d.lines, d.lines.line(at: o))
        let word = at - before
        s.ask(
            "textDocument/completion", s.about(d, at: o, ["context": context]),
            read: { Self.read($0, s, o, places, word) }
        ) { [weak self] r in
            // Typing on while waiting is fine: the list narrows to what is there by then.
            guard let self, turn == asking, window != nil else { return }
            if path != nil {
                completion.open(r?.0 ?? [], at: at, incomplete: r?.1 ?? false)
                if completion.shown.isEmpty { offerFiles() }
                return
            }
            let all = local + (r?.0 ?? [])
            all.isEmpty ? completion.close() : completion.open(all, at: at, incomplete: r?.1 ?? false)
        }
    }
    /// Away from the main thread, since lists can hold thousands.
    private static func read(_ j: JSON, _ s: Server, _ at: Int, _ l: (lines: LineIndex, line: Int), _ word: Int) -> (
        [Suggestion], Bool
    ) {
        let d = j.itemDefaults
        let start = l.lines.start(l.line)
        return (
            (j.array ?? j.items.list).compactMap { i in
                guard let label = i.label.string else { return nil }
                let e = i.textEdit
                let r =
                    e.range.exists
                    ? e.range : e.insert.exists ? e.insert : d.editRange.start.exists ? d.editRange : d.editRange.insert
                var before = word
                var after = 0
                if r.exists {
                    guard r.start.place.line == l.line else { return nil }
                    before = at - (start + r.start.place.column)
                    after = r.end.place.line == l.line ? max(0, start + r.end.place.column - at) : 0
                }
                var raw = i.raw as? [String: Any] ?? [:]
                if raw["data"] == nil, d.data.exists { raw["data"] = d.data.raw }
                let more = [i.labelDetails.detail.string, i.labelDetails.description.string].compactMap { $0 }.joined(
                    separator: " ")
                let detail = more.isEmpty ? i.detail.string ?? "" : more
                return .init(
                    label: label.trimmingCharacters(in: .whitespaces),
                    detail: detail.split(separator: "\n").first.map(String.init) ?? "", kind: i.kind.int ?? 1,
                    filter: i.filterText.string ?? label.trimmingCharacters(in: .whitespaces),
                    sort: i.sortText.string ?? label,
                    text: e.newText.string ?? i.textEditText.string ?? i.insertText.string ?? label,
                    isSnippet: (i.insertTextFormat.int ?? d.insertTextFormat.int) == 2, before: before, after: after,
                    origin: .server(s, JSON(raw)), deprecated: i.deprecated.isOn || i.tags.list.contains { $0.int == 1 }
                )
            }, j.isIncomplete.isOn
        )
    }
    private func localSuggestions(_ at: Int, _ start: Int) -> [Suggestion] {
        guard editor.excerpts == nil else { return [] }
        let d = editor.document
        let m = mathHere()
        let prose = d.language?.prose ?? false
        let line = d.lines.start(d.lines.line(at: at))
        let before = ns.substring(with: .init(location: line, length: at - line))
        let typed = ns.substring(with: .init(location: start, length: at - start))
        var out = ranges.count == 1 ? [Emmet.suggest(d, at: at)].compactMap { $0 } : []
        lazy var id = d.tree?.language(at: at, d.text, d.lines).id ?? d.language?.id
        lazy var low = before.lowercased()
        for u in snippets() where !u.auto && u.regex.isEmpty && u.fits(id, m) {
            for p in u.prefixes {
                // Prefixes with punctuation still match on the part typed so far.
                let n = (1...max(1, p.utf16.count)).reversed().first { low.hasSuffix(p.prefix($0).lowercased()) } ?? 0
                let k = max(n, typed.isEmpty ? 0 : at - start)
                guard k > 0, !prose || n >= 2 else { continue }
                out.append(
                    .init(
                        label: p, detail: u.name, kind: 15, filter: p, sort: "", text: u.body, isSnippet: true,
                        before: k, after: 0, origin: .snippet(u), deprecated: false))
            }
        }
        return out
    }
    /// Puts a suggestion in at every cursor. `moved` is how much was typed since it was offered.
    func insert(_ s: Suggestion, moved: Int) -> Bool {
        let n = s.before + moved
        let rs = ranges.map { r in
            let a = max(0, r.location - n)
            return NSRange(location: a, length: min(ns.length, r.upperBound + s.after) - a)
        }
        guard s.isSnippet || rs.contains(where: { ns.substring(with: $0) != s.text }) || hasImports(s) else {
            return false
        }
        let line = editor.document.lines.line(at: rs[0].location)
        let row = intelligence?.place(editor, rs[0].location).map { $0.d.lines.line(at: $0.at) } ?? line
        if s.isSnippet {
            expand(Snippet(s.text), rs)
        } else {
            var delta = 0
            let after = rs.map { r -> (range: NSRange, pivot: Int?) in
                let e = r.location + delta + s.text.utf16.count
                delta += s.text.utf16.count - r.length
                return (.init(location: e, length: 0), nil)
            }
            text.apply(rs.map { ($0, s.text) }, selections: after)
            text.scrollSelectionToVisible()
        }
        if s.isSnippet, s.text.contains("("), !sessions.isEmpty { askSignature() }
        if case .path = s.origin, s.text.hasSuffix("/") { complete(trigger: "/") }
        if case .server(let server, let j) = s.origin, let d = intelligence?.place(editor)?.d {
            /// Imports, which go above and so are still where the server meant, unless something else changed there.
            func above() -> String { d.text.substring(to: d.lines.start(min(row, d.lines.line(at: d.text.length)))) }
            let before = above()
            func rest(_ j: JSON) {
                guard above() == before else { return }
                let e = j.additionalTextEdits.list.filter { $0.range.end.place.line < row }.map {
                    (d.range($0.range), $0.newText.string ?? "")
                }
                if !e.isEmpty { d.apply(e) }
            }
            if j.additionalTextEdits.exists {
                rest(j)
            } else if server.capabilities.completionProvider.resolveProvider.isOn {
                server.ask("completionItem/resolve", j.raw as? [String: Any] ?? [:]) { $0.map(rest) }
            }
            if let c = j.command.command.string, server.capabilities.executeCommandProvider.commands.strings.contains(c)
            {
                server.command(c, j.command.arguments.raw ?? []) { _ in }
            }
        }
        return true
    }
    private func hasImports(_ s: Suggestion) -> Bool {
        if case .server(_, let j) = s.origin { !j.additionalTextEdits.list.isEmpty } else { false }
    }

    // MARK: Snippets
    private func snippets() -> [UserSnippet] {
        editor.excerpts == nil ? UserSnippet.all(for: editor.document.url, project: project) : []
    }
    /// Snippets that expand by themselves as soon as their trigger is complete.
    private func autoExpand() -> Bool {
        let rs = ranges
        guard editor.excerpts == nil, rs.allSatisfy(\.isEmpty), editor.document.storage.length < Document.plainTextLimit
        else { return false }
        let all = snippets().filter(\.auto)
        guard !all.isEmpty else { return false }
        let m = mathHere()
        if let m, rs.count == 1, let c = MathScan.command(ns, at: rs[0].location),
            rs[0].location - c.name.utf16.count > m.range.location
        {
            // Snippets stay out of commands typed by hand. A letter after a finished one starts something new.
            if c.grows { return false }
            if c.overshot, language == "markdown" {
                let at = rs[0].location
                text.apply(
                    [(.init(location: at - 1, length: 0), " ")], selections: [(.init(location: at + 1, length: 0), nil)]
                )
                return true
            }
        }
        // A bracket that was closed by itself just now belongs to what was typed.
        let closed = ns.length == lengthBefore + 2 * rs.count ? 1 : 0
        func before(_ r: NSRange) -> String {
            let a = max(
                editor.document.lines.start(editor.document.lines.line(at: r.location)), m?.range.location ?? 0,
                r.location - 200)
            return ns.substring(with: .init(location: min(a, r.location), length: max(0, r.location - a)))
        }
        for u in all where !u.usesSelection && u.fits(language, m) {
            guard let f = u.match(before(rs[0])) else { continue }
            let hits = rs.map { u.match(before($0)) }
            guard hits.allSatisfy({ $0?.captures == f.captures }) else { continue }
            var v: [String: String] = [:]
            for (i, c) in f.captures.enumerated() { v["MATCH_\(i)"] = c }
            return expand(
                Snippet(u.body), rs.map { .init(location: $0.location - f.length, length: f.length + closed) }, v)
        }
        return false
    }
    /// Tab after the whole name of a math snippet that waits to be asked.
    private func expandTyped() -> Bool {
        guard let m = mathHere(), ranges.count == 1, ranges[0].isEmpty else { return false }
        let at = ranges[0].location
        let a = max(m.range.location, editor.document.lines.start(editor.document.lines.line(at: at)), at - 200)
        let before = ns.substring(with: .init(location: min(a, at), length: max(0, at - a)))
        for u in snippets() where !u.auto && u.place != .anywhere && !u.usesSelection && u.fits(language, m) {
            guard let f = u.match(before) else { continue }
            var v: [String: String] = [:]
            for (i, c) in f.captures.enumerated() { v["MATCH_\(i)"] = c }
            return expand(Snippet(u.body), [.init(location: at - f.length, length: f.length)], v)
        }
        return false
    }
    /// Replaces each range with the snippet and starts filling it in, all as one undo step.
    @discardableResult func expand(_ s: Snippet, _ rs: [NSRange], _ extra: [String: String] = [:]) -> Bool {
        dismissCompletion()
        let d = editor.document
        var stops: [Snippet.Stop] = []
        var delta = 0
        var edits: [(range: NSRange, string: String)] = []
        let clip = NSPasteboard.general.string(forType: .string)
        for r in rs.sorted(by: { $0.location < $1.location }) {
            let l = d.lines.line(at: r.location)
            let content = d.lines.content(l, in: ns)
            let indent = String(ns.substring(with: content).prefix { $0 == " " || $0 == "\t" })
            let x = s.expand(
                { n in extra[n] ?? Self.variable(n, d, r, line: l, content: content, clip) }, indent: indent,
                newline: text.layoutManager.detectedLineEnding.rawValue, unit: d.indentation.unit)
            edits.append((r, x.text))
            stops += x.stops.map {
                var t = $0
                t.range.location += r.location + delta
                return t
            }
            delta += x.text.utf16.count - r.length
        }
        let new = SnippetSession(stops)
        text.apply(edits, selections: new.ranges.map { ($0, nil) })
        if new.current != 0 { sessions.append(new) }
        arrived(new)
        text.scrollSelectionToVisible()
        return true
    }
    private func arrived(_ s: SnippetSession) {
        guard let c = s.stops.first(where: { $0.index == s.current && !$0.choices.isEmpty }) else { return }
        let n = c.range.length
        text.selectionManager.setSelections(s.ranges.map { (.init(location: $0.upperBound, length: 0), nil) })
        completion.open(
            c.choices.enumerated().map {
                .init(
                    label: $1, detail: "", kind: 12, filter: $1, sort: String(format: "%03d", $0), text: $1,
                    isSnippet: false, before: n, after: 0, origin: .choice, deprecated: false)
            }, at: editor.cursor, incomplete: false)
    }
    private func step(_ by: Int) -> Bool {
        guard var s = sessions.last else { return false }
        let o = s.order
        let i = o.firstIndex(of: s.current)! + by
        guard i >= 0 else { return true }
        // Stops that repeat this one with changes are filled in on leaving it.
        if let from = s.ranges.first {
            let t = ns.substring(with: from)
            let e = s.stops.filter { $0.index == s.current && $0.transform != nil }.map {
                ($0.range, Snippet.transform(t, $0.transform!))
            }
            if !e.isEmpty {
                text.apply(e)
                s = sessions.last ?? s
            }
        }
        s.current = o[min(i, o.count - 1)]
        let target = s.ranges
        if s.current == 0 { sessions.removeLast() } else { sessions[sessions.count - 1] = s }
        text.selectionManager.setSelections(target.map { ($0, nil) })
        text.scrollSelectionToVisible()
        arrived(s)
        return true
    }
    private static func variable(_ n: String, _ d: Document, _ r: NSRange, line: Int, content: NSRange, _ clip: String?)
        -> String?
    {
        func date(_ f: String) -> String {
            let x = DateFormatter()
            x.locale = Locale(identifier: "en_US_POSIX")
            x.dateFormat = f
            return x.string(from: Date())
        }
        switch n {
        case "TM_SELECTED_TEXT": return d.text.substring(with: r)
        case "TM_CURRENT_LINE": return d.text.substring(with: content)
        case "TM_LINE_INDEX": return "\(line)"
        case "TM_LINE_NUMBER": return "\(line + 1)"
        case "TM_FILENAME": return d.name
        case "TM_FILENAME_BASE": return (d.name as NSString).deletingPathExtension
        case "TM_FILEPATH": return d.url?.path
        case "TM_DIRECTORY": return d.url?.deletingLastPathComponent().path
        case "CLIPBOARD": return clip
        case "CURRENT_YEAR": return date("yyyy")
        case "CURRENT_YEAR_SHORT": return date("yy")
        case "CURRENT_MONTH": return date("MM")
        case "CURRENT_MONTH_NAME": return date("MMMM")
        case "CURRENT_MONTH_NAME_SHORT": return date("MMM")
        case "CURRENT_DATE": return date("dd")
        case "CURRENT_DAY_NAME": return date("EEEE")
        case "CURRENT_DAY_NAME_SHORT": return date("EEE")
        case "CURRENT_HOUR": return date("HH")
        case "CURRENT_MINUTE": return date("mm")
        case "CURRENT_SECOND": return date("ss")
        case "CURRENT_SECONDS_UNIX": return "\(Int(Date().timeIntervalSince1970))"
        case "UUID": return UUID().uuidString.lowercased()
        case "RANDOM": return String(format: "%06d", Int.random(in: 0..<1_000_000))
        case "LINE_COMMENT": return d.language?.lineComment
        case "BLOCK_COMMENT_START": return d.language?.blockComment?.0
        case "BLOCK_COMMENT_END": return d.language?.blockComment?.1
        default: return nil
        }
    }

    // MARK: Math
    private var scanned: (version: Int, language: String, all: [MathRange])?
    func mathHere() -> MathRange? {
        guard editor.excerpts == nil, let l = editor.document.language?.id, l == "markdown" || l == "latex" else {
            return nil
        }
        if scanned?.version != editor.document.version || scanned?.language != l {
            scanned = (editor.document.version, l, MathScan.ranges(ns, latex: l == "latex"))
        }
        return MathScan.find(scanned!.all, editor.cursor, ns)
    }
    private func previewMath() {
        guard window != nil, window?.firstResponder === text, ranges.count == 1, !completion.isOpen, let m = mathHere()
        else {
            MathPreview.shared.hide(for: self)
            return
        }
        var tex = language == "markdown" ? MathScan.tex(ns, m.range) : ns.substring(with: m.range)
        let open = ns.substring(to: m.range.location) as NSString
        let b = open.range(of: "\\begin{", options: .backwards)
        if b.location != NSNotFound, open.length - b.location < 30, open.hasSuffix("}") {
            let e = open.substring(with: .init(location: b.upperBound, length: open.length - b.upperBound - 1))
            if ["align", "align*", "gather", "gather*", "alignat", "alignat*"].contains(e) {
                tex = "\\begin{\(e)}\(tex)\\end{\(e)}"
            }
        }
        previewed = m.range
        text.layoutSubtreeIfNeeded()
        let at = CGFloat(editor.cursor - m.range.location) / CGFloat(max(1, m.range.length))
        MathPreview.shared.show(tex, display: m.display, start: m.range.location, at: at, for: self)
    }
    /// The formula that is being drawn.
    private var previewed = NSRange()
    /// The lines of that formula, and the part of the screen that shows this text.
    func mathPlace() -> (block: NSRect, area: NSRect)? {
        guard let window, let screen = window.screen ?? NSScreen.main,
            let a = text.layoutManager.rectForOffset(min(previewed.location, ns.length)),
            let b = text.layoutManager.rectForOffset(min(previewed.upperBound, ns.length))
        else { return nil }
        let all = NSRect(
            x: min(a.minX, b.minX), y: a.minY, width: abs(a.minX - b.minX), height: max(a.height, b.maxY - a.minY))
        func onScreen(_ r: NSRect, _ v: NSView) -> NSRect { window.convertToScreen(v.convert(r, to: nil)) }
        return (onScreen(all, text), onScreen(editor.bounds, editor).intersection(screen.visibleFrame))
    }
    /// Where the longest visible line of that formula ends on screen.
    func mathRight() -> CGFloat {
        guard let window, let seen = text.visibleTextRange else { return 0 }
        let l = editor.document.lines
        func line(_ o: Int) -> Int { l.line(at: min(o, ns.length)) }
        let first = max(line(previewed.location), line(seen.location))
        let last = min(line(previewed.upperBound), line(seen.upperBound))
        var x: CGFloat = 0
        for i in first..<max(first, last + 1) {
            let r = l.content(i, in: ns)
            if r.length > 0 { x = max(x, text.layoutManager.rectsFor(range: r).map(\.maxX).max() ?? 0) }
        }
        return window.convertToScreen(text.convert(.init(x: x, y: 0, width: 0, height: 0), to: nil)).minX
    }
    private func mathTab() -> Bool {
        guard ranges.count == 1, ranges[0].isEmpty, let m = mathHere() else { return false }
        let at = ranges[0].location
        if MathScan.matrix(ns, in: m, at: at) != nil {
            text.apply(
                [(.init(location: at, length: 0), " & ")], selections: [(.init(location: at + 3, length: 0), nil)])
            return true
        }
        let to = MathScan.out(ns, in: m, at: at)
        guard to != at else { return false }
        text.selectionManager.setSelectedRange(.init(location: to, length: 0))
        return true
    }
    private func mathReturn(exit: Bool) -> Bool {
        guard ranges.count == 1, ranges[0].isEmpty, let m = mathHere(),
            let x = MathScan.matrix(ns, in: m, at: ranges[0].location)
        else { return false }
        let at = ranges[0].location
        if exit {
            text.selectionManager.setSelectedRange(.init(location: x.end, length: 0))
            return true
        }
        let l = editor.document.lines.content(editor.document.lines.line(at: at), in: ns)
        let quote = language == "markdown" ? MathScan.quote(ns, at: at) : ""
        let lead = quote.isEmpty ? String(ns.substring(with: l).prefix { $0 == " " || $0 == "\t" }) : quote
        let s = " \\\\" + (m.display ? text.layoutManager.detectedLineEnding.rawValue + lead : " ")
        text.apply(
            [(.init(location: at, length: 0), s)], selections: [(.init(location: at + s.utf16.count, length: 0), nil)])
        return true
    }

    // MARK: Signatures
    private var signatureTurn = 0, answered = 0
    /// Also when the help is still on its way.
    private func hideSignature() {
        signatureTurn += 1
        signature.hide()
    }
    /// Whether the cursor is inside something in the call that goes over several lines, like an object or a function.
    /// Servers still have help with the call there, but it would cover what is being written for as long as that takes.
    private var isPastCall: Bool {
        let at = editor.cursor
        let line = editor.document.lines.start(editor.document.lines.line(at: at))
        let tree = editor.document.tree
        var closed = 0, types = 0, isInside = false
        for i in stride(from: at - 1, through: max(0, at - 20_000), by: -1) {
            let c = ns.character(at: i)
            switch c {
            case 0x29, 0x5D, 0x7D, 0x28, 0x5B, 0x7B:  // ) ] } ( [ {
                // Before and after it, since the last character of a string is next to its end.
                if let tree, tree.isText(at: i) || tree.isText(at: i + 1) { continue }
                if c == 0x29 || c == 0x5D || c == 0x7D {
                    closed += 1
                } else if closed > 0 {
                    closed -= 1
                } else if c == 0x28 {
                    return isInside && i < line
                } else {
                    isInside = true
                }
            // The types of a call on this line, as in `call<`.
            case 0x3E where i >= line && closed == 0 && i > 0 && ![0x2D, 0x3D].contains(ns.character(at: i - 1)):
                types += 1
            case 0x3C where i >= line && closed == 0 && i > 0:
                if types > 0 {
                    types -= 1
                } else if !isInside, CodeTextView.isWord(ns.substring(with: .init(location: i - 1, length: 1))) {
                    return false
                }
            default: break
            }
        }
        return false
    }
    private func askSignature() {
        guard let i = intelligence, let (d, at) = i.place(editor), let s = i.server(d, "signatureHelpProvider"),
            !isPastCall
        else {
            hideSignature()
            return
        }
        signatureTurn += 1
        let turn = signatureTurn
        // Without an answer, what is shown is about somewhere else.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, turn == signatureTurn, answered != turn else { return }
            signature.hide()
        }
        s.ask("textDocument/signatureHelp", s.about(d, at: at)) { [weak self] j in
            guard let self, turn == signatureTurn, let w = window else { return }
            answered = turn
            guard let j, let g = j.signatures.array, !g.isEmpty else {
                signature.hide()
                return
            }
            let x = g[min(j.activeSignature.int ?? 0, g.count - 1)]
            let name = x.label.string ?? ""
            let out = NSMutableAttributedString(
                attributedString: Markup.markdown("```\(d.language?.id ?? "")\n\(name)\n```", d.language))
            let k = x.activeParameter.int ?? j.activeParameter.int ?? 0
            let p = x.parameters[k]
            var r: NSRange?
            if let a = p.label[0].int, let b = p.label[1].int {
                r = .init(location: a, length: b - a)
            } else if let l = p.label.string {
                r = (name as NSString).range(of: l)
            }
            if let r, r.location != NSNotFound, r.upperBound <= out.length {
                out.addAttributes(
                    [
                        .font: NSFont.monospacedSystemFont(ofSize: Settings.fontSize - 1, weight: .bold),
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: r)
            }
            let about = Markup.render(p.documentation, language: d.language)
            if about.length > 0 {
                out.append(Markup.plain("\n"))
                out.append(about)
            }
            signature.show(
                signatureText, size: signatureText.set(out, width: 560, height: 180), at: rect(editor.cursor), in: w,
                above: true)
        }
    }

    // MARK: Hover
    static let hoverStays = 0.5
    private func hideHover() {
        hoverTimer?.cancel()
        hoverEnd?.cancel()
        hoverDistance = .infinity
        hoverAt = nil
        hoverNext = nil
        hoverFromKeys = false
        hover.hide()
    }
    private var overHovered: Bool {
        guard let w = window, let r = hoverAt else { return false }
        let p = text.convert(w.mouseLocationOutsideOfEventStream, from: nil)
        return text.layoutManager.rectsFor(range: r).contains { $0.insetBy(dx: -2, dy: -3).contains(p) }
    }
    /// Hides what is shown soon, unless the pointer got to it or back to the name by then.
    private func endHover() {
        hoverEnd?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            hoverEnd = nil
            if !hover.pointerInside, !overHovered { hideHover() }
        }
        hoverEnd = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverStays, execute: w)
    }
    /// Whether the pointer moved closer to what is shown. That stays for as long as it does, whatever is in between.
    private func approaches(_ p: NSPoint) -> Bool {
        guard let w = window, let f = hover.place else { return false }
        let q = w.convertPoint(toScreen: text.convert(p, to: nil))
        let d = hypot(max(f.minX - q.x, 0, q.x - f.maxX), max(f.minY - q.y, 0, q.y - f.maxY))
        defer { hoverDistance = d }
        return d < hoverDistance
    }
    func pointer(at p: NSPoint) {
        let closer = hover.isVisible && approaches(p)
        guard let o = text.layoutManager.textOffsetAtPoint(p),
            let r = text.wordRange(at: o) ?? editor.problems(near: o).first,
            text.layoutManager.rectsFor(range: r).contains(where: { $0.contains(p) })
        else {
            hoverTimer?.cancel()
            hoverNext = nil
            // An answer that comes later would show beside a name the pointer has left.
            if !hover.isVisible { hoverAt = nil }
            if hover.isVisible, closer || hoverEnd?.isCancelled ?? true { endHover() }
            return
        }
        if r == hoverAt {
            hoverTimer?.cancel()
            hoverEnd?.cancel()
            hoverNext = nil
            return
        }
        if !hover.isVisible { hoverAt = nil }
        if hover.isVisible, closer || hoverEnd?.isCancelled ?? true { endHover() }
        if r == hoverNext, !closer { return }
        hoverTimer?.cancel()
        hoverNext = r
        let w = DispatchWorkItem { [weak self] in
            guard let self, !hover.pointerInside else { return }
            hideHover()
            hoverAt = r
            showHover(r, at: o)
        }
        hoverTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }
    func pointerLeft() {
        hoverTimer?.cancel()
        hoverNext = nil
        if hover.isVisible { endHover() } else { hoverAt = nil }
    }
    /// The problem first, then the type, then documentation.
    private func showHover(_ r: NSRange, at o: Int, problemOnly: Bool = false) {
        let found =
            editor.problems(near: o).isEmpty
            ? []
            : editor.problems().filter { $0.range.location <= o && o <= $0.range.upperBound }.sorted {
                $0.value.severity < $1.value.severity
            }
        let head = NSMutableAttributedString()
        for (_, p) in found where p.severity <= 3 || p.message.count > 0 {
            if head.length > 0 { head.append(Markup.plain("\n\n")) }
            head.append(
                NSAttributedString(
                    string: "● ",
                    attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: p.colour, .baselineOffset: 1]))
            head.append(Markup.plain(p.message.trimmingCharacters(in: .whitespacesAndNewlines)))
            if let s = p.source ?? p.code {
                head.append(
                    Markup.plain(
                        "  " + s + (p.source != nil && p.code != nil && p.code != p.source ? "(\(p.code!))" : ""),
                        colour: .secondaryLabelColor))
            }
        }
        func show(_ s: NSAttributedString) {
            guard s.length > 0, let w = window else { return }
            hoverAt = r
            hover.show(hoverText, size: hoverText.set(s, width: 560, height: 320), at: rect(r.location), in: w)
        }
        if head.length > 0 { show(head) }
        guard !problemOnly, let i = intelligence, let (d, at) = i.place(editor, o) else { return }
        for s in i.all(d, "hoverProvider").prefix(1) {
            s.ask("textDocument/hover", s.about(d, at: at)) { [weak self] j in
                guard let self, let j, hoverAt == r else { return }
                let t = Markup.render(j.contents, language: d.language)
                guard t.length > 0 else { return }
                let all = NSMutableAttributedString(attributedString: head)
                if head.length > 0 { all.append(Markup.plain("\n\n")) }
                all.append(t)
                show(all)
            }
        }
    }
    func showProblem(at o: Int) {
        if let p = editor.problems().first(where: { $0.range.location == o }) {
            let visit = visits
            DispatchQueue.main.async { [weak self] in
                guard let self, visit == visits else { return }
                hideHover()
                hoverFromKeys = true
                showHover(p.range, at: o, problemOnly: true)
            }
        }
    }
    var hovered: String { hover.isVisible ? hoverText.string : "" }
    var signatureShown: String { signature.isVisible ? signatureText.string : "" }

    // MARK: Renaming
    func rename() {
        guard field == nil, let i = intelligence, let (d, at) = i.place(editor), let s = i.server(d, "renameProvider"),
            let w = text.wordRange(at: editor.cursor)
        else {
            NSSound.beep()
            return
        }
        let spot = Spot(d, at, in: .init(location: at - (editor.cursor - w.location), length: w.length))
        func ask(_ r: NSRange, _ name: String) {
            guard let box = text.layoutManager.rectsFor(range: r).first else { return }
            let f = NSTextField(string: name)
            f.font = text.font
            f.isBordered = true
            f.isBezeled = false
            f.focusRingType = .exterior
            f.drawsBackground = true
            f.backgroundColor = Theme.background
            f.textColor = Theme.plain
            f.delegate = self
            f.cell?.isScrollable = true
            f.cell?.wraps = false
            f.frame = .init(x: box.minX - 2, y: box.minY + 1, width: 0, height: box.height + 2)
            text.addSubview(f)
            field = f
            fitField()
            renaming = spot
            window?.makeFirstResponder(f)
        }
        guard s.capabilities.renameProvider.prepareProvider.isOn else {
            ask(w, ns.substring(with: w))
            return
        }
        let here = Spot(editor.document, editor.cursor, in: w), visit = visits
        s.askSteadily("textDocument/prepareRename") {
            spot.offset.map { s.about(d, at: $0) }
        } then: { [weak self] j in
            guard let self, visit == visits, editor.cursor == here.offset, field == nil,
                let w = text.wordRange(at: editor.cursor)
            else { return }
            guard let j else {
                NSSound.beep()
                return
            }
            let r = j.range.exists ? j.range : j
            let x = r.start.exists ? d.range(r) : nil
            let y = x.flatMap { x in self.editor.excerpts.map { $0.buffer(of: d, x) } ?? x } ?? w
            ask(y, j.placeholder.string ?? ns.substring(with: y))
        }
    }
    func control(_ c: NSControl, textView v: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.insertNewline(_:)):
            commitRename(v.string)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            endRename()
            return true
        default: return false
        }
    }
    private func fitField() {
        if let f = field {
            f.frame.size.width = max(
                24,
                ceil(
                    ((f.currentEditor()?.string ?? f.stringValue) as NSString).size(withAttributes: [.font: f.font!])
                        .width) + 5)
        }
    }
    func controlTextDidChange(_ n: Notification) { fitField() }
    func controlTextDidEndEditing(_ n: Notification) { endRename() }
    private func endRename() {
        guard let f = field else { return }
        field = nil
        let had = f.currentEditor() != nil
        f.delegate = nil
        f.removeFromSuperview()
        if had { window?.makeFirstResponder(text) }
    }
    func commitRename(_ name: String) {
        guard let spot = renaming, let d = spot.document, let i = intelligence, let s = i.server(d, "renameProvider")
        else {
            endRename()
            return
        }
        endRename()
        renaming = nil
        guard !name.isEmpty else { return }
        s.askSteadily("textDocument/rename") {
            spot.offset.map { s.about(d, at: $0, ["newName": name]) }
        } then: { [weak i] j in
            if let j, s.fits(j), i?.apply(j, save: true) == true { return }
            NSSound.beep()
        }
    }

    // MARK: Fixes
    /// `seen` is the text it was made for.
    private struct Action { let server: Server, item: JSON, seen: [ObjectIdentifier: Int] }
    private func actions(_ d: Document, _ r: NSRange, only: [String]? = nil, _ done: @escaping ([Action]) -> Void) {
        let all = intelligence?.all(d, "codeActionProvider") ?? []
        var left = all.count
        var out: [Int: [Action]] = [:]
        guard left > 0 else {
            done([])
            return
        }
        let near = d.problems.list().filter { $0.range.location <= r.upperBound && r.location <= $0.range.upperBound }
        for (k, s) in all.enumerated() {
            // Problems go back with the positions they have now.
            let mine = near.filter { $0.value.by.server == s.kind.id }.map { p -> [String: Any] in
                var x = p.value.raw.raw as? [String: Any] ?? [:]
                x["range"] = d.json(p.range)
                return x
            }
            var c: [String: Any] = ["diagnostics": mine, "triggerKind": only == nil ? 1 : 2]
            if let only { c["only"] = only }
            let p = s.about(d, ["range": d.json(r), "context": c])
            let seen = s.versions
            s.ask("textDocument/codeAction", p) { j in
                out[k] = (j?.list ?? []).filter { a in
                    !a.disabled.exists && (only == nil || only!.contains { (a.kind.string ?? "").hasPrefix($0) })
                }.map { .init(server: s, item: $0, seen: seen) }
                left -= 1
                if left == 0 { done(all.indices.flatMap { out[$0] ?? [] }) }
            }
        }
    }
    private var offered: [Action] = []
    func showActions() {
        guard let i = intelligence, let (d, at) = i.place(editor) else {
            NSSound.beep()
            return
        }
        let v = d.version, visit = visits, cursor = editor.cursor
        let r =
            ranges.last.map { NSRange(location: at - (editor.cursor - $0.location), length: $0.length) }
            ?? .init(location: at, length: 0)
        actions(d, r) { [weak self] found in
            guard let self, d.version == v, visit == visits, cursor == editor.cursor, window != nil else { return }
            guard !found.isEmpty else {
                NSSound.beep()
                return
            }
            func rank(_ a: Action) -> Int {
                let k = a.item.kind.string ?? ""
                return a.item.isPreferred.isOn ? 0 : k.hasPrefix("quickfix") ? 1 : k.hasPrefix("refactor") ? 2 : 3
            }
            offered = found.enumerated().sorted { (rank($0.1), $0.0) < (rank($1.1), $1.0) }.map(\.1)
            let m = NSMenu()
            var last = -1
            for (k, a) in offered.enumerated() {
                let g = max(1, rank(a))
                if last >= 0, g != last { m.addItem(.separator()) }
                last = g
                let x = m.addItem(
                    withTitle: (a.item.title.string ?? "").replacingOccurrences(of: "\n", with: " "),
                    action: #selector(pick(_:)), keyEquivalent: "")
                x.target = self
                x.tag = k
            }
            let q = text.layoutManager.rectForOffset(editor.cursor) ?? .zero
            m.popUp(positioning: m.items.first, at: .init(x: q.minX, y: q.maxY + 4), in: text)
        }
    }
    @objc private func pick(_ m: NSMenuItem) { if offered.indices.contains(m.tag) { perform(offered[m.tag]) } }
    private func perform(_ a: Action) {
        let i = intelligence
        func run(_ j: JSON) {
            guard a.server.isCurrent(a.seen) else { return NSSound.beep() }
            if j.edit.exists, i?.apply(j.edit) != true { return NSSound.beep() }
            let c = j.command.string != nil ? j : j.command
            if let n = c.command.string {
                a.server.command(n, c.arguments.raw ?? []) { _ in }
            }
        }
        if !a.item.edit.exists, a.item.command.string == nil,
            a.server.capabilities.codeActionProvider.resolveProvider.isOn
        {
            a.server.ask("codeAction/resolve", a.item.raw as? [String: Any] ?? [:]) { run($0 ?? a.item) }
        } else {
            run(a.item)
        }
    }
    /// For tests: the names of the fixes here, and applying one by name.
    func fixNames(_ done: @escaping ([String]) -> Void) {
        guard let (d, at) = intelligence?.place(editor) else {
            done([])
            return
        }
        actions(d, .init(location: at, length: 0)) { [weak self] in
            self?.offered = $0
            done($0.map { $0.item.title.string ?? "" })
        }
    }
    func performFix(_ name: String) { if let a = offered.first(where: { $0.item.title.string == name }) { perform(a) } }
    func definition(at o: Int) {
        intelligence?.go("definition", "definitionProvider", from: editor, at: o, title: "Definitions of")
    }
}
