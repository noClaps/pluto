// swift-tools-version: 6.2
import PackageDescription

// Each grammar is its own target, because they all bring a slightly different `tree_sitter/parser.h`.
let grammars: [(name: String, path: String, scanner: Bool)] = [
    ("rust", "tree-sitter-rust", true), ("go", "tree-sitter-go", false),
    ("typescript", "tree-sitter-typescript/typescript", true),
    ("tsx", "tree-sitter-typescript/tsx", true), ("javascript", "tree-sitter-javascript", true),
    ("c", "tree-sitter-c", false),
    ("html", "tree-sitter-html", true), ("css", "tree-sitter-css", true),
    ("markdown", "tree-sitter-markdown/tree-sitter-markdown", true),
    ("markdown_inline", "tree-sitter-markdown/tree-sitter-markdown-inline", true), ("json", "tree-sitter-json", false),
    ("toml", "tree-sitter-toml", true), ("yaml", "tree-sitter-yaml", true), ("latex", "tree-sitter-latex", true),
    ("typst", "tree-sitter-typst", true), ("swift", "tree-sitter-swift", true), ("python", "tree-sitter-python", true),
]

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
        .target(
            name: "Grammars", dependencies: grammars.map { .init(stringLiteral: "Grammar_" + $0.name) },
            path: "Grammars", exclude: ["repos", "pins.txt"], sources: ["grammars.c"], publicHeadersPath: "include"),
        .systemLibrary(name: "PlutoCore", path: "core/include"),
        // Ghostty as built by libghostty-spm 2.2.2026121401. The checksum pins it.
        .binaryTarget(
            name: "libghostty",
            url:
                "https://github.com/Lakr233/libghostty-spm/releases/download/upstream.e92100b9874c/GhosttyKit.xcframework.zip",
            checksum: "a80aeef0fe520f19d394a0cb692ec02070e7a63987d6fc3305d7bb1ca6dc97aa"),
        .target(
            name: "PlutoApp",
            dependencies: [
                "TreeSitter", "Grammars", "PlutoCore", "CodeEditTextView", "libghostty",
                .product(name: "SwaTexRender", package: "SwaTex"),
            ],
            path: "App",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-L\(Context.packageDirectory)/core/target/release"]), .linkedLibrary("pluto_core"),
                .linkedLibrary("iconv"), .linkedLibrary("c++"), .linkedFramework("Carbon"),
            ]
        ),
        .executableTarget(
            name: "Pluto", dependencies: ["PlutoApp"], path: "Main", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "PlutoTests", dependencies: ["PlutoApp", .product(name: "SwaTexRender", package: "SwaTex")],
            path: "Tests",
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
        + grammars.map { g in
            .target(
                name: "Grammar_" + g.name, path: "Grammars/repos/" + g.path,
                sources: ["src/parser.c"] + (g.scanner ? ["src/scanner.c"] : []), publicHeadersPath: "src/tree_sitter",
                cSettings: [.headerSearchPath("src"), .unsafeFlags(["-w"])])
        }
)
