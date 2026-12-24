// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "TextPrototype",
    platforms: [.macOS("27.0")],
    dependencies: [.package(path: "vendor/CodeEditTextView")],
    targets: [
        .executableTarget(name: "TextPrototype", dependencies: ["CodeEditTextView"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "TreeSitter", path: "vendor/runtime", sources: ["src/lib.c"], publicHeadersPath: "include", cSettings: [.headerSearchPath("src"), .define("_DARWIN_C_SOURCE")]),
        .target(name: "Grammars", path: "vendor", exclude: ["CodeEditTextView", "CodeEditSourceEditor", "CodeEditLanguages", "tree-sitter", "queries", "runtime"], sources: [
            "ts-rust/src/parser.c", "ts-rust/src/scanner.c", "ts-typescript/typescript/src/parser.c", "ts-typescript/typescript/src/scanner.c",
            "ts-markdown/tree-sitter-markdown/src/parser.c", "ts-markdown/tree-sitter-markdown/src/scanner.c",
            "ts-markdown/tree-sitter-markdown-inline/src/parser.c", "ts-markdown/tree-sitter-markdown-inline/src/scanner.c",
        ], publicHeadersPath: "include", cSettings: [.headerSearchPath("ts-typescript/typescript/src")]),
        .executableTarget(name: "QueryPrototype", dependencies: ["Grammars", "TreeSitter"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
