import AppKit
import CodeEditTextView
import TreeSitter

/// Something that shows a document and must follow its changes.
protocol DocumentObserver: AnyObject {
    /// One exact replacement. `source` is whoever made it.
    func document(_ d: Document, replaced range: NSRange, with string: NSString, from source: AnyObject?)
    /// All replacements of one edit are done and the syntax tree is current.
    func documentDidFinishEdit(_ d: Document)
    func documentStateDidChange(_ d: Document)
    /// Problems, hints or colours from a server changed, but the text did not.
    func documentMarksDidChange(_ d: Document)
}
/// A place in a word, which stays there while the document changes.
final class Spot: DocumentObserver {
    private(set) weak var document: Document?
    /// Nil once the word is gone, or can no longer be told from others.
    private(set) var offset: Int?
    private let word: String, inside: Int
    init(_ d: Document, _ o: Int, in w: NSRange) {
        document = d
        offset = o
        word = d.text.substring(with: w)
        inside = o - w.location
        d.observe(self)
    }
    func document(_ d: Document, replaced r: NSRange, with s: NSString, from x: AnyObject?) {
        guard let o = offset else { return }
        let start = o - inside
        let end = start + word.utf16.count
        if r.upperBound <= start {
            offset = o + s.length - r.length
        } else if r.location < end {
            // Its line was written anew, as formatting does.
            let found = (s as String).ranges(of: word)
            let isWhole = r.location <= start && r.upperBound >= end
            offset = isWhole && found.count == 1 ? r.location + s.range(of: word).location + inside : nil
        }
    }
    func documentDidFinishEdit(_ d: Document) {}
    func documentStateDidChange(_ d: Document) {}
    func documentMarksDidChange(_ d: Document) {}
}

/// One open file, or an untitled one. Every tab showing the same file shares its document.
final class Document {
    enum Conflict { case none, changed, deleted }
    /// Beyond this, a file is plain text only.
    static let plainTextLimit = 10_000_000
    private static var open: [URL: Weak] = [:]
    private struct Weak { weak var document: Document? }
    private static var untitled = 0
    /// Untitled ones too.
    private static let everyone = NSHashTable<Document>.weakObjects()

    private(set) var url: URL?
    let storage: NSTextStorage, id: UUID
    /// Shared by every view of this document, so undo follows the text and not the tab.
    let undo = CEUndoManager()
    private(set) var name: String
    var language: Language? {
        didSet {
            syntax = nil
            parsed = false
            finish()
            if (oldValue?.id == "markdown") != (language?.id == "markdown") { editors.forEach { $0.liveChanged() } }
            if language?.tabs ?? false { indentation.tabs = true }
        }
    }
    /// The user picked it in the status bar, so the text no longer decides.
    private(set) var languageChosen = false
    /// Picks a language, nil for plain text, and remembers it for the next time the file opens.
    func choose(_ l: Language?) {
        languageChosen = true
        use(l)
        rememberLanguage()
    }
    /// Nothing is kept for a language the file would have had anyway.
    private func rememberLanguage() {
        guard let url else { return }
        let isOther = languageChosen && language?.id != Language.of(url, text)?.id
        State.shared.setLanguage(url, isOther ? language?.id ?? "" : nil)
    }
    private var firstLineChanged = false
    /// Follows the file's name, or else its first line.
    private func detectLanguage() {
        firstLineChanged = false
        guard !languageChosen, storage.length <= Self.plainTextLimit else { return }
        use(Language.of(url, text))
    }
    /// Colours and servers follow at once.
    private func use(_ l: Language?) {
        guard l?.id != language?.id else { return }
        language = l
        marksChanged(colours: true)
        changed()
        NotificationCenter.default.post(name: Self.languageChanged, object: self)
    }
    static let languageChanged = Notification.Name("PlutoLanguageChanged")
    private(set) var lines: LineIndex
    private(set) var isDirty = false
    var conflict = Conflict.none { didSet { if conflict != oldValue { changed() } } }
    /// Whether Markdown is shown the way it reads, or as plain source.
    var isLive = true { didSet { if isLive != oldValue { editors.forEach { $0.liveChanged() } } } }
    var indentation = Indentation(), config = EditorConfig()
    private var saved: NSString {
        didSet {
            seen = nil
            written = nil
        }
    }
    private var encoding = String.Encoding.utf8, crlf = false
    private var observers = NSHashTable<AnyObject>.weakObjects()
    private var syntax: Syntax? {
        didSet {
            if syntax !== oldValue {
                syntax?.embeddedCodeArrived = { [weak self] in self?.editors.forEach { $0.embeddedCodeArrived() } }
            }
        }
    }
    private var parsed = false, ahead: Ahead?
    /// Longer texts are always parsed in the background.
    private static let atOnce = 300_000
    /// Counts edits, for work that finishes later.
    private(set) var version = 0
    var text: NSString { storage.string as NSString }
    /// The last replacement's ends as they were before it, for servers.
    private(set) var edited = (start: Place(), end: Place())
    /// What language servers found. These follow the text until newer answers arrive.
    var problems = Marks<Problem>(), tokens = Marks<NSColor>()

    static func at(_ url: URL) throws -> Document {
        let url = url.standardizedFileURL.resolvingSymlinksInPath()
        if let d = open[url]?.document { return d }
        let d = try Document(url: url)
        open[url] = Weak(document: d)
        return d
    }
    static func loaded(_ url: URL) -> Document? { open[url.standardizedFileURL.resolvingSymlinksInPath()]?.document }
    static var all: [Document] { open.values.compactMap(\.document) }

    private init(url: URL) throws {
        let (text, encoding) = try Self.read(url)
        id = UUID()
        self.url = url
        name = url.lastPathComponent
        self.encoding = encoding
        saved = text as NSString
        crlf =
            text.utf8.withContiguousStorageIfAvailable { memmem($0.baseAddress!, $0.count, "\r\n", 2) != nil }
            ?? text.contains("\r\n")
        storage = NSTextStorage(string: text)
        lines = LineIndex(text as NSString)
        if saved.length <= Self.plainTextLimit {
            let id = State.shared.language(url)
            let picked = Language.all.first { $0.id == id }
            languageChosen = id == "" || picked != nil
            language = languageChosen ? picked : Language.of(url, saved)
        }
        // Parsed on another core while the text is laid out here.
        if let language, saved.length > 2000, saved.length < Self.atOnce, let s = Syntax(language) {
            ahead = Ahead(s.parsing(saved.copy() as! NSString), language.id)
        }
        (indentation, config) = Indentation.detect(saved, url: url, language: language)
        Self.everyone.add(self)
    }
    init(untitled text: String = "", name: String? = nil, id: UUID = UUID()) {
        self.id = id
        if let name {
            self.name = name
        } else {
            Self.untitled += 1
            self.name = Self.untitled == 1 ? "Untitled" : "Untitled \(Self.untitled)"
        }
        saved = ""
        storage = NSTextStorage(string: text)
        lines = LineIndex(text as NSString)
        isDirty = !text.isEmpty
        language = Language.of(nil, storage.string as NSString)
        Self.everyone.add(self)
    }
    static func read(_ url: URL) throws -> (String, String.Encoding) {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
            let s = String(data: data, encoding: .utf16)
        {
            return (s, .utf16)
        }
        if data.prefix(8000).contains(0) {
            throw CocoaError(
                .fileReadCorruptFile,
                userInfo: [NSLocalizedDescriptionKey: "\(url.lastPathComponent) is not a text file."])
        }
        if let s = String(data: data, encoding: .utf8) { return (s, .utf8) }
        guard let s = String(data: data, encoding: .isoLatin1) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return (s, .isoLatin1)
    }

    // MARK: Observing
    func observe(_ o: DocumentObserver) { observers.add(o) }
    func unobserve(_ o: DocumentObserver) { observers.remove(o) }
    private var all: [DocumentObserver] { observers.allObjects.compactMap { $0 as? DocumentObserver } }
    var editors: [EditorView] { all.compactMap { $0 as? EditorView } }
    private(set) var marksVersion = 0
    func marksChanged(colours: Bool) {
        if colours { marksVersion += 1 }
        all.forEach { $0.documentMarksDidChange(self) }
    }
    private func changed() { all.forEach { $0.documentStateDidChange(self) } }

    /// Follows what a formatter made of the text, so that typing goes on in its style.
    func followIndentation() {
        let new = Indentation.detect(text, url: url, language: language, before: indentation).0
        guard new != indentation else { return }
        indentation = new
        editors.forEach { $0.applyFont() }
        changed()
    }

    // MARK: Editing
    /// Records a replacement that is already in the storage.
    func replaced(_ range: NSRange, with string: String, from source: AnyObject?) {
        let new = string as NSString
        func at(_ o: Int) -> Place {
            let l = lines.line(at: o)
            return .init(line: l, column: o - lines.start(l))
        }
        edited = (at(range.location), at(range.upperBound))
        version += 1
        // Not while the line is still being typed, when `sh` may become anything.
        if edited.start.line == 0, new.rangeOfCharacter(from: .newlines).location != NSNotFound {
            firstLineChanged = true
        }
        lines.edit(range, new)
        problems.edit(range, new)
        tokens.edit(range, new)
        syntax?.edit(
            range, newLength: new.length, from: edited.start, to: edited.end, now: at(range.location + new.length))
        all.forEach { $0.document(self, replaced: range, with: new, from: source) }
    }
    /// Changes the text from outside its own editor. Call `finish()` once all changes are made.
    func replace(_ range: NSRange, with string: String, from source: AnyObject?) {
        guard range.upperBound <= storage.length, range.length > 0 || !string.isEmpty else { return }
        let editor = editors.first
        // With no view there is nothing to undo through, so older steps would no longer fit the text.
        if let editor {
            undo.setTextView(editor.textView)
            undo.registerMutation(TextMutation(string: string, range: range, limit: storage.length))
        } else {
            undo.clearStack()
        }
        storage.replaceCharacters(
            in: range,
            with: .init(string: string, attributes: editor?.textView.attributesForNewText(at: range.location) ?? [:]))
        replaced(range, with: string, from: source)
    }
    func finish() {
        if firstLineChanged { detectLanguage() }
        if parsed { reparse() }
        let dirty =
            url == nil ? storage.length > 0 : !(storage.length == saved.length && text.isEqual(to: saved as String))
        if dirty != isDirty {
            isDirty = dirty
            changed()
        }
        all.forEach { $0.documentDidFinishEdit(self) }
    }

    private var parseTime = 0.0, parsingLater = false
    /// Whether a newer tree, or one of embedded code, is on its way.
    var isParsing: Bool { parsingLater || syntax?.parsingInner == true }
    /// How long a keystroke or an opening file waits for the parser. Tests that look right after an edit wait longer.
    static var patience = 0.006
    /// Parses at once while that is quick. Otherwise the shifted old tree serves until a background parse is done.
    private func reparse() {
        guard let s = syntax else { return }
        guard !parsingLater else { return }
        if parseTime < 0.002 {
            let t = CACurrentMediaTime()
            let done = s.parse(text, within: Self.patience)
            parseTime = Self.patience > 1 ? 0 : CACurrentMediaTime() - t
            if done { return }
        }
        parsingLater = true
        let start = version
        let work = s.parsing(text.copy() as! NSString)
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let t = CACurrentMediaTime()
            let new = work()
            let took = CACurrentMediaTime() - t
            DispatchQueue.main.async { [weak self] in
                guard let self, syntax === s, version == start, let new else {
                    if let new { ts_tree_delete(new) }
                    self?.parsingLater = false
                    if let self, parsed, version != start { reparse() }
                    return
                }
                parsingLater = false
                parseTime = took
                s.install(new)
                all.forEach { $0.documentDidFinishEdit(self) }
            }
        }
    }

    /// The syntax tree, parsed on first use. Large files are parsed in the background and arrive later.
    var tree: Syntax? {
        if parsed { return syntax }
        guard let language, storage.length <= Self.plainTextLimit else { return nil }
        if syntax == nil {
            guard let s = Syntax(language), let new = Syntax(language) else { return nil }
            syntax = s
            // The first keystroke expects to take as long, and rather comes without new colours than late.
            func done(_ time: Double) -> Syntax {
                parsed = true
                parseTime = Self.patience > 1 ? 0 : time
                return s
            }
            let first = ahead
            ahead = nil
            if let first, version == 0, first.language == language.id {
                if let (new, time) = first.take(within: 5 * Self.patience) {
                    s.install(new)
                    return done(time)
                }
            } else if storage.length < Self.atOnce {
                let t = CACurrentMediaTime()
                if s.parse(text, within: 5 * Self.patience) { return done(CACurrentMediaTime() - t) }
            }
            let copy = text.copy() as! NSString
            let start = version
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                new.parse(copy)
                DispatchQueue.main.async { [weak self] in
                    guard let self, syntax === s else { return }
                    if version != start {
                        syntax = nil
                        _ = tree
                        return
                    }  // edited meanwhile, so start again
                    syntax = new
                    parsed = true
                    all.forEach { $0.documentDidFinishEdit(self) }
                }
            }
        }
        return nil
    }

    // MARK: Saving
    /// Trailing spaces to remove and the final newline to add.
    func tidying() -> [(range: NSRange, string: String)] {
        var edits: [(range: NSRange, string: String)] = []
        let t = text
        if !(language?.spaces ?? false), config.trim ?? !(language?.prose ?? false) {
            let r = try! NSRegularExpression(pattern: "[ \\t]+(?=\\r?$)", options: .anchorsMatchLines)
            edits = r.matches(in: t as String, range: .init(location: 0, length: t.length)).map { ($0.range, "") }
        }
        if config.finalNewline ?? true, t.length > 0, t.character(at: t.length - 1) != 10 {
            if let last = edits.last, last.range.upperBound == t.length {
                edits[edits.count - 1].string = crlf ? "\r\n" : "\n"
            } else {
                edits.append((.init(location: t.length, length: 0), crlf ? "\r\n" : "\n"))
            }
        }
        return edits
    }
    func save(tidy: Bool = true) throws {
        guard let url else { return }
        if tidy, storage.length <= Self.plainTextLimit {
            let edits = tidying()
            if let e = editors.first {
                if !edits.isEmpty { e.textView.apply(edits) }
            } else if !edits.isEmpty {
                for e in edits.reversed() { replace(e.range, with: e.string, from: nil) }
                finish()
            }
        }
        let snapshot = text.copy() as! NSString
        guard
            let data = Self.bytes(snapshot, encoding) ?? (snapshot as String).data(using: encoding)
                ?? (snapshot as String).data(using: .utf8)
        else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        // Written beside the file and swapped in, so a crash cannot leave half a file. Keeps permissions.
        try data.write(to: url, options: .atomic)
        saved = snapshot
        written = data
        isDirty = false
        detectLanguage()
        conflict = .none
        changed()
    }
    /// The quick way to encode a text, or nil if some of it can't be.
    private static func bytes(_ s: NSString, _ e: String.Encoding) -> Data? {
        guard e == .utf8, s.length > 0 else { return nil }
        var d = Data(count: s.maximumLengthOfBytes(using: e.rawValue))
        var used = 0
        var rest = NSRange()
        let n = d.count
        let done = d.withUnsafeMutableBytes {
            s.getBytes(
                $0.baseAddress, maxLength: n, usedLength: &used, encoding: e.rawValue, options: [],
                range: .init(location: 0, length: s.length), remaining: &rest)
        }
        return done && rest.length == 0 ? d.prefix(used) : nil
    }
    func save(as new: URL) throws {
        let new = new.standardizedFileURL.resolvingSymlinksInPath()
        if let url { Self.open[url] = nil }
        languageChosen = languageChosen && Language.isKept(from: url, to: new)
        url = new
        name = new.lastPathComponent
        Self.open[new] = Weak(document: self)
        language = languageChosen ? language : Language.of(new, text)
        rememberLanguage()
        (indentation, config) = Indentation.detect(text, url: new, language: language)
        try save()
        changed()
    }
    /// The file moved, for example by being renamed in the file tree.
    func moved(to new: URL) {
        let new = new.standardizedFileURL.resolvingSymlinksInPath()
        languageChosen = languageChosen && Language.isKept(from: url, to: new)
        if let url {
            Self.open[url] = nil
            State.shared.setLanguage(url, nil)
        }
        url = new
        name = new.lastPathComponent
        Self.open[new] = Weak(document: self)
        detectLanguage()
        rememberLanguage()
        conflict = .none
        changed()
    }

    /// Languages of code embedded in this one that Pluto has not downloaded.
    var missingLanguages: [String] { syntax?.missing.all ?? [] }
    /// A language was downloaded, so this may have colours now, or code in it may.
    static func grammarsChanged() {
        LiveMarkdown.forgetSources()
        for d in everyone.allObjects where d.language != nil {
            d.ahead = nil
            d.syntax = nil
            d.parsed = false
            d.marksChanged(colours: true)
            d.all.forEach { $0.documentDidFinishEdit(d) }
            d.editors.forEach { $0.liveChanged() }
        }
    }
    func extensionsChanged() { detectLanguage() }
    /// Saves without being asked, so never over a file that changed or disappeared meanwhile.
    func autosave() throws {
        guard url != nil, isDirty else { return }
        checkDisk()
        if isDirty, conflict == .none { try save() }
    }

    /// The file as it was when it last matched `saved`, and what was last written to it until that is seen there. Without a change there is no need to read it.
    private var seen: Stamp?, written: Data?
    private struct Stamp: Equatable {
        let size: Int64, inode: UInt64, seconds: Int, nanoseconds: Int
        init?(_ u: URL) {
            var s = stat()
            guard stat(u.path, &s) == 0 else { return nil }
            size = s.st_size
            inode = s.st_ino
            seconds = s.st_mtimespec.tv_sec
            nanoseconds = s.st_mtimespec.tv_nsec
        }
    }
    /// Compares with the disk. Clean files follow it; edited ones ask.
    func checkDisk() {
        guard let url else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            conflict = .deleted
            return
        }
        // Taken before reading, so that a change in between is noticed the next time.
        let now = Stamp(url)
        if let now, now == seen {
            if conflict == .deleted { conflict = .none }
            return
        }
        if let w = written, let d = try? Data(contentsOf: url), d == w {
            written = nil
            seen = now
            if conflict == .deleted { conflict = .none }
            return
        }
        guard let (disk, _) = try? Self.read(url) else { return }
        if saved.isEqual(to: disk) {
            written = nil
            seen = now
            if conflict == .deleted { conflict = .none }
            return
        }
        if text.isEqual(to: disk) {
            saved = disk as NSString
            isDirty = false
            conflict = .none
            changed()
        } else if isDirty {
            conflict = .changed
        } else {
            take(disk)
        }
    }
    /// Replaces the text with what is on disk, touching only the part that differs so cursors stay put.
    func takeDisk() { if let url, let (disk, _) = try? Self.read(url) { take(disk) } }
    private func take(_ disk: String) {
        let new = disk as NSString
        let old = text
        saved = new
        var a = 0
        var b = 0
        let shortest = min(old.length, new.length)
        while a < shortest, old.character(at: a) == new.character(at: a) { a += 1 }
        while b < shortest - a, old.character(at: old.length - 1 - b) == new.character(at: new.length - 1 - b) {
            b += 1
        }
        // Never split a surrogate pair.
        if a > 0, UTF16.isLeadSurrogate(old.character(at: a - 1)) { a -= 1 }
        if b > 0, UTF16.isTrailSurrogate(old.character(at: old.length - b)) { b -= 1 }
        replace(
            .init(location: a, length: old.length - a - b),
            with: new.substring(with: .init(location: a, length: new.length - a - b)), from: nil)
        conflict = .none
        finish()
        changed()
    }
    /// Keeps the editor's version; the next save overwrites the disk.
    func keepMine() {
        if let url, let (disk, _) = try? Self.read(url) { saved = disk as NSString }
        conflict = .none
    }
}

/// A new file's first parse.
private final class Ahead: @unchecked Sendable {
    let language: String
    private let ready = DispatchSemaphore(value: 0)
    private var tree: OpaquePointer?, time = 0.0
    init(_ work: @escaping () -> OpaquePointer?, _ l: String) {
        language = l
        DispatchQueue.global(qos: .userInteractive).async { [self] in
            let t = CACurrentMediaTime()
            tree = work()
            time = CACurrentMediaTime() - t
            ready.signal()
        }
    }
    /// Nil if it takes longer than `limit`.
    func take(within limit: Double) -> (OpaquePointer, Double)? {
        guard ready.wait(timeout: .now() + limit) == .success, let t = tree else { return nil }
        tree = nil
        return (t, time)
    }
    deinit { if let tree { ts_tree_delete(tree) } }
}
