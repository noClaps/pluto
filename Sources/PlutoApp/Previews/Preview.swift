import AppKit
import PDFKit

/// What a file looks like, as it is typed. An error is shown above the last good look.
class PreviewView: NSView {
    let document: Document
    weak var pane: PaneView?
    private(set) weak var window_: ProjectWindow?
    private let bar = FillView(NSColor.systemRed.withAlphaComponent(0.12)),
        errorText = label("", size: 12, color: .labelColor), note = label("", size: 13)
    private var place: Location?
    let observers = Observers()
    var timer: Timer?
    var title: String { "Preview \(document.name)" }
    /// What gets the keys.
    var focus: NSView { self }
    static func can(_ d: Document) -> Bool { TypstPreview.shows(d) || SVGPreview.shows(d) }
    static func make(_ d: Document, in w: ProjectWindow) -> PreviewView {
        SVGPreview.shows(d) ? SVGPreview(d, in: w) : TypstPreview(d, in: w)
    }

    init(_ d: Document, in w: ProjectWindow) {
        document = d
        window_ = w
        super.init(frame: .init(x: 0, y: 0, width: 600, height: 600))
        fill(FillView(Theme.background))
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { stop() }
    func shutDown() { stop() }
    private func stop() {
        timer?.invalidate()
        observers.clear()
    }
    func serversChanged() {}
    func mainChanged() {}
    func showProblems() {}
    /// Brings it up to date once nothing has changed for a while.
    func refresh(after t: Double) {
        timer?.invalidate()
        timer = .scheduledTimer(withTimeInterval: t, repeats: false) { [weak self] _ in self?.renew() }
    }
    func renew() {}
    // The text size shortcuts change only the preview while it has the focus.
    @objc func fontBigger(_ s: Any?) { zoom(1.1) }
    @objc func fontSmaller(_ s: Any?) { zoom(1 / 1.1) }
    func zoom(_ by: CGFloat) {}
    /// Its pane becomes the active one when it is clicked.
    func focused() {
        DispatchQueue.main.async { [weak self] in
            // The window may be gone by now.
            if let self, let w = self.window_, let p = self.pane, p.tab?.view === self, w.activePane !== p {
                w.focus(p)
            }
        }
    }
    /// Puts the content below the bar.
    func build(_ content: NSView) {
        let button = StatusItem(
            [symbol("xmark.circle.fill", size: 12, color: .systemRed), errorText], tip: "Go to the Error"
        ) { [weak self] in if let l = self?.place { self?.window_?.show(l) } }
        errorText.lineBreakMode = .byTruncatingTail
        errorText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.bottomLine = true
        bar.isHidden = true
        bar.addSubview(button)
        let s = NSStackView(views: [bar, content])
        s.orientation = .vertical
        s.spacing = 0
        s.distribution = .fill
        fill(s)
        content.setContentHuggingPriority(.init(1), for: .vertical)
        note.translatesAutoresizingMaskIntoConstraints = false
        note.alignment = .center
        note.maximumNumberOfLines = 3
        addSubview(note)
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 30), bar.widthAnchor.constraint(equalTo: s.widthAnchor),
            content.widthAnchor.constraint(equalTo: s.widthAnchor),
            button.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            button.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            button.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor, constant: -8),
            note.centerXAnchor.constraint(equalTo: centerXAnchor),
            note.centerYAnchor.constraint(equalTo: centerYAnchor),
            note.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
        ])
    }
    func say(_ s: String) {
        note.stringValue = s
        note.isHidden = s.isEmpty
    }
    /// What it says instead of showing something.
    var message: String? { note.isHidden ? nil : note.stringValue }
    /// Shows an error in the bar, which goes to its place.
    func show(error: String?, at p: Location? = nil) {
        place = p
        bar.isHidden = error == nil
        errorText.stringValue = error ?? ""
    }
    var error: String? { bar.isHidden ? nil : errorText.stringValue }
}

extension PDFView {
    /// Shows another document at the same size. `first` happens once that size is known.
    func replace(with d: PDFDocument, first: () -> Void = {}) {
        let (fits, scale) = (autoScales, scaleFactor)
        first()
        document = d
        if fits { autoScales = true } else { scaleFactor = scale }
    }
}

/// The pages of a Typst document as they will be printed. tinymist makes them.
final class TypstPreview: PreviewView, PDFViewDelegate {
    let pdf = Pages()
    private let cover = Cover()
    private weak var server: Server?
    private var uncover: Timer?, busy = false, again = false
    /// Which main file and server an answer was asked for.
    private var round = 0
    private var latest: Data?
    /// For tests: how often the pages were brought up to date.
    private(set) var updates = 0
    override var focus: NSView { pdf }
    static func shows(_ d: Document) -> Bool { d.language?.id == "typst" }
    /// The file whose pages are shown.
    var main: URL? { window_?.root.flatMap(State.shared.typstMain) ?? document.url }

    /// Shows the pages. It tells its pane when it is clicked.
    final class Pages: PDFView {
        var onFocus: () -> Void = {}
        override func becomeFirstResponder() -> Bool {
            let r = super.becomeFirstResponder()
            if r { onFocus() }
            return r
        }
        var scroll: NSScrollView? { documentView?.enclosingScrollView }
        /// How far down the pages are scrolled, and how far to the right.
        var place: NSPoint {
            get {
                guard let s = scroll, let d = s.documentView else { return .zero }
                let b = s.contentView.bounds
                return .init(x: b.minX, y: d.isFlipped ? b.minY : d.bounds.maxY - b.maxY)
            }
            set {
                guard let s = scroll, let d = s.documentView else { return }
                let b = s.contentView.bounds
                let p = NSPoint(x: newValue.x, y: d.isFlipped ? newValue.y : d.bounds.maxY - newValue.y - b.height)
                s.contentView.scroll(to: s.contentView.constrainBoundsRect(.init(origin: p, size: b.size)).origin)
                s.reflectScrolledClipView(s.contentView)
            }
        }
    }
    /// Draws the new pages at once, over PDFKit, which would show them blank first.
    private final class Cover: NSView {
        weak var pdf: Pages?
        override var isFlipped: Bool { false }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        override func draw(_ r: NSRect) {
            guard let pdf, let c = NSGraphicsContext.current?.cgContext else { return }
            for p in pdf.visiblePages {
                let page = p.bounds(for: pdf.displayBox)
                let f = convert(pdf.convert(page, from: p), from: pdf)
                guard page.width > 0, f.intersects(r) else { continue }
                c.saveGState()
                c.clip(to: f)
                c.setFillColor(.white)
                c.fill(f)
                c.translateBy(x: f.minX, y: f.minY)
                c.scaleBy(x: f.width / page.width, y: f.height / page.height)
                p.draw(with: pdf.displayBox, to: c)
                c.restoreGState()
            }
        }
    }

    override init(_ d: Document, in w: ProjectWindow) {
        super.init(d, in: w)
        pdf.displayMode = .singlePageContinuous
        pdf.displaysPageBreaks = true
        pdf.backgroundColor = Theme.background
        pdf.autoScales = true
        pdf.delegate = self
        pdf.isHidden = true
        pdf.onFocus = { [weak self] in self?.focused() }
        cover.pdf = pdf
        cover.isHidden = true
        let pages = NSView()
        pages.fill(pdf)
        pages.fill(cover)
        build(pages)
        func on(_ n: Notification.Name, _ f: @escaping (TypstPreview, Notification) -> Void) {
            observers.on(n) { [weak self] n in if let self { f(self, n) } }
        }
        on(Server.textSent) { if $1.object as? Server === $0.server { $0.refresh(after: 0.05) } }
        // tinymist watches the disk by itself, and may see a change a little later.
        on(Server.filesSeen) { if $1.object as? Server === $0.server { $0.refresh(after: 0.3) } }
        on(.PDFViewScaleChanged) { if $1.object as? PDFView === $0.pdf { $0.cover.isHidden = true } }
        on(NSView.boundsDidChangeNotification) {
            if !$0.cover.isHidden, $1.object as? NSView === $0.pdf.scroll?.contentView {
                $0.cover.needsDisplay = true
            }
        }
        serversChanged()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { uncover?.invalidate() }
    override func shutDown() {
        super.shutDown()
        uncover?.invalidate()
        server = nil
    }
    /// Begins once tinymist runs, and again after it restarted.
    override func serversChanged() {
        guard let w = window_ else { return }
        showProblems()
        let isEmpty = pdf.document == nil
        guard let i = w.intelligence else {
            if isEmpty { say("Open the file’s folder to preview Typst.") }
            return
        }
        guard i.trusted == true else {
            if isEmpty { say("Trust this project to preview Typst.") }
            return
        }
        guard let s = i.servers["tinymist"], s.phase == .ready else {
            if isEmpty {
                say(
                    Toolbox.shared.path != nil
                        && ServerKind.named("tinymist").map(Toolbox.shared.availability) == .missing
                        ? (Toolbox.shared.installing["tinymist"] != nil
                            ? "Installing tinymist…"
                            : "Previewing Typst needs tinymist. Install it from the bar above the code, or in Settings.")
                        : "Starting tinymist…")
            }
            return
        }
        guard s !== server, document.url != nil else { return }
        server = s
        round += 1
        busy = false
        if isEmpty { say("Preparing the preview…") }
        refresh(after: 0)
    }
    /// Another main file has other pages.
    override func mainChanged() {
        round += 1
        busy = false
        latest = nil
        pdf.document = nil
        pdf.isHidden = true
        say("Preparing the preview…")
        refresh(after: 0)
    }

    // MARK: Pages
    override func renew() {
        guard let server, server.phase == .ready, let main else { return }
        if busy {
            again = true
            return
        }
        busy = true
        again = false
        let round = round
        // Nothing is written to the disk: the answer holds the whole PDF, with what isn't saved yet.
        server.command("tinymist.exportPdf", [main.path, [String: Any](), ["write": false]]) { [weak self] j in
            let text = j?.data.string
            DispatchQueue.global(qos: .userInitiated).async {
                let data = text.flatMap { Data(base64Encoded: $0) }
                let pages = data.flatMap(PDFDocument.init(data:)).flatMap { $0.pageCount > 0 ? $0 : nil }
                DispatchQueue.main.async {
                    guard let self, round == self.round else { return }
                    self.busy = false
                    if let pages, let data { self.show(pages, data) } else { self.failed() }
                    if self.again { self.renew() }
                }
            }
        }
    }
    private func failed() {
        updates += 1
        if pdf.document == nil { say("The pages will show here once the errors are fixed.") }
    }
    private func show(_ d: PDFDocument, _ data: Data) {
        updates += 1
        guard data != latest else { return }
        latest = data
        say("")
        let isFirst = pdf.document == nil
        let place = pdf.place
        pdf.replace(with: d) { pdf.isHidden = false }
        pdf.layoutDocumentView()
        if isFirst { return }
        pdf.place = place
        cover.isHidden = false
        cover.needsDisplay = true
        uncover?.invalidate()
        uncover = .scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in self?.cover.isHidden = true
        }
    }
    /// Web addresses go to the browser, and the project's files open here.
    func pdfViewWillClick(onLink s: PDFView, with u: URL) {
        window_?.open(link: u.isFileURL ? u.path(percentEncoded: true) : u.absoluteString, from: document)
    }

    // MARK: Zoom
    /// Back to the full width.
    @objc func fontReset(_ s: Any?) { pdf.autoScales = true }
    override func zoom(_ by: CGFloat) {
        guard pdf.document != nil else { return }
        let fit = pdf.scaleFactorForSizeToFit
        pdf.scaleFactor = max(fit / 4, min(fit * 6, pdf.scaleFactor * by))
    }

    // MARK: Errors
    override func showProblems() {
        guard let w = window_ else { return }
        let all = w.intelligence?.problems ?? [:]
        let here = document.url
        let errors = all.flatMap { u, p in p.filter { $0.severity == 1 && u.pathExtension == "typ" }.map { (u, $0) } }
            .sorted {
                ($0.0 == here ? 0 : 1, $0.0.path, $0.1.start.line) < ($1.0 == here ? 0 : 1, $1.0.path, $1.1.start.line)
            }
        guard let (u, p) = errors.first else { return show(error: nil) }
        show(
            error: "\(u.lastPathComponent):\(p.start.line + 1): \(p.message.firstLine)",
            at: .init(url: u, start: p.start, end: p.end))
    }
}
