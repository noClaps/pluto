import AppKit
import XCTest

@testable import PlutoApp

extension AppTests {
    func testCommand() throws {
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
        XCTAssertTrue(spin { !a.isRunning })
        XCTAssertEqual(a.terminationStatus, 0)
        XCTAssertEqual(asked.first?.line, 2)
        XCTAssertEqual(asked.first?.column, 5)
        XCTAssertTrue(asked.first?.path.hasSuffix("src/main.rs") ?? false)
        XCTAssertEqual(asked.count, 2)
        let (b, _) = try pluto("--wait", "notes.md")
        XCTAssertTrue(spin { self.w.activePane.tab?.name == "notes.md" })
        XCTAssertFalse(spin(0.6) { !b.isRunning })
        type(w.activePane.editor!.textView, "x")
        w.closeTab(nil)
        XCTAssertTrue(spin { !b.isRunning })
        XCTAssertEqual(b.terminationStatus, 0)
        XCTAssertTrue(disk("notes.md").hasPrefix("x"))
        let (c, e) = try pluto("missing.rs")
        XCTAssertTrue(spin { !c.isRunning })
        XCTAssertEqual(c.terminationStatus, 1)
        XCTAssertTrue(text(e).contains("does not exist"))
        let (d, h) = try pluto("--help")
        XCTAssertTrue(spin { !d.isRunning })
        XCTAssertTrue(text(h).contains("--wait"))
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: Command.socket)[.posixPermissions] as? Int, 0o600)
        try write("odd:3", "x")
        XCTAssertNil(Command.item("odd:3", in: dir.path)?.line)
    }
    func testInstallingTheCommand() throws {
        let script = dir.appending(path: "P.app/Contents/Resources/pluto")
        let bin = dir.appending(path: ".local/bin/pluto").path
        XCTAssertEqual(try CommandInstaller.install(script, home: dir), .done)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: bin), script.path)
        XCTAssertEqual(try CommandInstaller.install(script, home: dir), .done, "again")
        try FileManager.default.removeItem(atPath: bin)
        try write(".local/bin/pluto", "mine")
        XCTAssertEqual(try CommandInstaller.install(script, home: dir), .taken(bin))
        XCTAssertEqual(disk(".local/bin/pluto"), "mine")
        XCTAssertTrue(CommandInstaller.isOnPath("/usr/bin:\(dir.path)/.local/bin/", home: dir))
        XCTAssertFalse(CommandInstaller.isOnPath("/usr/bin", home: dir))
        XCTAssertEqual(CommandInstaller.setup("zsh", home: dir).file.lastPathComponent, ".zshrc")
    }
}
