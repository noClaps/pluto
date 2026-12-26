import AppKit
import CodeEditTextView

extension ProjectWindow {
    func refreshStatus() {
        guard ready else { return }
        let e = activePane.editor
        let d = e?.document
        let p = e?.position ?? (line: 0, column: 0)
        let n = e?.textView.selectionManager.textSelections.count ?? 0
        let chosen = e?.textView.selectionManager.textSelections.reduce(0) { $0 + $1.range.length } ?? 0
        let place =
            n > 1 ? "\(n) cursors" : "\(p.line + 1):\(p.column + 1)" + (chosen > 0 ? " (\(chosen) selected)" : "")
        let isFile = e != nil && e?.excerpts == nil
        let indent =
            d?.indentation.title ?? ""
        let hexPlace = activePane.hex?.place
        let count = intelligence?.counts ?? (errors: 0, warnings: 0)
        let running = !(intelligence?.servers.isEmpty ?? true)
        let busy = serverStatus()
        let wrong = Settings.mistake
        let key = [
            branch ?? "", "\(running) \(count)", busy ?? "", hexPlace ?? place, indent,
            d?.language?.name ?? "Plain Text", "\(isFile)", "\(e != nil)", wrong ?? "",
            servingStatus ?? "",
        ]
        guard key != shownStatus else { return }
        var same = shownStatus
        if same.count == key.count { same[3] = key[3] }
        let moved = same == key
        shownStatus = key
        // Every key press and arrow key comes here, mostly with only another place.
        if moved, hexPlace == nil, let placeLabel, placeLabel.window != nil {
            placeLabel.stringValue = place
            return
        }
        for s in [content.left, content.right] { s.arrangedSubviews.forEach { $0.removeFromSuperview() } }
        if let branch {
            content.left.addArrangedSubview(
                StatusItem([symbol("arrow.triangle.branch", size: 10), label(branch, size: 11)], tip: "Branch") {
                    [weak self] in self?.pickBranch()
                })
        }
        if running {
            let e = count.errors > 0
            let w = count.warnings > 0
            content.left.addArrangedSubview(
                StatusItem(
                    [
                        symbol(
                            "xmark.circle\(e ? ".fill" : "")", size: 10, color: e ? .systemRed : .secondaryLabelColor),
                        label("\(count.errors)", size: 11),
                        symbol(
                            "exclamationmark.triangle\(w ? ".fill" : "")", size: 10,
                            color: w ? .systemYellow : .secondaryLabelColor), label("\(count.warnings)", size: 11),
                    ], tip: "Problems"
                ) { [weak self] in self?.showProblems(nil) })
        }
        if let servingStatus {
            content.left.addArrangedSubview(
                StatusItem([symbol("globe", size: 10), label(servingStatus, size: 11)], tip: "Served Folders") {
                    [weak self] in self.map { $0.pop($0.servingMenu()) }
                })
        }
        if let busy {
            let l = label(busy, size: 11, color: .tertiaryLabelColor)
            l.setContentCompressionResistancePriority(.init(200), for: .horizontal)
            content.left.addArrangedSubview(StatusItem([l], tip: busy))
        }
        if let wrong {
            content.left.addArrangedSubview(
                StatusItem(
                    [
                        symbol("exclamationmark.triangle.fill", size: 10, color: .systemYellow),
                        label("settings.json has a mistake", size: 11),
                    ], tip: wrong
                ) { AppDelegate.shared.open([Settings.url]) })
        }
        if let hexPlace {
            content.right.addArrangedSubview(StatusItem([label(hexPlace, size: 11)], tip: "Selected Bytes"))
        }
        defer {
            content.right.addArrangedSubview(
                StatusItem([symbol("terminal", size: 11)], tip: "Terminal") { [weak self] in self?.toggleTerminal(nil) }
            )
        }
        guard e != nil else { return }
        let l = label(place, size: 11)
        placeLabel = l
        content.right.addArrangedSubview(StatusItem([l], tip: "Go to Line") { [weak self] in self?.goToLine(nil) })
        guard isFile else { return }
        content.right.addArrangedSubview(
            StatusItem([label(indent, size: 11)], tip: "Indentation") { [weak self] in self?.pickIndentation() })
        content.right.addArrangedSubview(
            StatusItem([label(d?.language?.name ?? "Plain Text", size: 11)], tip: "Language") { [weak self] in
                self?.pickLanguage()
            })
    }
    /// What the servers are busy with, in a few words.
    private func serverStatus() -> String? {
        if let (id, p) = Toolbox.shared.installing.min(by: { $0.key < $1.key }) {
            return "Installing \(Grammars.name(id) ?? id)" + (p > 0.01 ? " \(Int(p * 100))%" : "…")
        }
        guard let i = intelligence else { return nil }
        if let id = i.broken.first { return "\(id) keeps stopping" }
        if let s = i.servers.values.sorted(by: { $0.kind.id < $1.kind.id }).first(where: {
            !$0.progress.isEmpty || $0.phase == .starting
        }) {
            guard let p = s.progress.last else { return "Starting \(s.kind.id)…" }
            return "\(s.kind.id): \(p.title)" + (p.percent.map { " \($0)%" } ?? "")
        }
        return nil
    }
    func pop(_ m: NSMenu, at p: NSPoint? = nil) {
        if let p = p ?? NSApp.currentEvent?.locationInWindow, let v = window?.contentView {
            m.popUp(positioning: nil, at: v.convert(p, from: nil), in: v)
        }
    }
    private func pickIndentation() {
        guard let d = activePane.tab?.document else { return }
        let m = NSMenu()
        for tabs in [false, true] {
            for w in [2, 4, 8] {
                let new = Indentation(tabs: tabs, width: w)
                let i = m.addItem(withTitle: new.title, action: #selector(setIndentation(_:)), keyEquivalent: "")
                i.target = self
                i.tag = tabs ? -w : w
                i.state = d.indentation == new ? .on : .off
            }
            if !tabs { m.addItem(.separator()) }
        }
        pop(m)
    }
    @objc private func setIndentation(_ i: NSMenuItem) {
        guard let d = activePane.tab?.document else { return }
        d.indent(with: .init(tabs: i.tag < 0, width: abs(i.tag)))
        refreshStatus()
    }
    private func pickLanguage() {
        guard let d = activePane.tab?.document else { return }
        let m = NSMenu()
        for (n, id) in [("Plain Text", "")] + Language.all.map({ ($0.name, $0.id) }).sorted(by: { $0.0 < $1.0 }) {
            let i = m.addItem(withTitle: n, action: #selector(setLanguage(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = id
            i.state = (d.language?.id ?? "") == id ? .on : .off
        }
        pop(m)
    }
    @objc private func setLanguage(_ i: NSMenuItem) {
        activePane.tab?.document?.choose((i.representedObject as? String).flatMap { Language.named($0) })
        refreshStatus()
    }
}
