import AppKit
import XCTest

@testable import PlutoApp

extension AppTests {
    func testSettingsFile() throws {
        let u = Settings.url
        XCTAssertFalse(u.path.contains(".config"))
        defer {
            try? FileManager.default.removeItem(at: u)
            Settings.load()
            XCTAssertEqual(Settings.values, .init())
        }
        func put(_ s: String) throws {
            try FileManager.default.createDirectory(
                at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(s.utf8).write(to: u)
            Settings.load()
        }
        Settings.start()
        let e = open("src/main.rs")
        let before = e.textView.layoutManager.estimatedHeight()
        try Data(#"{"fontSize": 20, "theme": "dark"}"#.utf8).write(to: u)
        XCTAssertTrue(spin { Settings.fontSize == 20 }, "edited by hand")
        XCTAssertEqual(NSApp.appearance?.name, .darkAqua)
        XCTAssertGreaterThan(e.textView.layoutManager.estimatedHeight(), before)
        for (bad, says) in [
            (#"{"fontSize": 14,"#, "line 1"), (#"{"fontSize": "big"}"#, "fontSize"),
            (#"{"fontsize": 14}"#, "fontsize is not a setting"), (#"{"theme": "blue"}"#, "theme"),
            (#"{"languages": {"cobol": {}}}"#, "cobol"),
            (#"{"servers": {"gopls": {"enabled": 1}}}"#, "servers.gopls.enabled"), ("[]", "object"),
        ] {
            try put(bad)
            XCTAssertTrue(Settings.mistake?.contains(says) ?? false, "\(bad): \(Settings.mistake ?? "nothing")")
            XCTAssertEqual(Settings.fontSize, 20)
        }
        Settings.fontSize = 15
        XCTAssertEqual(try String(contentsOf: u, encoding: .utf8), "[]", "a broken file is left alone")
        try put(
            #"{"languages": {"python": {"extensions": [".PYX", "py"], "formatOnSave": false}, "c": {"extensions": ["c"]}}, "servers": {"gopls": {"options": {"staticcheck": true}, "path": "~/x"}, "rust-analyzer": {"options": {"check": {"command": "clippy"}}}}}"#
        )
        XCTAssertNil(Settings.mistake)
        XCTAssertEqual(Language.of(URL(filePath: "/a.pyx"))?.id, "python")
        XCTAssertNil(Language.of(URL(filePath: "/a.h")))
        XCTAssertNil(Language.of(URL(filePath: "/a.pyi")))
        XCTAssertEqual(Language.of(URL(filePath: "/Cargo.lock"))?.id, "toml")
        let g = ServerKind.named("gopls")!.used.settings["gopls"] as! [String: Any]
        XCTAssertEqual(g["staticcheck"] as? Bool, true)
        XCTAssertEqual(g["semanticTokens"] as? Bool, true)
        XCTAssertNotNil((ServerKind.named("rust-analyzer")!.used.settings["rust-analyzer"] as! [String: Any])["check"])
        XCTAssertNotNil(ServerKind.named("rust-analyzer")!.used.options["check"])
        XCTAssertEqual(try Settings.read(Settings.write(Settings.values)), Settings.values)
        Settings.change { $0.servers["gopls", default: .init()].enabled = false }
        XCTAssertFalse(ServerKind.all(for: "go").contains { $0.id == "gopls" })
        XCTAssertTrue(try String(contentsOf: u, encoding: .utf8).contains("\"enabled\" : false"))
    }
    func testSettingsWindow() throws {
        defer {
            try? FileManager.default.removeItem(at: Settings.url)
            Settings.load()
            SettingsWindow.shared.close()
        }
        let s = SettingsWindow.shared
        s.show()
        _ = spin(0.5) { false }
        both("s-general", s)
        s.tabs.selectedTabViewItemIndex = 1
        _ = spin(1) { false }
        XCTAssertEqual(s.title, "Languages")
        XCTAssertGreaterThan(s.frame.width, 600)
        both("s-languages", s)
        s.tabs.selectedTabViewItemIndex = 2
        _ = spin(1) { false }
        XCTAssertEqual(s.title, "Snippets")
        both("s-snippets", s)
        try FileManager.default.createDirectory(
            at: Settings.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"fontSize": 14,}x"#.utf8).write(to: Settings.url)
        Settings.load()
        both("s-mistake", s)
        shoot(w.window, "s-mistake-bar")
    }
}
