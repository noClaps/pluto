import CryptoKit
import Foundation

/// Everything Pluto knows about one kind of file, from its entry in `languages.json`.
public struct Language {
    public let id: String
    public var name = "", extensions: [String] = [], aliases: [String] = []
    /// Whole names. They may have a `*`, and folders before them.
    public var filenames: [String] = []
    /// Programs whose name after `#!` says that a file is in this language.
    public var interpreters: [String] = []
    public var lineComment: String?, blockComment: (String, String)?
    /// Prose wraps, keeps trailing spaces where they mean something, and does not pair apostrophes.
    public var prose = false
    /// Characters that close themselves when typed.
    public var pairs = ""
    public var closesTags = false
    /// It only works when indented with tabs.
    public var tabs = false
    /// Spaces at the ends of lines mean something, so saving keeps them whatever anything else says.
    public var spaces = false
    /// Its own grammar, then others that only work together with it. Those are languages without a name.
    public var parts: [Part] = []
    public var servers: [LanguageServer] = []

    /// Whether a path ends with one of the names that have a folder or `*`, like `.git/config` or `tsconfig.*.json`.
    public static func named(_ names: [String], _ path: String) -> Bool {
        names.contains { n in
            guard n.contains("/") || n.contains("*") else { return false }
            let want = n.split(separator: "/")
            let have = path.split(separator: "/").suffix(want.count)
            return have.count == want.count
                && zip(want, have).allSatisfy(matches)
        }
    }
    /// Whether a name fits a pattern, where a `*` stands for anything.
    public static func matches(_ pattern: Substring, _ name: Substring) -> Bool {
        guard let star = pattern.firstIndex(of: "*") else { return pattern == name }
        let (a, b) = (pattern[..<star], pattern[pattern.index(after: star)...])
        return name.count >= a.count + b.count && name.hasPrefix(a) && name.hasSuffix(b)
    }

    /// Stands for what is downloaded for it, so that two lists can be compared.
    public var version: String {
        let s = parts.map(\.source)
        let d =
            (try? JSONSerialization.data(withJSONObject: s, options: [.sortedKeys, .withoutEscapingSlashes])) ?? .init()
        return SHA256.hash(data: d).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}

/// One grammar with the queries written for it.
public struct Part: Equatable {
    public let id: String
    public var url = "", revision = "", folder = "."
    /// Addresses, and lines of queries that are written in the list itself.
    public var queries: [String: [String]] = [:]
    /// Text without mistakes, which a new grammar has to parse before it is used.
    public var example = ""
    public var source: [String: Any] {
        [
            "id": id, "url": url, "revision": revision, "folder": folder,
            "queries": queries,
        ]
    }
}

/// How one language uses a server.
public struct LanguageServer {
    public enum Install: Equatable {
        case github(repository: String, file: String, program: String)
        case npm(package: String, program: String)
        case go(package: String, program: String)
    }
    public let name: String
    /// The protocol's name for the language.
    public var languageId = ""
    /// How to start it when it is on PATH. Pluto's own copy gets the same arguments.
    public var command: [String] = []
    /// The oldest major version on PATH that will do, as it says itself with `--version`.
    public var minimumVersion: Int?
    /// Nil when it comes with a toolchain that Pluto does not install.
    public var install: Install?
    /// Programs it does more with, which it looks for on PATH by their names. Only from GitHub.
    public var helpers: [Install] = []
    /// A program this needs, and what to tell the user when it is missing.
    public var needs: (program: String, advice: String)?
    /// Whether it formats this language, even where another server could.
    public var formats = false
    /// Whether it writes to the home folder wherever it is told to, so that it needs one of its own.
    public var ownHome = false
    public var settings: [String: Any] = [:], options: [String: Any] = [:]
    /// Where in its settings the user's options go. Without one they go at the top.
    public var section: String?

    /// What has to be the same wherever this server is listed, since one process serves all its languages.
    var shared: String {
        let a: [Any] = [
            command, minimumVersion ?? 0, ownHome, String(describing: install), String(describing: helpers),
            needs.map { [$0.program, $0.advice] } ?? [], settings,
            options,
            section ?? "",
        ]
        return (try? JSONSerialization.data(withJSONObject: a, options: .sortedKeys)).map {
            String(decoding: $0, as: UTF8.self)
        } ?? ""
    }
}

/// A logo, drawn in its own colours unless there is one for that appearance.
public struct FileLogo {
    public enum Colour: Equatable {
        case text
        case rgb(Int)
    }
    public let name: String
    public var url = "", light: Colour?, dark: Colour?, extensions: [String] = [], filenames: [String] = []
    /// One of the system's own, instead of an address.
    public var symbol: String?
}
