import AppKit

final class Node: NSObject {
    var url: URL
    let isFolder: Bool
    weak var parent: Node?
    /// Whether this is reached through a link to a folder, which the finder and search do not follow.
    var linked = false
    private(set) var loaded: [Node]?
    init(_ u: URL, folder: Bool, parent p: Node?) {
        url = u
        isFolder = folder
        parent = p
    }
    var name: String { url.lastPathComponent }
    var kids: [Node] {
        if loaded == nil { reload() }
        return loaded ?? []
    }
    /// Reads the folder again, keeping the nodes that are still there.
    func reload() {
        guard isFolder else { return }
        let old = Dictionary((loaded ?? []).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let all =
            (try? FileManager.default.contentsOfDirectory(
                at: url.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)) ?? []
        loaded = all.filter { ![".git", ".DS_Store"].contains($0.lastPathComponent) }.map { u in
            let folder = u.isFolder
            if let n = old[u.lastPathComponent], n.isFolder == folder { return n }
            let n = Node(
                url.appending(path: u.lastPathComponent, directoryHint: .notDirectory), folder: folder, parent: self)
            n.linked =
                linked || folder && (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
            return n
        }.sorted {
            $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

/// Turns its markers white while its row is selected.
private final class TreeCell: NSTableCellView {
    var markers: [(NSView, NSColor)] = []
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            for (v, c) in markers {
                let c = backgroundStyle == .emphasized ? .white : c
                (v as? NSTextField)?.textColor = c
                (v as? NSImageView)?.contentTintColor = c
            }
        }
    }
}

private final class Outline: NSOutlineView {
    var onReturn: () -> Void = {}
    override func keyDown(with e: NSEvent) { if e.keyCode == 36 { onReturn() } else { super.keyDown(with: e) } }
    /// A right click acts on the row under the pointer without opening it.
    override func menu(for e: NSEvent) -> NSMenu? {
        _ = super.menu(for: e)
        return menu
    }
}

/// The file tree and project switcher.
final class SidebarVC: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate,
    NSMenuDelegate
{
    private let outline = Outline(), root: Node
    unowned let owner: ProjectWindow
    private var git: [String: String] = [:], gitFolders: Set<String> = [], known: Set<String>?,
        scanned = Date.distantPast, renaming: Node?, fresh: URL?, following = false
    let project = NSPopUpButton(frame: .zero, pullsDown: true)
    init(_ w: ProjectWindow, root r: URL) {
        owner = w
        root = Node(r, folder: true, parent: nil)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        let col = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .default  // follows System Settings > Appearance > Sidebar icon size
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(single)
        outline.doubleAction = #selector(double)
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        outline.setAccessibilityLabel("Files")
        outline.onReturn = { [weak self] in self?.open(row: self?.outline.selectedRow ?? -1, keep: true) }
        let m = NSMenu()
        m.delegate = self
        outline.menu = m
        let s = NSScrollView()
        s.documentView = outline
        s.hasVerticalScroller = true
        s.drawsBackground = false
        s.automaticallyAdjustsContentInsets = false
        s.translatesAutoresizingMaskIntoConstraints = false
        let v = NSView()
        v.addSubview(s)
        project.isBordered = false
        project.font = .systemFont(ofSize: 13, weight: .semibold)
        project.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let pm = NSMenu()
        pm.delegate = self
        project.menu = pm
        pm.addItem(withTitle: root.name, action: nil, keyEquivalent: "")
        project.setAccessibilityLabel("Project")
        project.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(project)
        NSLayoutConstraint.activate([
            project.centerYAnchor.constraint(equalTo: v.topAnchor, constant: Metrics.topRowHeight / 2),
            project.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: Metrics.trafficLightWidth),
            project.trailingAnchor.constraint(
                lessThanOrEqualTo: v.trailingAnchor, constant: -Metrics.glassButtonSize - 12),
            s.topAnchor.constraint(equalTo: v.topAnchor, constant: Metrics.topRowHeight),
            s.bottomAnchor.constraint(equalTo: v.bottomAnchor), s.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            s.trailingAnchor.constraint(equalTo: v.trailingAnchor),
        ])
        view = v
        outline.reloadData()
    }
    private func path(_ n: Node) -> String { n.url.path(relativeTo: root.url) }

    // MARK: Following the disk
    func foldersChanged(_ paths: Set<String>) {
        func visit(_ n: Node) {
            guard n.loaded != nil else { return }
            if paths.contains(n.url.path), renaming == nil {
                n.reload()
                let s = selected
                outline.reloadItem(n === root ? nil : n, reloadChildren: true)
                if let s { select(s) }
            }
            n.loaded?.filter(\.isFolder).forEach(visit)
        }
        visit(root)
    }
    func update(git s: Git.Status?) {
        // Git reports /private/tmp for what macOS calls /tmp.
        let top = s.map { URL(filePath: $0.root).resolvingSymlinksInPath().path } ?? ""
        let base = root.url.path == top ? "" : String(root.url.path.dropFirst(top.count + 1)) + "/"
        git = Dictionary(
            uniqueKeysWithValues: (s?.files ?? [:]).compactMap { k, v in
                k.hasPrefix(base) ? (String(k.dropFirst(base.count)), v) : nil
            })
        gitFolders = Self.folders(of: git.keys)
        refreshRows()
    }
    private var errors: Set<String> = []
    func update(errors e: Set<String>) {
        if e != errors {
            errors = e
            refreshRows()
        }
    }
    /// Everything git does not ignore; the rest is dimmed.
    func update(notIgnored: Set<String>, at start: Date) {
        known = notIgnored
        scanned = start
        refreshRows()
    }
    private func isIgnored(_ n: Node) -> Bool {
        // What is behind a link looks like the link.
        var n = n
        while let up = n.parent, up.linked { n = up }
        guard let known, n !== root, !known.contains(path(n)) else { return false }
        if let up = n.parent, isIgnored(up) { return true }
        // Something newer than the last scan is not known to be ignored yet.
        return ((try? n.url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate ?? .distantPast)
            < scanned
    }
    static func folders(of paths: some Sequence<String>) -> Set<String> {
        var out: Set<String> = []
        for p in paths {
            var q = p as NSString
            while true {
                q = q.deletingLastPathComponent as NSString
                if q.length == 0 || !out.insert(q as String).inserted { break }
            }
        }
        return out
    }
    private func refreshRows() {
        guard renaming == nil, isViewLoaded else { return }
        outline.enumerateAvailableRowViews { row, i in
            guard let n = self.outline.item(atRow: i) as? Node, let c = row.view(atColumn: 0) as? TreeCell else {
                return
            }
            self.fillCell(c, n)
            c.backgroundStyle = row.interiorBackgroundStyle
        }
    }
    var selected: URL? { (outline.item(atRow: outline.selectedRow) as? Node)?.url }
    func expanded() -> [String] {
        (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? Node }.filter { outline.isItemExpanded($0) }
            .map(path)
    }
    func expand(_ paths: [String]) {
        for p in paths { if let n = node(root.url.appending(path: p)) { outline.expandItem(n) } }
    }
    /// Finds a file's node, opening the folders above it.
    private func node(_ url: URL, expanding: Bool = false) -> Node? {
        let base = root.url.path + "/"
        guard url.path.hasPrefix(base) else { return nil }
        var n = root
        for part in url.path.dropFirst(base.count).split(separator: "/") {
            guard let k = n.kids.first(where: { $0.name == part }) else { return nil }
            if expanding && n !== root { outline.expandItem(n) }
            n = k
        }
        return n
    }
    func select(_ url: URL?) {
        guard renaming == nil else { return }
        guard let url, let n = node(url, expanding: true) else {
            outline.deselectAll(nil)
            return
        }
        let r = outline.row(forItem: n)
        guard r >= 0, r != outline.selectedRow else { return }
        outline.selectRowIndexes([r], byExtendingSelection: false)
        outline.scrollRowToVisible(r)
    }

    // MARK: Opening
    @objc private func single() { open(row: outline.clickedRow, keep: false) }
    @objc private func double() { open(row: outline.clickedRow, keep: true) }
    private func open(row: Int, keep: Bool) {
        guard let n = outline.item(atRow: row) as? Node, renaming == nil else { return }
        if !n.isFolder {
            owner.activePane.open(n.url, keep: keep)
        } else if !keep || NSApp.currentEvent?.type == .keyDown {
            outline.isItemExpanded(n) ? outline.animator().collapseItem(n) : outline.animator().expandItem(n)
        }
    }

    // MARK: Rows
    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem i: Any?) -> Int { ((i as? Node) ?? root).kids.count }
    func outlineView(_ o: NSOutlineView, child c: Int, ofItem i: Any?) -> Any { ((i as? Node) ?? root).kids[c] }
    func outlineView(_ o: NSOutlineView, isItemExpandable i: Any) -> Bool { (i as! Node).isFolder }
    func outlineView(_ o: NSOutlineView, viewFor c: NSTableColumn?, item: Any) -> NSView? {
        let c = TreeCell()
        fillCell(c, item as! Node)
        return c
    }
    func outlineViewItemDidExpand(_ n: Notification) { if !errors.isEmpty { refreshRows() } }
    func outlineViewItemDidCollapse(_ n: Notification) { if !errors.isEmpty { refreshRows() } }
    private func fillCell(_ cell: TreeCell, _ n: Node) {
        cell.subviews.forEach { $0.removeFromSuperview() }
        cell.markers = []
        let icon =
            n.isFolder
            ? symbol("folder.fill", size: 13, color: .controlAccentColor) : NSImageView(image: FileIcon.image(n.name))
        let p = path(n)
        let text = NSTextField(labelWithString: n.name)
        text.lineBreakMode = .byTruncatingMiddle
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        text.delegate = self
        if isIgnored(n) {
            text.textColor = .tertiaryLabelColor
            icon.alphaValue = 0.5
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        var views: [NSView] = [icon, text, spacer]
        if let g = git[p] ?? (gitFolders.contains(p) ? "•" : nil) {
            let c: NSColor =
                ["M": .systemOrange, "A": .systemGreen, "?": .systemGreen, "D": .systemRed][g] ?? .systemOrange
            let m = label(g, size: 11, color: c, weight: .semibold)
            views.append(m)
            cell.markers.append((m, c))
        }
        // A folder shows it only while closed, so the file itself can be found.
        if errors.contains(p) || (n.isFolder && !outline.isItemExpanded(n) && errors.contains { $0.hasPrefix(p + "/") })
        {
            let m = symbol("xmark.circle.fill", size: 10, color: .systemRed)
            m.toolTip = "Has errors"
            views.insert(m, at: 3)
            cell.markers.append((m, .systemRed))
        }
        let s = hstack(views, spacing: 5)
        cell.addSubview(s)
        cell.textField = text
        cell.imageView = icon
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 18), s.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            s.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            s.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
    }

    // MARK: Menus
    func menuNeedsUpdate(_ m: NSMenu) {
        if m === project.menu {
            m.removeAllItems()
            m.addItem(withTitle: root.name, action: nil, keyEquivalent: "")  // a pull-down's first item is its title
            for u in State.shared.recents.prefix(12) {
                let i = m.addItem(withTitle: u.lastPathComponent, action: #selector(openProject(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = u
                i.toolTip = u.path
                i.state = u == root.url ? .on : .off
            }
            m.addItem(.separator())
            m.addItem(withTitle: "Open Folder…", action: #selector(AppDelegate.openFolder(_:)), keyEquivalent: "")
            return
        }
        m.removeAllItems()
        func add(_ t: String, _ a: Selector) { m.addItem(withTitle: t, action: a, keyEquivalent: "").target = self }
        add("New File", #selector(newFile))
        add("New Folder", #selector(newFolder))
        if target.isFolder {
            m.addItem(.separator())
            add(owner.server(for: target.url) == nil ? "Serve in Browser" : "Stop Serving", #selector(serve))
        }
        guard target !== root else { return }
        m.addItem(.separator())
        add("Rename", #selector(rename))
        add("Duplicate", #selector(duplicate))
        add("Copy Path", #selector(copyPath))
        add("Reveal in Finder", #selector(reveal))
        if target.name.hasSuffix(".typ") {
            m.addItem(.separator())
            add("Main Typst File", #selector(typstMain))
            m.items.last!.state = State.shared.typstMain(root.url) == target.url ? .on : .off
        }
        m.addItem(.separator())
        add("Move to Trash", #selector(trash))
    }
    @objc private func openProject(_ i: NSMenuItem) {
        if let u = i.representedObject as? URL { AppDelegate.shared.open(folder: u) }
    }
    private var target: Node {
        (outline.item(atRow: outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow) as? Node).flatMap {
            outline.clickedRow >= 0 || outline.window?.firstResponder === outline ? $0 : nil
        } ?? root
    }
    @objc private func typstMain() {
        owner.setTypstMain(State.shared.typstMain(root.url) == target.url ? nil : target.url)
    }
    @objc private func serve() { owner.toggleServing(target.url) }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { owner.report(error) } }
    private func free(_ u: URL) -> URL {
        let ext = u.pathExtension
        let base = u.deletingPathExtension().lastPathComponent
        var n = 2
        var v = u
        while FileManager.default.fileExists(atPath: v.path) {
            v = u.deletingLastPathComponent().appending(path: "\(base) \(n)" + (ext.isEmpty ? "" : "." + ext))
            n += 1
        }
        return v
    }
    private func create(folder: Bool) {
        let t = target
        let parent = t.isFolder ? t : t.parent ?? root
        let u = free(parent.url.appending(path: "untitled"))
        attempt {
            if folder {
                try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false)
            } else {
                try Data().write(to: u, options: .withoutOverwriting)
            }
            parent.reload()
            outline.reloadItem(parent === root ? nil : parent, reloadChildren: true)
            if parent !== root { outline.expandItem(parent) }
            fresh = u
            if let n = parent.kids.first(where: { $0.url.lastPathComponent == u.lastPathComponent }) { beginRename(n) }
        }
    }
    @objc private func newFile() { create(folder: false) }
    @objc private func newFolder() { create(folder: true) }
    @objc private func rename() { beginRename(target) }
    private func beginRename(_ n: Node) {
        let r = outline.row(forItem: n)
        guard r >= 0, let c = outline.view(atColumn: 0, row: r, makeIfNecessary: true) as? NSTableCellView,
            let f = c.textField
        else { return }
        outline.scrollRowToVisible(r)
        renaming = n
        f.isEditable = true
        f.window?.makeFirstResponder(f)
        let stem = (n.name as NSString).deletingPathExtension
        f.currentEditor()?.selectedRange = .init(
            location: 0, length: n.isFolder ? n.name.utf16.count : stem.utf16.count)
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        guard s == #selector(cancelOperation(_:)), let n = renaming else { return false }
        c.stringValue = n.name
        c.window?.makeFirstResponder(outline)
        return true
    }
    func controlTextDidEndEditing(_ o: Notification) {
        guard let n = renaming, let f = o.object as? NSTextField else { return }
        renaming = nil
        f.isEditable = false
        let name = f.stringValue.trimmingCharacters(in: .whitespaces)
        let made = fresh
        fresh = nil
        let parent = n.parent ?? root
        var to: URL? = n.url
        if name != n.name, !name.isEmpty {
            to = nil
            attempt { to = try place(n, as: name, isNew: made != nil) }
        }
        var changed: Set = [parent.url.path]
        if var u = to?.deletingLastPathComponent() {
            while u.path.hasPrefix(root.url.path), changed.insert(u.path).inserted { u.deleteLastPathComponent() }
        }
        foldersChanged(changed)
        guard let to else { return }
        if made != nil, !to.isFolder {
            owner.activePane.open(to, keep: true)
        } else if to.deletingLastPathComponent().path != parent.url.path {
            select(to)
        }
    }
    /// Slashes in the name lead into folders, which are made where they are missing. With a slash at the end, a new
    /// file becomes a folder, and anything else moves into that folder under its old name. Returns where it is now.
    private func place(_ n: Node, as name: String, isNew: Bool) throws -> URL {
        let wrong = CocoaError(.fileWriteInvalidFileName, userInfo: [NSFilePathErrorKey: name])
        var parts: [String] = []
        var up = n.parent
        while let f = up, f !== root {
            parts.insert(f.name, at: 0)
            up = f.parent
        }
        for p in name.split(separator: "/") where p != "." {
            // Never out of the project.
            if p == ".." { if parts.popLast() == nil { throw wrong } } else { parts.append(String(p)) }
        }
        let isInto = name.hasSuffix("/") && !n.isFolder
        guard let last = isInto ? n.name : parts.popLast() else { throw wrong }
        let fm = FileManager.default
        var folder = root.url
        for p in parts {
            folder.append(path: p, directoryHint: .notDirectory)
            // As it is written on the disk, which may be the same as `Src` for `src`.
            if let real = try? folder.resourceValues(forKeys: [.nameKey]).name, real != p {
                folder = folder.deletingLastPathComponent().appending(path: real, directoryHint: .notDirectory)
            }
        }
        let to = folder.appending(path: last, directoryHint: .notDirectory)
        // Checked first, so that no folders are made for nothing.
        guard !to.path.hasPrefix(n.url.path + "/") else { throw wrong }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if isInto, isNew {
            try fm.removeItem(at: n.url)
            return folder
        }
        if to.path != n.url.path { try move(n.url, to: to) }
        return to
    }
    /// Moves on disk and takes open tabs along. Never overwrites.
    private func move(_ from: URL, to: URL) throws {
        guard !to.lastPathComponent.contains("/") else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.moveItem(at: from, to: to)
        owner.moved(from, to: to)
    }
    @objc private func duplicate() {
        let n = target
        attempt {
            try FileManager.default.copyItem(
                at: n.url,
                to: free(
                    n.url.deletingLastPathComponent().appending(
                        path: (n.url.deletingPathExtension().lastPathComponent) + " copy"
                            + (n.url.pathExtension.isEmpty ? "" : "." + n.url.pathExtension))))
            foldersChanged([n.url.deletingLastPathComponent().path])
        }
    }
    @objc private func copyPath() {
        NSPasteboard.general.put(target.url.path)
    }
    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([target.url]) }
    @objc private func trash() {
        let n = target
        attempt {
            try FileManager.default.trashItem(at: n.url, resultingItemURL: nil)
            foldersChanged([n.url.deletingLastPathComponent().path])
        }
    }

    // MARK: Dragging
    func outlineView(_ o: NSOutlineView, pasteboardWriterForItem i: Any) -> (any NSPasteboardWriting)? {
        (i as! Node).url as NSURL
    }
    func outlineView(_ o: NSOutlineView, validateDrop s: NSDraggingInfo, proposedItem i: Any?, proposedChildIndex: Int)
        -> NSDragOperation
    {
        var n = (i as? Node) ?? root
        if !n.isFolder { n = n.parent ?? root }
        o.setDropItem(n === root ? nil : n, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return s.draggingSource as? NSOutlineView === outline ? .move : .copy
    }
    func outlineView(_ o: NSOutlineView, acceptDrop s: NSDraggingInfo, item i: Any?, childIndex: Int) -> Bool {
        let n = (i as? Node) ?? root
        let urls =
            s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL] ?? []
        let inside = s.draggingSource as? NSOutlineView === outline
        for u in urls {
            let to = n.url.appending(path: u.lastPathComponent)
            if u.deletingLastPathComponent().path == n.url.path || n.url.path.hasPrefix(u.path + "/")
                || n.url.path == u.path
            {
                continue
            }
            attempt { if inside { try move(u, to: to) } else { try FileManager.default.copyItem(at: u, to: to) } }
        }
        foldersChanged(Set(urls.map { $0.deletingLastPathComponent().path } + [n.url.path]))
        return !urls.isEmpty
    }
}
