// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Pluto",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(path: "Packages/CodeEditTextView"),
        .package(url: "https://github.com/PhraseHQ/SwaTex", exact: "0.6.0"),
    ],
    targets: [
        // Only the header: the code comes with the Rust core, so there is one copy of the parser.
        .systemLibrary(name: "TreeSitter", path: "Packages/TreeSitter/include"),
        // Reads languages.json, for the build and for the app.
        .target(name: "LanguageList", path: "LanguageList", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "LanguageTool", dependencies: ["LanguageList"], path: "LanguageTool",
            swiftSettings: [.swiftLanguageMode(.v5)]),
        .plugin(name: "EmbedLanguages", capability: .buildTool(), dependencies: ["LanguageTool"]),
        .systemLibrary(name: "PlutoCore", path: "core/include"),
        .target(name: "CrashLog", path: "CrashLog"),
        // Crashes on purpose, for the tests.
        .executableTarget(name: "CrashTest", dependencies: ["CrashLog"], path: "CrashTest"),
        // Ghostty as built by libghostty-spm 2.2.2026121401. The checksum pins it.
        .binaryTarget(
            name: "libghostty",
            url:
                "https://github.com/Lakr233/libghostty-spm/releases/download/upstream.e92100b9874c/GhosttyKit.xcframework.zip",
            checksum: "a80aeef0fe520f19d394a0cb692ec02070e7a63987d6fc3305d7bb1ca6dc97aa"),
        .target(
            name: "PlutoApp",
            dependencies: [
                "TreeSitter", "LanguageList", "PlutoCore", "CrashLog", "CodeEditTextView", "libghostty",
                .product(name: "SwaTexRender", package: "SwaTex"),
            ],
            path: "App",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-L\(Context.packageDirectory)/core/target/release"]), .linkedLibrary("pluto_core"),
                .linkedLibrary("iconv"), .linkedLibrary("c++"), .linkedFramework("Carbon"),
            ],
            plugins: ["EmbedLanguages"]
        ),
        .executableTarget(
            name: "Pluto", dependencies: ["PlutoApp"], path: "Main", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "PlutoTests", dependencies: ["PlutoApp", "CrashTest", .product(name: "SwaTexRender", package: "SwaTex")],
            path: "Tests",
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
