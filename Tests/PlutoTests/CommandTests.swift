import AppKit
import Testing

@testable import PlutoApp

extension AppTests {
    @Test func testCommand() throws {
        let server = CommandServer.shared
        let exe = Bundle(for: AppTests.self).bundleURL.deletingLastPathComponent().appending(path: "Pluto")
        server.windows = { [self.w!] }
        var asked: [Command.Item] = []
        server.open = {
            asked = $0
            for i in $0 { self.w.activePane.open(URL(filePath: i.path), keep: true) }
        }
        server.start()
        defer {
            server.stop()
            server.windows = { AppDelegate.shared.windows }
        }
        func pluto(_ a: String...) throws -> (Process, Pipe) {
            let p = Process()
            let e = Pipe()
            p.executableURL = exe
            p.arguments = ["--cli"] + a
            p.currentDirectoryURL = dir
            p.standardError = e
            p.standardOutput = e
            try p.run()
            return (p, e)
        }
        func text(_ p: Pipe) -> String { String(decoding: p.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
        let (a, _) = try pluto("src/main.rs:2:5", ".")
        #expect(spin { !a.isRunning })
        #expect(a.terminationStatus == 0)
        #expect(asked.first?.line == 2)
        #expect(asked.first?.column == 5)
        #expect(asked.first?.path.hasSuffix("src/main.rs") ?? false)
        #expect(asked.count == 2)
        let (b, _) = try pluto("--wait", "notes.md")
        #expect(spin { self.w.activePane.tab?.name == "notes.md" })
        #expect(!spin(0.6) { !b.isRunning })
        type(w.activePane.editor!.textView, "x")
        w.closeTab(nil)
        #expect(spin { !b.isRunning })
        #expect(b.terminationStatus == 0)
        #expect(disk("notes.md").hasPrefix("x"))
        let (c, e) = try pluto("missing.rs")
        #expect(spin { !c.isRunning })
        #expect(c.terminationStatus == 1)
        #expect(text(e).contains("does not exist"))
        let (d, h) = try pluto("--help")
        #expect(spin { !d.isRunning })
        #expect(text(h).contains("--wait"))
        #expect(try FileManager.default.attributesOfItem(atPath: Command.socket)[.posixPermissions] as? Int == 0o600)
        try write("odd:3", "x")
        #expect(Command.item("odd:3", in: dir.path)?.line == nil)
    }
    @Test func testInstallingTheCommand() throws {
        let script = dir.appending(path: "P.app/Contents/Resources/pluto")
        let bin = dir.appending(path: ".local/bin/pluto").path
        #expect(try CommandInstaller.install(script, home: dir) == .done)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: bin) == script.path)
        #expect(try CommandInstaller.install(script, home: dir) == .done, "again")
        try FileManager.default.removeItem(atPath: bin)
        try write(".local/bin/pluto", "mine")
        #expect(try CommandInstaller.install(script, home: dir) == .taken(bin))
        #expect(disk(".local/bin/pluto") == "mine")
        #expect(CommandInstaller.isOnPath("/usr/bin:\(dir.path)/.local/bin/", home: dir))
        #expect(!CommandInstaller.isOnPath("/usr/bin", home: dir))
        #expect(CommandInstaller.setup("zsh", home: dir).file.lastPathComponent == ".zshrc")
    }
}
