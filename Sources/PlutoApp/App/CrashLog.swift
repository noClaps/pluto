import AppKit
import CrashLog

/// Remembers what was done last and writes it down when Pluto crashes, with the reason and the place. scripts/crash.sh
/// shows it with the lines of the source. Everything stays on this Mac, and what is typed is never recorded.
enum CrashLog {
    static let prefix = "crash "

    static func start() {
        let now = Date.now
        let time = Date.VerbatimFormatStyle(
            format:
                "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
            timeZone: .current, calendar: .init(identifier: .gregorian))
        let folder = State.logs
        let file = folder.appending(path: prefix + now.formatted(time) + " \(getpid()).log")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        crash_log_start(
            file.path,
            "Pluto \(version), opened \(now.formatted(time))\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        NSSetUncaughtExceptionHandler { CrashLog.ending($0) }
        watchDrawing()
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            prune(folder)
        }
    }
    /// The names start with the date, so the last ones are the newest.
    static func prune(_ folder: URL, keeping n: Int = 20) {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for old in all.filter({ $0.hasPrefix(prefix) }).sorted().dropLast(n) {
            try? FileManager.default.removeItem(at: folder.appending(path: old))
        }
    }

    static func step(_ s: String, _ detail: String? = nil) { crash_log_step(s, detail) }
    /// macOS ends Pluto here after an exception while drawing, without telling any handler or saying why.
    static let end = class_getClassMethod(NSApplication.self, Selector(("_crashOnException:")))
    private static func watchDrawing() {
        guard let end else { return }
        typealias End = @convention(c) (AnyObject, Selector, NSException) -> Void
        let old = unsafeBitCast(method_getImplementation(end), to: End.self)
        let new: @convention(block) (AnyObject, NSException) -> Void = { app, e in
            ending(e)
            old(app, method_getName(end), e)
        }
        method_setImplementation(end, imp_implementationWithBlock(new))
    }
    private static func ending(_ e: NSException) { write(e, crash_log_exception) }
    static func problem(_ e: NSException) { write(e, crash_log_problem) }
    private static func write(_ e: NSException, _ to: (UnsafePointer<CChar>, UnsafePointer<UInt>, Int32) -> Void) {
        let stack = e.callStackReturnAddresses.map { UInt($0.uintValue) }
        to("Exception \(e.name.rawValue): \(e.reason ?? "no reason")", stack, Int32(stack.count))
    }
}

/// Records menu commands and clicks, and the exceptions that macOS would only swallow.
final class PlutoApplication: NSApplication {
    override func sendEvent(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown, .rightMouseDown:
            let p = e.locationInWindow
            CrashLog.step(
                e.type == .leftMouseDown ? "click" : "right click",
                "\(Int(p.x)),\(Int(p.y)) in \(e.window.map { "\(type(of: $0))" } ?? "no window")")
        default: break
        }
        super.sendEvent(e)
    }
    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        CrashLog.step(NSStringFromSelector(action), sender.map { "from \(type(of: $0))" })
        return super.sendAction(action, to: target, from: sender)
    }
    override func reportException(_ e: NSException) {
        CrashLog.problem(e)
        super.reportException(e)
    }
}
