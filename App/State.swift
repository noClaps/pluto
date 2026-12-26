import AppKit

/// Everything that comes back after quitting.
final class State {
    struct TabState: Codable {
        var path: String?, text: String?, name: String?, query: String?, mode: String?, preview: Bool?, source: Bool?,
            language: String?, temporary = false, cursor = 0
    }
    struct PaneState: Codable {
        var vertical: Bool?, sizes: [Double]?, children: [PaneState]?, tabs: [TabState]?, active: Int?, focused: Bool?
    }
    struct WindowState: Codable {
        var root: String?
        var frame: String
        var sidebarHidden: Bool = false
        var sidebarWidth: Double = 240
        var panes: PaneState
        var recent: [String] = []
        var expanded: [String] = []
        var terminalShown: Bool?, terminalHeight: Double?
    }
    private struct File: Codable {
        var recents: [String] = [], windows: [WindowState] = [], trusted: [String: Bool]?, declined: [String]?,
            typstMain: [String: String]?, languages: [String: String]?
    }

    static let shared = State()
    static let folder =
        ProcessInfo.processInfo.environment["PLUTO_STATE"].map { URL(filePath: $0) }
        ?? URL.applicationSupportDirectory.appending(path: "Pluto")
    /// Of crashes and of language servers. Console shows this folder too.
    static let logs =
        ProcessInfo.processInfo.environment["PLUTO_STATE"].map { URL(filePath: $0).appending(path: "logs") }
        ?? URL.libraryDirectory.appending(path: "Logs/Pluto")
    private var file = File(), pending = false
    private var url: URL { Self.folder.appending(path: "state.json") }
    private init() {
        if let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: d) { file = f }
    }

    var windows: [WindowState] { file.windows }
    var recents: [URL] {
        file.recents.map { URL(filePath: $0, directoryHint: .isDirectory) }.filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }
    func opened(_ u: URL) {
        file.recents.removeAll { $0 == u.path }
        file.recents.insert(u.path, at: 0)
        file.recents = Array(file.recents.prefix(30))
        save()
    }
    /// Nil until the user has decided about exactly this folder.
    func isTrusted(_ u: URL) -> Bool? { file.trusted?[u.path] }
    func trust(_ u: URL, _ on: Bool) {
        file.trusted = (file.trusted ?? [:]).merging([u.path: on]) { $1 }
        save()
    }
    /// The Typst file a project's preview and export start from.
    func typstMain(_ root: URL) -> URL? {
        file.typstMain?[root.path].map { URL(filePath: $0) }.flatMap {
            FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
        }
    }
    func setTypstMain(_ root: URL, _ u: URL?) {
        file.typstMain = (file.typstMain ?? [:]).filter { $0.key != root.path }
        if let u { file.typstMain![root.path] = u.path }
        save()
    }
    /// The language the user picked for a file, empty for plain text.
    func language(_ u: URL) -> String? { file.languages?[u.path] }
    func setLanguage(_ u: URL, _ id: String?) {
        guard file.languages?[u.path] != id else { return }
        file.languages = (file.languages ?? [:]).filter { $0.key != u.path }
        if let id { file.languages![u.path] = id }
        save()
    }
    /// A file or folder moved, and the languages picked for what is in it go along.
    func moved(_ from: URL, to: URL) {
        let from = from.real
        let to = to.real.path
        let gone = (file.languages ?? [:]).filter { $0.key == from.path || $0.key.hasPrefix(from.path + "/") }
        guard !gone.isEmpty else { return }
        for p in gone.keys { file.languages![p] = nil }
        for (p, id) in gone {
            let new = URL(filePath: to + p.dropFirst(from.path.count))
            if Language.isKept(from: URL(filePath: p), to: new) { file.languages![new.path] = id }
        }
        save()
    }
    /// Language servers the user did not want.
    func declined(_ id: String) -> Bool { file.declined?.contains(id) ?? false }
    func decline(_ ids: [String]) {
        file.declined = Array(Set((file.declined ?? []) + ids)).sorted()
        save()
    }
    func accept(_ id: String) {
        file.declined?.removeAll { $0 == id }
        save()
    }
    /// Saves shortly after a change, so a crash loses little.
    func changed() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            guard pending else { return }
            capture()
        }
    }
    func capture() {
        pending = false
        let w = AppDelegate.shared.windows
        if !w.isEmpty { file.windows = w.map(\.state) }
        save()
    }
    private func save() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(file) { try? d.write(to: url, options: .atomic) }
    }
}
