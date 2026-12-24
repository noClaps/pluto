import AppKit
import CodeEditTextView

// Usage: TextPrototype cursors | folding | speed | big
final class Fold: TextAttachment {
    var width: CGFloat = 24, isSelected = false
    func draw(in c: CGContext, rect: NSRect) { c.setFillColor(NSColor.systemGray.cgColor); c.fill(rect.insetBy(dx: 2, dy: 4)) }
}
struct Rig {
    let window: NSWindow, view: TextView
    init(_ s: String) {
        view = TextView(string: "", font: .monospacedSystemFont(ofSize: 13, weight: .regular), lineHeightMultiplier: 1.2, wrapLines: false)
        let scroll = NSScrollView(frame: .init(x: 0, y: 0, width: 1000, height: 700)); scroll.documentView = view; scroll.hasVerticalScroller = true
        window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll; window.isReleasedWhenClosed = false
        view._undoManagerForTest(); view.setText(s); view.updateFrameIfNeeded(); window.makeKeyAndOrderFront(nil); window.makeFirstResponder(view); settle()
    }
    func settle() { window.layoutIfNeeded(); window.displayIfNeeded(); CATransaction.flush() }
    var ranges: [NSRange] { view.selectionManager.textSelections.map(\.range).sorted { $0.location < $1.location } }
    func type(_ s: String) { view.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    func at(_ xs: [Int]) { view.selectionManager.setSelectedRanges(xs.map { NSRange(location: $0, length: 0) }) }
}
extension TextView { func _undoManagerForTest() { setUndoManager(CEUndoManager()) } }
func ms(_ f: () -> Void) -> Double { let t = CACurrentMediaTime(); f(); return (CACurrentMediaTime() - t) * 1000 }
func check(_ n: String, _ ok: Bool, _ detail: Any = "") { print(ok ? "PASS" : "FAIL", n, detail); fflush(stdout) }
let sample = (0..<200).map { "fn function_\($0)(value: usize) -> usize {\n    let result = value * \($0);\n    result\n}\n" }.joined()

func cursors() {
    let r = Rig("one\ntwo\nthree\n"); r.at([3, 7, 13])
    r.type("X"); r.type("Y"); check("type at 3 cursors", r.view.string == "oneXY\ntwoXY\nthreeXY\n", r.view.string.debugDescription)
    check("cursors follow", r.ranges.map(\.location) == [5, 11, 19], r.ranges)
    r.view.deleteBackward(nil); check("delete at 3 cursors", r.view.string == "oneX\ntwoX\nthreeX\n")
    var undos = 0; while r.view.undoManager!.canUndo { r.view.undoManager!.undo(); undos += 1 }
    check("typing then deleting is 2 undo steps", undos == 2, undos)
    check("undo restores text", r.view.string == "one\ntwo\nthree\n", r.view.string.debugDescription)
    check("undo restores 3 cursors", r.ranges.map(\.location) == [3, 7, 13], r.ranges)
    r.view.undoManager!.redo(); check("redo restores text and cursors", r.view.string == "oneXY\ntwoXY\nthreeXY\n" && r.ranges.count == 3, r.ranges)
    r.view.selectionManager.setSelectedRanges([NSRange(location: 0, length: 3), NSRange(location: 5, length: 0)])
    r.view.moveRight(nil); check("move mixed selections", r.ranges.count == 2, r.ranges)
    let j = Rig("a👩‍👩‍👧b\né中\n"); j.at([1]); j.view.moveRight(nil); check("arrow crosses whole emoji", j.ranges.first?.location == 9, j.ranges)
}
func folding() {
    let r = Rig(sample), s = r.view.string as NSString
    let body = NSRange(location: s.range(of: "{\n    let result = value * 1;").location + 1, length: 48), before = r.view.frame.height
    r.view.layoutManager.attachments.add(Fold(), for: body); r.settle()
    func fold() -> NSRange? { r.view.layoutManager.attachments.getAttachmentsOverlapping(r.view.documentRange).first?.range }
    check("fold hides lines", r.view.frame.height < before, "\(before) -> \(r.view.frame.height)")
    let hidden = s.substring(with: body)
    r.at([0, body.upperBound + 5]); r.type("ab"); r.settle()
    check("fold follows edits on both sides", fold().map { (r.view.string as NSString).substring(with: $0) } == hidden, fold() as Any)
    r.view.undoManager!.undo(); r.settle()
    check("fold survives undo", fold() == body, fold() as Any)
    check("text intact after undo", r.view.string == sample)
    r.at([body.location]); print("INFO fold at", fold() as Any); r.view.moveRight(nil); check("arrow skips over fold", r.ranges.first!.location >= body.upperBound, r.ranges)
    r.at([body.location + 10, 0]); r.type("z"); r.settle()
    print("INFO typing inside a fold: fold", fold() as Any, "length change", (r.view.string as NSString).length - (sample as NSString).length)
}
func latency(_ r: Rig, _ name: String, _ places: [Int], n: Int = 60) {
    r.at(places); r.view.scrollSelectionToVisible(); r.settle()
    let t = (0..<n).map { _ in ms { r.type("x"); r.settle() } }.sorted()
    let p95 = t[Int(Double(n) * 0.95)]; check("\(name): under 8.3 ms", p95 < 8.3, String(format: "median %.2f  p95 %.2f  max %.2f ms", t[n / 2], p95, t.last!))
}
func speed() {
    let r = Rig(String(repeating: sample, count: 4)), n = r.view.documentRange.length
    latency(r, "3,200 lines, 1 cursor", [n / 2]); latency(r, "3,200 lines, 50 cursors", (0..<50).map { n / 2 + $0 * 30 })
}
func big() {
    let unit = sample, s = String(repeating: unit, count: 10_000_000 / unit.utf8.count)
    var r: Rig!; let open = ms { r = Rig(s) }; let n = r.view.documentRange.length
    check("open 10 MB under 500 ms", open < 500, String(format: "%.0f ms, %d lines", open, r.view.layoutManager.lineCount))
    latency(r, "10 MB, start", [100]); latency(r, "10 MB, middle", [n / 2]); latency(r, "10 MB, end", [n + 120]); latency(r, "10 MB, cursors at both ends", [50, n], n: 5)
    let v = r.view; let steps = (0..<120).map { i in ms { v.scroll(NSPoint(x: 0, y: CGFloat(i) * 900)); r.settle() } }.sorted()
    check("10 MB scrolling under 8.3 ms", steps[113] < 8.3, String(format: "median %.2f p95 %.2f ms", steps[60], steps[113]))
}
final class Block: TextAttachment {
    let width: CGFloat, height: CGFloat?, text: String; var isSelected = false
    init(_ t: String, _ w: CGFloat, _ h: CGFloat) { text = t; width = w; height = h }
    func draw(in c: CGContext, rect: NSRect) {
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        NSColor.systemBlue.withAlphaComponent(0.12).setFill(); NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5).fill()
        (text as NSString).draw(at: .init(x: rect.minX + 10, y: rect.midY - 12), withAttributes: [.font: NSFont(name: "STIXTwoText-Italic", size: 19)!, .foregroundColor: NSColor.labelColor])
        NSGraphicsContext.restoreGraphicsState()
    }
}
func shot(_ r: Rig, _ n: String) {
    guard let d = ProcessInfo.processInfo.environment["SHOTS"] else { return }
    r.settle(); RunLoop.current.run(until: Date() + 0.3)
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", "-o", "-l", "\(r.window.windowNumber)", "\(d)/\(n).png"]; try? p.run(); p.waitUntilExit()
}
func inline() {
    let text = "# Lexer notes\n\nFor n bytes the cost is $O(n)$ overall.\n\n$$\\sum_{i=1}^{n} x_i$$\n\nAfter the equation.\n", r = Rig(text), s = text as NSString
    let heading = s.range(of: "# Lexer notes"), block = s.range(of: "$$\\sum_{i=1}^{n} x_i$$"), small = s.range(of: "$O(n)$")
    func line(_ o: Int) -> CGFloat { r.view.layoutManager.textLineForOffset(o)!.height }
    let plain = line(block.location)
    r.view.textStorage.addAttributes([.font: NSFont.systemFont(ofSize: 26, weight: .bold)], range: heading); r.settle()
    check("heading line grows with its font", line(0) > plain * 1.5, "\(plain) -> \(line(0))")
    r.view.layoutManager.attachments.add(Block("O(n)", 60, 24), for: small); r.view.layoutManager.attachments.add(Block("Σ xᵢ  (i = 1…n)", 240, 80), for: block)
    r.view.layoutManager.invalidateLayoutForRange(block); r.settle()
    check("block equation gets an 80 pt line", abs(line(block.location) - 80) < 1, line(block.location))
    let below = r.view.layoutManager.rectForOffset(s.range(of: "After").location)!.minY
    shot(r, "inline")
    r.view.layoutManager.attachments.remove(atOffset: block.location); r.settle()
    check("revealing the source restores the line", line(block.location) == plain, line(block.location))
    check("text below moves back up", r.view.layoutManager.rectForOffset(s.range(of: "After").location)!.minY < below)
    check("text never changed", r.view.string == text)
    r.at([s.range(of: "overall").location]); r.type("very "); r.settle(); check("typing after inline math", r.view.string.contains("$O(n)$ very overall"))
}
/// Several parts of several files, edited in one view.
final class Excerpts: TextViewDelegate {
    struct Part { var file: Int, source: NSRange, buffer: NSRange, header: NSRange }
    var files: [NSMutableString], parts: [Part] = [], text = "", refused = 0
    init(files n: Int, each m: Int) {
        files = (0..<n).map { _ in NSMutableString(string: sample) }
        for f in 0..<n { for e in 0..<m {
            let s = files[f], a = s.lineRange(for: s.range(of: "fn function_\(e * 40)(")), src = NSRange(location: a.location, length: a.length + 45), h = "src/file\(f).rs\n"
            let body = s.substring(with: src), end = body.hasSuffix("\n") ? "" : "\n", at = (text as NSString).length
            parts.append(.init(file: f, source: src, buffer: .init(location: at + h.count, length: src.length), header: .init(location: at, length: h.count))); chunks.append(h + body + end)
            total += h.count + src.length + end.count; if total != at { offsets.append(total) }
            pos = total; _ = pos; text = ""
        } }
    }
    private var chunks: [String] = [], total = 0, pos = 0, offsets: [Int] = []
    func build() -> String {
        var at = 0
        for i in parts.indices { let c = chunks[i], h = parts[i].header.length; parts[i].header.location = at; parts[i].buffer.location = at + h; at += (c as NSString).length }
        return chunks.joined()
    }
    func find(_ r: NSRange) -> Int? { // last part whose body starts at or before the edit
        var lo = 0, hi = parts.count; while lo < hi { let m = (lo + hi) / 2; if parts[m].buffer.location <= r.location { lo = m + 1 } else { hi = m } }
        guard lo > 0, r.upperBound <= parts[lo - 1].buffer.upperBound else { return nil }; return lo - 1
    }
    func textView(_ v: TextView, shouldReplaceContentsIn r: NSRange, with s: String) -> Bool { if find(r) == nil { refused += 1; return false }; return true }
    func textView(_ v: TextView, didReplaceContentsIn r: NSRange, with s: String) {
        guard let i = find(r) else { return }; let d = (s as NSString).length - r.length, p = parts[i]
        files[p.file].replaceCharacters(in: .init(location: p.source.location + r.location - p.buffer.location, length: r.length), with: s)
        parts[i].source.length += d; parts[i].buffer.length += d
        for j in parts.indices.dropFirst(i + 1) { parts[j].buffer.location += d; parts[j].header.location += d; if parts[j].file == p.file { parts[j].source.location += d } }
    }
    func consistent(_ v: TextView) -> Bool { let b = v.string as NSString; return parts.allSatisfy { b.substring(with: $0.buffer) == files[$0.file].substring(with: $0.source) } }
}
func excerpts() {
    let x = Excerpts(files: 300, each: 3), r = Rig(x.build()); r.view.delegate = x
    check("900 excerpts match their files", x.consistent(r.view), "\(r.view.layoutManager.lineCount) lines")
    let spots = [0, 1, 2, 450, 899].map { x.parts[$0].buffer.location + 3 }
    r.at(spots); r.type("new_"); r.settle()
    check("one edit reaches 3 files", x.files[0].components(separatedBy: "fn new_function").count == 4 && x.files[150].contains("fn new_function") && x.files[299].contains("fn new_function"))
    check("excerpts still match", x.consistent(r.view))
    r.view.undoManager!.undo(); r.settle()
    check("one undo reverts every file", x.files.allSatisfy { $0.isEqual(to: sample) } && x.consistent(r.view)); check("cursors return", r.ranges.map(\.location) == spots)
    r.at([x.parts[4].header.location + 2]); r.type("no"); check("headers are read-only", x.refused == 1 && x.consistent(r.view))
    r.at([x.parts[5].buffer.location + 10]); r.type("\n\n"); r.settle(); check("adding lines inside an excerpt", x.consistent(r.view))
    latency(r, "typing at 1 excerpt", [x.parts[7].buffer.location + 3]); latency(r, "typing at 100 excerpts", x.parts.prefix(100).map { $0.buffer.location + 3 }, n: 20)
    latency(r, "typing at all 900 excerpts", x.parts.map { $0.buffer.location + 3 }, n: 20); check("still consistent", x.consistent(r.view))
    r.view.scroll(.zero); shot(r, "excerpts")
}
func replacing() {
    let r = Rig("let foo = 1;\nuse(foo);\nprint(foo);\n")
    r.view.selectionManager.setSelectedRanges([.init(location: 4, length: 3), .init(location: 17, length: 3), .init(location: 29, length: 3)]); r.settle()
    let picked = r.ranges.map { (r.view.string as NSString).substring(with: $0) }; check("three words selected", picked == ["foo", "foo", "foo"], picked)
    r.type("a"); r.type("b"); r.type("cde"); r.settle()
    check("typing replaces every selection", r.view.string == "let abcde = 1;\nuse(abcde);\nprint(abcde);\n", r.view.string.debugDescription)
    check("cursors sit after each word", r.ranges.map(\.location) == [9, 24, 38], r.ranges)
    let drawn = r.view.subviews.filter { String(describing: type(of: $0)).contains("Cursor") }.map(\.frame.origin).sorted { $0.y < $1.y }
    let wanted = r.ranges.map { r.view.layoutManager.rectForOffset($0.location)!.origin }
    check("every cursor is drawn in place", drawn.count == wanted.count && zip(drawn, wanted).allSatisfy { abs($0.x - $1.x) < 1 && abs($0.y - $1.y) < 1 }, "\(drawn) wanted \(wanted)")
}
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
DispatchQueue.global().asyncAfter(deadline: .now() + 25) { print("FAIL timed out"); exit(2) }
DispatchQueue.main.async {
    ["cursors": cursors, "folding": folding, "speed": speed, "big": big, "inline": inline, "excerpts": excerpts, "replacing": replacing][CommandLine.arguments.dropFirst().first ?? "cursors"]!(); exit(0)
}
app.run()
