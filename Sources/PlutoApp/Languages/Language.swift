import AppKit
import PlutoCore
@_exported import LanguageList

extension Language {
    /// What `languages.json` said when Pluto was built. The build checks the file, so it can be read here.
    static let list = try! LanguageFile(Data(languagesFile.utf8))
    static let all = list.languages
    /// Nil until it was downloaded. Then the text has no colours, folding or symbols.
    var grammar: OpaquePointer? { Grammars.grammar(id) }

    var isMarkdown: Bool { id == "markdown" }

    static func with(id: String?) -> Language? { all.first { $0.id == id } }
    static func named(_ name: String) -> Language? {
        let n = name.lowercased()
        return all.first { $0.id == n || $0.aliases.contains(n) || $0.extensions.contains(n) }
    }
    static func of(_ url: URL) -> Language? {
        let e = url.pathExtension.lowercased()
        let f = url.lastPathComponent
        return all.first { $0.filenames.contains(f) } ?? all.first { named($0.filenames, url.path) }
            ?? (e.isEmpty
                ? nil
                : all.first { Settings.language($0.id).extensions?.contains(e) ?? false }
                    ?? all.first { Settings.language($0.id).extensions == nil && $0.extensions.contains(e) })
    }
    /// Whether a language picked for a file outlives its new name. It does not if that name now says another language.
    static func isKept(from old: URL?, to new: URL) -> Bool {
        let l = of(new)
        return l == nil || l?.id == old.flatMap { of($0) }?.id
    }
    /// By its name, or else by the program that its first line says to run it with.
    static func of(_ url: URL?, _ text: NSString) -> Language? {
        if let l = url.flatMap({ of($0) }) { return l }
        guard text.length > 2, text.character(at: 0) == 35, text.character(at: 1) == 33 else { return nil }
        let start = text.substring(to: min(text.length, 256))
        guard let program = Core.take(pluto_interpreter(start)) else { return nil }
        return all.first { $0.interpreters.contains(program) }
    }
}
