import CoreServices
import Foundation

/// Reports files changing anywhere below some folders, gathered into small batches.
final class Watcher {
    private var stream: FSEventStreamRef?
    private let changed: ([String]) -> Void
    convenience init(_ roots: URL..., f: @escaping ([String]) -> Void) { self.init(roots.map(\.path), f) }
    init(_ roots: [String], _ f: @escaping ([String]) -> Void) {
        changed = f
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        stream = FSEventStreamCreate(
            nil,
            { _, info, _, paths, _, _ in
                guard let info, let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
                Unmanaged<Watcher>.fromOpaque(info).takeUnretainedValue().changed(paths)
            }, &context, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15,
            UInt32(
                kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                    | kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }
    func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
    }
    deinit { stop() }
}
