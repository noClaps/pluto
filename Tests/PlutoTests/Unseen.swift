import AppKit

/// Keeps every window of the tests out of sight: popups, alerts and panels too. They are fully transparent, let clicks through and never come to the front,
/// but macOS lays them out and draws them as usual. PLUTO_VISIBLE=1 shows them, and so does taking pictures of them with PLUTO_SHOTS.
enum Unseen {
    nonisolated(unsafe) static var isOn = false
    static func start() {
        let env = ProcessInfo.processInfo.environment
        guard !isOn, env["PLUTO_VISIBLE"] == nil, env["PLUTO_SHOTS"] == nil else { return }
        isOn = true
        func swap(_ a: Selector, _ b: Selector) {
            method_exchangeImplementations(
                class_getInstanceMethod(NSWindow.self, a)!, class_getInstanceMethod(NSWindow.self, b)!)
        }
        swap(
            #selector(NSWindow.init(contentRect:styleMask:backing:defer:)),
            #selector(NSWindow.unseen_init(contentRect:styleMask:backing:defer:)))
        swap(#selector(setter: NSWindow.alphaValue), #selector(NSWindow.unseen_setAlpha(_:)))
        swap(#selector(setter: NSWindow.ignoresMouseEvents), #selector(NSWindow.unseen_setIgnoresMouse(_:)))
    }
}
extension NSWindow {
    @objc fileprivate dynamic func unseen_init(
        contentRect r: NSRect, styleMask s: NSWindow.StyleMask, backing b: NSWindow.BackingStoreType, defer d: Bool
    ) -> NSWindow {
        let w = unseen_init(contentRect: r, styleMask: s, backing: b, defer: d)
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        return w
    }
    @objc fileprivate dynamic func unseen_setAlpha(_ a: CGFloat) { unseen_setAlpha(0) }
    @objc fileprivate dynamic func unseen_setIgnoresMouse(_ i: Bool) { unseen_setIgnoresMouse(true) }
}
