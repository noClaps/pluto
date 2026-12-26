import Foundation

/// The installed git program. It never runs what an untrusted project's own settings name.
struct Git {
    let program: String, path: String, trusted: Bool
    /// Nil when git is not installed. Until the user's PATH is known, it is the one that comes with Xcode.
    init?(trusted t: Bool) {
        let box = Toolbox.shared
        guard let p = box.path == nil ? "/usr/bin/git" : box.find("git") else { return nil }
        program = p
        path = box.path ?? "/usr/bin:/bin"
        trusted = t
    }
    /// Waits for it to finish, so not for the main thread. `files` is whether it reads or writes the project's files, which
    /// settings can name programs for. Errors are part of the answer when `errors` is set.
    func run(_ arguments: [String], in folder: URL, files: Bool = true, errors: Bool = false) -> (code: Int32, Data) {
        var settings: [(String, String)] = []
        if !trusted {
            settings = [
                ("core.hooksPath", "/dev/null"), ("core.fsmonitor", "false"), ("submodule.recurse", "false"),
            ]
            if files { settings += filters(in: folder) }
        }
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(filePath: program)
        p.arguments = arguments
        p.currentDirectoryURL = folder
        // A git that started Pluto, to have a message written, says which repository it is working on.
        var e = ProcessInfo.processInfo.environment.filter { k, _ in
            !["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_PREFIX", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY"]
                .contains(k)
        }
        e["PATH"] = path
        e["GIT_TERMINAL_PROMPT"] = "0"
        if !settings.isEmpty {
            // Missing objects would be fetched, which can run programs too.
            e["GIT_NO_LAZY_FETCH"] = "1"
            // Not with `-c`, which misreads names with “=”.
            e["GIT_CONFIG_COUNT"] = "\(settings.count)"
            for (i, s) in settings.enumerated() {
                e["GIT_CONFIG_KEY_\(i)"] = s.0
                e["GIT_CONFIG_VALUE_\(i)"] = s.1
            }
        }
        p.environment = e
        p.standardOutput = out
        p.standardError = errors ? out : FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, Data(error.localizedDescription.utf8)) }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, d)
    }
    /// Settings that turn off every filter the repository brings along. The user's own stay.
    private func filters(in folder: URL) -> [(String, String)] {
        let (_, d) = run(
            ["config", "--null", "--show-scope", "--name-only", "--get-regexp", #"^filter\."#], in: folder,
            files: false)
        let all = String(decoding: d, as: UTF8.self).split(separator: "\0").map(String.init)
        let names = stride(from: 0, to: all.count - 1, by: 2).filter { ["local", "worktree"].contains(all[$0]) }
            .compactMap { all[$0 + 1].lastIndex(of: ".").map { [k = all[$0 + 1]] in String(k[..<$0]) } }
        return Set(names).flatMap {
            [($0 + ".clean", ""), ($0 + ".smudge", ""), ($0 + ".process", ""), ($0 + ".required", "false")]
        }
    }

    struct Status {
        var branch = "", root = ""
        /// Where the repository keeps itself, which for a worktree or a folder inside a repository is elsewhere.
        var folders: [String] = []
        /// Path → M, A, D or ?, from the top of the repository.
        var files: [String: String] = [:]
    }
    func status(_ folder: URL) -> Status? {
        let (found, places) = run(
            ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir"], in: folder,
            files: false)
        let lines = String(decoding: places, as: UTF8.self).split(separator: "\n").map(String.init)
        guard found == 0, lines.count == 3 else { return nil }
        // Without the locks it writes nothing, which would look like a change to look at again.
        // The settings of repositories inside this one are their own, so those are not looked into before trust.
        let (code, d) = run(
            [
                "--no-optional-locks", "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all",
                "--find-renames",
            ] + (trusted ? [] : ["--ignore-submodules=dirty"]), in: folder)
        guard code == 0 else { return nil }
        var s = Self.parse(String(decoding: d, as: UTF8.self))
        s.root = lines[0]
        s.folders = Array(lines[1...])
        return s
    }
    static func parse(_ text: String) -> Status {
        var s = Status()
        var id = ""
        var parts = text.split(separator: "\0").makeIterator()
        /// What follows the first `n` words, since a path can have spaces.
        func rest(_ l: Substring, _ n: Int) -> String? {
            let w = l.split(separator: " ", maxSplits: n, omittingEmptySubsequences: false)
            return w.count > n ? String(w[n]) : nil
        }
        while let l = parts.next() {
            switch l.first {
            case "#":
                let w = l.split(separator: " ", maxSplits: 2)
                if w.count == 3, w[1] == "branch.head" { s.branch = String(w[2]) }
                if w.count == 3, w[1] == "branch.oid" { id = String(w[2]) }
            case "?":
                guard let p = rest(l, 1) else { continue }
                s.files[p.hasSuffix("/") ? String(p.dropLast()) : p] = "?"
            case "1", "2":
                let isRenamed = l.first == "2"
                if isRenamed { _ = parts.next() }  // where it was
                guard let p = rest(l, isRenamed ? 9 : 8) else { continue }
                let xy = l.dropFirst(2).prefix(2)
                // Staged as new and then edited is still a new file.
                s.files[p] = xy.first == "A" ? "A" : xy.contains("D") ? "D" : "M"
            case "u": if let p = rest(l, 10) { s.files[p] = "M" }
            default: break
            }
        }
        if s.branch == "(detached)" { s.branch = String(id.prefix(7)) }
        return s
    }
    /// The file as it was in the last commit. Nil when it was not there, or is not text.
    func base(_ file: URL) -> String? {
        let (code, d) = run(
            ["cat-file", "blob", "HEAD:./" + file.lastPathComponent], in: file.deletingLastPathComponent(),
            files: false)
        return code == 0 ? String(data: d, encoding: .utf8) : nil
    }
}
