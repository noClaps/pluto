import AppKit
import Testing

@testable import CodeEditTextView
@testable import PlutoApp

extension AppTests {
    /// Run in an optimised build: PLUTO_SPEED=1.
    @Test func testSpeed() throws {
        guard ProcessInfo.processInfo.environment["PLUTO_SPEED"] != nil else { try Test.cancel("only on request") }
        func ms(_ f: () -> Void) -> Double {
            let t = CACurrentMediaTime()
            f()
            return (CACurrentMediaTime() - t) * 1000
        }
        func frame() {
            w.window!.contentView!.layoutSubtreeIfNeeded()
            w.window!.displayIfNeeded()
            CATransaction.flush()
        }
        func report(_ n: String, _ x: [Double]) {
            let s = x.sorted()
            print(
                String(
                    format: "SPEED %@ median %.2f ms, 95%% %.2f, worst %.2f", n, s[s.count / 2], s[s.count * 95 / 100],
                    s.last!))
        }
        let unit =
            "fn add(a: i32, b: i32) -> i32 {\n    let total = a + b; // sum\n    println!(\"{}\", total);\n    total\n}\n\n"
        for (name, copies) in [("3500 lines", 580), ("10 MB", 100_000)]
        where ProcessInfo.processInfo.environment["PLUTO_ONLY"] == nil || copies > 1000 {
            let file = "big\(copies).rs"
            try write(file, String(repeating: unit, count: copies))
            var v: CodeTextView!
            print(
                String(
                    format: "SPEED %@ open %.0f ms", name,
                    ms {
                        v = open(file).textView
                        frame()
                    }))
            _ = spin(3) { v.editor!.document.tree != nil }
            let mid = (v.string as NSString).range(
                of: "total", options: [], range: .init(location: v.string.utf16.count / 2, length: 1000)
            ).location
            v.editor!.reveal(.init(location: mid, length: 0))
            frame()
            if ProcessInfo.processInfo.environment["PLUTO_SPEED"]?.hasPrefix("profile") ?? false {
                if ProcessInfo.processInfo.environment["PLUTO_SPEED"] == "profile50" {
                    v.selectionManager.setSelectedRanges((0..<50).map { .init(location: $0 * 97, length: 0) })
                    frame()
                }
                try "\(getpid())".write(
                    toFile: NSTemporaryDirectory() + "pluto-profile", atomically: true, encoding: .utf8)
                let end = Date() + 8
                var n = 0
                while Date() < end {
                    type(v, "x")
                    frame()
                    n += 1
                    if ProcessInfo.processInfo.environment["PLUTO_QUIET"] == nil {
                        RunLoop.main.run(until: Date() + 0.001)
                    }
                }
                print("SPEED \(n) keys")
                return
            }
            report(
                name + " typing",
                (0..<60).map { i in
                    let t = ms {
                        type(v, i % 7 == 6 ? " " : "x")
                        frame()
                    }
                    RunLoop.main.run(until: Date() + 0.005)
                    return t
                })
            for (n, c) in [
                ("arrow down", #selector(NSResponder.moveDown(_:))),
                ("arrow right", #selector(NSResponder.moveRight(_:))),
            ] {
                report(
                    name + " " + n,
                    (0..<120).map { _ in
                        let t = ms {
                            v.doCommand(by: c)
                            frame()
                        }
                        RunLoop.main.run(until: Date() + 0.002)
                        return t
                    })
            }
            report(
                name + " scrolling",
                (0..<100).map { i in
                    ms {
                        v.scroll(.init(x: 0, y: CGFloat(i) * 137))
                        frame()
                    }
                })
            v.selectionManager.setSelectedRanges(
                (0..<50).map { .init(location: mid / 97 * 97 / 97 * 0 + $0 * 97, length: 0) })
            frame()
            let each = (0..<30).map { _ in
                ms {
                    type(v, "y")
                    frame()
                }
            }
            report(name + " 50 cursors", each)
            print("SPEED each", each.map { String(format: "%.1f", $0) }.joined(separator: " "))
        }
        print(
            String(
                format: "SPEED window %.0f ms",
                ms {
                    let n = ProjectWindow(root: dir)
                    n.window!.displayIfNeeded()
                    n.window!.close()
                }))
    }
}
