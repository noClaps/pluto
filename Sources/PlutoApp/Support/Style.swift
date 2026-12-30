import AppKit
import SwaTexRender

/// Every size worth arguing about lives here.
enum Metrics {
    static let tabBarHeight: CGFloat = 36, tabHeight: CGFloat = 24
    /// Top row and its controls, measured from a standard macOS 27 unified toolbar.
    static let topRowHeight: CGFloat = 52, topIconSize: CGFloat = 17, glassButtonSize: CGFloat = 36
    static let sidebarSlide: TimeInterval = 0.3
    static let tabMinWidth: CGFloat = 110
    static let breadcrumbHeight: CGFloat = 24, statusBarHeight: CGFloat = 26, statusItemPadding: CGFloat = 5
    static let trafficLightWidth: CGFloat = 92, sidebarWidth: CGFloat = 240
    static let lineHeight: CGFloat = 19 / 13  // of the font size
    static let gutterWidth: CGFloat = 58, textTop: CGFloat = 6
    /// Between live Markdown and the right edge, where the scroll bar is.
    static let liveMargin: CGFloat = 24
    static let uiSize: CGFloat = 11.5
    /// Height of the panel, and its history in bytes: at least 10,000 lines of 200 columns.
    static let terminalHeight: CGFloat = 230, terminalHistory = 40_000_000
}

func dyn(_ light: Int, _ dark: Int) -> NSColor {
    func c(_ h: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255,
            alpha: 1)
    }
    return NSColor(name: nil) { $0.isDark ? c(dark) : c(light) }
}

/// Xcode's default light and dark themes.
enum Theme {
    static let background = dyn(0xFFFFFF, 0x1F1F24)
    static let currentLine = dyn(0xE8F2FF, 0x23252B)
    static let plain = dyn(0x000000, 0xDFDFE0)
    /// Markdown's own characters.
    static let symbol = dyn(0x8C8C92, 0x75757D)
    static let keyword = dyn(0x9B2393, 0xFC5FA3)
    static let string = dyn(0xC41A16, 0xFC6A5D)
    static let comment = dyn(0x5D6C79, 0x6C7986)
    static let number = dyn(0x1C00CF, 0xD0BF69)
    static let type = dyn(0x0B4F79, 0x5DD8FF)
    static let function = dyn(0x326D74, 0x67B7A4)
    static let attribute = dyn(0x815F03, 0xBF8555)
    static let preprocessor = dyn(0x643820, 0xFD8F3F)
    static let link = dyn(0x0E0EFF, 0x8AB4FF)
    /// Behind lines that were added or deleted, and behind the words in them that are different.
    static let added = NSColor.systemGreen.withAlphaComponent(0.14), deleted = NSColor.systemRed.withAlphaComponent(0.14)
    static let addedWord = NSColor.systemGreen.withAlphaComponent(0.28)
    static let deletedWord = NSColor.systemRed.withAlphaComponent(0.28)
    static let guide = dyn(0xE6E6EA, 0x33343B)
    static let match = dyn(0xFFE58A, 0x6B5A17)
    static let occurrence = dyn(0xDDE3EA, 0x3A3D45)
    /// Quoted text, and the background of code in live Markdown.
    static let quote = dyn(0x6E6E76, 0x98989F), quoteBar = dyn(0xD9D9DF, 0x3A3B43), soft = dyn(0xF5F5F7, 0x292A30)
    static let note = dyn(0x0969DA, 0x4493F8), tip = dyn(0x1A7F37, 0x3FB950), important = dyn(0x8250DF, 0xAB7DF8)
    static let warning = dyn(0x9A6700, 0xD29922), caution = dyn(0xD1242F, 0xF85149)

    /// The terminal's sixteen: black, red, green, yellow, blue, magenta, cyan and white, then their brighter forms.
    static let terminal = [
        dyn(0x1F1F24, 0x43454F), dyn(0xC41A16, 0xFC6A5D), dyn(0x1F7A3A, 0x7BC77E), dyn(0x8A6500, 0xD0BF69),
        dyn(0x0E4FD6, 0x6FA8FF), dyn(0x9B2393, 0xFC5FA3), dyn(0x1A7485, 0x67B7A4), dyn(0x8E8E96, 0xDFDFE0),
        dyn(0x5D6C79, 0x7F8C99), dyn(0xE0383E, 0xFF8A80), dyn(0x2E9A50, 0x9ADB9C), dyn(0xB08300, 0xEBDB8C),
        dyn(0x3A78F2, 0x9CC4FF), dyn(0xB84BB0, 0xFF8FC0), dyn(0x2596A8, 0x8FD6C6), dyn(0xB4B4BC, 0xFFFFFF),
    ]

    /// Colours by capture name. The longest matching prefix wins, so `string.special.url` can differ from `string`.
    private static let captures: [String: NSColor] = [
        "keyword": keyword, "keyword.directive": preprocessor, "keyword.import": keyword, "boolean": keyword,
        "constant.builtin": keyword, "variable.builtin": keyword, "type.qualifier": keyword,
        "string": string, "character": number, "string.escape": number, "string.special.url": link,
        "string.regexp": string, "string.special.symbol": string,
        "comment": comment, "number": number, "type": type, "module": type, "constructor": type, "function": function,
        "constant": function, "function.macro": preprocessor, "constant.macro": preprocessor, "attribute": attribute,
        "property": function, "label": attribute,
        "tag": keyword, "tag.attribute": attribute, "tag.delimiter": plain,
        "markup.heading": keyword, "markup.raw": string, "markup.link": link, "markup.link.label": link,
        "markup.math": number, "markup.quote": comment, "markup.list": preprocessor,
        "diff.plus": tip, "diff.minus": caution, "diff.delta": warning,
        "variable": plain, "variable.parameter": plain, "variable.member": function, "operator": plain,
        "punctuation": plain,
    ]
    /// What servers know better than the parser. Keywords, strings and comments stay the parser's.
    static let semantic: [String: NSColor] = [
        "namespace": type, "type": type, "class": type, "enum": type, "interface": type, "struct": type,
        "typeParameter": type, "typeAlias": type, "trait": type, "union": type, "builtinType": keyword,
        "function": function, "method": function, "member": function, "macro": preprocessor, "decorator": attribute,
        "attribute": attribute, "property": function, "enumMember": function, "constant": function,
        "constParameter": function, "static": function,
        "variable": plain, "parameter": plain, "lifetime": attribute,
    ]
    private static var cache: [String: NSColor?] = [:]
    private static let lock = NSLock()
    static func colour(for capture: String) -> NSColor? {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[capture] { return hit }
        var name = Substring(capture)
        var found: NSColor?
        while found == nil {
            found = captures[String(name)]
            guard let dot = name.lastIndex(of: ".") else { break }
            name = name[..<dot]
        }
        cache[capture] = found
        return found
    }
}

extension NSAppearance { var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua } }

/// Fills with a dynamic colour, so it follows light/dark changes.
class FillView: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    var topLine = false, bottomLine = false
    init(_ c: NSColor) {
        fill = c
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        fill.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        if topLine { NSRect(x: 0, y: isFlipped ? 0 : bounds.maxY - 1, width: bounds.width, height: 1).fill() }
        if bottomLine { NSRect(x: 0, y: isFlipped ? bounds.maxY - 1 : 0, width: bounds.width, height: 1).fill() }
    }
}

func label(
    _ s: String, size: CGFloat = Metrics.uiSize, color: NSColor = .secondaryLabelColor, weight: NSFont.Weight = .regular
) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    return l
}
func image(_ name: String, _ description: String? = nil) -> NSImage {
    NSImage(systemSymbolName: name, accessibilityDescription: description ?? name) ?? NSImage()
}
func symbol(_ name: String, size: CGFloat = 11, color: NSColor = .secondaryLabelColor) -> NSImageView {
    let v = NSImageView(image: image(name))
    v.symbolConfiguration = .init(pointSize: size, weight: .regular)
    v.contentTintColor = color
    return v
}
func flatButton(_ title: String, _ sym: String?, tip: String? = nil, target: AnyObject? = nil, action: Selector? = nil)
    -> NSButton
{
    let b = NSButton(title: title, target: target, action: action)
    b.bezelStyle = .accessoryBarAction
    b.isBordered = true
    b.showsBorderOnlyWhileMouseInside = true
    b.controlSize = .small
    b.font = .systemFont(ofSize: Metrics.uiSize)
    b.contentTintColor = .secondaryLabelColor
    b.toolTip = tip
    b.refusesFirstResponder = true
    if let sym {
        b.image = image(sym, tip ?? title)
        b.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
    }
    return b
}
/// The Liquid Glass button used beside the window controls.
func glassButton(_ sym: String, _ name: String, target: AnyObject? = nil, action: Selector) -> NSButton {
    let b = NSButton(image: image(sym, name), target: target, action: action)
    b.bezelStyle = .glass
    b.borderShape = .circle
    b.contentTintColor = .labelColor
    b.symbolConfiguration = .init(pointSize: Metrics.topIconSize, weight: .regular)
    b.toolTip = name
    b.refusesFirstResponder = true
    b.translatesAutoresizingMaskIntoConstraints = false
    b.widthAnchor.constraint(equalToConstant: Metrics.glassButtonSize).isActive = true
    b.heightAnchor.constraint(equalToConstant: Metrics.glassButtonSize).isActive = true
    return b
}
/// Rows under each other, from the left.
func vstack(_ v: [NSView], spacing: CGFloat) -> NSStackView {
    let s = NSStackView(views: v)
    s.orientation = .vertical
    s.alignment = .leading
    s.spacing = spacing
    return s
}
func hstack(_ v: [NSView], spacing: CGFloat = 6) -> NSStackView {
    let s = NSStackView(views: v)
    s.orientation = .horizontal
    s.spacing = spacing
    s.alignment = .centerY
    s.translatesAutoresizingMaskIntoConstraints = false
    return s
}
extension NSView {
    /// As wide as asked where there is room.
    func preferWidth(_ w: CGFloat) {
        let c = widthAnchor.constraint(equalToConstant: w)
        c.priority = .init(480)
        c.isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: min(w, 120)).isActive = true
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
    }
    /// A bar's rows. In a pane too narrow for them, the end is cut off instead of widening the pane.
    func fillRow(_ v: NSView, bottom: CGFloat, right: CGFloat) {
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        clipsToBounds = true
        let end = v.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -right)
        end.priority = .init(700)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            v.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -bottom),
            v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), end,
        ])
    }
    /// Adds views that are as wide as this one. Their heights and what they are under is up to the caller.
    func addWide(_ views: [NSView]) {
        for v in views {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor),
                v.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
    }
    /// Asks for `mouseEntered` and `mouseExited`, and whatever else.
    func trackHover(_ more: NSTrackingArea.Options = []) {
        trackingAreas.forEach(removeTrackingArea)
        let all = more.union([.mouseEnteredAndExited, .activeInKeyWindow])
        addTrackingArea(.init(rect: bounds, options: all, owner: self))
    }
    func fill(_ v: NSView, insets i: NSEdgeInsets = .init()) {
        // Its size is known already, so what depends on it isn't laid out for another one first.
        let r = NSRect(
            x: i.left, y: isFlipped ? i.top : i.bottom, width: bounds.width - i.left - i.right,
            height: bounds.height - i.top - i.bottom)
        if r.width > 0, r.height > 0, v.frame != r {
            v.frame = r
            if v is EditorView { v.layoutSubtreeIfNeeded() }
        }
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: topAnchor, constant: i.top),
            v.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -i.bottom),
            v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: i.left),
            v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -i.right),
        ])
    }
}

/// Official logos where there is one, SF Symbols otherwise.
enum FileIcon {
    /// The logos in `languages.json`. The first that names a file or its extension counts.
    private static func logo(_ name: String, _ ext: String) -> FileLogo? {
        let all = Language.list.logos
        return all.first { $0.filenames.contains(name) } ?? all.first { Language.named($0.filenames, name) }
            ?? (ext.isEmpty ? nil : all.first { $0.extensions.contains(ext) })
    }
    private static func colour(_ c: FileLogo.Colour) -> NSColor {
        switch c {
        case .text: .labelColor
        case .rgb(let n): dyn(n, n)
        }
    }
    private static let symbols: [String: String] = [
        "png": "photo", "jpg": "photo", "jpeg": "photo", "gif": "photo", "svg": "photo", "icns": "photo",
        "webp": "photo", "heic": "photo", "pdf": "doc.richtext", "zip": "doc.zipper", "gz": "doc.zipper",
        "lock": "lock", "txt": "doc.text",
    ]
    private static var cache: [String: NSImage] = [:]
    static func image(_ name: String, side: CGFloat = 16) -> NSImage {
        let ext = (name as NSString).pathExtension.lowercased()
        let logo = logo(name, ext)
        if let logo, logo.symbol == nil {
            let key = "\(logo.name)\(side)"
            if let hit = cache[key] { return hit }
            if let svg = NSImage(contentsOf: Resources.icons.appending(path: "\(logo.name).svg")), svg.size.width > 0,
                svg.size.height > 0
            {
                let drawn = NSImage(size: .init(width: side, height: side), flipped: false) { r in
                    let room = r.insetBy(dx: 0.5, dy: 0.5)
                    let scale = min(room.width / svg.size.width, room.height / svg.size.height)
                    let size = NSSize(width: svg.size.width * scale, height: svg.size.height * scale)
                    svg.draw(
                        in: .init(
                            x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width,
                            height: size.height))
                    if let c = NSAppearance.currentDrawing().isDark ? logo.dark : logo.light {
                        colour(c).set()
                        r.fill(using: .sourceAtop)
                    }
                    return true
                }
                cache[key] = drawn
                return drawn
            }
        }
        let symbol = logo?.symbol ?? symbols[ext] ?? "doc"
        let key = "symbol \(symbol)\(side)"
        if let hit = cache[key] { return hit }
        let i =
            PlutoApp.image(symbol).withSymbolConfiguration(
                .init(pointSize: side - 4, weight: .regular).applying(.init(paletteColors: [.secondaryLabelColor])))
            ?? NSImage()
        cache[key] = i
        return i
    }
}

enum Resources {
    static let root: URL = {
        if let r = Bundle.main.resourceURL, FileManager.default.fileExists(atPath: r.appending(path: "terminal").path) {
            return r
        }
        // Running from source.
        return URL(filePath: #filePath).appending(path: "../../../../Resources").standardizedFileURL
    }()
    /// Downloaded while building.
    static let icons: URL =
        root == Bundle.main.resourceURL
        ? root.appending(path: "icons")
        : root.deletingLastPathComponent().appending(path: "build/icons")
    static func url(_ path: String) -> URL? {
        let u = root.appending(path: path)
        return u.exists ? u : nil
    }
}
