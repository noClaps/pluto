import AppKit
import Grammars

/// Everything Pluto knows about one kind of file. To support a new one, add its grammar and an entry here.
struct Language {
    let id: String, name: String
    var extensions: [String] = [], filenames: [String] = [], aliases: [String] = []
    /// The grammar that came with Pluto.
    let builtIn: OpaquePointer
    /// The grammar in use, which is a newer one where Pluto compiled one.
    var grammar: OpaquePointer { Grammars.loaded[id] ?? builtIn }
    var lineComment: String?, blockComment: (String, String)?
    /// Prose wraps, keeps trailing spaces where they mean something, and does not pair apostrophes.
    var prose = false
    var tabs = false, indent = 4
    /// Characters that close themselves when typed.
    var pairs = "(){}[]\"\"''``"
    var closesTags = false

    static let all: [Language] = [
        .init(
            id: "rust", name: "Rust", extensions: ["rs"], builtIn: tree_sitter_rust(), lineComment: "//",
            blockComment: ("/*", "*/"), pairs: "(){}[]\"\""),
        .init(
            id: "go", name: "Go", extensions: ["go"], aliases: ["golang"], builtIn: tree_sitter_go(), lineComment: "//",
            blockComment: ("/*", "*/"), tabs: true),
        .init(
            id: "typescript", name: "TypeScript", extensions: ["ts", "mts", "cts"], builtIn: tree_sitter_typescript(),
            lineComment: "//", blockComment: ("/*", "*/")),
        .init(
            id: "tsx", name: "TSX", extensions: ["tsx"], builtIn: tree_sitter_tsx(), lineComment: "//",
            blockComment: ("/*", "*/"), closesTags: true),
        .init(
            id: "javascript", name: "JavaScript", extensions: ["js", "mjs", "cjs", "jsx"],
            builtIn: tree_sitter_javascript(), lineComment: "//", blockComment: ("/*", "*/"), closesTags: true),
        .init(
            id: "c", name: "C", extensions: ["c", "h"], builtIn: tree_sitter_c(), lineComment: "//",
            blockComment: ("/*", "*/")),
        .init(
            id: "html", name: "HTML", extensions: ["html", "htm"], builtIn: tree_sitter_html(),
            blockComment: ("<!--", "-->"), closesTags: true),
        .init(id: "css", name: "CSS", extensions: ["css"], builtIn: tree_sitter_css(), blockComment: ("/*", "*/")),
        .init(
            id: "markdown", name: "Markdown", extensions: ["md", "markdown"], builtIn: tree_sitter_markdown(),
            blockComment: ("<!--", "-->"), prose: true, pairs: "(){}[]``"),
        .init(id: "markdown_inline", name: "", builtIn: tree_sitter_markdown_inline()),
        .init(
            id: "json", name: "JSON", extensions: ["json", "jsonc"], builtIn: tree_sitter_json(), lineComment: "//",
            pairs: "{}[]\"\""),
        .init(
            id: "toml", name: "TOML", extensions: ["toml"], filenames: ["Cargo.lock"], builtIn: tree_sitter_toml(),
            lineComment: "#"),
        .init(
            id: "yaml", name: "YAML", extensions: ["yaml", "yml"], builtIn: tree_sitter_yaml(), lineComment: "#",
            indent: 2),
        .init(
            id: "latex", name: "LaTeX", extensions: ["tex", "sty", "cls"], aliases: ["math"],
            builtIn: tree_sitter_latex(), lineComment: "%", prose: true, pairs: "(){}[]$$"),
        .init(
            id: "typst", name: "Typst", extensions: ["typ"], builtIn: tree_sitter_typst(), lineComment: "//",
            blockComment: ("/*", "*/"), prose: true, pairs: "(){}[]\"\"$$"),
        .init(
            id: "swift", name: "Swift", extensions: ["swift"], builtIn: tree_sitter_swift(), lineComment: "//",
            blockComment: ("/*", "*/"), pairs: "(){}[]\"\""),
        .init(
            id: "python", name: "Python", extensions: ["py", "pyi"], aliases: ["py"], builtIn: tree_sitter_python(),
            lineComment: "#", pairs: "(){}[]\"\"''"),
    ]
    static func named(_ name: String) -> Language? {
        let n = name.lowercased()
        return all.first { $0.id == n || $0.aliases.contains(n) || $0.extensions.contains(n) }
    }
    static func of(_ url: URL) -> Language? {
        let e = url.pathExtension.lowercased()
        let f = url.lastPathComponent
        return all.first { $0.filenames.contains(f) }
            ?? (e.isEmpty
                ? nil
                : all.first { Settings.language($0.id).extensions?.contains(e) ?? false }
                    ?? all.first { Settings.language($0.id).extensions == nil && $0.extensions.contains(e) })
    }
}
