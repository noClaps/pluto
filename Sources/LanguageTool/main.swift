import Foundation
import LanguageList

// Used while building:
//   LanguageTool embed languages.json out.swift       checks the file and puts it into the app
//   LanguageTool icons languages.json folder          downloads the icons it names
// Every week, or by hand after `swift build --build-tests`:
//   LanguageTool update languages.json [--no-tests]   moves to newer commits that work
// By hand:
//   LanguageTool latex-suite data.json out.json       turns the snippets of Obsidian's Latex Suite into Pluto's
func stop(_ s: String) -> Never {
    FileHandle.standardError.write(Data((s + "\n").utf8))
    exit(1)
}
/// macOS misreads arcs whose two flags are written without spaces, such as `a32 32 0 00-.8-7.8`, so those get spaces.
func spacingArcs(_ svg: String) -> String {
    svg.replacing(#/(\sd\s*=\s*)(["'])(.*?)\2/#.dotMatchesNewlines()) { m in
        let path = m.3.replacing(#/([aA])([^a-zA-Z]*(?:[eE][-+]?\d[^a-zA-Z]*)*)/#) { arc in
            var rest = Substring(arc.2)
            var out: [Substring] = []
            while true {
                rest = rest.drop { $0.isWhitespace || $0 == "," }
                guard !rest.isEmpty else { break }
                // The fourth and fifth of every seven numbers are the flags, which are one digit each.
                let isFlag = [3, 4].contains(out.count % 7)
                guard
                    let n = isFlag
                        ? rest.prefixMatch(of: #/[01]/#)?.0
                        : rest.prefixMatch(of: #/[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/#)?.0
                else { return String(arc.0) }
                out.append(n)
                rest = rest.dropFirst(n.count)
            }
            return arc.1 + out.joined(separator: " ")
        }
        return "\(m.1)\(m.2)\(path)\(m.2)"
    }
}
let a = CommandLine.arguments
if a.count == 4, a[1] == "latex-suite" {
    do {
        let s = try LatexSuite(Data(contentsOf: URL(filePath: a[2])))
        try s.write(to: a[3])
        print("\(s.result.count) snippets written")
        for l in s.left { print("left out: \(l)") }
    } catch { stop("error: \(error.localizedDescription)") }
    exit(0)
}
guard a.count > 2, let data = FileManager.default.contents(atPath: a[2]) else {
    stop("error: cannot read languages.json")
}
let list: LanguageFile
do { list = try LanguageFile(data) } catch let m as LanguageFile.Mistakes {
    stop(m.all.map { "\(a[2]): error: \($0)" }.joined(separator: "\n"))
}

switch a[1] {
case "embed" where a.count == 4:
    let text = String(decoding: data, as: UTF8.self)
    try "let languagesFile = ##\"\"\"\n\(text)\n\"\"\"##\n".write(toFile: a[3], atomically: true, encoding: .utf8)
case "icons" where a.count == 4:
    let folder = URL(filePath: a[3], directoryHint: .isDirectory)
    let record = folder.appending(path: "sources.json")
    let old = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: record))) ?? [:]
    let logos = list.logos.filter { $0.symbol == nil }
    let new = Dictionary(uniqueKeysWithValues: logos.map { ($0.name, $0.url) })
    func file(_ n: String, _ end: String = "svg") -> URL { folder.appending(path: "\(n).\(end)") }
    let wanted = logos.filter {
        old[$0.name] != $0.url || !FileManager.default.fileExists(atPath: file($0.name).path)
    }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if !wanted.isEmpty {
        func download() throws -> Bool {
            let p = Process()
            p.executableURL = URL(filePath: "/usr/bin/curl")
            p.arguments =
                ["-fsSL", "--proto", "=https", "--connect-timeout", "20", "--parallel", "--fail-early"]
                + wanted.flatMap { ["-o", file($0.name, "part").path, $0.url] }
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        }
        // Not with curl's own retries: together with --parallel they can report success for a download that failed.
        if try !download(), try !download() { stop("error: the icons could not be downloaded.") }
        for l in wanted {
            guard let s = try? String(contentsOf: file(l.name, "part"), encoding: .utf8), s.contains("<svg") else {
                stop("languages.json: error: the icon of \(l.name) is not an SVG: \(l.url)")
            }
            try spacingArcs(s).write(to: file(l.name), atomically: true, encoding: .utf8)
            try FileManager.default.removeItem(at: file(l.name, "part"))
        }
    }
    for n in old.keys where new[n] == nil { try? FileManager.default.removeItem(at: file(n)) }
    try JSONEncoder().encode(new).write(to: record)
case "update" where a.count == 3 || a.count == 4 && a[3] == "--no-tests":
    // Between what the tests print, also in a log.
    setvbuf(stdout, nil, _IOLBF, 0)
    do { try Update(a[2]).run(tests: a.count == 3) } catch { stop("error: \(error.localizedDescription)") }
default: stop("error: unknown command \(a.dropFirst().joined(separator: " "))")
}
