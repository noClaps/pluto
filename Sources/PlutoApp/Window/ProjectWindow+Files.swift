import AppKit
import CodeEditTextView

extension ProjectWindow {
    // MARK: Following the disk
    func rescan() {
        guard let root else { return }
        if scanning {
            scanAgain = true
            return
        }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let start = Date()
            let f = Core.Files(root: root)
            let paths = f.find("", limit: f.count).map(\.path)
            let all = Set(paths + f.folders), kinds = WarmUp.kinds(of: paths)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                files = f
                WarmUp.prepare(kinds)
                sidebar?.update(notIgnored: all, at: start)
                // Builds write constantly, so there is a pause between scans.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self else { return }
                    scanning = false
                    if scanAgain {
                        scanAgain = false
                        rescan()
                    }
                }
            }
        }
    }
    func refreshGit() {
        guard let root else { return }
        if gitBusy {
            gitAgain = true
            return
        }
        gitBusy = true
        let git = Git(trusted: intelligence?.trusted == true)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let s = git?.status(root)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                branch = s?.branch
                watchGit(s?.folders ?? [])
                sidebar?.update(git: s)
                refreshStatus()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self else { return }
                    gitBusy = false
                    if gitAgain {
                        gitAgain = false
                        refreshGit()
                    }
                }
            }
        }
    }
    /// A worktree, or a folder inside a repository, has its commits recorded outside the project.
    private func watchGit(_ all: [String]) {
        let out = Set(all.filter { !$0.hasPrefix(root!.path + "/") })
        guard out != gitWatcher?.folders ?? [] else { return }
        gitWatcher?.watcher.stop()
        gitWatcher =
            out.isEmpty
            ? nil
            : (
                out,
                Watcher(Array(out)) { [weak self] in
                    if $0.contains(where: { !$0.hasSuffix(".lock") }) {
                        self?.committed()
                        self?.refreshGit()
                    }
                }
            )
    }
    private func committed() { allPanes.flatMap(\.tabs).forEach { $0.editor?.loadBase() } }
    func diskChanged(_ raw: [String]) {
        guard let root else { return }
        // macOS reports /private/tmp for what everything else calls /tmp.
        let paths = raw.map { $0.hasPrefix("/private" + root.path) ? String($0.dropFirst(8)) : $0 }
        let git = root.path + "/.git"
        let outside = paths.filter { $0 != git && !$0.hasPrefix(git + "/") }
        if outside.count < paths.count, paths.contains(where: { $0.hasPrefix(git) && !$0.hasSuffix(".lock") }) {
            committed()
        }
        refreshGit()
        guard !outside.isEmpty else { return }
        intelligence?.servers.values.forEach { $0.filesChanged(Array(Set(outside))) }
        for p in Set(outside) { Document.loaded(URL(filePath: p))?.checkDisk() }
        checkOthers()
        sidebar?.foldersChanged(Set(outside.map { ($0 as NSString).deletingLastPathComponent }))
        rescan()
    }

    /// Pictures, PDFs and bytes follow the disk too.
    func checkOthers() {
        for p in allPanes { for t in p.tabs { if case .other(let o) = t.kind, o.checkDisk() { p.refresh() } } }
    }
    /// Open tabs, folders that are served and languages that were picked go along when something is moved.
    func moved(_ from: URL, to: URL) {
        let all = Set([from.resolvingSymlinksInPath().path, from.standardizedFileURL.path])
        func new(_ u: URL) -> URL? {
            all.first { u.path == $0 || u.path.hasPrefix($0 + "/") }.map {
                URL(filePath: to.path + u.path.dropFirst($0.count))
            }
        }
        for s in webServers { if let u = new(s.folder) { s.folder = u } }
        for p in allPanes {
            for t in p.tabs {
                if case .other(let o) = t.kind, let u = new(o.url) {
                    o.url = u
                    p.refresh()
                }
            }
        }
        State.shared.moved(from, to: to)
        for d in Document.all { if let u = d.url.flatMap(new) { d.moved(to: u) } }
    }

    // MARK: Saving
    func report(_ e: Error) {
        if let window { NSAlert(error: e).beginSheetModal(for: window) } else { NSAlert(error: e).runModal() }
    }
    func autosave(_ t: Tab) {
        guard ready else { return }
        do {
            if let d = t.document { try autosave(d) }
            try t.excerpts?.sources.forEach(autosave)
        } catch { report(error) }
    }
    /// Formats on the way, then saves if nothing else has happened to the file.
    private func autosave(_ d: Document) throws {
        guard d.url != nil, d.isDirty else { return }
        d.checkDisk()
        guard d.isDirty, d.conflict == .none else { return }
        guard let i = intelligence else {
            try d.autosave()
            return
        }
        i.format(d) { [weak self] _ in do { try d.autosave() } catch { self?.report(error) } }
    }
    func autosaveAll() { allPanes.flatMap(\.tabs).forEach(autosave) }
    /// Makes sure nothing unsaved is lost when `t` closes. False means stay open.
    func settle(_ t: Tab) -> Bool {
        if let d = t.document { return settle(d) }
        return t.excerpts.map(settle) ?? true
    }
    private func settle(_ x: Excerpts) -> Bool {
        x.sources.allSatisfy { d in !d.isDirty || Document.isShown(d, besides: x) || settle(d) }
    }
    func settle(_ d: Document) -> Bool {
        d.checkDisk()
        if d.url != nil, d.isDirty, d.conflict == .none { intelligence?.formatNow(d) }
        do { try d.autosave() } catch {
            report(error)
            return false
        }
        guard d.isDirty else { return true }
        let a = NSAlert()
        func ask(_ title: String, _ info: String, _ buttons: [String]) -> Int {
            a.messageText = title
            a.informativeText = info
            buttons.forEach { a.addButton(withTitle: $0) }
            return a.runModal().rawValue - 1000
        }
        do {
            if d.conflict == .changed {
                switch ask(
                    "“\(d.name)” also changed on disk.", "Your edits have not been saved.",
                    ["Keep My Edits", "Cancel", "Use the Version on Disk"])
                {
                case 0:
                    d.keepMine()
                    try d.save()
                    return true
                case 2:
                    d.takeDisk()
                    return true
                default: return false
                }
            }
            switch ask(
                d.url == nil ? "Save “\(d.name)”?" : "“\(d.name)” was deleted from disk.",
                "Your changes will be lost if you don’t save them.", ["Save", "Cancel", "Don’t Save"])
            {
            case 0:
                if d.url == nil { return saveAs(d) }
                try d.save()
                return true
            case 2: return true
            default: return false
            }
        } catch {
            report(error)
            return false
        }
    }
    @discardableResult private func saveAs(_ d: Document) -> Bool {
        let p = NSSavePanel()
        p.nameFieldStringValue = d.url?.lastPathComponent ?? d.name
        p.directoryURL = d.url?.deletingLastPathComponent() ?? root
        p.isExtensionHidden = false
        guard p.runModal() == .OK, let u = p.url else { return false }
        do {
            try d.save(as: u)
            return true
        } catch {
            report(error)
            return false
        }
    }
    @objc func save(_ s: Any?) { save(formatting: true) }
    private func save(formatting: Bool) {
        guard let t = activePane.tab else { return }
        guard let d = t.document else {
            if formatting {
                autosave(t)
            } else if let x = t.editor?.excerpts {
                do { try x.save() } catch { report(error) }
            }
            return
        }
        if d.url == nil {
            saveAs(d)
            return
        }
        d.checkDisk()
        if d.conflict == .changed {
            _ = settle(d)
            return
        }
        func write() { do { try d.save() } catch { report(error) } }
        if formatting, let i = intelligence { i.format(d) { _ in write() } } else { write() }
    }
    @objc func saveWithoutFormatting(_ s: Any?) { save(formatting: false) }
    @objc func saveAsPanel(_ s: Any?) { if let d = activePane.tab?.document { saveAs(d) } }
}
