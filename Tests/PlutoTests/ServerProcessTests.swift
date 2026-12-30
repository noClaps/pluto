import AppKit
import Testing

@testable import PlutoApp

extension AppTests {
    /// What a server said, in order. Its end is nil.
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Data?] = []
        var all: [Data?] { lock.withLock { list } }
        var ended: Bool { all.contains(nil) }
        func add(_ d: Data?) { lock.withLock { list.append(d) } }
    }
    private func start(_ command: [String], _ h: Heard, log: String = "/dev/null") -> ServerProcess? {
        ServerProcess(command, folder: "/", path: "/bin:/usr/bin", log: log) { h.add($0) }
    }
    private func isRunning(_ id: Int32) -> Bool { kill(id, 0) == 0 }

    @Test func testServerMessages() {
        /// Read in pieces of every size, as pipes do.
        func messages(_ s: String, _ size: Int) -> [String] {
            var rest = Array(s.utf8)[...]
            var m = ServerMessages { b in
                let n = min(size, rest.count, b.count)
                b.copyBytes(from: rest.prefix(n))
                rest = rest.dropFirst(n)
                return n
            }
            var out: [String] = []
            while let d = m.next() { out.append(String(decoding: d, as: UTF8.self)) }
            return out
        }
        let two =
            "Content-Length: 2\r\nContent-Type: x\r\n\r\n{}content-length: 6\r\n\r\n[\"é\"]Content-Length: 9\r\n\r\ncut"
        for size in [1, 2, 3, 7, 1000] { #expect(messages(two, size) == ["{}", "[\"é\"]"], "\(size)") }
        #expect(messages("Content-Length: 0\r\n\r\nContent-Length: 1\r\n\r\n1", 5) == ["", "1"])
        for bad in ["", "\r\n\r\n", "Content-Length: -1\r\n\r\n{}", "Content-Length: x\r\n\r\n{}", "Content-Length: 2"] {
            #expect(messages(bad, 4) == [], "\(bad)")
        }
        #expect(messages("Content-Length: 9000000000000000000\r\n\r\n{}", 4) == [], "claims no memory")
    }
    @Test func testServerEchoesAndEnds() throws {
        let h = Heard()
        var s = start(["/bin/cat"], h)
        #expect(s != nil)
        // Far more than a pipe holds, so writing and reading have to go on at the same time.
        let long = Data(repeating: 97, count: 3_000_000)
        s?.send(Data(#"{"a":1}"#.utf8))
        s?.send(long)
        s?.send(Data("{}".utf8))
        s = nil  // what was sent still arrives
        #expect(spin { h.ended })
        #expect(h.all == [Data(#"{"a":1}"#.utf8), long, Data("{}".utf8), nil])
    }
    /// One that ignores being asked is ended anyway, with what it started.
    @Test func testStubbornServers() throws {
        let h = Heard()
        let log = dir.appending(path: "log")
        var s = start(
            ["/bin/sh", "-c", "trap '' TERM; sleep 60 & echo $$ $! >&2; while :; do sleep 0.2; done"], h, log: log.path)
        #expect(s != nil)
        #expect(spin { disk("log").hasSuffix("\n") })
        let ids = disk("log").split { $0 == " " || $0 == "\n" }.compactMap { Int32($0) }
        #expect(ids.count == 2)
        #expect(ids.allSatisfy(isRunning))
        s = nil
        #expect(spin(10) { h.ended })
        #expect(spin { !ids.contains(where: isRunning) })
    }
    /// A server that stops listening must not take Pluto with it.
    @Test func testWritingToADeadServer() throws {
        let h = Heard()
        let s = start(["/bin/sh", "-c", "exec <&-; sleep 1"], h)
        #expect(s != nil)
        _ = spin(0.4) { false }
        for _ in 0..<3 {
            s?.send(Data("{}".utf8))
            _ = spin(0.1) { false }
        }
        #expect(spin { h.ended })
        s?.send(Data("{}".utf8))
        _ = spin(0.1) { false }
        #expect(h.all == [nil], "ends once")
    }
    @Test func testServersThatCannotStart() {
        let h = Heard()
        #expect(start(["/no/such"], h) == nil)
        #expect(ServerProcess(["/bin/cat"], folder: "/no/such", path: "", log: "/dev/null") { h.add($0) } == nil)
        #expect(h.all == [])
    }
    /// Its folder, PATH and log, and none of Pluto's other files.
    @Test func testWhatServersGet() throws {
        let h = Heard()
        let log = dir.appending(path: "log")
        let s = ServerProcess(
            ["/bin/sh", "-c", "pwd >&2; echo $PATH >&2; i=3; while [ $i -lt 60 ]; do [ -e /dev/fd/$i ] && echo open $i >&2; i=$((i+1)); done"], folder: dir.path, path: "/bin:/x",
            log: log.path
        ) { h.add($0) }
        #expect(s != nil)
        #expect(spin { h.ended })
        let said = disk("log").split(separator: "\n").map(String.init)
        #expect(said.count == 2, "\(said)")
        #expect(said[0].hasSuffix(dir.path), "\(said)")
        #expect(said[1] == "/bin:/x")
    }
}
