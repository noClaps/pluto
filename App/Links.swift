import AppKit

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
