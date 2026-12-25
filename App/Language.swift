import AppKit
@_exported import LanguageList

extension Language {
    /// What `languages.json` said when Pluto was built. The build checks the file, so it can be read here.
    static let list = try! LanguageFile(Data(languagesFile.utf8))
    static let all = list.languages
    /// Nil until it was downloaded. Then the text has no colours, folding or symbols.
    var grammar: OpaquePointer? { Grammars.grammar(id) }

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
