import AppKit

/// What a changed place said in the last commit, beside its mark in the gutter.
enum OldText {
    private final class Controller: NSViewController {
        let hunk: Core.Hunk
        weak var editor: EditorView?
        weak var popover: NSPopover?
        init(_ h: Core.Hunk, _ e: EditorView) {
            hunk = h
            editor = e
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func loadView() {
            let old = editor?.oldText(hunk) ?? ""
            let v = NSView()
            let revert = NSButton(title: "Revert", target: self, action: #selector(revert))
            revert.controlSize = .small
            let title = label(
                hunk.oldCount == 0
                    ? "Added since the last commit" : hunk.count == 0 ? "Deleted since the last commit" : "Before",
                size: 11)
            let gap = NSView()
            gap.setContentHuggingPriority(.init(1), for: .horizontal)
            let bar = hstack([title, gap, revert], spacing: 12)
            v.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: v.topAnchor, constant: 8),
                bar.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
                bar.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -8),
                v.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
            ])
            view = v
            guard hunk.oldCount > 0 else {
                bar.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -8).isActive = true
                return
            }
            let font = NSFont.monospacedSystemFont(ofSize: Settings.fontSize - 1, weight: .regular)
            let text = NSMutableAttributedString(string: old, attributes: [.font: font, .foregroundColor: Theme.plain])
            if let l = editor?.document.language, old.utf16.count < 50_000 {
                let s = Syntax(l)
                let t = old as NSString
                s.parse(t)
                for (r, c) in s.colours(in: .init(location: 0, length: t.length), of: t, lines: LineIndex(t)) {
                    text.addAttribute(.foregroundColor, value: c, range: r)
                }
            }
            let scroll = NSTextView.scrollableTextView()
            let tv = scroll.documentView as! NSTextView
            tv.isEditable = false
            tv.drawsBackground = false
            scroll.drawsBackground = false
            tv.textContainerInset = .init(width: 7, height: 4)
            tv.isHorizontallyResizable = true
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.size = .init(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            tv.maxSize = tv.textContainer!.size
            tv.textStorage?.setAttributedString(text)
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            let size = text.size()
            let line = ceil(font.ascender - font.descender + font.leading) + 1
            scroll.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 6),
                scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
                scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -4),
                scroll.widthAnchor.constraint(equalToConstant: min(720, max(260, size.width + 34))),
                scroll.heightAnchor.constraint(
                    equalToConstant: min(320, max(size.height, line * CGFloat(hunk.oldCount)) + 12)),
            ])
        }
        @objc func revert() {
            popover?.close()
            editor?.revert(hunk)
        }
    }
    @discardableResult static func show(_ h: Core.Hunk, in e: EditorView, at r: NSRect, of v: NSView) -> NSPopover {
        let c = Controller(h, e)
        let p = NSPopover()
        c.popover = p
        p.contentViewController = c
        p.behavior = .transient
        p.show(relativeTo: r, of: v, preferredEdge: .maxX)
        return p
    }
}
