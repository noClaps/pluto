import XCTest

@testable import LanguageList
@testable import PlutoApp

/// Installs things served from disk.
final class InstallerTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "pluto-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }
    private func at(_ p: String) -> URL { dir.appending(path: p) }
    private func write(_ p: String, _ s: String, runs: Bool = false) throws {
        try FileManager.default.createDirectory(at: at(p).deletingLastPathComponent(), withIntermediateDirectories: true)
        try s.write(to: at(p), atomically: true, encoding: .utf8)
        if runs { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: at(p).path) }
    }
    private func read(_ p: String) -> String { (try? String(contentsOf: at(p), encoding: .utf8)) ?? "" }
    private func count(_ p: String) throws -> Int { try FileManager.default.contentsOfDirectory(atPath: at(p).path).count }
    @discardableResult private func tool(_ program: String, _ arguments: String...) throws -> Data {
        try Tool(program: program, arguments: arguments).run()
    }

    func testTools() throws {
        func sh(_ s: String) -> Tool { .init(program: "/bin/sh", arguments: ["-c", s]) }
        func why(_ f: () throws -> Void) -> String? {
            do { try f() } catch { return error.localizedDescription }
            return nil
        }
        // More than a pipe holds, on both sides.
        XCTAssertEqual(try sh("yes | head -c 300000 >&2; yes | head -c 300000").run().count, 300_000)
        XCTAssertEqual(why { try sh("echo a >&2; echo ' b ' >&2; echo >&2; exit 1").run() }, "b")
        XCTAssertEqual(why { try sh("exit 1").run() }, "It failed without saying why.")
        XCTAssertEqual(why { try sh("kill -9 $$").run() }, "It failed without saying why.")
        XCTAssertNotNil(why { try Tool(program: "/nonexistent").run() })
        XCTAssertNil(why { try sh("true").run(limit: 10) })
        XCTAssertEqual(why { try sh("echo 'x: error: y' >&2; echo z >&2; exit 1").run(limit: 10) }, "x: error: y")
        XCTAssertEqual(why { try sh("echo z >&2; exit 1").run(limit: 10) }, "z")
        let start = Date()
        XCTAssertEqual(why { try sh("exec sleep 30").run(limit: 0.3) }, "It took too long.")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        let t = Tool(
            program: "/bin/sh", arguments: ["-c", "echo $PATH $A; pwd -P"], path: "/usr/bin:/bin", folder: dir,
            environment: ["A": "b"])
        XCTAssertEqual(
            String(decoding: try t.run(), as: UTF8.self), "/usr/bin:/bin b\n\(dir.resolvingSymlinksInPath().path.hasPrefix("/private") ? "" : "/private")\(dir.resolvingSymlinksInPath().path)\n")
    }
    func testAssetNames() {
        for (pattern, name, fits) in [
            ("a-*.zip", "a-1.zip", true), ("a-*.zip", "a-1.zip.sig", false), ("a", "a", true), ("a", "ab", false),
            ("aba*aba", "ababa", false), ("*", "x", true),
        ] { XCTAssertEqual(Installer.matches(pattern, name), fits, "\(pattern) \(name)") }
    }
    /// A release in each form that servers are published in.
    func testReleases() throws {
        try write("in/deep/tool", "#!/bin/sh\necho hi\n")
        let deep = at("in/deep/tool").path
        try tool("/usr/bin/tar", "-czf", at("t-1.tar.gz").path, "-C", at("in").path, "deep")
        try tool("/usr/bin/tar", "-cJf", at("t-1.tar.xz").path, "-C", at("in").path, "deep")
        try tool("/usr/bin/ditto", "-c", "-k", at("in").path, at("t-1.zip").path)
        try tool("/usr/bin/gzip", "-c", deep).write(to: at("t-1.gz"))
        try tool("/bin/cp", deep, at("t-1-plain").path)
        for name in ["t-1.tar.gz", "t-1.tar.xz", "t-1.zip", "t-1.gz", "t-1-plain"] {
            let sum = String(decoding: try tool("/usr/bin/shasum", "-a", "256", at(name).path), as: UTF8.self).prefix(64)
            func release(_ tag: String, _ digest: String?) throws {
                var a: [String: Any] = [
                    "name": name, "size": 1, "browser_download_url": "file://\(at(name).path)",
                ]
                a["digest"] = digest
                try write("latest", JSON.text(["tag_name": tag, "assets": [a]] as [String: Any]))
            }
            let latest = "file://\(at("latest").path)"
            func install(_ asset: String, _ program: String, _ to: String) -> String? {
                Installer(source: .release(url: latest, asset: asset, program: program), folder: at(to), path: "").run()
            }
            let pattern = name.replacingOccurrences(of: "1", with: "*")
            let out = "out-\(name)"
            try release("v/1", "sha256:\(sum)")
            XCTAssertNil(install(pattern, "tool", out))
            XCTAssertEqual(try tool(at("\(out)/v-v-1/tool").path), Data("hi\n".utf8), name)
            XCTAssertFalse(at("\(out)/v-v-1/download").isFile)
            // A program given with its path stays there.
            if name.contains(".tar") || name.contains(".zip") {
                XCTAssertNil(install(name, "deep/tool", "kept-\(name)"))
                XCTAssertTrue(at("kept-\(name)/v-v-1/deep/tool").isFile)
                XCTAssertEqual(install(name, "other", "none-\(name)"), "The download does not contain the program.")
            }
            // The same version is not downloaded again, and a bad checksum leaves the working one alone.
            try release("v/1", "sha256:00")
            XCTAssertNil(install(pattern, "tool", out))
            try release("v2", "sha256:00")
            XCTAssertTrue(install(pattern, "tool", out)?.contains("did not match its published checksum") ?? false)
            try release("v2", nil)
            XCTAssertTrue(install(pattern, "tool", out)?.contains("no checksum") ?? false)
            XCTAssertEqual(install("other", "tool", out), "The latest release has nothing for this Mac.")
            XCTAssertEqual(JSON(data: Data(read("\(out)/installed.json").utf8)).version.string, "v/1")
            XCTAssertEqual(try count(out), 2)
            try release("v3", "sha256:\(sum)")
            XCTAssertNil(install(pattern, "tool", out))
            XCTAssertTrue(at("\(out)/v-v3/tool").isFile)
        }
        try write("latest", "[]")
        XCTAssertTrue(
            Installer(source: .release(url: "file://\(at("latest").path)", asset: "a", program: "a"), folder: at("x"), path: "")
                .run()?.contains("unexpected answer") ?? false)
    }

    /// With stand-ins for Pluto's JavaScript runtime and for Go, which write down how they were called.
    func testPackages() throws {
        let base = "file://\(dir.path)"
        try write("npm/@a/b/latest", #"{"version": "1.2.0"}"#)
        try write("go/x.org/tool/@latest", #"{"Version": "v0.3.0"}"#)
        try write(
            "bin/bun",
            "#!/bin/sh\necho \"$@|$PATH|$BUN_INSTALL_CACHE_DIR\" > asked\nmkdir -p \"$BUN_INSTALL_CACHE_DIR\" node_modules\n",
            runs: true)
        try write("bin/go", "#!/bin/sh\necho \"$@|$GOFLAGS|\" > asked\n[ -e ../nothing ] || echo > \"$GOBIN/tool\"\n", runs: true)
        let path = "\(at("bin").path):/usr/bin:/bin"
        func npm() -> String? {
            Installer(
                source: .npm(registry: base + "/npm", package: "@a/b"), folder: at("n"), path: path,
                runtime: at("bin/bun").path
            ).run()
        }
        XCTAssertNil(npm())
        XCTAssertEqual(
            read("n/v-1.2.0/asked"),
            "install --production --ignore-scripts --registry \(base)/npm|\(path)|\(at("n/cache").path)\n")
        let package = JSON(data: Data(read("n/v-1.2.0/package.json").utf8))
        XCTAssertEqual(package.dependencies["@a/b"].string, "1.2.0")
        XCTAssertTrue(at("n/v-1.2.0/node_modules").isFolder)
        XCTAssertEqual(try count("n"), 2, "the cache is gone")
        // The same version is not installed again. A failure leaves the working one.
        try write("bin/bun", "#!/bin/sh\necho no >&2; exit 1\n", runs: true)
        XCTAssertNil(npm())
        try write("npm/@a/b/latest", #"{"version": "1.3.0"}"#)
        XCTAssertEqual(npm(), "no")
        XCTAssertTrue(read("n/installed.json").contains("v-1.2.0"))

        func go() -> String? {
            Installer(source: .go(proxy: base + "/go", package: "x.org/tool", program: "tool"), folder: at("g"), path: path)
                .run()
        }
        XCTAssertNil(go())
        XCTAssertEqual(read("g/v-v0.3.0/asked"), "install x.org/tool@v0.3.0||\n")
        XCTAssertTrue(at("g/v-v0.3.0/tool").isFile)
        try write("go/x.org/tool/@latest", #"{"Version": "v0.4.0"}"#)
        try write("g/nothing", "")
        XCTAssertEqual(go(), "Go built nothing.")
        XCTAssertTrue(read("g/installed.json").contains("v-v0.3.0"))
    }

    private static let parser =
        "typedef int TSLanguage;\nvoid *tree_sitter_a_external_scanner_create(void);\nconst TSLanguage *tree_sitter_a(void) { return (void *)VALUE; }\n"
    /// Two grammars that belong together.
    func testGrammars() throws {
        let fm = FileManager.default
        func pack(_ folder: String, _ to: String) throws {
            try fm.createDirectory(at: at(to).deletingLastPathComponent(), withIntermediateDirectories: true)
            try tool("/usr/bin/tar", "-czf", at(to).path, "-C", dir.path, folder)
        }
        let base = "file://\(dir.path)"
        try write("q/base.scm", "(y) @b\n")
        try write("q/a.scm", "(x) @a")
        try write("ga/src/parser.c", Self.parser.replacingOccurrences(of: "VALUE", with: "1"))
        try write(
            "ga/src/scanner.cc",
            "#include <string>\nextern \"C\" void *tree_sitter_a_external_scanner_create() { return new std::string(\"a\"); }\n"
        )
        try pack("ga", "ga/archive/r1.tar.gz")
        try write("ga/src/parser.c", "nonsense")
        try pack("ga", "ga/archive/r2.tar.gz")
        try write("gb/in/b/grammar.js", "")
        try pack("gb", "gb/archive/r1.tar.gz")
        // Stands in for both programs: one writes a parser, the other refuses what the file `bad` names.
        let parser = Self.parser.trimmingCharacters(in: .newlines).replacingOccurrences(of: "VALUE", with: "2")
        try write(
            "tool",
            """
            #!/bin/sh
            if [ "$1" = generate ]; then mkdir -p src; echo '\(parser)' > src/parser.c
            else echo "$@" >> '\(dir.path)/asked'; ! grep -q "^$3$" '\(dir.path)/bad' || { echo refused >&2; exit 1; }; fi

            """, runs: true)
        try write("bad", "")
        func install(
            _ version: String, _ revision: String, _ query: String, generator: String? = nil,
            progress: @escaping (Double) -> Void = { _ in }
        ) -> String? {
            var a = part("a", base + "/ga", revision)
            a.queries = [
                "highlights": ["\(base)/q/base.scm", "\(base)/q/\(query).scm"],
                "symbols": ["; https://a.b in a line", "(z) @c"],
            ]
            var b = part("b", base + "/gb", "r1")
            b.folder = "in/b"
            return Installer(
                source: .grammars(version: version, parts: [a, b], compare: true, checker: at("tool").path),
                folder: at("out"), path: "/usr/bin:/bin", generator: generator ?? at("tool").path, progress: progress
            ).run()
        }
        var most = 0.0
        XCTAssertNil(
            install("s1", "r1", "a") {
                XCTAssertGreaterThanOrEqual($0, most)
                most = $0
            })
        XCTAssertGreaterThan(most, 0.99)
        XCTAssertEqual(read("out/v-s1/a/highlights.scm"), "(y) @b\n\n(x) @a\n")
        XCTAssertEqual(read("out/v-s1/a/symbols.scm"), "; https://a.b in a line\n(z) @c\n")
        XCTAssertTrue(at("out/v-s1/b/parser.dylib").isFile)
        XCTAssertEqual(read("out/v-s1/a/source"), "\(base)/ga r1 .")
        for p in ["a", "b"] {
            let j = JSON(data: Data(read("out/v-s1/\(p)/part.json").utf8))
            XCTAssertEqual(j.function.string, "tree_sitter_a")
            XCTAssertEqual(j.example.string, "x")
        }
        XCTAssertFalse(at("out/v-s1/work").isFolder)
        // One without a parser needs the program that makes it.
        try fm.removeItem(at: at("out/v-s1/b/source"))
        XCTAssertEqual(install("s2", "r1", "a", generator: ""), Installer.needsGenerator)
        // What does not compile, fails its check, is not there or has no safe version changes nothing.
        XCTAssertNotNil(install("s2", "r2", "a"))
        let gone = install("s2", "r1", "gone") ?? ""
        XCTAssertTrue(gone.contains("gone.scm"), gone)
        try write("bad", "b\n")
        XCTAssertEqual(install("s3", "r1", "a"), "refused")
        XCTAssertNotNil(install("../s1", "r1", "a"))
        XCTAssertTrue(read("out/installed.json").contains("v-s1"))
        XCTAssertEqual(try count("out"), 2)
        XCTAssertTrue(read("asked").hasSuffix(" b \(at("out/v-s1").path)\n"), "it is compared with the one in use")
        // Only the queries changed, so nothing is compiled for them.
        try write("bad", "")
        XCTAssertNil(install("s3", "r1", "a"))
        try fm.removeItem(at: at("gb"))
        try fm.removeItem(at: at("ga"))
        try write("q/new.scm", "(z) @a\n")
        XCTAssertNil(install("s4", "r1", "new"))
        XCTAssertTrue(read("out/v-s4/a/part.json").contains("\"tree_sitter_a\""))
        XCTAssertTrue(read("out/v-s4/a/highlights.scm").contains("(z) @a"))
        XCTAssertTrue(at("out/v-s4/b/parser.dylib").isFile)
    }
    private func part(_ id: String, _ url: String, _ revision: String) -> Part {
        var p = Part(id: id)
        p.url = url
        p.revision = revision
        p.example = "x"
        return p
    }
    func testUnsafeParts() {
        let good = part("c", "https://github.com/x/c", "v1")
        XCTAssertTrue(good.isSafe)
        for change in [
            { $0.url = "http://github.com/x/c" }, { $0.url = "https://github.com/x/../c" }, { $0.url = "https://" },
            { $0.revision = "../v1" }, { $0.revision = "-o" }, { $0.revision = "é" }, { $0.folder = "/etc" },
            { $0 = self.part("../c", $0.url, $0.revision) }, { $0.queries["../x"] = [] },
        ] as [(inout Part) -> Void] {
            var p = good
            change(&p)
            XCTAssertFalse(p.isSafe, "\(p)")
        }
    }
    func testFunctionNames() {
        for (text, name) in [
            ("x TSLanguage *tree_sitter_a_b2(void) {", "tree_sitter_a_b2"), ("TSLanguage *tree_sitter_a;", nil),
            ("TSLanguage *tree_sitter_a", nil), ("nonsense", nil), ("", nil),
        ] as [(String, String?)] { XCTAssertEqual(GrammarBuilder.function(Data(text.utf8)), name) }
    }
}
