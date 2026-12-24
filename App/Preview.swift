import AppKit
import UniformTypeIdentifiers
import WebKit

/// Gives preview pages Pluto's own files, and pictures from the disk.
final class PreviewFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "pluto-preview"
    /// Whether pictures may come from the web, which only trusted projects may ask for.
    var remote = false
    /// Documents bring no code: only Pluto's own scripts run, and nothing can be sent anywhere.
    private var policy: String {
        "default-src 'none'; script-src pluto-preview://app; style-src pluto-preview://app 'unsafe-inline'; font-src pluto-preview://app data:; img-src pluto-preview: data:\(remote ? " https:" : ""); base-uri 'none'; form-action 'none'"
    }
    private var stopped = Set<ObjectIdentifier>()
    func webView(_ w: WKWebView, start t: WKURLSchemeTask) {
        guard let u = t.request.url else { return }
        let id = ObjectIdentifier(t)
        stopped.remove(id)
        let app = u.host() == "app"
        let fonts = app && u.path.hasPrefix("/fonts/")
        let root = (fonts ? Resources.mathFonts : Resources.root).standardizedFileURL
        let path = String(u.path.dropFirst(fonts ? 7 : 1))
        let file = (app ? root.appending(path: path) : URL(filePath: u.path)).standardizedFileURL
        let type = UTType(filenameExtension: file.pathExtension)
        guard app ? file.path.hasPrefix(root.path + "/") : type?.conforms(to: .image) ?? false else {
            t.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = try? Data(contentsOf: file)
            DispatchQueue.main.async { [self] in
                guard !stopped.contains(id) else { return }
                guard let data else {
                    t.didFailWithError(URLError(.fileDoesNotExist))
                    return
                }
                let mime = type?.preferredMIMEType ?? "application/octet-stream"
                t.didReceive(
                    HTTPURLResponse(
                        url: u, statusCode: 200, httpVersion: nil,
                        headerFields: [
                            "Content-Type": mime.hasPrefix("text/") || mime.contains("javascript")
                                ? mime + "; charset=utf-8" : mime, "Content-Security-Policy": policy,
                            "Cache-Control": "no-store",
                        ])!)
                t.didReceive(data)
                t.didFinish()
            }
        }
    }
    func webView(_ w: WKWebView, stop t: WKURLSchemeTask) { stopped.insert(ObjectIdentifier(t)) }
}

/// The web view of a preview. It tells its pane when it is clicked.
final class PreviewWeb: WKWebView {
    var onFocus: () -> Void = {}
    override func becomeFirstResponder() -> Bool {
        let r = super.becomeFirstResponder()
        if r { onFocus() }
        return r
    }
    override func willOpenMenu(_ m: NSMenu, with e: NSEvent) {
        super.willOpenMenu(m, with: e)
        m.items.removeAll {
            [
                "WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
                "WKMenuItemIdentifierDownloadImage", "WKMenuItemIdentifierDownloadLinkedFile",
                "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierOpenImageInNewWindow",
            ].contains($0.identifier?.rawValue ?? "")
        }
    }
}

/// Shows what a Markdown or Typst document will look like, as it is typed.
final class PreviewView: NSView, DocumentObserver, WKNavigationDelegate, WKScriptMessageHandler {
    let document: Document, web: PreviewWeb
    weak var pane: PaneView?
    private weak var window_: ProjectWindow?
    /// The line to begin at.
    var start = 0.0
    let isTypst: Bool
    private let files = PreviewFiles()
    private var loaded = false, timer: Timer?, busy = false, again = false, observers: [Any] = []
    private(set) lazy var typst = TypstPreview(self)
    var title: String { "Preview \(document.name)" }
    /// For tests: how often the page was brought up to date.
    private(set) var updates = 0
    static func can(_ d: Document) -> Bool { ["markdown", "typst"].contains(d.language?.id) }
    var owner: ProjectWindow? { window_ }

    /// WebKit keeps whoever listens, so it gets this instead.
    private final class Ear: NSObject, WKScriptMessageHandler {
        weak var to: PreviewView?
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            to?.userContentController(c, didReceive: m)
        }
    }
    init(_ d: Document, in w: ProjectWindow) {
        document = d
        window_ = w
        isTypst = d.language?.id == "typst"
        let c = WKWebViewConfiguration()
        let ear = Ear()
        c.websiteDataStore = .nonPersistent()
        c.setURLSchemeHandler(files, forURLScheme: PreviewFiles.scheme)
        c.userContentController.add(ear, name: "pluto")
        web = PreviewWeb(frame: .init(x: 0, y: 0, width: 600, height: 600), configuration: c)
        super.init(frame: web.frame)
        ear.to = self
        web.navigationDelegate = self
        web.underPageBackgroundColor = Theme.background
        web.setValue(false, forKey: "drawsBackground")
        web.allowsLinkPreview = false
        web.onFocus = { [weak self] in
            DispatchQueue.main.async {
                if let self, let p = self.pane, p.tab?.view === self, p.window_.activePane !== p { p.window_.focus(p) }
            }
        }
        fill(FillView(Theme.background))
        files.remote = trusted
        if isTypst {
            typst.start()
        } else {
            fill(web)
            d.observe(self)
            load()
        }
        observers.append(
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: nil, queue: nil)
            { [weak self] n in self?.editorScrolled(n.object as? NSClipView) })
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { shutDown() }
    func shutDown() {
        timer?.invalidate()
        timer = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        document.unobserve(self)
        if isTypst { typst.stop() }
    }
    private var trusted: Bool { window_?.intelligence?.trusted == true }
    func trustChanged() {
        if isTypst {
            typst.serversChanged()
            return
        }
        guard files.remote != trusted else { return }
        files.remote = trusted
        load()
    }

    // MARK: The page
    private func load() {
        loaded = false
        web.load(URLRequest(url: URL(string: "\(PreviewFiles.scheme)://app/preview/markdown.html")!))
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        loaded = true
        if isTypst { typst.shown() } else { update() }
    }
    /// The page stays where it is: links go through `link`.
    func webView(
        _ w: WKWebView, decidePolicyFor a: WKNavigationAction,
        decisionHandler done: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let u = a.request.url
        if u?.scheme == PreviewFiles.scheme && !isTypst && a.navigationType == .other || isTypst && typst.allows(u) {
            done(.allow)
        } else {
            done(.cancel)
            if a.navigationType == .linkActivated, let u { open(link: u.absoluteString) }
        }
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { if isTypst { typst.start() } else { load() } }
    func document(_ d: Document, replaced range: NSRange, with string: NSString, from source: AnyObject?) {}
    func documentStateDidChange(_ d: Document) {}
    func documentMarksDidChange(_ d: Document) {}
    func documentDidFinishEdit(_ d: Document) {
        timer?.invalidate()
        timer = .scheduledTimer(withTimeInterval: 0.12, repeats: false) { [weak self] _ in self?.update() }
    }
    private func update() {
        guard loaded, !isTypst else { return }
        if busy {
            again = true
            return
        }
        busy = true
        let text = document.text.copy() as! String
        let base = (document.url?.deletingLastPathComponent() ?? window_?.root)?.path ?? "/"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let p = Core.markdown(text) else { return }
            var math: [String: [String: String]] = [:]
            for m in p.math {
                let key = (m.display ? "display" : "inline") + "\n" + m.tex
                if math[key] != nil { continue }
                switch MathPictures.svg(m.tex, display: m.display) {
                case .success(let s): math[key] = ["svg": s]
                case .failure(let e): math[key] = ["wrong": e.message]
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let state: [String: Any] = [
                    "base": base, "root": self.window_?.root?.path ?? "", "remote": self.files.remote,
                    "colours": Dictionary(
                        p.code.compactMap { c in
                            Self.coloured(c.text, c.language).map { (c.language + "\n" + c.text, $0) }
                        }
                    ) { a, _ in a }, "captions": Dictionary(p.captions.map { ($0.position, $0.html) }) { a, _ in a },
                    "math": math,
                ]
                self.web.callAsyncJavaScript(
                    "update(html, state)", arguments: ["html": p.html, "state": state], in: nil, in: .page
                ) { _ in
                    self.busy = false
                    self.updates += 1
                    if self.start > 0 {
                        self.scroll(to: self.start)
                        self.start = 0
                    }
                    if self.again {
                        self.again = false
                        self.update()
                    }
                }
            }
        }
    }
    private static var cache: [String: String] = [:]
    /// Code as HTML in the editor's colours, for light and dark at once.
    static func coloured(_ s: String, _ language: String) -> String? {
        guard let l = Language.named(language), s.utf16.count < 200_000 else { return nil }
        let key = l.id + "\n" + s
        if let c = cache[key] { return c }
        let t = s as NSString
        let x = Syntax(l)
        x.parse(t)
        var out = ""
        var at = 0
        func plain(_ r: NSRange) -> String {
            t.substring(with: r).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(
                of: "<", with: "&lt;")
        }
        for (r, c) in x.colours(in: .init(location: 0, length: t.length), of: t, lines: LineIndex(t)) {
            out +=
                plain(.init(location: at, length: r.location - at)) + "<span style=\"color:\(css(c))\">" + plain(r)
                + "</span>"
            at = r.upperBound
        }
        out += plain(.init(location: at, length: t.length - at))
        if cache.count > 400 { cache = [:] }
        cache[key] = out
        return out
    }
    private static func css(_ c: NSColor) -> String {
        func hex(_ n: NSAppearance.Name) -> String {
            var s = ""
            NSAppearance(named: n)!.performAsCurrentDrawingAppearance {
                let c = c.usingColorSpace(.sRGB)!
                s = String(
                    format: "#%02x%02x%02x", Int(c.redComponent * 255 + 0.5), Int(c.greenComponent * 255 + 0.5),
                    Int(c.blueComponent * 255 + 0.5))
            }
            return s
        }
        return "light-dark(\(hex(.aqua)),\(hex(.darkAqua)))"
    }

    // MARK: Scrolling
    /// The editor of this document that can be seen in the same window.
    private var editor: EditorView? {
        window_?.allPanes.compactMap { $0.tab?.editor }.first { $0.document === document && $0.excerpts == nil }
    }
    private var led = Date.distantPast
    private func scroll(to l: Double) {
        web.callAsyncJavaScript("goTo(line)", arguments: ["line": l], in: nil, in: .page)
    }
    private func editorScrolled(_ clip: NSClipView?) {
        guard let clip, !isTypst, loaded, window != nil, Date().timeIntervalSince(led) > 0.3, let e = editor,
            e.scroll.contentView === clip
        else { return }
        scroll(to: e.topLine)
    }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let b = m.body as? [String: Any] else { return }
        if let l = b["line"] as? Double, let e = editor {
            led = Date()
            e.topLine = l
        }
        if let s = b["link"] as? String { open(link: s) }
    }
    /// Web addresses go to the browser, and the project's files open here.
    func open(link s: String) { window_?.open(link: s, from: document) }
    func file(_ s: String) -> URL? { window_?.file(s, from: document) }
}
extension ProjectWindow {
    func open(link s: String, from document: Document) {
        if let u = URL(string: s), let scheme = u.scheme?.lowercased() {
            if ["http", "https", "mailto"].contains(scheme) { NSWorkspace.shared.open(u) } else { NSSound.beep() }
            return
        }
        if let f = file(s, from: document) { openLink(f, at: nil) } else { NSSound.beep() }
    }
    func file(_ s: String, from document: Document) -> URL? {
        let p = String(s.prefix { $0 != "#" && $0 != "?" })
        let path = p.removingPercentEncoding ?? p
        let root = root
        guard !path.isEmpty, let base = document.url?.deletingLastPathComponent() ?? root else { return nil }
        // As on GitHub, a leading slash means the top of the project.
        let u =
            (path.hasPrefix("/") && root != nil
            ? root!.appending(path: String(path.dropFirst())) : URL(filePath: path, relativeTo: base))
            .standardizedFileURL.resolvingSymlinksInPath()
        return FileManager.default.fileExists(atPath: u.path)
            && root.map { u.path == $0.path || u.path.hasPrefix($0.path + "/") } ?? true ? u : nil
    }
}
