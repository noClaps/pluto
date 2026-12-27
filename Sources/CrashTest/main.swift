import CrashLog
import Darwin

// CrashTest <log> <way>
setvbuf(stdout, nil, _IONBF, 0)
// No reports from macOS about crashes that are meant to happen.
task_set_exception_ports(mach_task_self_, exception_mask_t(1 << EXC_CRASH), 0, EXCEPTION_DEFAULT, THREAD_STATE_NONE)

@inline(never) func negative(_ n: Int) -> Range<Int> { 0..<n }
@inline(never) func endless(_ n: Int) -> Int { n == -1 ? 0 : endless(n + 1) + n }

let way = CommandLine.arguments[2]
crash_log_start(CommandLine.arguments[1], "A test")
for i in 0..<250 { crash_log_step("step \(i)", nil) }
for i in 0..<3 { crash_log_step("moveWordLeftAndModifySelection:", "at \(i)") }
switch way {
case "check": print(negative(-CommandLine.arguments.count))
case "message": fatalError("a reason to stop")
case "memory": print(UnsafePointer<Int>(bitPattern: 64)!.pointee)
case "stack": print(endless(1))
case "abort": abort()
case "thread":
    var t: pthread_t?
    pthread_create(&t, nil, { _ in abort() }, nil)
    pthread_join(t!, nil)
case "exception":
    crash_log_exception("Exception Test: thrown", [1, 2], 2)
    abort()
case "problem": crash_log_problem("Exception Test: went on", [1], 1)
default: break
}
