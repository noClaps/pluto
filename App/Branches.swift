import AppKit

/// Branches of a project's repository, through the installed git. Nothing is ever stashed or thrown away: when git refuses, its reason is shown.
struct Branch: Equatable {
    var name: String, remote: String? = nil, current = false
    /// Newest first. Remote branches that also exist here are left out, since switching goes to the one here.
    static func parse(_ s: String) -> [Branch] {
        let all = s.split(separator: "\n").compactMap { l -> Branch? in
            let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3, f[2].isEmpty else { return nil }
            if f[0].hasPrefix("refs/heads/") {
                return Branch(name: String(f[0].dropFirst(11)), remote: nil, current: f[1] == "*")
            }
            let parts = f[0].dropFirst(13).split(separator: "/", maxSplits: 1).map(String.init)
            guard f[0].hasPrefix("refs/remotes/"), parts.count == 2 else { return nil }
            return Branch(name: parts[1], remote: parts[0])
        }
        let here = Set(all.filter { $0.remote == nil }.map(\.name))
        return all.filter { $0.remote == nil || !here.contains($0.name) }
    }
}

extension ProjectWindow {
    private func git(_ a: [String], then: @escaping (Int32, String) -> Void) {
        guard let root else { return }
        Toolbox.shared.whenReady { [weak self] path in
            guard let self else { return }
            guard let git = Toolbox.shared.find("git") else {
                gitFailed(
                    "Git is not installed",
                    "Branches need the git program. Apple’s developer tools include it: run “xcode-select --install” in a terminal."
                )
                return
            }
            // Hooks are programs too, so they only run in a trusted project.
            let safe =
                intelligence?.trusted == true ? [] : ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"]
            let p = Process()
            let out = Pipe()
            p.executableURL = URL(filePath: git)
            p.arguments = safe + a
            p.currentDirectoryURL = root
            p.environment = ProcessInfo.processInfo.environment.merging(["PATH": path, "GIT_TERMINAL_PROMPT": "0"]) {
                $1
            }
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
    }
    private func gitFailed(_ title: String, _ text: String) {
        guard let window else { return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1500))
        a.beginSheetModal(for: window)
    }
    func listBranches(_ then: @escaping ([Branch]) -> Void) {
        git([
            "for-each-ref", "--sort=-committerdate", "--format=%(refname)%09%(HEAD)%09%(symref)", "refs/heads",
            "refs/remotes",
        ]) { [weak self] code, s in
            if code == 0 { then(Branch.parse(s)) } else { self?.gitFailed("The branches could not be listed", s) }
        }
    }
    func pickBranch() {
        let at = NSApp.currentEvent?.locationInWindow
        listBranches { [weak self] b in
            guard let self else { return }
            pop(branchMenu(b), at: at)
        }
    }
    func branchMenu(_ all: [Branch]) -> NSMenu {
        let m = NSMenu()
        let here = all.filter { $0.remote == nil }
        let remote = all.filter { $0.remote != nil }
        func add(_ b: Branch) {
            let i = m.addItem(
                withTitle: b.remote.map { "\($0)/\(b.name)" } ?? b.name, action: #selector(chooseBranch(_:)),
                keyEquivalent: "")
            i.target = self
            i.representedObject = b
            i.state = b.current ? .on : .off
        }
        here.forEach(add)
        if !remote.isEmpty {
            m.addItem(.sectionHeader(title: "Remote"))
            remote.forEach(add)
        }
        m.addItem(.separator())
        let n = m.addItem(withTitle: "New Branch…", action: #selector(newBranch(_:)), keyEquivalent: "")
        n.target = self
        return m
    }
    @objc func chooseBranch(_ i: NSMenuItem) { if let b = i.representedObject as? Branch, !b.current { switchTo(b) } }
    func switchTo(_ b: Branch, then: (() -> Void)? = nil) {
        git(b.remote.map { ["switch", "-c", b.name, "--track", "\($0)/\(b.name)"] } ?? ["switch", b.name]) {
            [weak self] code, s in
            if code != 0 { self?.gitFailed("Could not switch to “\(b.name)”", s) }
            self?.refreshGit()
            then?()
        }
    }
    @objc func newBranch(_ s: Any?) {
        guard let window else { return }
        let a = NSAlert()
        let f = NSTextField(frame: .init(x: 0, y: 0, width: 230, height: 22))
        f.placeholderString = "Name"
        f.setAccessibilityLabel("Branch Name")
        a.messageText = "New Branch"
        a.informativeText = "It starts from where you are now, and becomes the current branch."
        a.accessoryView = f
        a.addButton(withTitle: "Create")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        a.beginSheetModal(for: window) { [weak self] r in
            let n = f.stringValue.trimmingCharacters(in: .whitespaces)
            if r == .alertFirstButtonReturn, !n.isEmpty { DispatchQueue.main.async { self?.createBranch(n) } }
        }
    }
    func createBranch(_ n: String, then: (() -> Void)? = nil) {
        git(["switch", "-c", n]) { [weak self] code, s in
            if code != 0 { self?.gitFailed("Could not create “\(n)”", s) }
            self?.refreshGit()
            then?()
        }
    }
}
