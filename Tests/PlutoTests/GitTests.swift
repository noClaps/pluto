import XCTest

@testable import PlutoApp

extension AppTests {
    private func commit() throws {
        try git("add", ".")
        try git("commit", "-qm", "x")
    }
    private func folder(_ f: String) throws {
        try FileManager.default.createDirectory(at: dir.appending(path: f), withIntermediateDirectories: true)
    }
    func testGitStatus() throws {
        let g = try XCTUnwrap(Git(trusted: false))
        XCTAssertNil(g.status(dir))
        try git("init", "-q", "-b", "trunk")
        XCTAssertEqual(g.status(dir)?.branch, "trunk", "works before the first commit")
        try folder("d")
        for f in ["same", "changed", "a b", "é", "gone", "unstaged", "moved", "both", "d/x"] { try write(f, "\(f)\n") }
        try write(".gitignore", "ign\nsrc\nnotes.md\n")
        try commit()
        XCTAssertEqual(g.status(dir)?.files, [:])
        for f in ["changed", "a b", "é", "both"] { try write(f, "2\n") }
        try git("add", "both")
        for (f, s) in [("both", "3\n"), ("ign", ""), ("new", ""), ("d/new one", ""), ("staged", "")] { try write(f, s) }
        try git("add", "staged")
        try write("staged", "edited")
        try git("mv", "moved", "to here")
        try git("rm", "-q", "gone")
        try FileManager.default.removeItem(at: dir.appending(path: "unstaged"))
        let s = try XCTUnwrap(g.status(dir))
        XCTAssertEqual(
            s.files,
            [
                "changed": "M", "a b": "M", "é": "M", "both": "M", "gone": "D", "unstaged": "D", "to here": "M",
                "staged": "A", "new": "?", "d/new one": "?",
            ])
        XCTAssertEqual(g.status(dir.appending(path: "d"))?.root, s.root, "from a folder inside")
        XCTAssertEqual(s.folders.map { ($0 as NSString).lastPathComponent }, [".git", ".git"])
        XCTAssertEqual(g.base(dir.appending(path: "a b")), "a b\n")
        XCTAssertEqual(g.base(dir.appending(path: "d/x")), "d/x\n")
        XCTAssertNil(g.base(dir.appending(path: "new")))
        try Data([0xff, 0xfe]).write(to: dir.appending(path: "same"))
        try commit()
        XCTAssertNil(g.base(dir.appending(path: "same")), "not text")
        try git("checkout", "-q", "--detach")
        XCTAssertEqual(g.status(dir)?.branch.count, 7)
        // A worktree keeps its own state elsewhere.
        try git("worktree", "add", "-q", "-b", "side", "tree")
        let tree = try XCTUnwrap(g.status(dir.appending(path: "tree")))
        XCTAssertEqual(tree.branch, "side")
        XCTAssertTrue(tree.folders[0].hasSuffix(".git/worktrees/tree"), tree.folders[0])
        XCTAssertTrue(tree.folders[1].hasSuffix("/.git"), tree.folders[1])
        XCTAssertEqual(tree.files, [:])
    }
    func testGitConflicts() {
        let id = String(repeating: "a", count: 40)
        let s = Git.parse(
            "# branch.oid \(id)\0# branch.head (detached)\0"
                + "u UU N... 100644 100644 100644 100644 \(id) \(id) \(id) in a way\0"
                + "2 RD N... 100644 100644 000000 \(id) \(id) R100 now\0before\0? nested/\0")
        XCTAssertEqual(s.branch, "aaaaaaa")
        XCTAssertEqual(s.files, ["in a way": "M", "now": "D", "nested": "?"])
    }
    /// A repository's own settings can name programs. They run only in a trusted project.
    func testGitRunsNothingBeforeTrust() throws {
        // Not in the open window's folder. It looks at Git whenever something changes, and on a slow machine the filters
        // below could appear after it had read which ones to turn off, and before it asked for the status.
        w.window?.close()
        dir = dir.appending(path: "repository")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try write("notes.md", "# Notes\n")
        let ran = FileManager.default.temporaryDirectory.appending(path: "pluto-ran-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ran) }
        func log() -> String { (try? String(contentsOf: ran, encoding: .utf8)) ?? "" }
        func trap(_ folder: String, _ name: String) throws {
            for (k, v) in [
                ("filter.\(name).clean", "echo clean >> '\(ran.path)'; cat"),
                ("filter.\(name).smudge", "echo smudge >> '\(ran.path)'; cat"), ("filter.\(name).required", "true"),
                ("core.fsmonitor", "echo fsmonitor >> '\(ran.path)'; false"),
            ] { try git("-C", folder, "config", k, v) }
            try write(folder + "/.git/hooks/post-checkout", "#!/bin/sh\necho hook >> '\(ran.path)'\n")
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: dir.appending(path: folder + "/.git/hooks/post-checkout").path)
        }
        try folder("inner")
        for f in ["inner", "."] {
            try write(f + "/a.txt", "one\n")
            try write(f + "/.gitattributes", "* filter=\(f == "." ? "a=b" : f)\n")
            try git("init", "-q", "-b", "main", f)
            try git("-C", f, "add", ".")
            try git("-C", f, "commit", "-qm", "x")
        }
        try git("switch", "-qc", "other")
        try write("a.txt", "two\n")
        try commit()
        try trap("inner", "inner")
        try trap(".", "a=b")
        try git("config", "submodule.recurse", "true")
        // Saved again without a change, so that git has to read them, through their filters.
        try write("a.txt", "two\n")
        try write("inner/a.txt", "one\n")
        try write("notes.md", "other\n")
        func all(_ g: Git) {
            XCTAssertEqual(g.status(dir)?.files["notes.md"], "M")
            XCTAssertEqual(g.base(dir.appending(path: "a.txt")), "two\n")
        }
        all(try XCTUnwrap(Git(trusted: false)))
        XCTAssertEqual(log(), "")
        try write("notes.md", "three\n")
        Toolbox.shared.usePath("/usr/bin:/bin")
        State.shared.trust(dir, false)
        w = ProjectWindow(root: dir)
        XCTAssertTrue(spin { self.w.branch == "other" })
        var done = false
        w.switchTo(.init(name: "main")) { done = true }
        XCTAssertTrue(spin { done && self.w.branch == "main" })
        XCTAssertEqual(disk("a.txt"), "one\n")
        XCTAssertEqual(log(), "")
        // With trust they are part of the project.
        try write("a.txt", "one\n")
        _ = Git(trusted: true)?.status(dir)
        XCTAssertTrue(log().contains("clean") && log().contains("fsmonitor"), log())
    }
}
