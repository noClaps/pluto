import AppKit

private final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

/// The Spotlight-like file finder.
final class FileFinder: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let panel = KeyPanel(
        contentRect: .init(x: 0, y: 0, width: 620, height: 60), styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: true)
    private let field = NSTextField(), table = NSTableView(), scroll = NSScrollView()
    private var results: [Core.Found] = [], position: (Int, Int)?
    private unowned let owner: ProjectWindow
    private var generation = 0
    static let rowHeight: CGFloat = 30, visibleRows = 11
    init(_ w: ProjectWindow) {
        owner = w
        super.init()
        let glass = NSGlassEffectView()
        glass.cornerRadius = 22
        let v = NSView()
        glass.contentView = v
        panel.contentView = glass
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20)
        field.placeholderString = "Go to File"
        field.delegate = self
        field.setAccessibilityLabel("Go to File")
        let glassIcon = symbol("magnifyingglass", size: 18)
        table.addTableColumn(NSTableColumn(identifier: .init("file")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = Self.rowHeight
        table.style = .inset
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        table.intercellSpacing = .zero
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        for x in [glassIcon, field, scroll] as [NSView] {
            x.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(x)
        }
        NSLayoutConstraint.activate([
            glassIcon.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 18),
            glassIcon.centerYAnchor.constraint(equalTo: v.topAnchor, constant: 28),
            field.leadingAnchor.constraint(equalTo: glassIcon.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -18),
            field.centerYAnchor.constraint(equalTo: glassIcon.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: v.topAnchor, constant: 56),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -8),
        ])
    }
    var isShown: Bool { panel.isVisible }
    func show(_ text: String = "") {
        guard let w = owner.window else { return }
        field.stringValue = text
        update()
        place(w)
        w.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = .init(location: text.utf16.count, length: 0)
    }
    func hide() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
    func windowDidResignKey(_ n: Notification) { hide() }
    private func place(_ w: NSWindow) {
        let rows = min(results.count, Self.visibleRows)
        let h = 56 + (rows == 0 ? 0 : CGFloat(rows) * Self.rowHeight + 18)
        let f = w.frame
        panel.setFrame(.init(x: f.midX - 310, y: f.maxY - 130 - h, width: 620, height: h), display: true)
    }
    func type(_ s: String) {
        field.stringValue = s
        update(wait: true)
    }
    var shown: [String] { results.map(\.path) }
    func controlTextDidChange(_ n: Notification) { update() }
    private func update(wait: Bool = false) {
        var q = field.stringValue
        position = nil
        if let m = q.range(of: #":(\d+)?(?::(\d+)?)?$"#, options: .regularExpression) {
            let n = q[m].split(separator: ":").compactMap { Int($0) }
            if let l = n.first { position = (max(0, l - 1), max(0, (n.count > 1 ? n[1] : 1) - 1)) }
            q = String(q[..<m.lowerBound])
        }
        // Only a line number: go there in the current file.
        guard let files = owner.files, !field.stringValue.hasPrefix(":") else {
            results = []
            table.reloadData()
            if let w = owner.window { place(w) }
            return
        }
        generation += 1
        let g = generation
        let recent = owner.recentPaths
        let show = { [weak self] (r: [Core.Found]) in
            guard let self, generation == g else { return }
            results = r
            table.reloadData()
            if !r.isEmpty {
                table.selectRowIndexes([0], byExtendingSelection: false)
                table.scrollRowToVisible(0)
            }
            if let w = owner.window { place(w) }
        }
        if wait || files.count < 20000 {
            show(files.find(q, recent: recent))
        } else {
            DispatchQueue.global(qos: .userInteractive).async {
                let r = files.find(q, recent: recent)
                DispatchQueue.main.async { show(r) }
            }
        }
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): open(split: false)
        case #selector(NSResponder.cancelOperation(_:)): hide()
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), NSSelectorFromString("noop:"):
            if NSApp.currentEvent?.keyCode == 36 { open(split: true) } else { return false }
        default: return false
        }
        return true
    }
    private func move(_ d: Int) {
        guard !results.isEmpty else { return }
        let r = (table.selectedRow + d + results.count) % results.count
        table.selectRowIndexes([r], byExtendingSelection: false)
        table.scrollRowToVisible(r)
    }
    @objc private func clicked() { open(split: NSApp.currentEvent?.modifierFlags.contains(.command) ?? false) }
    func open(split: Bool) {
        guard results.indices.contains(table.selectedRow), let root = owner.root else {
            if let p = position, field.stringValue.hasPrefix(":") {
                hide()
                owner.jump { owner.activePane.editor?.reveal(line: p.0, column: p.1) }
            }
            return
        }
        let u = root.appending(path: results[table.selectedRow].path)
        let p = position
        hide()
        owner.openFound(u, at: p, split: split)
    }
    func numberOfRows(in t: NSTableView) -> Int { results.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let r = results[row]
        let chars = Array(r.path)
        let start = (chars.lastIndex(of: "/") ?? -1) + 1
        let hits = Set(r.hits)
        func styled(_ range: Range<Int>, _ size: CGFloat, _ color: NSColor) -> NSAttributedString {
            let a = NSMutableAttributedString()
            for i in range {
                a.append(
                    .init(
                        string: String(chars[i]),
                        attributes: [
                            .font: NSFont.systemFont(ofSize: size, weight: hits.contains(i) ? .bold : .regular),
                            .foregroundColor: hits.contains(i) ? .labelColor : color,
                        ]))
            }
            return a
        }
        let name = NSTextField(labelWithAttributedString: styled(start..<chars.count, 13, .labelColor))
        let folder = NSTextField(labelWithAttributedString: styled(0..<max(0, start - 1), 11.5, .secondaryLabelColor))
        folder.lineBreakMode = .byTruncatingHead
        folder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cell = NSTableCellView()
        let s = hstack([NSImageView(image: FileIcon.image(String(chars[start...]))), name, folder], spacing: 7)
        cell.addSubview(s)
        cell.setAccessibilityLabel(r.path)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            s.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            s.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
