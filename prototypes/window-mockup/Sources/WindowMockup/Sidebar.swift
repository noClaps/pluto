import AppKit

final class Node {
    let name: String, kids: [Node]?, git: String?, error: Bool
    init(_ n: String, _ k: [Node]? = nil, git: String? = nil, error: Bool = false) { name = n; kids = k; self.git = git; self.error = error }
}

let tree: [Node] = [
    Node("src", [
        Node("codegen", [Node("emit.rs"), Node("mod.rs")]),
        Node("parser", [Node("expr.rs", git: "M"), Node("mod.rs"), Node("stmt.rs", git: "A")], git: "•"),
        Node("lexer.rs", git: "M", error: true), Node("main.rs"), Node("types.rs"),
    ], git: "•", error: true),
    Node("tests", [Node("fail", []), Node("opt", []), Node("hello.nc")]),
    Node("tooling", [Node("grammar.js"), Node("package.json")]),
    Node(".gitignore"), Node("Cargo.lock"), Node("Cargo.toml"), Node("notes.md", git: "?"), Node("README.md"),
]

/// Turns its markers white while its row is selected.
final class TreeCell: NSTableCellView {
    var markers: [(NSView, NSColor)] = []
    override var backgroundStyle: NSView.BackgroundStyle { didSet {
        for (v, c) in markers {
            let c = backgroundStyle == .emphasized ? NSColor.white : c
            (v as? NSTextField)?.textColor = c; (v as? NSImageView)?.contentTintColor = c
        }
    } }
}

final class SidebarVC: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let outline = NSOutlineView()
    var onOpen: ((String, Bool) -> Void)?
    override func loadView() {
        let col = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(col); outline.outlineTableColumn = col
        outline.headerView = nil; outline.style = .sourceList
        outline.rowSizeStyle = .default // follows System Settings > Appearance > Sidebar icon size
        outline.dataSource = self; outline.delegate = self
        outline.target = self; outline.action = #selector(single); outline.doubleAction = #selector(double)
        let s = NSScrollView(); s.documentView = outline; s.hasVerticalScroller = true; s.drawsBackground = false
        s.automaticallyAdjustsContentInsets = false; s.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView(); root.addSubview(s)
        let project = NSPopUpButton(frame: .zero, pullsDown: true); project.isBordered = false
        project.addItems(withTitles: ["ncc", "ncc", "discuit", "pluto", "matrix"]); project.menu?.addItem(.separator()); project.addItem(withTitle: "Open Folder…")
        project.font = .systemFont(ofSize: 13, weight: .semibold); project.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [project] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v); v.centerYAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.topRowHeight / 2).isActive = true }
        NSLayoutConstraint.activate([
            project.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.trafficLightWidth), project.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -Metrics.glassButtonSize - 12),
            s.topAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.topRowHeight), s.bottomAnchor.constraint(equalTo: root.bottomAnchor), s.leadingAnchor.constraint(equalTo: root.leadingAnchor), s.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        view = root
        outline.reloadData()
        outline.expandItem(tree[0]); outline.expandItem(tree[0].kids![1])
        outline.selectRowIndexes([outline.row(forItem: tree[0].kids![2])], byExtendingSelection: false)
    }
    @objc func single() { open(false) }
    @objc func double() { open(true) }
    func open(_ keep: Bool) {
        guard let n = outline.item(atRow: outline.clickedRow) as? Node else { return }
        if n.kids == nil { onOpen?(n.name, keep) }
        else if outline.isItemExpanded(n) { outline.animator().collapseItem(n) } else { outline.animator().expandItem(n) }
    }
    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem i: Any?) -> Int { (i as? Node)?.kids?.count ?? (i == nil ? tree.count : 0) }
    func outlineView(_ o: NSOutlineView, child c: Int, ofItem i: Any?) -> Any { (i as? Node)?.kids?[c] ?? tree[c] }
    func outlineView(_ o: NSOutlineView, isItemExpandable i: Any) -> Bool { (i as! Node).kids != nil }
    func outlineView(_ o: NSOutlineView, viewFor c: NSTableColumn?, item: Any) -> NSView? {
        let n = item as! Node
        let cell = TreeCell()
        let icon: NSImageView
        if n.kids != nil { icon = symbol("folder.fill", size: 13, color: .controlAccentColor) } else { icon = NSImageView(image: fileIcon(n.name)) }
        let text = NSTextField(labelWithString: n.name); text.lineBreakMode = .byTruncatingMiddle
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if n.name.hasPrefix(".") { text.textColor = .tertiaryLabelColor }
        let spacer = NSView(); spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        var views: [NSView] = [icon, text, spacer]
        if n.error { let e = symbol("xmark.octagon.fill", size: 10, color: .systemRed); views.append(e); cell.markers.append((e, .systemRed)) }
        if let g = n.git {
            let col: NSColor = ["M": .systemOrange, "A": .systemGreen, "?": .systemGreen][g] ?? .systemOrange
            let m = label(g, size: 11, color: col, weight: .semibold); views.append(m); cell.markers.append((m, col))
        }
        let s = hstack(views, spacing: 5); cell.addSubview(s)
        cell.textField = text; cell.imageView = icon
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: cell.leadingAnchor), s.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            s.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
