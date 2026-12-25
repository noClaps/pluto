import Foundation
import PlutoCore

/// Swift's side of the Rust core. Everything here may be called from any thread.
enum Core {
    struct Found: Decodable { let path: String, hits: [Int] }
    struct Match: Decodable {
        let line: Int, start: Int, end: Int
        var endLine: Int?, replacement: String?
    }
    struct FileMatches: Decodable { let path: String, matches: [Match] }
    struct GitStatus: Decodable { let branch: String, root: String, git: [String], files: [String: String] }
    struct Hunk: Decodable, Equatable { let start: Int, count: Int, oldStart: Int, oldCount: Int }
    struct Request: Encodable {
        var query = "", mode = "text", caseSensitive = false, word = false, kind = "", scope = "", replacement: String?,
            include = "", exclude = "", unsaved: [String: String] = [:]
    }

    static func take(_ text: UnsafeMutablePointer<CChar>?) -> String? {
        guard let text else { return nil }
        defer { pluto_free(text) }
        return String(cString: text)
    }
    private static func decode<T: Decodable>(_ text: String?) -> T? {
        text.flatMap { try? JSONDecoder().decode(T.self, from: Data($0.utf8)) }
    }
    private static func json(_ v: some Encodable) -> String {
        (try? JSONEncoder().encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// A project's file list as it was when scanned.
    final class Files: @unchecked Sendable {
        private let handle: OpaquePointer
        init(root: URL) { handle = pluto_files_scan(root.path) }
        deinit { pluto_files_free(handle) }
        var count: Int { Int(pluto_files_count(handle)) }
        /// The folders that are not ignored, empty ones included.
        var folders: [String] { Core.decode(Core.take(pluto_files_folders(handle))) ?? [] }
        func find(_ query: String, recent: [String] = [], limit: Int = 60) -> [Found] {
            Core.decode(Core.take(pluto_files_find(handle, query, Core.json(recent), UInt32(limit)))) ?? []
        }
    }

    /// Patterns that a language server watches files with.
    final class Globs: @unchecked Sendable {
        private let handle: OpaquePointer
        init(_ patterns: [String]) { handle = pluto_globs_new(Core.json(patterns)) }
        deinit { pluto_globs_free(handle) }
        func match(_ path: String) -> Bool { pluto_globs_match(handle, path) }
    }

    /// Languages whose code can be searched by meaning. Prose has no symbols.
    private static let languages: Void = addLanguages()
    /// The core takes the first match, so languages with extensions chosen by the user come first.
    static func addLanguages() {
        for l in Language.all.sorted(by: {
            Settings.language($0.id).extensions != nil && Settings.language($1.id).extensions == nil
        }) where !l.prose && !l.name.isEmpty {
            guard let grammar = l.grammar else { continue }
            pluto_add_language(
                l.id, ((Settings.language(l.id).extensions ?? l.extensions) + l.filenames + l.interpreters.map { "#!" + $0 }).joined(separator: ","),
                UnsafeRawPointer(grammar))
        }
    }
    /// Symbol and Pattern matches in one text.
    static func search(text: String, _ language: Language, _ request: Request) -> (matches: [Match], error: String?) {
        struct Within: Decodable { let matches: [Match], error: String? }
        _ = languages
        let r: Within? = decode(take(pluto_search_text(text, language.id, json(request))))
        return (r?.matches ?? [], r?.error)
    }
    /// Reports each file as it is found, from several threads. Returns an error message for a bad query.
    static func search(root: URL, _ request: Request, found: @escaping (FileMatches) -> Bool) -> String? {
        final class Box {
            let call: (FileMatches) -> Bool
            init(_ c: @escaping (FileMatches) -> Bool) { call = c }
        }
        _ = languages
        let box = Box(found)
        return withExtendedLifetime(box) {
            take(
                pluto_search(
                    root.path, json(request),
                    { context, text in
                        guard let context, let text,
                            let file = try? JSONDecoder().decode(
                                FileMatches.self, from: Data(bytes: text, count: strlen(text)))
                        else { return true }
                        return Unmanaged<Box>.fromOpaque(context).takeUnretainedValue().call(file)
                    }, Unmanaged.passUnretained(box).toOpaque()))
        }
    }
    static func unescape(_ html: String, attribute: Bool) -> String { take(pluto_unescape(html, attribute)) ?? html }
    static func gitStatus(_ root: URL) -> GitStatus? { decode(take(pluto_git_status(root.path))) }
    static func gitBase(_ file: URL) -> String? { take(pluto_git_base(file.path)) }
    static func diff(_ before: String, _ after: String) -> [Hunk] { decode(take(pluto_diff(before, after))) ?? [] }
}
