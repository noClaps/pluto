import AppKit
import CodeEditTextView

/// Pictures that documents show, from the disk or, for trusted projects, the web.
final class LivePictures {
    static let shared = LivePictures(), changed = Notification.Name("PlutoLivePictures"), limit = 30_000_000
    private struct Entry { var image: NSImage?, date: Date?, loading: Bool }
    private var all: [URL: Entry] = [:]
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()
    func picture(_ u: URL) -> NSImage? {
        let date = u.isFileURL ? u.modified : nil
        if let e = all[u], e.loading || e.date == date { return e.image }
        if u.isFileURL, date == nil { return nil }
        all[u] = .init(image: all[u]?.image, date: date, loading: true)
        func done(_ d: Data?) {
            let i = d.flatMap { $0.count < Self.limit ? NSImage(data: $0) : nil }
            let good = i.map { $0.isValid && $0.size.width > 0 && $0.size.height > 0 } ?? false
            DispatchQueue.main.async {
                self.all[u] = .init(image: good ? i : nil, date: date, loading: false)
                NotificationCenter.default.post(name: Self.changed, object: nil)
            }
        }
        if u.isFileURL {
            DispatchQueue.global(qos: .userInitiated).async { done(try? Data(contentsOf: u)) }
        } else {
            session.dataTask(with: u) { d, _, _ in done(d) }.resume()
        }
        return nil
    }
}
