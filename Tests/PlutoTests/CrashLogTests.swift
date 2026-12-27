import CrashLog
import XCTest

@testable import PlutoApp

extension AppTests {
    private func crash(_ way: String) throws -> (status: Process, log: String) {
        let log = dir.appending(path: "\(way).log")
        let p = Process()
        p.executableURL = Bundle(for: AppTests.self).bundleURL.deletingLastPathComponent().appending(path: "CrashTest")
        p.arguments = [log.path, way]
        p.standardError = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return (p, (try? String(contentsOf: log, encoding: .utf8)) ?? "")
    }
    func testCrashLogs() throws {
        for (way, signal, title) in [
            ("check", SIGTRAP, "SIGTRAP"), ("message", SIGTRAP, "SIGTRAP"), ("memory", SIGSEGV, "SIGSEGV"),
            ("stack", SIGSEGV, "SIGSEGV"), ("abort", SIGABRT, "SIGABRT"), ("thread", SIGABRT, "SIGABRT"),
            ("exception", SIGABRT, "SIGABRT"),
        ] {
            let (p, log) = try crash(way)
            XCTAssertEqual(p.terminationReason, .uncaughtSignal, way)
            if way != "stack" { XCTAssertEqual(p.terminationStatus, signal, way) }
            XCTAssertTrue(log.hasPrefix("A test\nBuild: "), log)
            if way != "stack" { XCTAssertTrue(log.contains(" seconds: \(title)"), log) }
            XCTAssertTrue(log.contains(way == "thread" ? "On a background thread" : "On the main thread"), log)
            XCTAssertTrue(log.contains("  moveWordLeftAndModifySelection:  at 2  (3 times, until "), log)
            XCTAssertTrue(log.contains("  step 249\n") && !log.contains("  step 50\n"), "only the last ones: \(log)")
            XCTAssertTrue(log.contains("\n  Pluto 0x1000"), log)
            XCTAssertTrue(log.contains("The same with the names of the system's functions:\n  "), log)
            if way == "message" { XCTAssertTrue(log.contains("a reason to stop"), log) }
            if way == "check" { XCTAssertTrue(log.contains("Range requires lowerBound <= upperBound"), log) }
            XCTAssertEqual(log.contains("Exception Test: thrown\n"), way == "exception", log)
            XCTAssertEqual(
                log.contains("Where the exception was thrown, the innermost first:\n  0x1\n  0x2\n"), way == "exception",
                log)
            if way == "memory" { XCTAssertTrue(log.contains(" at 0x40\n"), log) }
        }
        XCTAssertTrue(try crash("problem").log.contains("Went on after "))
        XCTAssertEqual(try crash("nothing").log, "", "a normal end leaves no log")
        XCTAssertNotNil(CrashLog.end, "macOS ends Pluto some other way now, so exceptions while drawing go unnamed")
    }
    func testOldCrashLogsGo() throws {
        let f = dir.appending(path: "logs")
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        for n in ["crash 2026-01-01.log", "crash 2026-01-03.log", "crash 2026-01-02.log", "rust-analyzer.log"] {
            try "".write(to: f.appending(path: n), atomically: true, encoding: .utf8)
        }
        CrashLog.prune(f, keeping: 2)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: f.path).sorted(),
            ["crash 2026-01-02.log", "crash 2026-01-03.log", "rust-analyzer.log"])
    }
}
