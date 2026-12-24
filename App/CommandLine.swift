import AppKit

/// The `pluto` command. It hands what it was given to the running app through a socket, and starts the app when there is none.
enum Command {
    struct Item: Codable, Equatable { var path: String, line: Int?, column: Int? }
    struct Request: Codable { var items: [Item], wait: Bool }
    static let usage = """
        Usage: pluto [--wait] [folder | file | file:line | file:line:column]…

          --wait, -w   Return once the files are closed, for example: git config --global core.editor "pluto --wait"
          --help, -h   Show this
        """
    /// Socket paths have to be short.
    static let socket: String = {
        let p = State.folder.appending(path: "pluto.sock").path
        return p.utf8.count < 100
            ? p
            : NSTemporaryDirectory()
                + "pluto-\(UInt32(truncatingIfNeeded: p.utf8.reduce(5381 as UInt64) { $0 &* 33 &+ UInt64($1) })).sock"
    }()

    private static func say(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
    /// `file:22:5` names a place in a file, unless a file is really called that.
    static func item(_ s: String, in folder: String = FileManager.default.currentDirectoryPath) -> Item? {
        func at(_ p: String) -> String? {
            let u = URL(filePath: p, relativeTo: URL(filePath: folder, directoryHint: .isDirectory)).standardizedFileURL
            return FileManager.default.fileExists(atPath: u.path) ? u.path : nil
        }
        if let p = at(s) { return .init(path: p, line: nil, column: nil) }
        var parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        var n: [Int] = []
        while parts.count > 1, n.count < 2, let last = parts.last, last.isEmpty || Int(last) != nil {
            if let i = Int(last) { n.insert(i, at: 0) }
            parts.removeLast()
        }
        return at(parts.joined(separator: ":")).map { .init(path: $0, line: n.first, column: n.count > 1 ? n[1] : nil) }
    }
    /// Runs the command and returns its exit code.
    static func run(_ arguments: [String]) -> Int32 {
        var r = Request(items: [], wait: false)
        var names = false
        for a in arguments {
            switch a {
            case "--" where !names: names = true
            case "--wait" where !names, "-w" where !names: r.wait = true
            case "--help" where !names, "-h" where !names:
                print(usage)
                return 0
            case _ where a.hasPrefix("-") && !names:
                say("pluto: \(a) is not an option.\n\n" + usage)
                return 2
            default:
                guard let i = item(a) else {
                    say("pluto: \(a) does not exist.")
                    return 1
                }
                r.items.append(i)
            }
        }
        let app = Bundle.main.bundlePath
        let isApp = app.hasSuffix(".app")
        // Asking macOS to open the app also brings it forward, which an app may not do by itself.
        func open() {
            guard isApp else { return }
            let p = Process()
            p.executableURL = URL(filePath: "/usr/bin/open")
            p.arguments = ["-a", app]
            try? p.run()
            p.waitUntilExit()
        }
        var s = connect()
        if s < 0 {
            open()
            let end = Date() + 15
            while isApp, s < 0, Date() < end {
                usleep(50_000)
                s = connect()
            }
        } else {
            open()
        }
        guard s >= 0 else {
            say("pluto: Pluto did not start.")
            return 1
        }
        write(s, try! JSONEncoder().encode(r) + [10])
        while let l = line(s) {
            if l == "done" { return 0 }
            if l == "open", !r.wait { return 0 }
        }
        say("pluto: Pluto stopped before the files were closed.")
        return 1
    }

    // MARK: Socket
    static func address<T>(_ f: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &a.sun_path) { b in
            socket.utf8.prefix(b.count - 1).enumerated().forEach { b[$0] = $1 }
        }
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
    static func connect() -> Int32 {
        let s = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if address({ Darwin.connect(s, $0, $1) }) != 0 {
            close(s)
            return -1
        }
        return s
    }
    static func write(_ s: Int32, _ d: Data) {
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        d.withUnsafeBytes { b in
            var n = 0
            while n < b.count {
                let k = Darwin.write(s, b.baseAddress! + n, b.count - n)
                if k <= 0 { return }
                n += k
            }
        }
    }
    static func line(_ s: Int32) -> String? {
        var out: [UInt8] = []
        var c: UInt8 = 0
        while read(s, &c, 1) == 1 {
            if c == 10 { return String(decoding: out, as: UTF8.self) }
            out.append(c)
            if out.count > 1_000_000 { return nil }
        }
        return nil
    }
}

/// The app's end of the `pluto` command. Used from the main thread.
final class CommandServer {
    static let shared = CommandServer()
    private var listener: Int32 = -1, waiting: [(socket: Int32, paths: Set<String>)] = [], timer: Timer?
    var windows: () -> [ProjectWindow] = { AppDelegate.shared.windows }
    var open: ([Command.Item]) -> Void = { AppDelegate.shared.open($0) }
    func start() {
        // A second Pluto leaves the first one's socket alone.
        let live = Command.connect()
        if live >= 0 {
            close(live)
            return
        }
        unlink(Command.socket)
        try? FileManager.default.createDirectory(at: State.folder, withIntermediateDirectories: true)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)
        // Only this user may connect.
        let mask = umask(0o177)
        let bound = Command.address { bind(s, $0, $1) }
        umask(mask)
        guard bound == 0, listen(s, 8) == 0 else {
            close(s)
            return
        }
        listener = s
        Thread.detachNewThread {
            while true {
                let c = accept(s, nil, nil)
                guard c >= 0 else {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                _ = fcntl(c, F_SETFD, FD_CLOEXEC)
                DispatchQueue.global().async {
                    guard let l = Command.line(c),
                        let r = try? JSONDecoder().decode(Command.Request.self, from: Data(l.utf8))
                    else {
                        close(c)
                        return
                    }
                    DispatchQueue.main.async { self.take(r, c) }
                }
            }
        }
    }
    private func take(_ r: Command.Request, _ c: Int32) {
        open(r.items)
        Command.write(c, Data("open\n".utf8))
        guard r.wait, !r.items.isEmpty else {
            close(c)
            return
        }
        waiting.append(
            (c, Set(r.items.map { URL(filePath: $0.path).standardizedFileURL.resolvingSymlinksInPath().path })))
        if timer == nil {
            timer = .scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.check() }
        }
    }
    /// Lets go of every command whose files are closed everywhere.
    private func check() {
        let shown = Set(
            windows().flatMap { w in
                [w.root?.path].compactMap { $0 } + w.allPanes.flatMap(\.tabs).compactMap { $0.url?.path }
            })
        for w in waiting where w.paths.isDisjoint(with: shown) { finish(w.socket) }
        waiting.removeAll { $0.paths.isDisjoint(with: shown) }
        if waiting.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }
    private func finish(_ s: Int32) {
        Command.write(s, Data("done\n".utf8))
        close(s)
    }
    /// Quitting saved the files, so whoever waits may go on.
    func stop() {
        waiting.forEach { finish($0.socket) }
        waiting = []
        timer?.invalidate()
        timer = nil
        if listener >= 0 {
            close(listener)
            unlink(Command.socket)
            listener = -1
        }
    }
}

/// Puts the `pluto` command where the shell finds it.
enum CommandInstaller {
    enum Outcome: Equatable { case done, taken(String) }
    static func install(_ script: URL, home: URL = .homeDirectory) throws -> Outcome {
        let fm = FileManager.default
        let bin = home.appending(path: ".local/bin")
        let at = bin.appending(path: "pluto")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        if let old = try? fm.destinationOfSymbolicLink(atPath: at.path) {
            guard old.hasSuffix("/Contents/Resources/pluto") || old == script.path else { return .taken(at.path) }
            try fm.removeItem(at: at)
        } else if fm.fileExists(atPath: at.path) {
            return .taken(at.path)
        }
        try fm.createSymbolicLink(at: at, withDestinationURL: script)
        return .done
    }
    static func isOnPath(_ path: String, home: URL = .homeDirectory) -> Bool {
        let bin = home.appending(path: ".local/bin").path
        return path.split(separator: ":").contains { ($0.hasSuffix("/") ? String($0.dropLast()) : String($0)) == bin }
    }
    /// The file the user's shell reads, and the line that adds the folder.
    static func setup(_ shell: String, home: URL = .homeDirectory) -> (file: URL, line: String) {
        switch shell {
        case "fish": (home.appending(path: ".config/fish/config.fish"), "fish_add_path ~/.local/bin")
        case "bash": (home.appending(path: ".bash_profile"), #"export PATH="$HOME/.local/bin:$PATH""#)
        default: (home.appending(path: ".zshrc"), #"export PATH="$HOME/.local/bin:$PATH""#)
        }
    }
}
extension AppDelegate {
    @objc func installCommand(_ s: Any?) {
        guard let script = Resources.url("pluto") else { return }
        let a = NSAlert()
        do {
            if case .taken(let p) = try CommandInstaller.install(script) {
                a.messageText = "Something else is already at \((p as NSString).abbreviatingWithTildeInPath)."
                a.informativeText = "Move it away, then try again."
                a.runModal()
                return
            }
        } catch {
            NSApp.presentError(error)
            return
        }
        Toolbox.shared.whenReady { path in
            a.messageText = "The pluto command is installed."
            a.informativeText =
                "Try “pluto .” in a terminal, or “pluto file:22”. With --wait it returns once the file is closed."
            guard !CommandInstaller.isOnPath(path) else {
                a.runModal()
                return
            }
            let (file, line) = CommandInstaller.setup(Ghostty.shell)
            let name = (file.path as NSString).abbreviatingWithTildeInPath
            a.informativeText =
                "Your shell does not look in ~/.local/bin yet. Add this line to \(name), then open a new terminal:\n\n\(line)"
            a.addButton(withTitle: "Copy Line and Open \(name)")
            a.addButton(withTitle: "Not Now")
            guard a.runModal() == .alertFirstButtonReturn else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
            if !FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data().write(to: file)
            }
            self.open([file])
        }
    }
    /// What the `pluto` command asked for. Without anything, Pluto only comes forward.
    func open(_ items: [Command.Item]) {
        for i in items {
            open([URL(filePath: i.path)])
            if let l = i.line {
                windows.first {
                    $0.window?.isKeyWindow ?? false
                        || $0.activePane.tab?.url?.path == URL(filePath: i.path).resolvingSymlinksInPath().path
                }?.activePane.editor?.reveal(line: max(0, l - 1), column: max(0, (i.column ?? 1) - 1))
            }
        }
        NSApp.activate()
    }
}
