import AppKit
import CodeEditTextView

/// The places someone has been to in a window, for going back and forward.
final class History: DocumentObserver {
    /// A tab, and in a file also the cursor. A file that was closed can be opened again, other tabs are gone.
    final class Place {
        fileprivate(set) weak var tab: Tab?
        fileprivate weak var pane: PaneView?
        fileprivate weak var document: Document?
        /// Tells documents apart faster than the weak reference does.
        fileprivate var id: ObjectIdentifier?
        fileprivate(set) var url: URL?, offset = 0
        fileprivate var temporary = false
    }
    enum Move {
        /// Typing, clicking and choosing tabs. Within a file, only far moves make a new place.
        case any
        /// To a definition, a line or a result. Even a near one can be undone by going back.
        case jump
        /// Through matches, problems or changes. All of them in a row make one new place.
        case step
    }
    private unowned let window: ProjectWindow
    private(set) var places: [Place] = [], at = -1
    private var holds = 0, stepping = false
    init(_ w: ProjectWindow) { window = w }

    /// With every tab closed, going back starts with the last place itself.
    private var isAway: Bool { window.activePane?.tab == nil }
    var canGoBack: Bool { at > (isAway ? -1 : 0) }
    var canGoForward: Bool { at < places.count - 1 }

    /// Whatever happens on the way counts as one move.
    func hold<T>(_ m: Move, _ go: () -> T) -> T {
        holds += 1
        defer {
            holds -= 1
            record(m)
        }
        return go()
    }
    func record(_ m: Move = .any) {
        guard holds == 0, let pane = window.activePane else { return }
        guard let t = pane.tab else {
            tidy()
            window.updateArrows()
            return
        }
        tidy(t.document)
        let steps = m == .step && stepping
        let isNew = !steps && !(places.indices.contains(at) && isHere(places[at], t, m))
        if isNew {
            places = Array(places.prefix(at + 1).suffix(99)) + [Place()]
            at = places.count - 1
        }
        let p = places[at], was = isNew ? -1 : p.offset
        p.tab = t
        p.pane = pane
        p.url = t.url
        p.document = t.document
        p.offset = t.document == nil ? 0 : t.editor?.cursor ?? 0
        p.temporary = t.temporary
        if isNew || p.id != t.document.map(ObjectIdentifier.init) {
            t.document?.observe(self)
            tidy(t.document)
        }
        // Clicking into the find bar, for one, moves nothing.
        stepping = m == .step ? steps || isNew : stepping && was == p.offset
        window.updateArrows()
    }
    /// The same file in another pane is the same place.
    private func isHere(_ p: Place, _ t: Tab, _ m: Move) -> Bool {
        guard p.tab === t || (p.url != nil && p.url == t.url) else { return false }
        guard let d = t.document, let e = t.editor else { return true }
        let far = abs(d.lines.line(at: min(p.offset, d.lines.length)) - e.position.line)
        return far < (m == .any ? 10 : 1)
    }
    func travel(_ d: Int) {
        tidy()
        if d < 0, isAway { at += 1 }
        while places.indices.contains(at + d) {
            let p = places[at + d]
            holds += 1
            let t = open(p)
            holds -= 1
            if let t {
                at += d
                stepping = false
                p.tab = t
                p.pane = window.activePane
                p.document = t.document
                t.document?.observe(self)
                tidy(t.document)
                window.updateArrows()
                return
            }
            // The file is gone, so the place before it is next.
            places.remove(at: at + d)
            if d < 0 { at -= 1 }
            merge()
        }
        at = min(at, places.count - 1)
        window.updateArrows()
        NSSound.beep()
    }
    /// In the pane it was in, if that is still there.
    private func open(_ p: Place) -> Tab? {
        let panes = window.allPanes
        var t = p.tab
        if let tab = t, let pane = panes.first(where: { $0.tabs.contains { $0 === tab } }) {
            pane.select(pane.tabs.firstIndex { $0 === tab }!)
        } else {
            guard let u = p.url, FileManager.default.fileExists(atPath: u.path) else { return nil }
            let pane = panes.first { $0 === p.pane } ?? panes.first { $0.tabs.contains { $0.url == u } }
                ?? window.activePane!
            t = pane.open(u, keep: !p.temporary)
        }
        if let t, t.document != nil { t.editor?.reveal(.init(location: p.offset, length: 0)) }
        return t
    }
    /// Forgets closed tabs that can't be opened again, and follows files that were renamed or opened again as `d`.
    private func tidy(_ d: Document? = nil) {
        for p in places {
            if let d, p.url != nil, p.url == d.url { p.document = d }
            p.id = p.document.map(ObjectIdentifier.init)
            if let u = p.document?.url { p.url = u }
        }
        guard places.contains(where: { $0.url == nil }) else { return }
        let open = Set(window.allPanes.flatMap(\.tabs).map(ObjectIdentifier.init))
        let isGone = places.map { p in p.url == nil && !(p.tab.map { open.contains(ObjectIdentifier($0)) } ?? false) }
        guard isGone.contains(true) else { return }
        at -= isGone.prefix(at + 1).count { $0 }
        places = zip(places, isGone).filter { !$0.1 }.map(\.0)
        merge()
    }
    /// Where a place between two equal ones went away, one of them is enough.
    private func merge() {
        for i in places.indices.dropFirst().reversed() {
            let (a, b) = (places[i - 1], places[i])
            guard a.tab === b.tab || a.url != nil, a.url == b.url, a.offset == b.offset else { continue }
            places.remove(at: i)
            if at >= i { at -= 1 }
        }
    }

    // MARK: Following edits
    func document(_ d: Document, replaced r: NSRange, with s: NSString, from x: AnyObject?) {
        let id = ObjectIdentifier(d)
        if places.indices.contains(at), places[at].id == id { stepping = false }
        for p in places where p.id == id && p.offset >= r.location {
            p.offset =
                p.offset >= r.upperBound
                ? p.offset + s.length - r.length : r.location + min(p.offset - r.location, s.length)
        }
    }
    func documentDidFinishEdit(_ d: Document) {}
    func documentStateDidChange(_ d: Document) {}
    func documentMarksDidChange(_ d: Document) {}
}
