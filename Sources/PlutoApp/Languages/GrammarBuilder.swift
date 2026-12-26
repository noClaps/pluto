import Foundation

/// Compiles a language's grammars on this Mac, from the sources and queries that the list of languages names.
struct GrammarBuilder {
    let parts: [Part]
    /// The version in use, and the folder for the new one.
    let old: URL?, new: URL
    let compare: Bool, checker: String, generator: String, path: String
    let progress: (Double) -> Void

    /// Fills `new` with a folder for each part. If one can't be built or fails its check, none is used, since they belong together.
    func build() throws {
        let fm = FileManager.default
        guard !parts.isEmpty, parts.allSatisfy(\.isSafe) else {
            throw InstallFailure("The list of languages has an unexpected entry.")
        }
        do { try Tool(program: "/usr/bin/xcode-select", arguments: ["-p"]).run() } catch {
            throw InstallFailure("Compiling needs Apple’s command line tools. Install them with “xcode-select --install”.")
        }
        let work = new.appending(path: "work")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try getQueries(work)
        progress(0.1)
        for (i, p) in parts.enumerated() {
            let to = new.appending(path: p.id)
            let library = to.appending(path: "parser.dylib")
            let function: String
            // When only its queries changed, it is not compiled again.
            if let f = old?.appending(path: p.id), f.appending(path: "parser.dylib").isFile,
                (try? String(contentsOf: f.appending(path: "source"), encoding: .utf8)) == p.origin
            {
                try fm.copyItem(at: f.appending(path: "parser.dylib"), to: library)
                function = JSON(data: try Data(contentsOf: f.appending(path: "part.json"))).function.string ?? ""
            } else {
                let name = String(p.repository.map { $0.utf8.allSatisfy(\.isLetterOrDigit) ? $0 : "-" })
                let place = work.appending(path: name)
                if !place.isFolder { try unpack("\(p.url)/archive/\(p.revision).tar.gz", to: place) }
                progress(0.1 + 0.9 * (Double(i) + 0.4) / Double(parts.count))
                function = try compile(place.appending(path: p.folder), to: library)
            }
            try Data(p.origin.utf8).write(to: to.appending(path: "source"))
            try Data(JSON.text(["function": function, "example": p.example]).utf8).write(
                to: to.appending(path: "part.json"))
            let inUse = compare ? old.map { [$0.path] } ?? [] : []
            try Tool(program: checker, arguments: ["--check-grammar", new.path, p.id] + inUse).run(limit: 60)
            progress(0.1 + 0.9 * Double(i + 1) / Double(parts.count))
        }
        try fm.removeItem(at: work)
    }
    /// Gives back the name of the function that returns the grammar.
    private func compile(_ from: URL, to library: URL) throws -> String {
        let src = from.appending(path: "src")
        let parser = src.appending(path: "parser.c")
        if !parser.isFile {
            guard !generator.isEmpty else { throw InstallFailure(Installer.needsGenerator) }
            try Tool(program: generator, arguments: ["generate", "--js-runtime", "native"], path: path, folder: from).run(
                limit: 600)
        }
        guard let text = try? Data(contentsOf: parser, options: .mappedIfSafe) else {
            throw InstallFailure("Its source has no src/parser.c.")
        }
        guard let function = Self.function(text) else {
            throw InstallFailure("Its src/parser.c does not say which function returns the grammar.")
        }
        // Each file by itself, since a scanner can be C++ and a parser is always C.
        var objects: [String] = []
        for (file, compiler, standard) in [
            ("parser.c", "clang", "-std=gnu11"), ("scanner.c", "clang", "-std=gnu11"),
            ("scanner.cc", "clang++", "-std=gnu++17"), ("scanner.cpp", "clang++", "-std=gnu++17"),
        ] where src.appending(path: file).isFile {
            let object = from.appending(path: file + ".o").path
            try Tool(
                program: "/usr/bin/xcrun",
                arguments: [
                    compiler, "-O2", "-w", standard, "-c", "-I", src.path, "-o", object, src.appending(path: file).path,
                ], path: path
            ).run(limit: 600)
            objects.append(object)
        }
        try Tool(
            program: "/usr/bin/xcrun", arguments: ["clang++", "-dynamiclib", "-o", library.path] + objects, path: path
        ).run(limit: 60)
        return function
    }
    /// The function that returns the grammar, which its generated parser declares once. Parsers can have many megabytes.
    static func function(_ parser: Data) -> String? {
        let mark = Array("TSLanguage *tree_sitter_".utf8)
        return parser.withUnsafeBytes { all in
            guard let base = all.baseAddress, let at = memmem(base, all.count, mark, mark.count) else { return nil }
            let rest = all[(at - UnsafeMutableRawPointer(mutating: base) + "TSLanguage *".utf8.count)...]
            let name = rest.prefix { $0.isLetterOrDigit || $0 == UInt8(ascii: "_") }
            return rest.dropFirst(name.count).first == UInt8(ascii: "(") ? String(decoding: name, as: UTF8.self) : nil
        }
    }
    /// Downloads and unpacks an archive of a repository.
    private func unpack(_ url: String, to: URL) throws {
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        let file = to.appending(path: "download.tar.gz")
        try Tool.curl(["--retry", "2", "-o", file.path, url]).run()
        try Tool(program: "/usr/bin/tar", arguments: ["-xzf", file.path, "--strip-components", "1", "-C", to.path]).run()
        try FileManager.default.removeItem(at: file)
    }
    /// Downloads the queries of all parts at once, and writes one file for each kind.
    private func getQueries(_ work: URL) throws {
        func isAddress(_ s: String) -> Bool {
            (s.hasPrefix("https://") || s.hasPrefix("file:///")) && !s.contains(where: \.isWhitespace)
        }
        let all = Set(parts.flatMap { $0.queries.values.joined() }.filter(isAddress)).sorted()
        let files = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1, work.appending(path: "\($0).scm")) })
        if !all.isEmpty {
            // Not with curl's own retries: together with these it can report success for a download that failed.
            let c = Tool.curl(["--parallel", "--fail-early"] + all.flatMap { ["-o", files[$0]!.path, $0] })
            do { try c.run() } catch { try c.run() }
        }
        for p in parts {
            let to = new.appending(path: p.id)
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            for (kind, lines) in p.queries {
                let text = try lines.map { l in
                    try (files[l].map { try String(contentsOf: $0, encoding: .utf8) } ?? l) + "\n"
                }
                try Data(text.joined().utf8).write(to: to.appending(path: kind + ".scm"))
            }
        }
    }
}

extension Part {
    fileprivate var repository: String { "\(url) \(revision)" }
    /// Everything that decides what is compiled.
    fileprivate var origin: String { "\(repository) \(folder)" }
    /// The list was checked when it was read. This holds even if that ever misses something.
    var isSafe: Bool {
        func inside(_ s: some StringProtocol) -> Bool {
            !s.isEmpty && !s.hasPrefix("-") && !s.hasPrefix("/") && !s.split(separator: "/").contains("..")
                && s.utf8.allSatisfy { $0.isLetterOrDigit || "._-/".utf8.contains($0) }
        }
        guard let start = ["https://", "file:///"].first(where: url.hasPrefix) else { return false }
        return inside(url.dropFirst(start.count)) && [id, revision, folder].allSatisfy { inside($0) }
            && queries.keys.allSatisfy { inside($0) }
    }
}
