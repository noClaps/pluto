import AppKit
import Testing

@testable import CodeEditTextView
@testable import PlutoApp

@Suite(.serialized, OnMainLoop()) final class AppTests {
    var dir: URL!, w: ProjectWindow!
    private static let prepared: Void = {
        // From scripts/test.sh. The programs that tests start don't need them.
        for v in ["DYLD_FRAMEWORK_PATH", "DYLD_LIBRARY_PATH"] { unsetenv(v) }
        setenv(
            "PLUTO_STATE",
            ProcessInfo.processInfo.environment["PLUTO_DOWNLOADS"] ?? NSTemporaryDirectory()
                + "pluto-state-\(UUID().uuidString)", 1)
        setenv("SHELL", "/bin/zsh", 1)  // whose prompts the terminal knows best
        NSApplication.shared.setActivationPolicy(.accessory)
        Unseen.start()
        LiveMarkdown.isDragging = { false }
    }()
    /// Tests that run at the same time share the clipboard, so whichever asks for it first keeps it until it ends.
    static let clipboard: NSPasteboard = {
        flock(
            Darwin.open(NSTemporaryDirectory() + "pluto-tests-clipboard", O_CREAT | O_RDWR | O_CLOEXEC, 0o600), LOCK_EX)
        return .general
    }()
    static let repo = URL(filePath: #filePath).appending(path: "../../..").standardizedFileURL
    /// The ones scripts/test.sh downloaded.
    private static func useGrammars() throws {
        guard Grammars.countsStarts else { return }
        Grammars.countsStarts = false
        let fm = FileManager.default
        let from = repo.appending(path: "build/grammars")
        try fm.createDirectory(at: Toolbox.folder, withIntermediateDirectories: true)
        for n in try fm.contentsOfDirectory(atPath: from.path) where n.hasPrefix(Grammars.prefix) {
            let to = Toolbox.folder.appending(path: n)
            if !fm.fileExists(atPath: to.path) {
                try fm.createSymbolicLink(at: to, withDestinationURL: from.appending(path: n))
            }
        }
        Grammars.load()
        for l in Language.all { #expect(l.grammar != nil, "\(l.id) is missing. scripts/test.sh downloads it.") }
    }
    init() throws {
        Self.prepared
        try Self.useGrammars()
        if ProcessInfo.processInfo.environment["PLUTO_SPEED"] == nil { Document.patience = 2 }  // so that colours are there right after an edit
        dir = URL(filePath: NSTemporaryDirectory()).appending(path: "pluto-test-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir.appending(path: "src"), withIntermediateDirectories: true)
        try write(
            "src/main.rs",
            "fn main() {\n    let total = add(1, 2);\n    println!(\"{}\", total);\n}\n\nfn add(a: i32, b: i32) -> i32 {\n    a + b\n}\n"
        )
        try write("src/other.rs", "fn other() {\n    add(3, 4);\n}\n")
        try write("notes.md", "# Notes\n\n- one\n")
        State.shared.trust(dir, false)
        w = ProjectWindow(root: dir)
    }
    deinit { w?.window?.close() }
    func write(_ p: String, _ s: String) throws {
        try s.write(to: dir.appending(path: p), atomically: true, encoding: .utf8)
    }
    func disk(_ p: String) -> String {
        (try? String(contentsOf: dir.appending(path: p), encoding: .utf8)) ?? "<missing>"
    }
    /// Waits up to `t` seconds, or longer on GitHub's slower machines.
    func spin(_ t: Double = 5, until f: () -> Bool) -> Bool {
        let end = Date() + (t >= 2 && ProcessInfo.processInfo.environment["CI"] != nil ? t * 4 : t)
        while !f() {
            if Date() > end { return false }
            RunLoop.main.run(until: Date() + 0.02)
        }
        return true
    }
    @discardableResult func open(_ p: String) -> EditorView {
        w.activePane.open(dir.appending(path: p), keep: true)!.editor!
    }
    /// A Rust file holding `s`, with the cursor (or cursors) where each | is.
    func rust(_ s: String, _ name: String = "t.rs") throws -> CodeTextView {
        let parts = s.components(separatedBy: "|")
        try write(name, parts.joined())
        let v = open(name).textView
        var at = 0
        let r = parts.dropLast().map { p -> NSRange in
            at += p.utf16.count
            return .init(location: at, length: 0)
        }
        v.selectionManager.setSelectedRanges(r)
        return v
    }
    /// The text with | at every cursor.
    func shown(_ v: CodeTextView) -> String {
        let s = NSMutableString(string: v.string)
        for r in v.selectionManager.textSelections.map(\.range).reversed() { s.insert("|", at: r.upperBound) }
        return s as String
    }
    func type(_ v: CodeTextView, _ s: String) {
        for c in s {
            c == "\n"
                ? v.insertNewline(nil)
                : v.insertText(String(c), replacementRange: .init(location: NSNotFound, length: 0))
        }
    }
    func git(_ a: String...) throws {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + a
        p.standardOutput = nil
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }
    func key(_ v: CodeTextView, _ s: Selector) { v.doCommand(by: s) }
    func key(_ v: NSView, _ c: String, _ code: UInt16, _ f: NSEvent.ModifierFlags = []) {
        let first = v is TerminalView ? w.terminal : v  // as in the app, the panel is asked before its terminal
        for k in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(
                with: k, location: .zero, modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: v.window!.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c,
                isARepeat: false, keyCode: code)!
            if k == .keyUp { v.keyUp(with: e) } else if !first.performKeyEquivalent(with: e) { v.keyDown(with: e) }
        }
    }
    let tab = #selector(NSResponder.insertTab(_:)), back = #selector(NSResponder.insertBacktab(_:)),
        enter = #selector(NSResponder.insertNewline(_:))
    func snippets(_ s: String) throws {
        try FileManager.default.createDirectory(at: dir.appending(path: ".pluto"), withIntermediateDirectories: true)
        try write(".pluto/snippets.json", s)
    }
    static let shellPath: String = {
        let p = Process()
        let o = Pipe()
        p.executableURL = URL(filePath: "/bin/zsh")
        p.arguments = ["-lic", "printf '%s' \"$PATH\""]
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        try? p.run()
        return String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }()
    func program(_ name: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: dir.appending(path: "bin"), withIntermediateDirectories: true)
        try write("bin/" + name, text)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: dir.appending(path: "bin/" + name).path)
    }
}
