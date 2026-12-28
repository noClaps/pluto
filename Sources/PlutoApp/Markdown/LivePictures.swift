import AppKit
import CodeEditTextView

/// Pictures that documents show, from the disk or, for trusted projects, the web.
final class LivePictures {
    static let shared = LivePictures(), changed = Notification.Name("PlutoLivePictures"), limit = 30_000_000
    private struct Entry {
        var image: NSImage?, date: Date?, loading = true
        /// The editors that asked for it.
        let users = NSHashTable<LiveMarkdown>.weakObjects()
    }
    private var all: [URL: Entry] = [:]
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()
    /// An editor was closed. Pictures that no other one shows go too.
    func editorClosed() { all = all.filter { $0.value.users.anyObject != nil } }
    var count: Int { all.count }
    func picture(_ u: URL, for user: LiveMarkdown) -> NSImage? {
        let date = u.isFileURL ? u.modified : nil
        all[u]?.users.add(user)
        if let e = all[u], e.loading || e.date == date { return e.image }
        if u.isFileURL, date == nil { return nil }
        var e = all[u] ?? .init()
        (e.date, e.loading) = (date, true)
        e.users.add(user)
        all[u] = e
        func done(_ d: Data?) {
            let i = d.flatMap { $0.count < Self.limit ? NSImage(data: $0) : nil }
            let good = i.map { $0.isValid && $0.size.width > 0 && $0.size.height > 0 } ?? false
            DispatchQueue.main.async {
                guard self.all[u] != nil else { return }
                self.all[u]!.image = good ? i : nil
                self.all[u]!.loading = false
                NotificationCenter.default.post(name: Self.changed, object: nil)
            }
        }
        if u.isFileURL {
            DispatchQueue.global(qos: .userInitiated).async { done(u.isPlain ? try? Data(contentsOf: u) : nil) }
        } else {
            session.dataTask(with: u) { d, _, _ in done(d) }.resume()
        }
        return nil
    }
}
