import AppKit

/// Every size worth arguing about lives here.
enum Metrics {
    static let tabBarHeight: CGFloat = 36
    static let tabHeight: CGFloat = 24
    /// Top row and its controls, measured from a standard macOS 27 unified toolbar.
    static let topRowHeight: CGFloat = 52
    static let topTabHeight: CGFloat = 36
    static let sidebarSlide: TimeInterval = 0.3
    static let topIconSize: CGFloat = 17
    static let tabMaxWidth: CGFloat = 200
    static let tabCornerRadius: CGFloat = 7
    static let breadcrumbHeight: CGFloat = 24
    static let statusBarHeight: CGFloat = 26
    static let statusItemPadding: CGFloat = 5
    static let trafficLightWidth: CGFloat = 92
    static let sidebarWidth: CGFloat = 240
    static let terminalHeight: CGFloat = 190
    static let codeSize: CGFloat = 13
    static let lineHeight: CGFloat = 19
    static let gutterWidth: CGFloat = 58
    static let glassButtonSize: CGFloat = 36
    static let selectionRadius: CGFloat = 4
    static let caretWidth: CGFloat = 2
    /// Time constant of a single move: the cursor covers 95% of the distance in three of these.
    static let caretGlide: TimeInterval = 0.015
    static let caretBlinkDelay: TimeInterval = 0.5
    static let uiSize: CGFloat = 11.5
}

func dyn(_ light: Int, _ dark: Int) -> NSColor {
    func c(_ h: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1)
    }
    return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light) }
}

/// Approximation of Xcode's default light and dark themes.
enum Theme {
    static let background = dyn(0xFFFFFF, 0x1F1F24)
    static let currentLine = dyn(0xE8F2FF, 0x23252B)
    static let plain = dyn(0x000000, 0xDFDFE0)
    static let keyword = dyn(0x9B2393, 0xFC5FA3)
    static let string = dyn(0xC41A16, 0xFC6A5D)
    static let comment = dyn(0x5D6C79, 0x6C7986)
    static let number = dyn(0x1C00CF, 0xD0BF69)
    static let type = dyn(0x0B4F79, 0x5DD8FF)
    static let function = dyn(0x326D74, 0x67B7A4)
}

/// Fills with a dynamic colour, so it follows light/dark changes.
class FillView: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    var topLine = false
    init(_ c: NSColor) { fill = c; super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        fill.setFill(); bounds.fill()
        if topLine { NSColor.separatorColor.setFill(); NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill() }
    }
}

func label(_ s: String, size: CGFloat = Metrics.uiSize, color: NSColor = .secondaryLabelColor, weight: NSFont.Weight = .regular) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = .systemFont(ofSize: size, weight: weight); l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    return l
}

func symbol(_ name: String, size: CGFloat = 11, color: NSColor = .secondaryLabelColor) -> NSImageView {
    let v = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: name) ?? NSImage())
    v.symbolConfiguration = .init(pointSize: size, weight: .regular); v.contentTintColor = color
    return v
}

func flatButton(_ title: String, _ sym: String?, target: AnyObject? = nil, action: Selector? = nil) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    b.bezelStyle = .accessoryBarAction; b.isBordered = true; b.showsBorderOnlyWhileMouseInside = true
    b.controlSize = .small; b.font = .systemFont(ofSize: Metrics.uiSize)
    b.contentTintColor = .secondaryLabelColor
    if let sym {
        b.image = NSImage(systemSymbolName: sym, accessibilityDescription: title.isEmpty ? sym : title)
        b.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
    }
    return b
}

/// The Liquid Glass button used beside the window controls.
func glassButton(_ sym: String, _ name: String, target: AnyObject? = nil, action: Selector) -> NSButton {
    let b = NSButton(image: NSImage(systemSymbolName: sym, accessibilityDescription: name)!, target: target, action: action)
    b.bezelStyle = .glass; b.borderShape = .circle; b.contentTintColor = .labelColor; b.symbolConfiguration = .init(pointSize: Metrics.topIconSize, weight: .regular)
    b.translatesAutoresizingMaskIntoConstraints = false
    b.widthAnchor.constraint(equalToConstant: Metrics.glassButtonSize).isActive = true
    b.heightAnchor.constraint(equalToConstant: Metrics.glassButtonSize).isActive = true
    return b
}

/// Back and forward, joined in one glass capsule as in Safari.
func glassHistory() -> NSView {
    let buttons = [("chevron.left", "Back"), ("chevron.right", "Forward")].map { n, l in
        let b = NSButton(image: NSImage(systemSymbolName: n, accessibilityDescription: l)!, target: nil, action: nil)
        b.isBordered = false; b.symbolConfiguration = .init(pointSize: Metrics.topIconSize, weight: .medium); b.contentTintColor = .labelColor
        b.widthAnchor.constraint(equalToConstant: 42).isActive = true; b.heightAnchor.constraint(equalToConstant: Metrics.glassButtonSize).isActive = true
        return b
    }
    buttons[1].isEnabled = false
    let line = NSBox(); line.boxType = .separator; line.heightAnchor.constraint(equalToConstant: 20).isActive = true; line.widthAnchor.constraint(equalToConstant: 1).isActive = true
    let g = NSGlassEffectView(); g.cornerRadius = Metrics.glassButtonSize / 2; g.translatesAutoresizingMaskIntoConstraints = false
    g.contentView = hstack([buttons[0], line, buttons[1]], spacing: 0)
    return g
}

func hstack(_ v: [NSView], spacing: CGFloat = 6) -> NSStackView {
    let s = NSStackView(views: v); s.orientation = .horizontal; s.spacing = spacing; s.alignment = .centerY
    s.translatesAutoresizingMaskIntoConstraints = false
    return s
}

/// Placeholder file icons: real logos wait until an icon set is chosen.
func fileIcon(_ name: String, side: CGFloat = 16) -> NSImage {
    let ext = (name as NSString).pathExtension
    let (t, c): (String, Int) = switch ext {
        case "rs": ("R", 0xCE5A2B)
        case "nc": ("N", 0x6B5BD2)
        case "md": ("M", 0x4A7FB5)
        case "toml", "lock": ("T", 0x8A6D5B)
        case "json": ("J", 0xB8952A)
        case "js": ("JS", 0xC9A800)
        default: ("·", 0x8E8E93)
    }
    return NSImage(size: .init(width: side, height: side), flipped: false) { r in
        dyn(c, c).setFill()
        NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 3.5, yRadius: 3.5).fill()
        let a = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: t.count > 1 ? 8 : 10, weight: .bold), .foregroundColor: NSColor.white])
        let s = a.size(); a.draw(at: .init(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
        return true
    }
}
