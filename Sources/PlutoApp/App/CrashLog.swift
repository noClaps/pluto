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
        NSSetUncaughtExceptionHandler { CrashLog.problem("Uncaught", $0) }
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
    static func problem(_ kind: String, _ e: NSException) {
        let stack = e.callStackReturnAddresses.map { UInt($0.uintValue) }
        crash_log_problem("\(kind) \(e.name.rawValue): \(e.reason ?? "no reason")", stack, Int32(stack.count))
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
        CrashLog.problem("Exception", e)
        super.reportException(e)
    }
}
