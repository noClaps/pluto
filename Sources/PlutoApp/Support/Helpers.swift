import AppKit
import CodeEditTextView
import TreeSitter

extension Character {
    /// Whether it can indent a line.
    var isBlank: Bool { self == " " || self == "\t" }
}
extension String {
    /// Whether this path leads into a folder, at any depth.
    func isBelow(_ folder: String) -> Bool { hasPrefix(folder + "/") }
    var firstLine: String { split(separator: "\n").first.map(String.init) ?? "" }
}
extension URL {
    /// Follows links.
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}
extension NSRange {
    /// Whether they have any text in common.
    func meets(_ o: NSRange) -> Bool { NSIntersectionRange(self, o).length > 0 }
}
extension NSPasteboard {
    /// Replaces what was copied.
    func put(_ s: String) {
        clearContents()
        setString(s, forType: .string)
    }
    var files: [URL] {
        readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}
extension NSRect {
    /// Fills it with the current colour and round corners.
    func fill(round r: CGFloat) { NSBezierPath(roundedRect: self, xRadius: r, yRadius: r).fill() }
}
extension NSView {
    var projectWindow: ProjectWindow? { window?.delegate as? ProjectWindow }
    func removeSubviews() { subviews.forEach { $0.removeFromSuperview() } }
}
extension ProjectWindow {
    var allTabs: [Tab] { allPanes.flatMap(\.tabs) }
}
extension CodeTextView {
    /// The newest one, where there are several.
    var selection: NSRange? { selectionManager.textSelections.last?.range }
    /// Leaves one cursor, and nothing selected.
    func moveCursor(to o: Int) { selectionManager.setSelectedRange(.init(location: o, length: 0)) }
}
extension TSNode {
    /// The smallest node around some text.
    func descendant(_ from: Int, _ to: Int) -> TSNode {
        ts_node_descendant_for_byte_range(self, UInt32(from * 2), UInt32(to * 2))
    }
}

/// Follows notifications for as long as it exists.
final class Observers {
    private var all: [Any] = []
    func on(
        _ n: Notification.Name, from o: Any? = nil, queue: OperationQueue? = nil,
        _ f: @escaping (Notification) -> Void
    ) {
        all.append(NotificationCenter.default.addObserver(forName: n, object: o, queue: queue, using: f))
    }
    func clear() {
        all.forEach(NotificationCenter.default.removeObserver)
        all = []
    }
    deinit { clear() }
}

/// Does something once at a time with a pause after it, and once more if that was asked for meanwhile.
final class Throttle {
    private let pause: Double
    private var isBusy = false, again = false
    init(pause p: Double) { pause = p }
    /// False when it has to wait. Otherwise `ended` has to follow.
    func begin() -> Bool {
        again = isBusy
        defer { isBusy = true }
        return !isBusy
    }
    func ended(_ repeats: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + pause) { [weak self] in
            guard let self else { return }
            isBusy = false
            if again { repeats() }
        }
    }
}
