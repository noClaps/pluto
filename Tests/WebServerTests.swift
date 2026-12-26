import AppKit
import XCTest

@testable import PlutoApp

extension AppTests {
    /// What curl prints: the status, the headers and the body.
    private func curl(_ a: [String]) throws -> String {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/curl")
        p.arguments = ["-s", "-i", "-m", "5", "--path-as-is", "--noproxy", "*"] + a
        p.standardOutput = out
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
    private func serve(_ u: URL) -> WebServer {
        w.toggleServing(u)
        XCTAssertTrue(spin(5) { (w.server(for: u)?.port ?? 0) > 0 })
        return w.server(for: u)!
    }

    func testServingAFolder() throws {
        let open = WebServer.openInBrowser
        defer {
            w.stopServing(w.webServers)
            WebServer.openInBrowser = open
        }
        var opened: [URL] = []
        WebServer.openInBrowser = { opened.append($0) }
        try FileManager.default.createDirectory(
            at: w.root!.appending(path: "site/sub"), withIntermediateDirectories: true)
        try write("site/index.html", "<h1>é</h1>")
        try write("site/a b.txt", "0123456789")
        try write("site/app.ts", "let a = 1")
        try write("site/LICENSE", "text")
        try write("site/sub/x&y.js", "1")
        try write("site/empty.css", "")
        try write("outside.txt", "in the project")
        let site = w.root!.appending(path: "site")
        let away = FileManager.default.temporaryDirectory.appending(path: "away-\(UUID()).txt")
        try "secret".write(to: away, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: away) }
        for (name, to) in [("near", w.root!.appending(path: "outside.txt")), ("far", away)] {
            try FileManager.default.createSymbolicLink(at: site.appending(path: name), withDestinationURL: to)
        }
        XCTAssertEqual(mkfifo(site.appending(path: "pipe").path, 0o600), 0)

        let s = serve(site)
        XCTAssertEqual(opened, [s.address])
        XCTAssertEqual(w.servingStatus, "localhost:\(s.port)")
        let at = "http://localhost:\(s.port)"
        func get(_ path: String, _ more: String...) throws -> String {
            try curl(more + [at + path])
        }
        func check(_ answer: String, _ parts: String..., line: UInt = #line) {
            for p in parts { XCTAssertTrue(answer.contains(p), "no \(p) in \(answer)", line: line) }
        }
        check(try get("/"), "200 OK", "text/html; charset=utf-8", "no-store", "<h1>é</h1>")
        check(try get("/a%20b.txt?x#y"), "text/plain; charset=utf-8", "Content-Length: 10", "0123456789")
        check(try get("/app.ts"), "text/plain; charset=utf-8", "let a = 1")
        check(try get("/LICENSE"), "text/plain; charset=utf-8")
        check(try get("/empty.css"), "200 OK", "text/css", "Content-Length: 0")
        // Both of this Mac's own addresses, and no other.
        check(try curl(["http://127.0.0.1:\(s.port)/LICENSE"]), "200 OK")
        check(try curl(["http://[::1]:\(s.port)/LICENSE"]), "200 OK")
        let sockets = Process()
        let list = Pipe()
        sockets.executableURL = URL(filePath: "/usr/sbin/lsof")
        sockets.arguments = ["-nP", "-a", "-p", "\(getpid())", "-iTCP:\(s.port)", "-sTCP:LISTEN", "-Fn"]
        sockets.standardOutput = list
        try sockets.run()
        let names = String(decoding: list.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").filter { $0.hasPrefix("n") }
        XCTAssertEqual(names.sorted(), ["n127.0.0.1:\(s.port)", "n[::1]:\(s.port)"])
        // Folders.
        check(try get("/sub"), "301 Moved", "Location: /sub/\r\n")
        check(try get("//sub"), "Location: /sub/\r\n")
        check(try get("/sub/"), "200 OK", "href=\"./x%26y.js\">x&amp;y.js</a>", "href=\"../\"")
        check(try get("/sub/x%26y.js"), "text/javascript")
        // Pages without their extension.
        for f in ["both", "blog"] {
            try FileManager.default.createDirectory(
                at: site.appending(path: f), withIntermediateDirectories: true)
            try write("site/\(f).html", "page \(f)")
        }
        try write("site/both/index.html", "folder both")
        try write("site/blog/a post.html", "the post")
        try write("site/LICENSE.html", "not this")
        try FileManager.default.createSymbolicLink(at: site.appending(path: "away.html"), withDestinationURL: away)
        check(try get("/blog?x"), "200 OK", "text/html; charset=utf-8", "page blog")
        check(try get("/blog.html"), "200 OK", "page blog")
        check(try get("/blog/"), "200 OK", "href=\"./a%20post.html\"")
        check(try get("/blog/a%20post"), "200 OK", "the post")
        check(try get("/both"), "301 Moved", "Location: /both/\r\n")
        check(try get("/both/"), "folder both")
        check(try get("/LICENSE"), "\r\n\r\ntext")
        check(try get("/index"), "200 OK", "<h1>é</h1>")
        for p in ["/away", "/blog/a%20post/", "/blog/none"] { check(try get(p), "404 Not Found") }
        // Parts of a file.
        check(try get("/a%20b.txt", "-r", "2-4"), "206 Partial", "bytes 2-4/10", "\r\n\r\n234")
        check(try get("/a%20b.txt", "-r", "-3"), "206 Partial", "\r\n\r\n789")
        check(try get("/a%20b.txt", "-r", "8-99"), "bytes 8-9/10", "\r\n\r\n89")
        check(try get("/a%20b.txt", "-r", "50-"), "416 Range", "bytes */10")
        let head = try get("/a%20b.txt", "-I")
        check(head, "200 OK", "Content-Length: 10")
        XCTAssertFalse(head.contains("0123"))
        // What is not served.
        let outside = ["/../outside.txt", "/%2e%2e/outside.txt", "/sub/..%2f..%2foutside.txt", "/far"]
        for p in outside + ["/no.txt", "/LICENSE/"] {
            check(try get(p), "404 Not Found")
        }
        check(try get("/near"), "in the project")
        check(try get("/pipe"), "403 Forbidden")
        check(try get("/", "-H", "Host: evil.example"), "403 Forbidden")
        check(try get("/", "-H", "Host: localhost.evil.example"), "403 Forbidden")
        check(try get("/", "-X", "POST"), "405 Method", "Allow: GET, HEAD")
        // As it is on disk now.
        try write("site/index.html", "new")
        check(try get("/"), "\r\n\r\nnew")
        // Larger than one piece.
        let big = Data((0..<3_500_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        try big.write(to: site.appending(path: "big.bin"))
        let copy = away.appendingPathExtension("copy")
        defer { try? FileManager.default.removeItem(at: copy) }
        check(try curl(["-D", "-", "-o", copy.path, "--no-include", at + "/big.bin"]), "application/octet-stream")
        XCTAssertEqual(try Data(contentsOf: copy), big)

        // Another folder has its own port.
        let root = serve(w.root!)
        XCTAssertNotEqual(root.port, s.port)
        XCTAssertEqual(w.servingStatus, "2 folders served")
        XCTAssertEqual(
            w.servingMenu().items.filter { !$0.isSeparatorItem }.map(\.title),
            [
                "site – localhost:\(s.port)", "Open in Browser", "Copy Address", "Stop Serving",
                "\(w.root!.lastPathComponent) – localhost:\(root.port)", "Open in Browser", "Copy Address",
                "Stop Serving", "Stop Serving All",
            ])
        // It follows a rename.
        try FileManager.default.moveItem(at: site, to: w.root!.appending(path: "web"))
        w.moved(site.path, to: w.root!.appending(path: "web").path)
        check(try get("/LICENSE"), "200 OK")
        // Stopped, and started again on the same port.
        w.toggleServing(w.root!.appending(path: "web"))
        XCTAssertEqual(w.servingStatus, "localhost:\(root.port)")
        XCTAssertTrue(spin(5) { (try? get("/LICENSE")) == "" })
        XCTAssertEqual(serve(w.root!.appending(path: "web")).port, s.port)
        w.stopServing(w.webServers)
        XCTAssertNil(w.servingStatus)
    }
}
