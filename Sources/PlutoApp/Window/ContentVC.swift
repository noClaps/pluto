import AppKit

/// The panes over the terminal. While only one of them shows, there is no line between them.
final class PanelSplit: NSSplitView {
    override var dividerThickness: CGFloat { arrangedSubviews.contains(where: \.isHidden) ? 0 : super.dividerThickness }
}

final class SplitVC: NSSplitViewController {
    var resized: () -> Void = {}
    override func splitViewDidResizeSubviews(_ n: Notification) {
        super.splitViewDidResizeSubviews(n)
        resized()
    }
}

/// Panes above the status bar.
final class ContentVC: NSViewController {
    let outer = PanelSplit(), panes = NSSplitView(), left = hstack([], spacing: 0), right = hstack([], spacing: 0)
    override func loadView() {
        view = FillView(Theme.background)
        view.translatesAutoresizingMaskIntoConstraints = true
        panes.isVertical = true
        panes.dividerStyle = .thin
        outer.isVertical = false
        outer.dividerStyle = .thin
        outer.addArrangedSubview(panes)
        outer.setHoldingPriority(.init(249), forSubviewAt: 0)
        let status = FillView(Theme.background)
        status.topLine = true
        for v in [outer, status] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        status.addSubview(left)
        status.addSubview(right)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: view.topAnchor),
            outer.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            outer.trailingAnchor.constraint(equalTo: g.trailingAnchor),
            outer.bottomAnchor.constraint(equalTo: status.topAnchor),
            status.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: g.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            status.heightAnchor.constraint(equalToConstant: Metrics.statusBarHeight),
            left.leadingAnchor.constraint(equalTo: status.leadingAnchor, constant: 5),
            left.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: status.trailingAnchor, constant: -5),
            right.centerYAnchor.constraint(equalTo: status.centerYAnchor),
        ])
    }
}

/// Holds the one sidebar button, which rides the sidebar's edge and rests beside the window buttons.
final class RootVC: NSViewController {
    let split: SplitVC, content: ContentVC, hasSidebar: Bool
    var clearance: (CGFloat) -> Void = { _ in }, hidden = false
    lazy var button = glassButton("sidebar.left", "Toggle Sidebar", target: self, action: #selector(toggle))
    lazy var x = button.leadingAnchor.constraint(equalTo: view.leadingAnchor)
    init(_ s: SplitVC, _ c: ContentVC, sidebar: Bool) {
        split = s
        content = c
        hasSidebar = sidebar
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        view = NSView()
        addChild(split)
        view.fill(split.view)
        if hasSidebar {
            button.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(button)
            NSLayoutConstraint.activate([
                x, button.centerYAnchor.constraint(equalTo: view.topAnchor, constant: Metrics.topRowHeight / 2),
            ])
        }
        split.resized = { [weak self] in self?.follow() }
    }
    override func viewDidLayout() {
        super.viewDidLayout()
        follow()
    }
    func follow() {
        let edge = content.view.convert(NSPoint.zero, to: view).x
        guard hasSidebar else {
            clearance(Metrics.trafficLightWidth)
            return
        }
        x.constant = max(Metrics.trafficLightWidth, edge - Metrics.glassButtonSize - 8)
        clearance(x.constant + Metrics.glassButtonSize + 6 - edge)
    }
    @objc func toggle() {
        guard hasSidebar else { return }
        hidden.toggle()
        NSAnimationContext.runAnimationGroup { c in
            c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Metrics.sidebarSlide
            c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            // macOS puts off animations in windows that cannot be seen.
            let item = split.splitViewItems[0]
            if view.window?.occlusionState.contains(.visible) == true {
                item.animator().isCollapsed = hidden
            } else {
                item.isCollapsed = hidden
            }
        }
        State.shared.changed()
    }
}
