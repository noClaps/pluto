import AppKit
import CodeEditTextView
import TreeSitter

extension Syntax {
    /// A name like `^some-name` that ends a paragraph, so that links can go there.
    func mark(endOf paragraph: NSRange, _ text: NSString) -> NSRange? {
        let space = CharacterSet.whitespacesAndNewlines
        let last = text.rangeOfCharacter(from: space.inverted, options: .backwards, range: paragraph)
        guard last.length > 0 else { return nil }
        let before = text.rangeOfCharacter(
            from: space, options: .backwards,
            range: .init(location: paragraph.location, length: last.location - paragraph.location))
        let a = before.length > 0 ? before.upperBound : paragraph.location
        let r = NSRange(location: a, length: last.upperBound - a)
        guard r.length > 1, text.character(at: a) == 94 else { return nil }
        return text.substring(with: r).utf8.dropFirst().allSatisfy {
            switch $0 {
            case 45, 48...57, 65...90, 97...122: true
            default: false
            }
        } ? r : nil
    }
    /// Where the block starts that a name belongs to. A name in a paragraph of its own is that of the block before it.
    func block(named name: String, _ text: NSString) -> Int? {
        func find(_ n: TSNode) -> Int? {
            var before: Int?
            for k in n.namedChildren {
                switch k.type {
                case "block_continuation", "block_quote_marker": continue
                case "section", "block_quote", "list", "list_item":
                    if let i = find(k) { return i }
                case "paragraph":
                    guard let m = mark(endOf: k.range, text) else { break }
                    let isAlone = text.substring(with: k.range).trimmingCharacters(in: .whitespacesAndNewlines).utf16
                        .count == m.length
                    if text.substring(with: m).dropFirst().lowercased() == name.lowercased() {
                        return isAlone ? before ?? m.location : k.range.location
                    }
                    if isAlone { continue }
                default: if k.type.hasPrefix("list_marker") || k.type.hasPrefix("task_list_marker") { continue }
                }
                before = k.range.location
            }
            return nil
        }
        return root.flatMap(find)
    }
    /// A piece of Markdown that live Markdown shows differently.
    struct Live {
        enum Kind {
            case heading(Int)
            case strong, emphasis, strike, code, underline, key, raised, lowered
            /// Only its tags are hidden.
            case plain
            case link(String)
            case image(String, alt: NSRange)
            case escape, source
            /// A block of code between lines of backticks.
            case fence(open: NSRange, close: NSRange?, language: String, inside: NSRange)
            case html, comment, rule, lineBreak
            case picture(HTMLPage.Picture)
            /// The mention of a footnote, or the start of its text.
            case note(String, isText: Bool)
            /// The address of a reference link, or the name of a block.
            case definition
            case table([[NSRange]], [NSTextAlignment])
        }
        var kind: Kind, range: NSRange, hidden: [NSRange] = []
        /// What is between two hidden ends.
        var inside: NSRange? {
            hidden.count == 2
                ? .init(location: hidden[0].upperBound, length: hidden[1].location - hidden[0].upperBound) : nil
        }
        /// Whether it is in a table, which is drawn as a whole or shown as source.
        var table = false
        /// The whole paragraph, when it holds only this.
        var alone: NSRange?
    }
    /// What moves whole lines to the right: quotes, items of lists, and code. Outer ones come first.
    struct LiveBox {
        enum Kind {
            case quote(LiveCallout?)
            case item(LiveItem)
            case code
        }
        var kind: Kind
        /// Its first and last line.
        var lines: ClosedRange<Int>
    }
    struct LiveItem {
        /// The marker with the spaces and the box behind it.
        var marker: NSRange
        /// How many characters of the lines that follow belong to the indentation.
        var column: Int
        var isOrdered: Bool, task: NSRange?, depth: Int
        /// The first and last number of the list, which decide how much room all get.
        var ends: [String] = []
    }
    func live(in range: NSRange, _ text: NSString, _ lines: LineIndex) -> (items: [Live], boxes: [LiveBox]) {
        tidy()
        guard let root else { return ([], []) }
        var out: [Live] = []
        var boxes: [LiveBox] = []
        /// Without what only continues on the next line.
        func end(_ n: TSNode) -> Int {
            var n = n
            while ["list", "list_item", "block_quote", "paragraph"].contains(n.type),
                let last = n.namedChildren.last(where: { $0.type != "block_continuation" })
            {
                n = last
            }
            return trimmed(n.range).upperBound
        }
        func span(_ from: Int, _ to: Int) -> ClosedRange<Int> {
            let a = lines.line(at: from)
            return a...max(a, lines.line(at: max(from, to - 1)))
        }
        func marker(_ n: TSNode) -> NSRange? {
            n.namedChildren.first { $0.type.hasPrefix("list_marker") }.map { trimmed($0.range) }
        }
        var tables: [NSRange] = []
        var paragraphs: [NSRange] = []
        /// How many quotes are around the block that is being read.
        var quotes = 0
        func block(_ n: TSNode, _ depth: Int, _ ends: [String]) {
            guard n.range.location <= range.upperBound, n.range.upperBound >= range.location else { return }
            let kids = n.namedChildren
            let r = n.range
            switch n.type {
            case "atx_heading":
                guard let mark = kids.first, let level = mark.type.dropFirst(5).first.flatMap({ Int(String($0)) })
                else { return }
                let l = lines.content(at: mark.range.location, in: text)
                let body = kids.first { $0.type == "inline" }?.range
                out.append(
                    .init(
                        kind: .heading(level),
                        range: .init(location: r.location, length: max(0, l.upperBound - r.location)),
                        hidden: body.map {
                            [.init(location: mark.range.location, length: $0.location - mark.range.location)]
                        } ?? []))
                return
            case "setext_heading":
                guard let line = kids.last, let p = kids.first else { return }
                out.append(
                    .init(
                        kind: .heading(line.type.contains("h1") ? 1 : 2),
                        range: .init(
                            location: p.range.location,
                            length: lines.content(
                                lines.line(at: max(p.range.location, line.range.location - 1)), in: text
                            ).upperBound - p.range.location)))
                return
            case "pipe_table":
                tables.append(r)
                out.append(.init(kind: .source, range: r))
                guard r.length < 100_000 else { return }
                /// The parts between bars, but not the escaped ones.
                func cells(_ n: TSNode) -> [NSRange] {
                    let r = trimmed(n.range)
                    var a = r.location
                    var out: [NSRange] = []
                    var i = a
                    if r.length > 0, text.character(at: a) == 124 {
                        a += 1
                        i = a
                    }
                    while i < r.upperBound {
                        let c = text.character(at: i)
                        if c == 92 {
                            i += 2
                            continue
                        }
                        if c == 124 {
                            out.append(trimmed(.init(location: a, length: i - a)))
                            a = i + 1
                        }
                        i += 1
                    }
                    if a < r.upperBound { out.append(trimmed(.init(location: a, length: r.upperBound - a))) }
                    return out
                }
                guard let head = kids.first(where: { $0.type == "pipe_table_header" }),
                    let line = kids.first(where: { $0.type == "pipe_table_delimiter_row" })
                else { return }
                let first = cells(head)
                guard !first.isEmpty else { return }
                let sides = cells(line).map { c -> NSTextAlignment in
                    let s = text.substring(with: c)
                    let l = s.hasPrefix(":")
                    let r = s.hasSuffix(":")
                    return l && r ? .center : r ? .right : .natural
                }
                // As on GitHub, a row has as many cells as the first one.
                let rows =
                    [first]
                    + kids.filter { $0.type == "pipe_table_row" }.map { n in
                        let c = cells(n)
                        let end = trimmed(n.range).upperBound
                        return first.indices.map { $0 < c.count ? c[$0] : .init(location: end, length: 0) }
                    }
                out.append(
                    .init(
                        kind: .table(rows, first.indices.map { $0 < sides.count ? sides[$0] : .natural }),
                        range: trimmed(r)))
                return
            case "paragraph":
                paragraphs.append(r)
                if let m = mark(endOf: r, text) { out.append(.init(kind: .definition, range: m)) }
                return
            case "fenced_code_block":
                out.append(.init(kind: .source, range: r))
                let marks = kids.filter { $0.type == "fenced_code_block_delimiter" }
                guard let open = marks.first?.range else { return }
                boxes.append(.init(kind: .code, lines: span(r.location, trimmed(r).upperBound)))
                let l = lines.content(at: open.location, in: text)
                out.append(
                    .init(
                        kind: .fence(
                            open: .init(location: open.location, length: l.upperBound - open.location),
                            close: marks.count > 1 ? marks.last!.range : nil,
                            language: kids.first { $0.type == "info_string" }?.namedChildren.first.map {
                                text.substring(with: $0.range)
                            } ?? "", inside: kids.first { $0.type == "code_fence_content" }?.range ?? .init()),
                        range: trimmed(r)))
                return
            case "indented_code_block":
                out.append(.init(kind: .source, range: r))
                boxes.append(.init(kind: .code, lines: span(r.location, trimmed(r).upperBound)))
                return
            case "html_block":
                out.append(.init(kind: .source, range: r))
                out.append(.init(kind: .html, range: trimmed(r)))
                return
            case "minus_metadata", "plus_metadata":
                out.append(.init(kind: .source, range: r))
                return
            case "thematic_break":
                out.append(.init(kind: .rule, range: trimmed(r)))
                return
            case "link_reference_definition":
                let l = kids.first { $0.type == "link_label" }?.range
                if let l, l.length > 3, text.character(at: l.location + 1) == 94 {
                    note(l, in: r)
                } else {
                    out.append(.init(kind: .definition, range: trimmed(r)))
                }
                return
            case "block_quote":
                var callout: LiveCallout?
                if let p = kids.first(where: { $0.type != "block_quote_marker" && $0.type != "block_continuation" }),
                    p.type == "paragraph"
                {
                    let l = lines.content(at: p.range.location, in: text)
                    let t = trimmed(.init(location: p.range.location, length: max(0, l.upperBound - p.range.location)))
                    callout = LiveCallout(text, t)
                    if let title = callout?.title { out.append(.init(kind: .strong, range: title)) }
                }
                boxes.append(.init(kind: .quote(callout), lines: span(r.location, trimmed(r).upperBound)))
                quotes += 1
                kids.forEach { block($0, depth, ends) }
                quotes -= 1
            case "list":
                let items = kids.filter { $0.type == "list_item" }
                let ends = [items.first, items.last].compactMap { $0.flatMap(marker) }.map(text.substring)
                kids.forEach { block($0, depth, ends) }
            case "list_item":
                guard let m = marker(n) else { return }
                let rest = kids.dropFirst().first { $0.type != "block_continuation" }
                let task = rest.flatMap { $0.type.hasPrefix("task_list_marker") ? $0.range : nil }
                let l = lines.content(at: m.location, in: text)
                func after(_ at: Int) -> Int {
                    var i = at
                    while i < l.upperBound, [9, 32].contains(text.character(at: i)) { i += 1 }
                    // More than four spaces are code.
                    return i - at > 4 ? at + 1 : i
                }
                let content = after(m.upperBound)
                let start = task.map { after($0.upperBound) } ?? content
                let isOrdered = (48...57).contains(text.character(at: m.location))
                boxes.append(
                    .init(
                        kind: .item(
                            .init(
                                marker: .init(location: m.location, length: start - m.location),
                                column: max(content, m.upperBound + 1) - l.location, isOrdered: isOrdered, task: task,
                                depth: depth, ends: ends)), lines: span(m.location, max(end(n), start))))
                kids.forEach { block($0, isOrdered ? depth : depth + 1, []) }
            default: kids.forEach { block($0, depth, ends) }
            }
        }
        func trimmed(_ r: NSRange) -> NSRange {
            var a = r.location
            var b = r.upperBound
            while a < b, [9, 10, 13, 32].contains(text.character(at: a)) { a += 1 }
            func blanks() { while b > a, [9, 10, 13, 32].contains(text.character(at: b - 1)) { b -= 1 } }
            blanks()
            // In a quote, a block goes on over the ">" of the next line, even when nothing of it is there.
            while quotes > 0 {
                var i = b
                var marks = 0
                while i > a, [9, 32, 62].contains(text.character(at: i - 1)) {
                    i -= 1
                    if text.character(at: i) == 62 { marks += 1 }
                }
                guard (1...quotes).contains(marks), i > a, [10, 13].contains(text.character(at: i - 1)) else { break }
                b = i
                blanks()
            }
            return .init(location: a, length: b - a)
        }
        func note(_ l: NSRange, in line: NSRange) {
            let name = text.substring(with: .init(location: l.location + 2, length: l.length - 3)).lowercased()
            var b = l.upperBound
            let full = lines.content(at: l.location, in: text)
            let before = text.substring(with: .init(location: full.location, length: l.location - full.location))
            let isText = b < full.upperBound && text.character(at: b) == 58 && before.allSatisfy(\.isWhitespace)
            if isText {
                b += 1
                while b < full.upperBound, [9, 32].contains(text.character(at: b)) { b += 1 }
            }
            let r = NSRange(location: l.location, length: b - l.location)
            out.append(.init(kind: .note(name, isText: isText), range: r))
        }
        block(root, 0, [])
        var tags: [(tag: HTMLTag, range: NSRange)] = []
        func inline(_ n: TSNode, _ table: Bool, _ outer: NSRange?) {
            let r = n.range
            lazy var kids = n.children
            var item: Live?
            /// The grammar gives "**" as two of one character.
            func delimiters(_ t: String) -> [NSRange] {
                kids.filter { $0.type == t }.map(\.range).reduce(into: []) {
                    if let l = $0.last, l.upperBound == $1.location {
                        $0[$0.count - 1].length += $1.length
                    } else {
                        $0.append($1)
                    }
                }
            }
            switch n.type {
            case "strikethrough":
                // The grammar reads "~~a~~" as one inside another.
                let k =
                    n.namedChildren.contains {
                        $0.type == "strikethrough" && $0.range == .init(location: r.location + 1, length: r.length - 2)
                    } ? 2 : 1
                if outer == .init(location: r.location - 1, length: r.length + 2) { break }
                item = .init(
                    kind: .strike, range: r,
                    hidden: [.init(location: r.location, length: k), .init(location: r.upperBound - k, length: k)])
            case "code_span": item = .init(kind: .code, range: r, hidden: delimiters("code_span_delimiter"))
            case "backslash_escape":
                item = .init(kind: .escape, range: r, hidden: [.init(location: r.location, length: 1)])
            case "inline_link":
                guard let t = kids.first(where: { $0.type == "link_text" })?.range,
                    let d = kids.first(where: { $0.type == "link_destination" })?.range
                else { break }
                item = .init(
                    kind: .link(text.substring(with: d)), range: r,
                    hidden: [
                        .init(location: r.location, length: t.location - r.location),
                        .init(location: t.upperBound, length: r.upperBound - t.upperBound),
                    ])
            case "full_reference_link", "collapsed_reference_link", "shortcut_link":
                guard let t = kids.first(where: { $0.type == "link_text" })?.range else { break }
                if n.type == "shortcut_link", t.length > 1, text.character(at: t.location) == 94 {
                    note(r, in: r)
                    out[out.count - 1].table = table
                    return
                }
                if n.type == "shortcut_link", r.upperBound < text.length, text.character(at: r.upperBound) == 58 {
                    let full = lines.content(at: r.location, in: text)
                    let before = NSRange(location: full.location, length: r.location - full.location)
                    if text.substring(with: before).allSatisfy(\.isWhitespace) {
                        out.append(
                            .init(
                                kind: .definition,
                                range: .init(location: r.location, length: full.upperBound - r.location)))
                        return
                    }
                }
                let l =
                    kids.first { $0.type == "link_label" }.map {
                        NSRange(location: $0.range.location + 1, length: max(0, $0.range.length - 2))
                    } ?? t
                guard let to = notes(text).addresses[LiveNotes.label(text.substring(with: l))] else { break }
                item = .init(
                    kind: .link(to), range: r,
                    hidden: [
                        .init(location: r.location, length: t.location - r.location),
                        .init(location: t.upperBound, length: r.upperBound - t.upperBound),
                    ])
            case "uri_autolink", "email_autolink":
                let to = text.substring(with: .init(location: r.location + 1, length: max(0, r.length - 2)))
                item = .init(
                    kind: .link(n.type == "email_autolink" ? "mailto:" + to : to), range: r,
                    hidden: [.init(location: r.location, length: 1), .init(location: r.upperBound - 1, length: 1)])
            case "html_tag":
                if let t = HTMLTag(text.substring(with: r)) {
                    tags.append((t, r))
                } else if text.substring(with: r).hasPrefix("<!--") {
                    item = .init(kind: .comment, range: r)
                }
            case "image":
                let label = kids.first { $0.type == "link_label" }?.range
                let address =
                    kids.first { $0.type == "link_destination" }.map { text.substring(with: $0.range) }
                    ?? label.flatMap {
                        notes(text).addresses[
                            LiveNotes.label(text.substring(with: $0).trimmingCharacters(in: .init(charactersIn: "[]")))]
                    }
                guard let address else { break }
                let whole = outer.map { [33, 91].contains(text.character(at: $0.location)) ? $0 : r } ?? r
                let alone = paragraphs.first { trimmed($0) == whole }.map { _ in whole }
                item = .init(
                    kind: .image(
                        address,
                        alt: kids.first { $0.type == "image_description" }?.range
                            ?? .init(location: r.location + 2, length: 0)), range: r, alone: alone)
            default: break
            }
            if var item {
                item.table = table
                out.append(item)
                if case .code = item.kind { return }
                if case .image = item.kind { return }
            }
            for k in n.namedChildren(in: range) {
                inline(k, table, ["inline_link", "strikethrough"].contains(n.type) ? r : nil)
            }
        }
        for i in injections(root, language, in: range, text, lines) where i.language.id == "markdown_inline" {
            guard let tree = inner(i, text, lines) else { continue }
            let at = i.ranges[0].location
            let table = tables.contains { $0.location <= at && at < $0.upperBound }
            tags = []
            inline(ts_tree_root_node(tree), table, nil)
            for e in emphasis(ts_tree_root_node(tree), text)
            where e.range.location <= range.upperBound && e.range.upperBound >= range.location {
                out.append(.init(kind: e.isStrong ? .strong : .emphasis, range: e.range, hidden: e.marks, table: table))
            }
            let missed = missedTags(ts_tree_root_node(tree), in: range, text)
            if !missed.isEmpty {
                tags += missed.compactMap { r in HTMLTag(text.substring(with: r)).map { ($0, r) } }
                tags.sort { $0.range.location < $1.range.location }
            }
            pair(table)
        }
        /// Turns the tags in a paragraph into what they mean, each opening one with the one that closes it.
        func pair(_ table: Bool) {
            var open: [(tag: HTMLTag, range: NSRange)] = []
            for (t, r) in tags {
                func add(_ k: Live.Kind, _ range: NSRange, _ hidden: [NSRange] = []) {
                    out.append(.init(kind: k, range: range, hidden: hidden, table: table))
                }
                if t.name == "br" {
                    add(.lineBreak, r)
                } else if let p = HTMLPage.Picture(t) {
                    add(.picture(p), r)
                } else if !t.isClosing {
                    open.append((t, r))
                } else if let i = open.lastIndex(where: { $0.tag.name == t.name }),
                    let look = HTMLStyle.look(open[i].tag)
                {
                    let a = open[i].range
                    let kind: Live.Kind =
                        switch look {
                        case .bold: .strong
                        case .italic: .emphasis
                        case .struck: .strike
                        case .underlined: .underline
                        case .code: .code
                        case .key: .key
                        case .raised: .raised
                        case .lowered: .lowered
                        case .link(let to): .link(to)
                        case .plain: .plain
                        }
                    add(kind, .init(location: a.location, length: r.upperBound - a.location), [a, r])
                    open.removeSubrange(i...)
                }
            }
        }
        return (out, boxes)
    }
}
