import Foundation

/// Runs a language server and frames its messages. Letting go of it closes the server's input, and ends the server if it is
/// still running shortly afterwards.
final class ServerProcess: @unchecked Sendable {
    /// Its input, and a pipe that a small shell waits on.
    private let input: Int32, alive: Int32
    /// Never blocks who sends, also while the server does not read.
    private let writing = DispatchQueue(label: "dev.pluto.server")

    /// `event` gets each message on another thread, then nil once when the server has gone.
    init?(
        _ command: [String], folder: String, path: String, environment: [String: String] = [:], log: String,
        event: @escaping @Sendable (Data?) -> Void
    ) {
        guard let stdin = Self.pipe() else { return nil }
        guard let stdout = Self.pipe() else {
            Self.close(stdin.read, stdin.write)
            return nil
        }
        guard let waits = Self.pipe() else {
            Self.close(stdin.read, stdin.write, stdout.read, stdout.write)
            return nil
        }
        let nothing = open("/dev/null", O_RDWR | O_CLOEXEC)
        let file = open(log, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o666)
        defer {
            Self.close(stdin.read, stdout.write, waits.read, nothing)
            if file >= 0 { Self.close(file) }
        }
        let server = Self.spawn(
            command, folder: folder, path: path, environment: environment, input: stdin.read, output: stdout.write,
            errors: file >= 0 ? file : nothing)
        // Ends a server that does not stop by itself once nothing holds this pipe any more, which is also so after Pluto quits or crashes.
        let watcher = server.flatMap {
            Self.spawn(
                ["/bin/sh", "-c", "read x; sleep 1.5; kill -9 -- -$0", "\($0)"], input: waits.read, output: nothing,
                errors: nothing)
        }
        guard let server, let watcher else {
            if let server {
                kill(-server, SIGKILL)
                Self.wait(for: server)
            }
            Self.close(stdin.write, stdout.read, waits.write)
            return nil
        }
        input = stdin.write
        alive = waits.write
        // Writing to a server that has died is an error, and not a signal that ends Pluto.
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        let output = stdout.read
        Thread.detachNewThread {
            var messages = ServerMessages { read(output, $0.baseAddress, $0.count) }
            while let m = messages.next() { autoreleasepool { event(m) } }
            Self.close(output)
            kill(watcher, SIGKILL)
            Self.wait(for: watcher)
            kill(-server, SIGTERM)  // before waiting, while the number is certainly still its own
            let end = Date() + 1
            var ended = Self.wait(for: server, WNOHANG)
            while !ended, Date() < end {
                usleep(20_000)
                ended = Self.wait(for: server, WNOHANG)
            }
            if !ended {
                kill(-server, SIGKILL)
                Self.wait(for: server)
            }
            event(nil)
        }
    }
    deinit {
        Self.close(alive)
        // After everything that was sent.
        writing.async { [input] in Self.close(input) }
    }

    func send(_ message: Data) {
        writing.async { [input] in
            var all = Data("Content-Length: \(message.count)\r\n\r\n".utf8)
            all.append(message)
            all.withUnsafeBytes { bytes in
                var rest = bytes[...]
                while !rest.isEmpty {
                    let n = write(input, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { return }  // it has died, which the reading thread notices
                    rest = rest.dropFirst(n)
                }
            }
        }
    }

    // MARK: Programs
    /// Both ends stay out of the other programs that Pluto starts, which would keep them open.
    private static func pipe() -> (read: Int32, write: Int32)? {
        var ends: [Int32] = [-1, -1]
        guard Darwin.pipe(&ends) == 0 else { return nil }
        for e in ends { _ = fcntl(e, F_SETFD, FD_CLOEXEC) }
        return (ends[0], ends[1])
    }
    private static func close(_ files: Int32...) { for f in files { _ = Darwin.close(f) } }
    /// Whether the program has ended.
    @discardableResult private static func wait(for id: pid_t, _ options: Int32 = 0) -> Bool {
        while true {
            let r = waitpid(id, nil, options)
            if r != -1 || errno != EINTR { return r != 0 }
        }
    }
    /// Starts a program in its own process group, so whatever it starts can be ended with it. `Process` cannot.
    private static func spawn(
        _ command: [String], folder: String? = nil, path: String? = nil,
        environment more: [String: String] = [:], input: Int32, output: Int32, errors: Int32
    ) -> pid_t? {
        var files: posix_spawn_file_actions_t?
        var settings: posix_spawnattr_t?
        posix_spawn_file_actions_init(&files)
        posix_spawnattr_init(&settings)
        defer {
            posix_spawn_file_actions_destroy(&files)
            posix_spawnattr_destroy(&settings)
        }
        for (from, to) in [(input, 0), (output, 1), (errors, 2)] as [(Int32, Int32)] {
            posix_spawn_file_actions_adddup2(&files, from, to)
        }
        if let folder { posix_spawn_file_actions_addchdir(&files, folder) }
        // Only those three files, and no signals that this thread happens to hold back or ignore.
        posix_spawnattr_setflags(
            &settings,
            Int16(
                POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&settings, 0)
        var none = sigset_t()
        var all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&settings, &none)
        posix_spawnattr_setsigdefault(&settings, &all)
        var environment = ProcessInfo.processInfo.environment.merging(more) { $1 }
        if let path { environment["PATH"] = path }
        var arguments = command.map { strdup($0) } + [nil]
        var variables = environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { (arguments + variables).forEach { free($0) } }
        var id: pid_t = 0
        return posix_spawnp(&id, command[0], &files, &settings, &arguments, &variables) == 0 ? id : nil
    }
}

/// Takes the messages of a language server apart.
struct ServerMessages {
    /// Fills a buffer and says how much it read. Nothing means the end.
    private let fill: (UnsafeMutableRawBufferPointer) -> Int
    private var buffer = [UInt8](repeating: 0, count: 1 << 16), at = 0, end = 0

    init(_ f: @escaping (UnsafeMutableRawBufferPointer) -> Int) { fill = f }

    /// The next message, or nothing once the stream ends or stops making sense.
    mutating func next() -> Data? {
        var length: Int?
        while true {
            guard let line = line() else { return nil }
            if line.isEmpty {
                if length != nil { break } else { continue }
            }
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "content-length" {
                length = Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        guard var missing = length, missing >= 0 else { return nil }
        // Grows as it arrives, so a nonsense length cannot claim all memory.
        var body = Data()
        while missing > 0 {
            guard at < end || more() else { return nil }
            let n = min(missing, end - at)
            body.append(contentsOf: buffer[at..<at + n])
            at += n
            missing -= n
        }
        return body
    }
    private mutating func line() -> String? {
        var bytes: [UInt8] = []
        while true {
            guard at < end || more() else { return nil }
            let part = buffer[at..<end]
            let stop = part.firstIndex(of: 10)
            bytes += part[..<(stop ?? end)]
            at = stop.map { $0 + 1 } ?? end
            if stop != nil {
                return String(validating: bytes, as: UTF8.self)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }
    private mutating func more() -> Bool {
        var n = 0
        repeat { n = buffer.withUnsafeMutableBytes(fill) } while n < 0 && errno == EINTR
        at = 0
        end = max(n, 0)
        return end > 0
    }
}
