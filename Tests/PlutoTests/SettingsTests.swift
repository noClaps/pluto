import AppKit
import Testing

@testable import PlutoApp

extension AppTests {
    @Test func testSettings() throws {
        defer {
            Settings.forget()
            #expect(Settings.values == .init())
        }
        let e = open("src/main.rs")
        let before = e.textView.layoutManager.estimatedHeight()
        Settings.change {
            $0.fontSize = 20
            $0.theme = .dark
        }
        #expect(NSApp.appearance?.name == .darkAqua)
        #expect(e.textView.layoutManager.estimatedHeight() > before)
        let json = #"{"fontSize": 20, "theme": "dark", "languages": {"python": {"extensions": [".PYX", "py"], "formatOnSave": false}, "c": {"extensions": ["c"]}}, "servers": {"gopls": {"options": {"staticcheck": true, "none": null}, "path": "~/x"}, "rust-analyzer": {"options": {"check": {"command": "clippy"}}}}}"#
        Settings.change { $0 = Settings.read(json) }
        let kept = Settings.values
        Settings.load()
        #expect(Settings.values == kept, "the same after a restart")
        #expect(Settings.fontSize == 20)
        #expect(Language.of(URL(filePath: "/a.pyx"))?.id == "python")
        #expect(Language.of(URL(filePath: "/a.h")) == nil)
        #expect(Language.of(URL(filePath: "/a.pyi")) == nil)
        #expect(Language.of(URL(filePath: "/Cargo.lock"))?.id == "toml")
        let g = ServerKind.named("gopls")!.used.settings["gopls"] as! [String: Any]
        #expect(g["staticcheck"] as? Bool == true)
        #expect(g["semanticTokens"] as? Bool == true)
        #expect((ServerKind.named("rust-analyzer")!.used.settings["rust-analyzer"] as! [String: Any])["check"] != nil)
        #expect(ServerKind.named("rust-analyzer")!.used.options["check"] != nil)
        Settings.change { $0.servers["gopls", default: .init()].enabled = false }
        #expect(!ServerKind.all(for: "go").contains { $0.id == "gopls" })
        Settings.load()
        #expect(!Settings.server("gopls").enabled)
        // From another version of Pluto: what this one doesn't know doesn't take the rest along.
        let odd = Settings.read(
            #"{"new": 1, "theme": "blue", "fontSize": 15, "languages": {"cobol": {}, "c": {"formatOnSave": false}}, "servers": 3}"#
        )
        #expect(odd == .init(fontSize: 15, languages: ["c": .init(formatOnSave: false)]))
        #expect(Settings.read("nonsense") == .init())
    }
    @Test func testSettingsWindow() throws {
        defer {
            Settings.forget()
            SettingsWindow.shared.close()
        }
        let s = SettingsWindow.shared
        s.show()
        _ = spin(0.5) { false }
        both("s-general", s)
        s.tabs.selectedTabViewItemIndex = 1
        _ = spin(1) { false }
        #expect(s.title == "Languages")
        #expect(s.frame.width > 600)
        both("s-languages", s)
        s.tabs.selectedTabViewItemIndex = 2
        _ = spin(1) { false }
        #expect(s.title == "Snippets")
        both("s-snippets", s)
    }
}
