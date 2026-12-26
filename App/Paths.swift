import Foundation

/// A path that is being typed, starting with `./` or `../`.
struct TypedPath {
    /// The folder it has reached, and what is typed of the name after it.
    let folder: String, name: String
    private static let typed = try! NSRegularExpression(
        pattern: #"(?<![\w./~$@})\]-])(\.\.?/(?:[^\s/"'`<>()\[\]{}|;,]+/)*)([^\s/"'`<>()\[\]{}|;,]*)$"#)
    /// Nil when the text doesn't end in one.
    init?(endOf line: String) {
        let s = line as NSString
        guard s.range(of: "./").location != NSNotFound,
            let m = Self.typed.firstMatch(in: line, range: .init(location: 0, length: s.length))
        else { return nil }
        folder = s.substring(with: m.range(at: 1))
        name = s.substring(with: m.range(at: 2))
    }
    /// What is in the folder, in the order of the file tree. With `escaped`, spaces are written as in addresses.
    func suggestions(from base: URL, escaped: Bool) -> [Suggestion] {
        let at = base.appending(path: escaped ? folder.removingPercentEncoding ?? folder : folder)
        let node = Node(at.standardizedFileURL, folder: true, parent: nil)
        return node.kids.enumerated().map { i, n in
            let text = (escaped ? n.name.replacingOccurrences(of: " ", with: "%20") : n.name) + (n.isFolder ? "/" : "")
            return .init(
                label: n.name + (n.isFolder ? "/" : ""), detail: "", kind: n.isFolder ? 19 : 17, filter: text,
                sort: String(format: "%06d", i), text: text, isSnippet: false, before: name.utf16.count, after: 0,
                origin: .path, deprecated: false)
        }
    }
}
