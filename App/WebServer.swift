import AppKit
import Network
import UniformTypeIdentifiers

/// Serves a folder's files over HTTP as they are on disk, to this Mac only.
final class WebServer {
    /// Opens an address in the default browser.
    static var openInBrowser: (URL) -> Void = { NSWorkspace.shared.open($0) }
    struct NoPort: LocalizedError {
        var errorDescription: String? { "The folder could not be served, since no port from 8000 to 8099 is free." }
    }

    /// What is served. It follows the folder when it is renamed in the sidebar.
    var folder: URL { didSet { queue.async { [folder] in self.served = folder } } }
    private(set) var port: UInt16 = 0
    var address: URL { URL(string: "http://localhost:\(port)/")! }
    /// The project, which links may lead to.
    private let project: URL
    private let queue = DispatchQueue(label: "web server")
    // Only used on the queue.
    private var served: URL
    private var listeners: [NWListener] = []
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(_ f: URL, project p: URL) {
        folder = f
        served = f
        project = p
    }

    // MARK: Starting and stopping
    /// Listens on the first free port from 8000. Calls back on the main thread, unless it was stopped before that.
    func start(_ done: @escaping (Error?) -> Void) {
        queue.async { [self] in listen(8000, done) }
    }
    func stop() {
        queue.async { [self] in
            isStopped = true
            listeners.forEach { $0.cancel() }
            connections.values.forEach { $0.cancel() }
            listeners = []
            connections = [:]
        }
    }
    private var isStopped = false
    private func listen(_ port: UInt16, _ done: @escaping (Error?) -> Void) {
        guard !isStopped else { return }
        guard port < 8100 else {
            DispatchQueue.main.async { done(NoPort()) }
            return
        }
        // Ports can be shared below, or a server that was just stopped would leave its own taken for a while. So
        // someone else who listens there has to be looked for.
        if Self.isTaken(port) { return listen(port + 1, done) }
        var waiting = 2
        var failed = false
        // Browsers try both for `localhost`. Nothing outside this Mac can reach either.
        for host in [NWEndpoint.Host.ipv4(.loopback), .ipv6(.loopback)] {
            let p = NWParameters.tcp
            p.requiredLocalEndpoint = .hostPort(host: host, port: .init(rawValue: port)!)
            p.allowLocalEndpointReuse = true
            func next() {
                guard !failed else { return }
                failed = true
                listeners.forEach { $0.cancel() }
                listeners = []
                listen(port + 1, done)
            }
            guard let l = try? NWListener(using: p) else { return next() }
            listeners.append(l)
            l.newConnectionHandler = { [weak self] in self?.accept($0) }
            l.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    waiting -= 1
                    guard waiting == 0, !failed else { return }
                    DispatchQueue.main.async {
                        self?.port = port
                        done(nil)
                    }
                case .failed, .waiting: if waiting > 0 { next() }
                default: break
                }
            }
            l.start(queue: queue)
        }
    }
    private static func isTaken(_ port: UInt16) -> Bool {
        var four = sockaddr_in()
        four.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        four.sin_family = sa_family_t(AF_INET)
        four.sin_port = port.bigEndian
        four.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var six = sockaddr_in6()
        six.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        six.sin6_family = sa_family_t(AF_INET6)
        six.sin6_port = port.bigEndian
        six.sin6_addr = in6addr_loopback
        func answers<A>(_ a: A, _ family: Int32) -> Bool {
            let s = socket(family, SOCK_STREAM, 0)
            defer { close(s) }
            return withUnsafeBytes(of: a) {
                connect(s, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) == 0
            }
        }
        return answers(four, AF_INET) || answers(six, AF_INET6)
    }

    // MARK: Requests
    private func accept(_ c: NWConnection) {
        connections[ObjectIdentifier(c)] = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let c else { return }
            switch state {
            case .failed: c.cancel()
            case .cancelled: self?.connections[ObjectIdentifier(c)] = nil
            default: break
            }
        }
        c.start(queue: queue)
        read(c, Data())
    }
    private func read(_ c: NWConnection, _ before: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, ended, error in
            let all = before + (data ?? Data())
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                self?.answer(c, String(decoding: all[..<end.lowerBound], as: UTF8.self))
            } else if ended || error != nil || all.count > 1 << 16 {
                c.cancel()
            } else {
                self?.read(c, all)
            }
        }
    }
    private func answer(_ c: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let colon = l.firstIndex(of: ":") else { continue }
            headers[l[..<colon].lowercased()] = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard first.count == 3 else { return reply(c, "400 Bad Request") }
        let isHead = first[0] == "HEAD"
        guard isHead || first[0] == "GET" else {
            return reply(c, "405 Method Not Allowed", ["Allow: GET, HEAD"])
        }
        // A website can point its own name at this Mac to read what is here. The browser still sends that name.
        let host = (headers["host"] ?? "").lowercased().replacing(#/:\d+$/#, with: "")
        guard ["localhost", "127.0.0.1", "[::1]"].contains(host) || host.hasSuffix(".localhost") else {
            return reply(c, "403 Forbidden", isHead: isHead)
        }
        let target = first[1].prefix { $0 != "?" && $0 != "#" }
        guard target.hasPrefix("/"), let path = String(target).removingPercentEncoding, !path.contains("\0") else {
            return reply(c, "400 Bad Request", isHead: isHead)
        }
        let parts = path.split(separator: "/").filter { $0 != "." }
        guard !parts.contains(".."), var file = inside(parts.reduce(served) { $0.appending(path: String($1)) }) else {
            return reply(c, "404 Not Found", isHead: isHead)
        }
        var isFolder: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder)
        // `/about` is about.html, unless there is a file of that name or a folder with a page of its own.
        if !exists || isFolder.boolValue, !path.hasSuffix("/"), let last = parts.last,
            !FileManager.default.fileExists(atPath: file.appending(path: "index.html").path),
            let page = inside(
                parts.dropLast().reduce(served) { $0.appending(path: String($1)) }.appending(path: last + ".html")),
            (try? page.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false
        {
            return send(c, page, headers["range"], isHead)
        }
        guard exists else {
            return reply(c, "404 Not Found", isHead: isHead)
        }
        if isFolder.boolValue {
            // Without the slash, links on the page would start from the folder above.
            guard path.hasSuffix("/") else {
                let to = "/" + parts.map { Self.escaped(String($0)) + "/" }.joined()
                return reply(c, "301 Moved Permanently", ["Location: \(to)"], isHead: isHead)
            }
            guard let index = inside(file.appending(path: "index.html")),
                FileManager.default.fileExists(atPath: index.path)
            else {
                let page = Self.list(file, isTop: parts.isEmpty)
                return reply(c, "200 OK", ["Content-Type: text/html; charset=utf-8"], Data(page.utf8), isHead: isHead)
            }
            file = index
        } else if path.hasSuffix("/") {
            return reply(c, "404 Not Found", isHead: isHead)
        }
        send(c, file, headers["range"], isHead)
    }
    /// Where a file really is, unless links lead out of both the served folder and the project. Otherwise a page in a
    /// downloaded project could read the user's other files through a link.
    private func inside(_ u: URL) -> URL? {
        let real = u.resolvingSymlinksInPath().path
        let isInside = [served, project].contains {
            let top = $0.resolvingSymlinksInPath().path
            return real == top || real.hasPrefix(top == "/" ? "/" : top + "/")
        }
        return isInside ? URL(filePath: real) : nil
    }
    private static func escaped(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.intersection(.init(charactersIn: "\0"..."\u{7f}"))
            .union(.init(charactersIn: "-._~"))) ?? s
    }

    // MARK: Answers
    /// Without a body, the page says what went wrong.
    private func reply(
        _ c: NWConnection, _ status: String, _ headers: [String] = [], _ body: Data? = nil, isHead: Bool = false
    ) {
        let content = body ?? Data((status + "\n").utf8)
        let type = body == nil ? ["Content-Type: text/plain; charset=utf-8"] : []
        let data = Self.head(status, headers + type + ["Content-Length: \(content.count)"])
        finish(c, isHead ? data : data + content)
    }
    private static func head(_ status: String, _ headers: [String]) -> Data {
        // Never kept by the browser, so a reload always shows what is on disk.
        let all = ["HTTP/1.1 \(status)"] + headers + ["Cache-Control: no-store", "Connection: close"]
        return Data((all.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }
    private func finish(_ c: NWConnection, _ data: Data?) {
        c.send(
            content: data, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in c.cancel() })
    }
    private func send(_ c: NWConnection, _ file: URL, _ range: String?, _ isHead: Bool) {
        // Reading something that is not a plain file, such as a pipe, could wait forever.
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false,
            let handle = try? FileHandle(forReadingFrom: file), let size = try? handle.seekToEnd()
        else { return reply(c, "403 Forbidden", isHead: isHead) }
        try? handle.seek(toOffset: 0)
        var headers = ["Content-Type: \(Self.type(file, handle))", "Accept-Ranges: bytes"]
        var part = 0..<size
        var status = "200 OK"
        // Safari only plays video that comes in parts.
        if let range, let asked = Self.part(range, of: size) {
            guard let asked else {
                return reply(c, "416 Range Not Satisfiable", ["Content-Range: bytes */\(size)"], isHead: isHead)
            }
            part = asked
            status = "206 Partial Content"
            headers.append("Content-Range: bytes \(part.lowerBound)-\(part.upperBound - 1)/\(size)")
        }
        headers.append("Content-Length: \(part.count)")
        let head = Self.head(status, headers)
        if isHead || part.isEmpty { return finish(c, head) }
        try? handle.seek(toOffset: part.lowerBound)
        c.send(
            content: head,
            completion: .contentProcessed { [weak self] in
                if $0 == nil { self?.stream(c, handle, UInt64(part.count)) } else { c.cancel() }
            })
    }
    /// Sends a piece at a time, so that large files don't have to fit in memory.
    private func stream(_ c: NWConnection, _ handle: FileHandle, _ left: UInt64) {
        guard let data = try? handle.read(upToCount: Int(min(left, 1 << 20))), !data.isEmpty else { return c.cancel() }
        let rest = left - UInt64(data.count)
        if rest == 0 { return finish(c, data) }
        c.send(
            content: data,
            completion: .contentProcessed { [weak self] in
                if $0 == nil { self?.stream(c, handle, rest) } else { c.cancel() }
            })
    }
    /// `bytes=a-b`, `bytes=a-` or `bytes=-n`. Nothing if it is something else, which means the whole file, and nothing
    /// inside if it is outside the file.
    static func part(_ s: String, of size: UInt64) -> Range<UInt64>?? {
        guard let m = s.wholeMatch(of: #/bytes=(\d*)-(\d*)/#) else { return nil }
        switch (UInt64(m.1), UInt64(m.2)) {
        case (let a?, let b?):
            if b < a { return nil }
            return .some(a < size ? a..<min(b, size - 1) + 1 : nil)
        case (let a?, nil): return .some(a < size ? a..<size : nil)
        case (nil, let n?): return .some(n > 0 && size > 0 ? size - min(n, size)..<size : nil)
        case (nil, nil): return nil
        }
    }
    /// What the browser should take a file for.
    private static func type(_ file: URL, _ handle: FileHandle) -> String {
        let ext = file.pathExtension.lowercased()
        // Those macOS doesn't know, or takes for something else.
        let known = [
            "html": "text/html", "htm": "text/html", "css": "text/css", "js": "text/javascript",
            "mjs": "text/javascript", "json": "application/json", "map": "application/json",
            "webmanifest": "application/manifest+json", "wasm": "application/wasm", "xml": "application/xml",
            "xhtml": "application/xhtml+xml", "svg": "image/svg+xml", "woff": "font/woff", "woff2": "font/woff2",
            "ttf": "font/ttf", "otf": "font/otf", "webp": "image/webp", "avif": "image/avif",
            "bin": "application/octet-stream",
        ]
        if let t = known[ext] { return t.hasPrefix("text/") ? t + "; charset=utf-8" : t }
        // TypeScript is not a video. Text is shown instead of downloaded.
        let start = (try? handle.read(upToCount: 8192)) ?? Data()
        try? handle.seek(toOffset: 0)
        let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        let isMedia = ["image/", "audio/", "application/pdf"].contains { mime.hasPrefix($0) }
        return isMedia || start.contains(0) ? mime : "text/plain; charset=utf-8"
    }
    /// A page with what is in a folder that has no `index.html`.
    private static func list(_ folder: URL, isTop: Bool) -> String {
        func safe(_ s: String) -> String {
            s.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
        }
        let all =
            (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
        let rows = all.map { u in
            let isFolder =
                (try? u.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return (name: u.lastPathComponent, isFolder: isFolder)
        }.sorted {
            $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let links = rows.map { r in
            let slash = r.isFolder ? "/" : ""
            return "<li><a href=\"./\(escaped(r.name))\(slash)\">\(safe(r.name))\(slash)</a></li>"
        }
        let name = safe(folder.lastPathComponent)
        return """
            <!doctype html>
            <html lang="en">
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width">
            <title>\(name)</title>
            <style>
            :root { color-scheme: light dark; font: 14px/1.7 system-ui; }
            body { margin: 32px; }
            h1 { font-size: 17px; }
            ul { list-style: none; padding: 0; }
            a:not(:hover) { text-decoration: none; }
            </style>
            <h1>\(name)</h1>
            <ul>
            \(((isTop ? [] : ["<li><a href=\"../\">../</a></li>"]) + links).joined(separator: "\n"))
            </ul>
            </html>
            """
    }
}

/// The folders a window serves, in the status bar and the menus.
extension ProjectWindow {
    func server(for u: URL) -> WebServer? { webServers.first { $0.folder.path == u.path } }
    /// Starts serving a folder and opens it in the browser, or stops.
    func toggleServing(_ u: URL) {
        if let s = server(for: u) { return stopServing([s]) }
        guard let root else { return }
        let s = WebServer(u, project: root)
        webServers.append(s)
        s.start { [weak self] error in
            guard let self, webServers.contains(where: { $0 === s }) else { return }
            if let error {
                stopServing([s])
                report(error)
            } else {
                refreshStatus()
                WebServer.openInBrowser(s.address)
            }
        }
    }
    func stopServing(_ s: [WebServer]) {
        s.forEach { $0.stop() }
        webServers.removeAll { w in s.contains { $0 === w } }
        refreshStatus()
    }
    @objc func serveProject(_ s: Any?) { if let root { toggleServing(root) } }
    /// Short enough for the status bar. Nothing before the first one has its port.
    var servingStatus: String? {
        let on = webServers.filter { $0.port > 0 }
        return on.isEmpty ? nil : on.count == 1 ? "localhost:\(on[0].port)" : "\(on.count) folders served"
    }
    func servingMenu() -> NSMenu {
        let m = NSMenu()
        let on = webServers.filter { $0.port > 0 }
        func add(_ t: String, _ a: Selector, _ s: [WebServer]) {
            let i = m.addItem(withTitle: t, action: a, keyEquivalent: "")
            i.target = self
            i.representedObject = s
        }
        for s in on {
            if m.numberOfItems > 0 { m.addItem(.separator()) }
            m.addItem(.sectionHeader(title: "\(s.folder.lastPathComponent) – localhost:\(s.port)"))
            add("Open in Browser", #selector(openServed(_:)), [s])
            add("Copy Address", #selector(copyServed(_:)), [s])
            add("Stop Serving", #selector(stopServed(_:)), [s])
        }
        if on.count > 1 {
            m.addItem(.separator())
            add("Stop Serving All", #selector(stopServed(_:)), on)
        }
        return m
    }
    @objc private func openServed(_ i: NSMenuItem) {
        (i.representedObject as? [WebServer])?.forEach { WebServer.openInBrowser($0.address) }
    }
    @objc private func copyServed(_ i: NSMenuItem) {
        guard let s = (i.representedObject as? [WebServer])?.first else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s.address.absoluteString, forType: .string)
    }
    @objc private func stopServed(_ i: NSMenuItem) { stopServing(i.representedObject as? [WebServer] ?? []) }
}
