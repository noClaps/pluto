import Foundation
import QuartzCore

/// When something that may take any length of time has to stop. It can be stopped early from another thread.
final class TimeLimit: @unchecked Sendable {
    /// How long the main thread may stop for one thing. Longer than that, and the app would feel stuck.
    static var atOnce: Double { Document.patience > 1 ? 10 : 0.05 }
    /// The same for what is shown once and kept, which would stay incomplete.
    static var once: Double { 5 * atOnce }
    private let lock = NSLock()
    private var end: Double, over = false
    init(_ seconds: Double = TimeLimit.atOnce) { end = CACurrentMediaTime() + seconds }
    /// For the main thread only. Others may take as long as they need.
    static func here(_ seconds: Double = atOnce) -> TimeLimit? { Thread.isMainThread ? .init(seconds) : nil }
    /// Whether something was cut short.
    var isOver: Bool { lock.withLock { over } }
    /// Asked again and again by the work. True once it has to stop.
    func check() -> Bool {
        lock.withLock {
            if !over, CACurrentMediaTime() > end { over = true }
            return over
        }
    }
    var left: Double { lock.withLock { max(0, end - CACurrentMediaTime()) } }
    func stop() { lock.withLock { over = true } }
}

/// Runs work that goes as deep as the code it reads is nested, on a thread with more room for that than others have.
func inDepth(_ work: @escaping () -> Void) {
    let t = Thread { autoreleasepool(invoking: work) }
    t.stackSize = 64 << 20
    t.qualityOfService = .userInteractive
    t.start()
}

extension NSRegularExpression {
    /// All matches, or nil when finding them takes too long. Some expressions, like `(a+)+$`, would take years.
    func matches(
        in s: String, options: MatchingOptions = [], range: NSRange? = nil, _ limit: TimeLimit, first: Bool = false
    ) -> [NSTextCheckingResult]? {
        var out: [NSTextCheckingResult] = []
        enumerateMatches(
            in: s, options: options.union(.reportProgress), range: range ?? .init(location: 0, length: s.utf16.count)
        ) { m, _, stop in
            if let m { out.append(m) }
            if limit.check() || first && m != nil { stop.pointee = true }
        }
        return limit.isOver ? nil : out
    }
    /// The first match, or nil when there is none or looking for it takes too long.
    func match(in s: String, options: MatchingOptions = [], range: NSRange? = nil) -> NSTextCheckingResult? {
        matches(in: s, options: options, range: range, TimeLimit(), first: true)?.first
    }
}
