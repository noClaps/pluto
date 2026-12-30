import Foundation
import Testing

/// Runs tests on the main thread, straight from its run loop. From the main queue, where Swift puts the main actor, a test
/// that waits would keep everything else on that queue from happening.
struct OnMainLoop: SuiteTrait, TestTrait, TestScoping {
    private final class Executor: TaskExecutor {
        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                job.runSynchronously(on: self.asUnownedTaskExecutor())
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }
    private static let executor = Executor()
    var isRecursive: Bool { true }
    func provideScope(
        for test: Test, testCase: Test.Case?, performing work: @Sendable () async throws -> Void
    ) async throws {
        try await withTaskExecutorPreference(Self.executor) { try await work() }
    }
}
