import AppKit

struct TabItem { var name: String; var temporary = false; var dirty = false; var symbol: String? = nil }

enum TabStyle: Int, CaseIterable {
    case native, safari, compact
    static var current = TabStyle.safari
    var title: String { ["Native Tabs", "Safari-style Tabs", "Compact Tabs"][rawValue] }
}

func tabIcon(_ i: TabItem) -> NSImage {
    if let s = i.symbol { return NSImage(systemSymbolName: s, accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 10, weight: .regular))! }
    return fileIcon(i.name, side: 14)
}

/// One drawn tab, used by the two non-native styles.
final class DrawnTab: NSView {
    let item: TabItem, selected: Bool, safari: Bool, height: CGFloat, select: () -> Void, close: () -> Void
    var hover = false { didSet { refresh() } }
    var keep: () -> Void = {}
    let x = NSButton(), dot = symbol("circle.fill", size: 7)
    override var mouseDownCanMoveWindow: Bool { false }
    init(_ i: TabItem, selected s: Bool, safari f: Bool, height h: CGFloat, select: @escaping () -> Void, close: @escaping () -> Void) {
        item = i; selected = s; safari = f; height = h; self.select = select; self.close = close
        super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false
        let t = label(i.name, size: h > 30 ? 13 : Metrics.uiSize, color: s ? .labelColor : .secondaryLabelColor)
        if i.temporary { t.font = NSFontManager.shared.convert(t.font!, toHaveTrait: .italicFontMask) }
        t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        x.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")
        x.symbolConfiguration = .init(pointSize: 8, weight: .semibold); x.isBordered = false
        x.contentTintColor = .secondaryLabelColor; x.target = self; x.action = #selector(doClose)
        let end = NSView()
        for v in [x, dot] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false; end.addSubview(v)
            NSLayoutConstraint.activate([v.centerXAnchor.constraint(equalTo: end.centerXAnchor), v.centerYAnchor.constraint(equalTo: end.centerYAnchor)])
        }
        end.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([end.widthAnchor.constraint(equalToConstant: 14), end.heightAnchor.constraint(equalToConstant: 14), heightAnchor.constraint(equalToConstant: height)])
        let icon = NSImageView(image: tabIcon(i)); icon.contentTintColor = .secondaryLabelColor
        if f { // close on the left, title centred, equal widths
            let mid = hstack([icon, t], spacing: 5); addSubview(mid); addSubview(end)
            NSLayoutConstraint.activate([
                end.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7), end.centerYAnchor.constraint(equalTo: centerYAnchor),
                mid.centerXAnchor.constraint(equalTo: centerXAnchor), mid.centerYAnchor.constraint(equalTo: centerYAnchor),
                mid.leadingAnchor.constraint(greaterThanOrEqualTo: end.trailingAnchor, constant: 3),
            ])
        } else {
            let st = hstack([icon, t, end], spacing: 5); addSubview(st)
            NSLayoutConstraint.activate([
                st.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), st.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
                st.centerYAnchor.constraint(equalTo: centerYAnchor), widthAnchor.constraint(lessThanOrEqualToConstant: Metrics.tabMaxWidth),
            ])
        }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    func refresh() {
        x.isHidden = !(hover || (selected && !item.dirty && !safari)); dot.isHidden = !item.dirty || hover; needsDisplay = true
    }
    @objc func doClose() { close() }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(.init(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseExited(with e: NSEvent) { hover = false }
    override func mouseDown(with e: NSEvent) { e.clickCount == 2 ? keep() : select() }
    override func otherMouseDown(with e: NSEvent) { close() }
    override func draw(_ r: NSRect) {
        guard selected || hover else { return }
        let radius = safari ? bounds.height / 2 : Metrics.tabCornerRadius
        (selected ? (safari ? dyn(0xFFFFFF, 0x4A4A50) : NSColor.quaternaryLabelColor) : NSColor.quinaryLabel).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

final class Capsule: NSView {
    override func draw(_ r: NSRect) { dyn(0xE4E4E7, 0x2E2E33).setFill(); NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill() }
}

/// Tab bar shared by panes and the terminal panel.
final class TabStrip: FillView {
    var tabs: [TabItem]; var active: Int
    let trailing: NSStackView, newName: String, newSymbol: String?
    var changed: () -> Void = {}, focus: () -> Void = {}
    lazy var history = glassHistory()
    let hasHistory: Bool
    /// Where the row's contents begin. Animated when the sidebar opens or closes.
    lazy var startInset = start.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6)
    private let start = NSLayoutGuide()
    lazy var rowHeight = heightAnchor.constraint(equalToConstant: hasHistory ? Metrics.topRowHeight : Metrics.tabBarHeight)
    private var body: NSView?
    init(_ t: [TabItem], active a: Int = 0, newName n: String, newSymbol s: String? = nil, history: Bool = false, buttons: [NSView] = []) {
        tabs = t; active = a; newName = n; newSymbol = s; hasHistory = history; trailing = hstack([], spacing: 0)
        super.init(Theme.background)
        addSubview(trailing)
        addLayoutGuide(start); startInset.isActive = true; start.widthAnchor.constraint(equalToConstant: 0).isActive = true
        if history {
            addSubview(self.history)
            NSLayoutConstraint.activate([self.history.leadingAnchor.constraint(equalTo: start.leadingAnchor), self.history.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }
        ([history ? glassButton("plus", "New Tab", target: self, action: #selector(add)) : flatButton("", "plus", target: self, action: #selector(add))] + buttons).forEach(trailing.addArrangedSubview)
        NSLayoutConstraint.activate([
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6), trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            rowHeight,
        ])
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func add() { tabs.append(.init(name: newName, symbol: newSymbol)); active = tabs.count - 1; focus(); reload() }
    func select(_ i: Int) { guard tabs.indices.contains(i) else { return }; active = i; focus(); reload() }
    /// Like Safari: 1 to 8 pick that tab, 9 picks the last.
    func shortcut(_ n: Int) { select(n == 9 ? tabs.count - 1 : n - 1) }
    func keep(_ i: Int) { guard tabs.indices.contains(i) else { return }; tabs[i].temporary = false; select(i) }
    func close(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        tabs.remove(at: i); active = max(0, min(active > i ? active - 1 : active, tabs.count - 1)); reload()
    }
    @objc func picked(_ s: NSSegmentedControl) { select(s.selectedSegment) }
    func reload() {
        body?.removeFromSuperview(); body = nil
        let start = hasHistory ? history.trailingAnchor : start.leadingAnchor
        defer { changed() }
        guard !tabs.isEmpty else { return }
        let v: NSView, fills: Bool
        switch TabStyle.current {
        case .native:
            let s = NSSegmentedControl(); s.role = .tabs; s.segmentCount = tabs.count; s.trackingMode = .selectOne
            for (i, t) in tabs.enumerated() {
                s.setLabel(t.name + (t.dirty ? " •" : ""), forSegment: i); s.setImage(tabIcon(t), forSegment: i)
            }
            s.segmentDistribution = .fillEqually; s.selectedSegment = active; s.target = self; s.action = #selector(picked)
            s.setContentHuggingPriority(.init(1), for: .horizontal); s.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            v = s; fills = true
        case .safari:
            let c = Capsule(), st = hstack(drawn(true), spacing: 0); st.distribution = .fillEqually; c.addSubview(st)
            NSLayoutConstraint.activate([st.leadingAnchor.constraint(equalTo: c.leadingAnchor), st.trailingAnchor.constraint(equalTo: c.trailingAnchor), st.topAnchor.constraint(equalTo: c.topAnchor), st.bottomAnchor.constraint(equalTo: c.bottomAnchor)])
            v = c; fills = true
        case .compact:
            v = hstack(drawn(false), spacing: 2); fills = false
        }
        v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v); body = v
        let end = fills ? v.trailingAnchor.constraint(equalTo: trailing.leadingAnchor, constant: -4) : v.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -4)
        end.priority = .defaultHigh
        NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: start, constant: hasHistory ? 6 : 0), v.centerYAnchor.constraint(equalTo: centerYAnchor), end])
    }
    private func drawn(_ safari: Bool) -> [NSView] {
        tabs.enumerated().map { i, t in
            let d = DrawnTab(t, selected: i == active, safari: safari, height: hasHistory ? Metrics.topTabHeight : Metrics.tabHeight, select: { [weak self] in self?.select(i) }, close: { [weak self] in self?.close(i) })
            d.keep = { [weak self] in self?.keep(i) }
            return d
        }
    }
}

/// Tight, borderless status bar button.
final class StatusItem: NSView {
    var hover = false { didSet { needsDisplay = true } }
    let action: () -> Void
    init(_ views: [NSView], action: @escaping () -> Void = {}) {
        self.action = action; super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false
        let s = hstack(views, spacing: 3); addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.statusItemPadding), s.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.statusItemPadding),
            s.centerYAnchor.constraint(equalTo: centerYAnchor), heightAnchor.constraint(equalToConstant: 20),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(.init(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseExited(with e: NSEvent) { hover = false }
    override func mouseDown(with e: NSEvent) { action() }
    override func draw(_ r: NSRect) { if hover { NSColor.quinaryLabel.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill() } }
}
