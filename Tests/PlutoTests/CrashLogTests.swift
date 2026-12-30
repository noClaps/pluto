import CrashLog
import AppKit
import Testing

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
    @Test func testCrashLogs() throws {
        for (way, signal, title) in [
            ("check", SIGTRAP, "SIGTRAP"), ("message", SIGTRAP, "SIGTRAP"), ("memory", SIGSEGV, "SIGSEGV"),
            ("stack", SIGSEGV, "SIGSEGV"), ("abort", SIGABRT, "SIGABRT"), ("thread", SIGABRT, "SIGABRT"),
            ("exception", SIGABRT, "SIGABRT"),
        ] {
            let (p, log) = try crash(way)
            #expect(p.terminationReason == .uncaughtSignal, "\(way)")
            if way != "stack" { #expect(p.terminationStatus == signal, "\(way)") }
            #expect(log.hasPrefix("A test\nBuild: "), "\(log)")
            if way != "stack" { #expect(log.contains(" seconds: \(title)"), "\(log)") }
            #expect(log.contains(way == "thread" ? "On a background thread" : "On the main thread"), "\(log)")
            #expect(log.contains("  moveWordLeftAndModifySelection:  at 2  (3 times, until "), "\(log)")
            #expect(log.contains("  step 249\n") && !log.contains("  step 50\n"), "only the last ones: \(log)")
            #expect(log.contains("\n  Pluto 0x1000"), "\(log)")
            #expect(log.contains("The same with the names of the system's functions:\n  "), "\(log)")
            if way == "message" { #expect(log.contains("a reason to stop"), "\(log)") }
            if way == "check" { #expect(log.contains("Range requires lowerBound <= upperBound"), "\(log)") }
            #expect(log.contains("Exception Test: thrown\n") == (way == "exception"), "\(log)")
            #expect(
                log.contains("Where the exception was thrown, the innermost first:\n  0x1\n  0x2\n")
                    == (way == "exception"), "\(log)")
            if way == "memory" { #expect(log.contains(" at 0x40\n"), "\(log)") }
        }
        #expect(try crash("problem").log.contains("Went on after "))
        #expect(try crash("nothing").log == "", "a normal end leaves no log")
        #expect(CrashLog.end != nil, "macOS ends Pluto some other way now, so exceptions while drawing go unnamed")
    }
    @Test func testOldCrashLogsGo() throws {
        let f = dir.appending(path: "logs")
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        for n in ["crash 2026-01-01.log", "crash 2026-01-03.log", "crash 2026-01-02.log", "rust-analyzer.log"] {
            try "".write(to: f.appending(path: n), atomically: true, encoding: .utf8)
        }
        CrashLog.prune(f, keeping: 2)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: f.path).sorted() == [
                "crash 2026-01-02.log", "crash 2026-01-03.log", "rust-analyzer.log",
            ])
    }
}
