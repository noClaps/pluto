// Draws formulas for Pluto. Starting a web view holds up the main thread for a third of a second, so it happens in this
// process instead of the editor's. Reads one request per line and answers each with one line, until its input ends.
import AppKit
import WebKit

struct Request: Decodable {
    struct Formula: Decodable { var tex: String, display: Bool }
    var size: Double, dark: Bool, list: [Formula]
}
struct Picture: Encodable { var png: Data, width: Double, height: Double, baseline: Double }

final class Painter: NSObject, WKNavigationDelegate {
    let web = WKWebView(frame: .init(x: 0, y: 0, width: 900, height: 400)), folder: URL
    var ready = false, busy = false, waiting: [Request] = []
    init(_ f: URL) {
        folder = f
        super.init()
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        load()
    }
    func load() {
        ready = false
        web.loadFileURL(folder.appending(path: "batch.html"), allowingReadAccessTo: folder)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        ready = true
        next()
    }
    /// Pluto starts a new helper and asks again.
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { exit(1) }
    func answer(_ all: [Picture?]) {
        FileHandle.standardOutput.write((try! JSONEncoder().encode(all)) + [10])
        busy = false
        next()
    }
    func next() {
        guard ready, !busy, !waiting.isEmpty else { return }
        busy = true
        let r = waiting.removeFirst()
        let none = [Picture?](repeating: nil, count: r.list.count)
        web.callAsyncJavaScript(
            "return batch(list, size, color)",
            arguments: [
                "list": r.list.map { ["tex": $0.tex, "display": $0.display] as [String: Any] }, "size": r.size,
                "color": r.dark ? "#dfdfe0" : "#000",
            ], in: nil, in: .page
        ) { [self] result in
            guard case .success(let v) = result, let rows = v as? [Any], rows.count == r.list.count else {
                answer(none)
                return
            }
            let boxes = rows.map { ($0 as? [Double]).flatMap { $0.count == 5 ? $0 : nil } }
            let w = boxes.compactMap { $0.map { $0[0] + $0[2] } }.max() ?? 0
            let h = boxes.compactMap { $0.map { $0[1] + $0[3] } }.max() ?? 0
            guard w > 0, h > 0 else {
                answer(none)
                return
            }
            web.frame.size = .init(width: min(3000, ceil(w) + 2), height: min(8000, ceil(h) + 2))
            let size = web.frame.size
            web.takeSnapshot(with: nil) { [self] i, _ in
                guard let c = i?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    answer(none)
                    return
                }
                let k = CGFloat(c.width) / size.width
                answer(
                    boxes.map { b in
                        guard let b,
                            let cut = c.cropping(
                                to: CGRect(x: b[0] * k, y: b[1] * k, width: b[2] * k, height: b[3] * k).integral),
                            let png = NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:])
                        else { return nil }
                        return Picture(png: png, width: b[2], height: b[3], baseline: b[4])
                    })
            }
        }
    }
}

guard CommandLine.arguments.count == 2 else { exit(2) }
NSApplication.shared.setActivationPolicy(.prohibited)
let painter = Painter(URL(filePath: CommandLine.arguments[1]))
Thread.detachNewThread {
    while let line = readLine() {
        if let r = try? JSONDecoder().decode(Request.self, from: Data(line.utf8)) {
            DispatchQueue.main.async {
                painter.waiting.append(r)
                painter.next()
            }
        }
    }
    exit(0)  // Pluto has quit
}
NSApplication.shared.run()
