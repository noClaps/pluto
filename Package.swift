// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Pluto",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(path: "Packages/CodeEditTextView"),
        .package(url: "https://github.com/PhraseHQ/SwaTex", exact: "0.6.0"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6", traits: []),
    ],
    targets: [
        // Only the header: the code comes with the Rust core, so there is one copy of the parser.
        .systemLibrary(name: "TreeSitter"),
        // Reads languages.json, for the build and for the app.
        .target(name: "LanguageList", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "LanguageTool", dependencies: ["LanguageList"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .plugin(name: "EmbedLanguages", capability: .buildTool(), dependencies: ["LanguageTool"]),
        .systemLibrary(name: "PlutoCore", path: "crates/pluto-core/include"),
        .target(name: "CrashLog"),
        // Crashes on purpose, for the tests.
        .executableTarget(name: "CrashTest", dependencies: ["CrashLog"]),
        .target(
            name: "PlutoApp",
            dependencies: [
                "TreeSitter", "LanguageList", "PlutoCore", "CrashLog", "CodeEditTextView",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "SwaTexRender", package: "SwaTex"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-L\(Context.packageDirectory)/target/release"]), .linkedLibrary("pluto_core"),
                .linkedLibrary("iconv"),
            ],
            plugins: ["EmbedLanguages"]
        ),
        .executableTarget(
            name: "Pluto", dependencies: ["PlutoApp"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "PlutoTests", dependencies: [
                "PlutoApp", "CrashTest", "LanguageTool", .product(name: "SwaTexRender", package: "SwaTex"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
