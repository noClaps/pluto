import AppKit
import WebKit

/// The inside of a Typst preview: tinymist draws the pages, and an error is shown above the last good ones.
final class TypstPreview {
    private unowned let view: PreviewView
    private let task = UUID().uuidString.lowercased(), bar = FillView(NSColor.systemRed.withAlphaComponent(0.12)),
        errorText = label("", size: 12, color: .labelColor), note = label("", size: 13)
    private weak var server: Server?
    private var asking = false, address: URL?, observer: Any?, place: Location?
    init(_ v: PreviewView) { view = v }
    /// The file whose pages are shown.
    var main: URL? { view.owner?.root.flatMap(State.shared.typstMain) ?? view.document.url }

    func start() {
        if bar.superview == nil { build() }
        view.web.isHidden = true
        address = nil
        asking = false
        server = nil
        serversChanged()
    }
    func stop() {
        if let s = server, s.phase == .ready { s.command("tinymist.doKillPreview", [task]) { _ in } }
        server = nil
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
    }
    private func build() {
        let button = StatusItem(
            [symbol("xmark.circle.fill", size: 12, color: .systemRed), errorText], tip: "Go to the Error"
        ) { [weak self] in if let l = self?.place { self?.view.owner?.show(l) } }
        errorText.lineBreakMode = .byTruncatingTail
        errorText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.bottomLine = true
        bar.isHidden = true
        bar.addSubview(button)
        let s = NSStackView(views: [bar, view.web])
        s.orientation = .vertical
        s.spacing = 0
        s.distribution = .fill
        view.fill(s)
        view.web.setContentHuggingPriority(.init(1), for: .vertical)
        note.translatesAutoresizingMaskIntoConstraints = false
        note.alignment = .center
        note.maximumNumberOfLines = 3
        view.addSubview(note)
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 30), bar.widthAnchor.constraint(equalTo: s.widthAnchor),
            view.web.widthAnchor.constraint(equalTo: s.widthAnchor),
            button.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            button.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            button.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor, constant: -8),
            note.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            note.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            note.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
        ])
    }
    private func say(_ s: String) {
        note.stringValue = s
        note.isHidden = s.isEmpty
    }

    /// Begins once tinymist runs, and again after it restarted.
    func serversChanged() {
        guard let w = view.owner else { return }
        showProblems()
        guard let i = w.intelligence else {
            say("Open the file’s folder to preview Typst.")
            return
        }
        guard i.trusted == true else {
            say("Trust this project to preview Typst.")
            return
        }
        guard let s = i.servers["tinymist"], s.phase == .ready else {
            if address == nil {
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
        guard s !== server, !asking, let main, view.document.url != nil else { return }
        server = s
        asking = true
        say("Preparing the preview…")
        s.command(
            "tinymist.doStartPreview",
            [
                [
                    "--task-id", task, "--data-plane-host", "127.0.0.1:0", "--invert-colors", "never",
                    "--partial-rendering", "true", main.path,
                ]
            ]
        ) { [weak self, weak s] j in
            guard let self, let s, server === s else { return }
            asking = false
            guard let port = j?.staticServerPort.int ?? j?.dataPlanePort.int else {
                say("tinymist could not start a preview.")
                return
            }
            address = URL(string: "http://127.0.0.1:\(port)/")
            view.web.load(URLRequest(url: address!, cachePolicy: .reloadIgnoringLocalCacheData))
        }
    }
    /// The page may only be tinymist's own, on this computer.
    func allows(_ u: URL?) -> Bool {
        u?.absoluteString == "about:blank"
            || (address != nil && u?.host() == address!.host() && u?.port == address!.port)
    }
    func shown() {
        say("")
        view.web.isHidden = false
    }
    /// Another main file needs another preview.
    func mainChanged() {
        stop()
        start()
    }

    // MARK: Zoom
    /// tinymist's page fits its pages to the width again whenever it is scaled from outside, so this presses the page's own zoom keys. Zero goes back to the full width.
    func zoom(_ d: Int) {
        view.web.callAsyncJavaScript(
            """
            const press = key => document.body.dispatchEvent(new KeyboardEvent("keydown", { key, metaKey: true, bubbles: true }))
            if (d) return press(d > 0 ? "=" : "-")
            for (let i = 0; i < 40; i++) {
                const page = document.querySelector("#typst-app .typst-doc")?.getBoundingClientRect().width, ratio = page / document.querySelector("#typst-container-main")?.clientWidth
                if (!(Math.abs(ratio - 1) > 0.04)) return
                press(ratio > 1 ? "-" : "="); await new Promise(r => setTimeout(r, 60))
            }
            """, arguments: ["d": d], in: nil, in: .page)
    }

    // MARK: Errors
    func showProblems() {
        guard let w = view.owner else { return }
        let all = w.intelligence?.problems ?? [:]
        let here = view.document.url
        let errors = all.flatMap { u, p in p.filter { $0.severity == 1 && u.pathExtension == "typ" }.map { (u, $0) } }
            .sorted {
                ($0.0 == here ? 0 : 1, $0.0.path, $0.1.start.line) < ($1.0 == here ? 0 : 1, $1.0.path, $1.1.start.line)
            }
        bar.isHidden = errors.isEmpty
        guard let (u, p) = errors.first else {
            place = nil
            return
        }
        place = .init(url: u, start: p.start, end: p.end)
        errorText.stringValue =
            "\(u.lastPathComponent):\(p.start.line + 1): \(p.message.split(separator: "\n").first ?? "")"
    }
    var error: String? { bar.isHidden ? nil : errorText.stringValue }
}

/// Turns a Typst document into files through the `typst` command.
final class TypstExport: NSObject {
    static let pdfStandards = ["1.7", "2.0", "a-1b", "a-2b", "a-3b", "a-4", "ua-1"]
    enum Format: String, CaseIterable { case pdf, svg, png }
    struct Options { var format = Format.pdf, pages = "", scale = 2.0, standard: String? }
    /// Pages like "1-3, 5, 9-".
    static func pages(_ s: String) -> String? {
        let t = s.filter { !$0.isWhitespace }
        if t.isEmpty { return "" }
        for p in t.split(separator: ",", omittingEmptySubsequences: false) {
            let b = p.split(separator: "-", omittingEmptySubsequences: false)
            guard b.count <= 2, p != "-", b.allSatisfy({ $0.isEmpty || (Int($0) ?? 0) > 0 }), !p.isEmpty else {
                return nil
            }
            if b.count == 2, let x = Int(b[0]), let y = Int(b[1]), x > y { return nil }
        }
        return t
    }
    /// Pictures are one file per page: `paper-1.png`, `paper-2.png` and so on, or `paper.png` when there is only one.
    static func target(_ u: URL, _ f: Format) -> URL {
        f == .pdf
            ? u
            : u.deletingLastPathComponent().appending(
                path: u.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "{", with: "")
                    .replacingOccurrences(of: "}", with: "") + "-{p}." + f.rawValue)
    }
    static func arguments(_ main: URL, to u: URL, root: URL, _ o: Options) -> [String] {
        var a = ["compile", "--root", root.path, "--format", o.format.rawValue]
        if let p = pages(o.pages), !p.isEmpty { a += ["--pages", p] }
        if o.format == .png { a += ["--ppi", "\(Int((72 * o.scale).rounded()))"] }
        if o.format == .pdf, let s = o.standard { a += ["--pdf-standard", s] }
        return a + [main.path, target(u, o.format).path]
    }
    /// The pages an export wrote to a folder, in order.
    static func made(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }
    /// Puts finished files where the user wanted them. A single one gets exactly the chosen name, which the save dialog has already asked about.
    static func place(_ all: [URL], at u: URL, replacing: ([String]) -> Bool) throws {
        let fm = FileManager.default
        let moves =
            all.count == 1
            ? [(all[0], u)] : all.map { ($0, u.deletingLastPathComponent().appending(path: $0.lastPathComponent)) }
        let old = moves.map(\.1).filter { fm.fileExists(atPath: $0.path) }
        if all.count > 1, !old.isEmpty, !replacing(old.map(\.lastPathComponent)) { return }
        for (a, b) in moves {
            if fm.fileExists(atPath: b.path) {
                _ = try fm.replaceItemAt(b, withItemAt: a)
            } else {
                try fm.moveItem(at: a, to: b)
            }
        }
    }
    static func run(_ program: String, _ arguments: [String], in folder: URL, then: @escaping (Int32, String) -> Void) {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(filePath: program)
        p.arguments = arguments
        p.currentDirectoryURL = folder
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        DispatchQueue.global(qos: .userInitiated).async {
            do { try p.run() } catch {
                DispatchQueue.main.async { then(-1, error.localizedDescription) }
                return
            }
            let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            DispatchQueue.main.async { then(p.terminationStatus, s) }
        }
    }
    static func version(in s: String) -> String? {
        s.range(of: #"\d+\.\d+\.\d+[-\w.]*"#, options: .regularExpression).map { String(s[$0]) }
    }

    // MARK: The save dialog
    private let main: URL, root: URL, program: String, window: NSWindow
    private var options = Options()
    private let panel = NSSavePanel(), format = NSPopUpButton(), pagesField = NSTextField(), scale = NSPopUpButton(),
        standard = NSPopUpButton(), warning = label("", size: 11, color: .systemOrange)
    private var grid: NSGridView!
    private static var current: TypstExport?
    init(_ m: URL, root r: URL, program p: String, window w: NSWindow) {
        main = m
        root = r
        program = p
        window = w
    }
    func ask() {
        Self.current = self
        format.addItems(withTitles: ["PDF", "SVG", "PNG"])
        format.target = self
        format.action = #selector(formatChanged)
        pagesField.placeholderString = "All, or for example 1-3, 5"
        for (t, k) in [
            ("1× (72 per inch)", 1), ("2× (144 per inch)", 2), ("3× (216 per inch)", 3), ("4× (288 per inch)", 4),
        ] {
            scale.addItem(withTitle: t)
            scale.lastItem!.tag = k
        }
        scale.selectItem(withTag: 2)
        fill(standards: Self.pdfStandards)
        warning.maximumNumberOfLines = 2
        warning.isHidden = true
        grid = NSGridView(views: [
            [label("Format:", size: 13, color: .labelColor), format],
            [label("Pages:", size: 13, color: .labelColor), pagesField],
            [label("Resolution:", size: 13, color: .labelColor), scale],
            [label("PDF standard:", size: 13, color: .labelColor), standard], [NSGridCell.emptyContentView, warning],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.row(at: 4).isHidden = true
        for v in [format, pagesField, scale, standard] as [NSView] {
            v.widthAnchor.constraint(equalToConstant: 220).isActive = true
        }
        let v = NSView()
        v.fill(grid, insets: .init(top: 14, left: 20, bottom: 14, right: 20))
        panel.accessoryView = v
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        panel.directoryURL = main.deletingLastPathComponent()
        panel.nameFieldStringValue = main.deletingPathExtension().lastPathComponent + ".pdf"
        panel.prompt = "Export"
        formatChanged()
        compareVersions()
        panel.beginSheetModal(for: window) { [self] r in
            guard r == .OK, let u = panel.url else {
                Self.current = nil
                return
            }
            DispatchQueue.main.async { self.export(to: u) }
        }
    }
    private func fill(standards all: [String]) {
        let old = standard.selectedItem?.representedObject as? String
        standard.removeAllItems()
        standard.addItem(withTitle: "Default")
        for s in all {
            standard.addItem(withTitle: Self.title(s))
            standard.lastItem!.representedObject = s
            if s == old { standard.select(standard.lastItem) }
        }
    }
    static func title(_ s: String) -> String {
        s.hasPrefix("a-") ? "PDF/A-" + s.dropFirst(2) : s.hasPrefix("ua-") ? "PDF/UA-" + s.dropFirst(3) : "PDF " + s
    }
    @objc private func formatChanged() {
        let f = Format.allCases[format.indexOfSelectedItem]
        grid.row(at: 2).isHidden = f != .png
        grid.row(at: 3).isHidden = f != .pdf
        panel.allowedContentTypes = [f == .pdf ? .pdf : f == .svg ? .svg : .png]
    }
    /// Asks the installed `typst` what it can do, and whether it matches the preview.
    private func compareVersions() {
        Self.run(program, ["compile", "--help"], in: root) { [weak self] _, s in
            let r = s.range(of: "--pdf-standard")
            if let self, let r {
                let all = Self.values(String(s[r.upperBound...]))
                if !all.isEmpty { fill(standards: all) }
            }
        }
        guard let k = ServerKind.named("tinymist"), case .command(let c) = Toolbox.shared.availability(k) else {
            return
        }
        Self.run(program, ["--version"], in: root) { [weak self] _, mine in
            guard let self else { return }
            Self.run(c[0], ["--version"], in: root) { [weak self] _, theirs in
                guard let self, let a = Self.version(in: mine),
                    let b = theirs.split(separator: "\n").first(where: { $0.lowercased().contains("typst version") })
                        .flatMap({ Self.version(in: String($0)) }), a != b
                else { return }
                warning.stringValue =
                    "The preview uses Typst \(b), but this exports with \(a).\nThe result may look different."
                warning.isHidden = false
                grid.row(at: 4).isHidden = false
            }
        }
    }
    /// The values an option's help lists, either inline or one per line.
    static func values(_ help: String) -> [String] {
        let part =
            help.range(of: #"\n\s*(-\w, )?--\w"#, options: .regularExpression).map { String(help[..<$0.lowerBound]) }
            ?? help
        let r = try! NSRegularExpression(pattern: #"(?m)(?:^\s*-\s+|[\[ ,])((?:a-|ua-)?\d(?:\.\d)?[a-z]?)(?=[:,\]])"#)
        let n = part as NSString
        return r.matches(in: part, range: .init(location: 0, length: n.length)).map {
            n.substring(with: $0.range(at: 1))
        }
    }
    private func fail(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.beginSheetModal(for: window)
    }
    private func export(to u: URL) {
        Self.current = nil
        options = .init(
            format: Format.allCases[format.indexOfSelectedItem], pages: pagesField.stringValue,
            scale: Double(scale.selectedTag()), standard: standard.selectedItem?.representedObject as? String)
        guard Self.pages(options.pages) != nil else {
            fail("“\(options.pages)” is not a list of pages.", "Write pages like 1-3, 5 or 9-.")
            return
        }
        let folder: URL
        do {
            folder = try FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: u, create: true)
        } catch {
            fail("Typst could not export \(main.lastPathComponent).", error.localizedDescription)
            return
        }
        Self.run(
            program, Self.arguments(main, to: folder.appending(path: u.lastPathComponent), root: root, options),
            in: root
        ) { [self] code, text in
            defer { try? FileManager.default.removeItem(at: folder) }
            guard code == 0 else {
                fail(
                    "Typst could not export \(main.lastPathComponent).",
                    String(
                        text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                            .prefix(1200)))
                return
            }
            do {
                try Self.place(Self.made(folder), at: u) { old in
                    let a = NSAlert()
                    a.messageText =
                        old.count == 1 ? "Replace \(old[0])?" : "Replace \(old[0]) and \(old.count - 1) more?"
                    a.informativeText = "Pictures from an earlier export have the same names."
                    a.addButton(withTitle: "Replace")
                    a.addButton(withTitle: "Cancel")
                    return a.runModal() == .alertFirstButtonReturn
                }
            } catch { fail("Typst could not export \(main.lastPathComponent).", error.localizedDescription) }
        }
    }
}

extension ProjectWindow {
    /// The Typst file to export: the project's main file, or the one in front.
    var typstTarget: URL? {
        let d = activePane.editor?.document ?? activePane.preview?.document
        guard d?.language?.id == "typst", let u = d?.url else { return nil }
        return root.flatMap(State.shared.typstMain) ?? u
    }
    @objc func exportTypst(_ s: Any?) {
        guard let main = typstTarget, let window else {
            NSSound.beep()
            return
        }
        autosaveAll()
        Toolbox.shared.whenReady { [weak self] _ in
            guard let self else { return }
            if case .command(let c) = Toolbox.shared.availability(.typst) {
                TypstExport(main, root: root ?? main.deletingLastPathComponent(), program: c[0], window: window).ask()
                return
            }
            let a = NSAlert()
            if Toolbox.shared.installing["typst"] != nil {
                a.messageText = "Typst is still being installed."
                a.informativeText = "Export again in a moment."
                a.runModal()
                return
            }
            a.messageText = "Exporting needs the typst command."
            a.informativeText =
                (Toolbox.shared.failures["typst"].map { "The last try failed: \($0)\n\n" } ?? "")
                + "Pluto can download it from Typst’s releases on GitHub. The status bar shows the progress."
            a.addButton(withTitle: "Install")
            a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn { Toolbox.shared.install([.typst]) }
        }
    }
    /// Chooses the file that previews and exports start from, or goes back to the file in front.
    func setTypstMain(_ u: URL?) {
        guard let root else { return }
        State.shared.setTypstMain(root, u)
        intelligence?.pinTypst()
        for w in [self] {
            w.allPanes.flatMap(\.tabs).compactMap { $0.view as? PreviewView }.filter(\.isTypst).forEach {
                $0.typst.mainChanged()
            }
        }
    }
}
extension Server {
    func command(_ c: String, _ arguments: [Any], then: @escaping (JSON?) -> Void) {
        ask("workspace/executeCommand", ["command": c, "arguments": arguments], then: then)
    }
}
extension Intelligence {
    func pinTypst() {
        if let s = servers["tinymist"], s.phase == .ready {
            s.command("tinymist.pinMain", [State.shared.typstMain(root)?.path ?? NSNull()]) { _ in }
        }
    }
}
extension PreviewView {
    // The text size shortcuts change only the preview while it has the focus.
    @objc func fontBigger(_ s: Any?) { magnify(1) }
    @objc func fontSmaller(_ s: Any?) { magnify(-1) }
    @objc func fontReset(_ s: Any?) { magnify(0) }
    private func magnify(_ d: Int) {
        if isTypst {
            typst.zoom(d)
        } else {
            web.pageZoom = d == 0 ? 1 : max(0.5, min(3, web.pageZoom * (d > 0 ? 1.1 : 1 / 1.1)))
        }
    }
}
