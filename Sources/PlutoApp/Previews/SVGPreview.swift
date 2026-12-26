import AppKit
import WebKit

/// An SVG file as a browser draws it.
final class SVGPreview: PreviewView, WKNavigationDelegate {
    private let web: Web
    private var isReady = false, busy = false, again = false, hasDrawing = false
    /// For tests: how often a drawing was shown.
    private(set) var updates = 0
    override var focus: NSView { web }
    static func shows(_ d: Document) -> Bool { (d.name as NSString).pathExtension.lowercased() == "svg" }

    final class Web: WKWebView {
        var onFocus: () -> Void = {}, onZoom: (CGFloat) -> Void = { _ in }
        override func becomeFirstResponder() -> Bool {
            let r = super.becomeFirstResponder()
            if r { onFocus() }
            return r
        }
        override func magnify(with e: NSEvent) { onZoom(1 + e.magnification) }
        /// Its menu is for pages, with entries such as Reload.
        override func willOpenMenu(_ m: NSMenu, with e: NSEvent) { m.removeAllItems() }
    }
    /// As the source of a picture, the drawing runs no scripts and loads nothing. The squares show what is transparent,
    /// and let both black and white shapes be seen.
    private static let page = """
        <!DOCTYPE html><meta http-equiv="Content-Security-Policy"
        content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
        <style>
        :root { color-scheme: light dark }
        html, body { height: 100%; margin: 0; cursor: default; -webkit-user-select: none }
        #room { box-sizing: border-box; min-width: 100%; min-height: 100%; width: max-content; padding: 24px;
            display: grid; place-items: center }
        img { display: block; background: repeating-conic-gradient(#ddd 0 25%, #fff 0 50%) 0 0 / 16px 16px;
            -webkit-user-drag: none }
        </style><div id="room"></div><script>
        const room = document.getElementById("room"), view = document.scrollingElement;
        let image, scale = 1, fits = true;
        const fit = () => Math.min(1, (innerWidth - 48) / image.naturalWidth, (innerHeight - 48) / image.naturalHeight);
        function lay() {
            if (!image) return;
            if (fits) scale = Math.max(0.01, fit());
            // What is in the middle stays there.
            const x = (view.scrollLeft + innerWidth / 2) / view.scrollWidth,
                y = (view.scrollTop + innerHeight / 2) / view.scrollHeight;
            image.style.width = image.naturalWidth * scale + "px";
            image.style.height = image.naturalHeight * scale + "px";
            view.scrollLeft = x * view.scrollWidth - innerWidth / 2;
            view.scrollTop = y * view.scrollHeight - innerHeight / 2;
        }
        function zoom(by) {
            if (!image) return;
            fits = by === 0;
            const most = Math.max(1, 16000 / Math.max(image.naturalWidth, image.naturalHeight));
            scale = Math.min(most, Math.max(fit() / 4, scale * by));
            lay();
        }
        async function show(data) {
            const next = new Image();
            next.src = "data:image/svg+xml;base64," + data;
            try { await next.decode() } catch { return false }
            if (!next.naturalWidth || !next.naturalHeight) return false;
            const [x, y] = [view.scrollLeft, view.scrollTop];
            image = next;
            if (fits) scale = Math.max(0.01, fit());
            image.style.width = image.naturalWidth * scale + "px";
            image.style.height = image.naturalHeight * scale + "px";
            room.replaceChildren(image);
            view.scrollTo(x, y);
            return true;
        }
        addEventListener("resize", lay);
        </script>
        """

    override init(_ d: Document, in w: ProjectWindow) {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        web = Web(frame: .zero, configuration: c)
        super.init(d, in: w)
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.navigationDelegate = self
        // A file dropped here would be opened as a page.
        web.unregisterDraggedTypes()
        web.onFocus = { [weak self] in self?.focused() }
        web.onZoom = { [weak self] in self?.zoom($0) }
        build(web)
        say("")
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification, object: d.storage, queue: nil
            ) { [weak self] _ in self?.refresh() })
        load()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func load() {
        isReady = false
        busy = false
        web.loadHTMLString(Self.page, baseURL: nil)
    }
    func webView(_ v: WKWebView, didFinish n: WKNavigation!) {
        isReady = true
        draw()
    }
    func webViewWebContentProcessDidTerminate(_ v: WKWebView) { load() }

    // MARK: Drawing
    private func refresh() {
        timer?.invalidate()
        timer = .scheduledTimer(withTimeInterval: 0.05, repeats: false) { [weak self] _ in self?.draw() }
    }
    private func draw() {
        guard isReady else { return }
        if busy {
            again = true
            return
        }
        busy = true
        again = false
        let data = Data(document.storage.string.utf8)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let mistake = Self.mistake(data)
            let text = mistake == nil ? data.base64EncodedString() : ""
            DispatchQueue.main.async {
                guard let self else { return }
                if let mistake { return self.done(mistake) }
                self.web.callAsyncJavaScript(
                    "return await show(data)", arguments: ["data": text], in: nil, in: .page
                ) { [weak self] r in
                    let isShown = (try? r.get()) as? Bool ?? false
                    self?.done(isShown ? nil : (nil, "This can't be drawn."))
                }
            }
        }
    }
    private func done(_ mistake: (line: Int?, text: String)?) {
        busy = false
        if let (line, text) = mistake {
            let at = document.url.flatMap { u in
                line.map { Location(url: u, start: .init(line: $0, column: 0), end: .init(line: $0, column: 0)) }
            }
            show(error: "\(document.name)\(line.map { ":\($0 + 1)" } ?? ""): \(text)", at: at)
            if !hasDrawing { say("The drawing will show here once the errors are fixed.") }
        } else {
            updates += 1
            hasDrawing = true
            say("")
            show(error: nil)
        }
        if again { draw() }
    }
    /// Why it isn't a drawing. Lines count from 0.
    static func mistake(_ d: Data) -> (line: Int?, text: String)? {
        if d.allSatisfy({ [9, 10, 13, 32].contains($0) }) { return (nil, "The file is empty.") }
        do {
            let x = try XMLDocument(data: d, options: .nodeLoadExternalEntitiesNever).rootElement()
            guard x?.localName == "svg" else { return (nil, "The outermost tag must be <svg>.") }
            return x?.uri == "http://www.w3.org/2000/svg"
                ? nil : (nil, "The <svg> tag needs xmlns=\"http://www.w3.org/2000/svg\".")
        } catch {
            // Such as "Line 3: Opening and ending tag mismatch: g line 2 and svg", with a line for each mistake.
            let s = error.localizedDescription.split(separator: "\n").first.map(String.init) ?? ""
            guard let m = s.wholeMatch(of: #/Line (\d+): (.+)/#), let n = Int(m.1) else { return (nil, s) }
            return (max(0, n - 1), String(m.2))
        }
    }

    // MARK: Zoom
    // As in the Typst preview, the text size shortcuts change only the preview while it has the focus.
    @objc func fontBigger(_ s: Any?) { zoom(1.1) }
    @objc func fontSmaller(_ s: Any?) { zoom(1 / 1.1) }
    /// Back to its own size, or what fits.
    @objc func fontReset(_ s: Any?) { zoom(0) }
    private func zoom(_ by: CGFloat) { web.evaluateJavaScript("zoom(\(by))") }
}
