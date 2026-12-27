import AppKit
import CodeEditTextView

extension CodeTextView {
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let watching { removeTrackingArea(watching) }
        let t = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self
        )
        addTrackingArea(t)
        watching = t
    }
    override func mouseMoved(with e: NSEvent) {
        super.mouseMoved(with: e)
        let p = convert(e.locationInWindow, from: nil)
        follow(p, e.modifierFlags)
        editor?.changes.pointer = p
        if link == nil { editor?.assist.pointer(at: p) }
    }
    override func mouseExited(with e: NSEvent) {
        super.mouseExited(with: e)
        link = nil
        editor?.assist.pointerLeft()
        editor?.changes.pointer = nil
    }
    override func flagsChanged(with e: NSEvent) {
        super.flagsChanged(with: e)
        if let w = window { follow(convert(w.mouseLocationOutsideOfEventStream, from: nil), e.modifierFlags) }
    }
    /// While ⌘ is held, names under the pointer look like the links they are.
    private func follow(_ p: NSPoint, _ f: NSEvent.ModifierFlags) {
        guard f.intersection([.command, .shift, .option, .control]) == .command,
            (window?.delegate as? ProjectWindow)?.intelligence?.servers.isEmpty == false, visibleRect.contains(p),
            let o = layoutManager.textOffsetAtPoint(p), let r = wordRange(at: o),
            layoutManager.rectsFor(range: r).contains(where: { $0.contains(p) })
        else {
            link = nil
            return
        }
        link = r
    }
    /// Goes to a place in this file, or opens what the link names.
    private func follow(_ link: String) {
        if let o = editor?.live.target(link) {
            editor?.reveal(.init(location: o, length: 0))
        } else {
            (window?.delegate as? ProjectWindow)?.open(link: link, from: doc)
        }
    }
    override func mouseDown(with e: NSEvent) {
        let keys = e.modifierFlags.intersection([.command, .shift, .option, .control])
        let p = convert(e.locationInWindow, from: nil)
        if keys == .command, e.clickCount == 1, let o = layoutManager.textOffsetAtPoint(p) {
            if let l = editor?.live.drawnLink(at: p) {
                link = nil
                follow(l)
                return
            }
            window?.makeFirstResponder(self)
            selectionManager.setSelectedRange(.init(location: o, length: 0))
            link = nil
            if let n = editor?.live.note(at: o) {
                editor?.reveal(.init(location: n, length: 0))
                return
            }
            if let l = editor?.live.link(at: o) {
                follow(l.to)
                return
            }
            editor?.assist.definition(at: o)
            return
        }
        editor?.assist.dismissCompletion()
        if keys.isEmpty, editor?.live.click(at: p) ?? false {
            window?.makeFirstResponder(self)
            return
        }
        if keys.isEmpty, e.clickCount == 1, let o = editor?.live.cell(at: p) {
            window?.makeFirstResponder(self)
            selectionManager.setSelectedRange(.init(location: o, length: 0))
            return
        }
        if keys.isEmpty, e.clickCount == 1, let live = editor?.live, let o = live.formula(at: p) {
            window?.makeFirstResponder(self)
            live.edit(at: o)
            return
        }
        super.mouseDown(with: e)
    }
}
