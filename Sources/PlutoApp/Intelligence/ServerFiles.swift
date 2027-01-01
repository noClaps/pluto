import Foundation

/// Where servers keep their own files, such as caches and logs, so that they don't end up all over the user's home.
enum ServerFiles {
    static let folder = State.folder.appending(path: "server-files")

    /// What to start a server with. Its settings are still read from the user's home.
    static func environment(
        ownHome: Bool, folder: URL = folder, home: URL? = nil,
        from current: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let fm = FileManager.default
        let home = home ?? URL(filePath: current["HOME"] ?? NSHomeDirectory())
        let cache = folder.appending(path: "cache")
        let state = folder.appending(path: "state")
        // Not every program makes the folders it is told to use.
        for f in [cache, state] { try? fm.createDirectory(at: f, withIntermediateDirectories: true) }
        var e = [
            "XDG_CACHE_HOME": cache.path, "XDG_STATE_HOME": state.path,
            "TYPST_PACKAGE_CACHE_PATH": cache.appending(path: "typst/packages").path,
        ]
        guard ownHome else { return e }
        let own = folder.appending(path: "home")
        try? fm.createDirectory(at: own, withIntermediateDirectories: true)
        for name in [".gitconfig", ".netrc", ".npmrc"] {
            let link = own.appending(path: name)
            let real = home.appending(path: name)
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == real.path { continue }
            try? fm.removeItem(at: link)
            try? fm.createSymbolicLink(at: link, withDestinationURL: real)
        }
        e["HOME"] = own.path
        e["XDG_CONFIG_HOME"] = current["XDG_CONFIG_HOME"] ?? home.appending(path: ".config").path
        // Go's settings, and the modules it has downloaded, which the user's own builds need as well.
        let go = current["GOENV"] ?? home.appending(path: "Library/Application Support/go/env").path
        e["GOENV"] = go
        let set = (try? String(contentsOfFile: go, encoding: .utf8))?.split(separator: "\n") ?? []
        if current["GOPATH"] == nil, !set.contains(where: { $0.hasPrefix("GOPATH=") }) {
            e["GOPATH"] = home.appending(path: "go").path
        }
        return e
    }
}
