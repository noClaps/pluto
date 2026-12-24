import AppKit
import CodeEditTextView

/// Repeats a held arrow key as fast as macOS can be set to, whatever it is set to, so that the cursor doesn't crawl.
/// The Mac's own repeats only tell that the key is still down. Without them, or with key repeat turned off, nothing repeats.
final class KeyRepeat {
    static let delay = 0.225, interval = 0.03
    private var event: NSEvent?, timer: Timer?, seen = 0.0, patience = 0.0
    private let step: (NSEvent) -> Void
    init(_ s: @escaping (NSEvent) -> Void) { step = s }
    deinit { timer?.invalidate() }
    var isRunning: Bool { event != nil }

    /// Takes a key press. Returns whether it was a repeat that this already takes care of.
    func pressed(_ e: NSEvent) -> Bool {
        let own = NSEvent.keyRepeatInterval
        if e.isARepeat, let event, event.keyCode == e.keyCode {
            seen = CACurrentMediaTime()
            patience = 3 * own + 0.1
            return true
        }
        stop()
        guard (123...126).contains(e.keyCode), own < 1, own > Self.interval || NSEvent.keyRepeatDelay > Self.delay
        else { return false }
        event = NSEvent.keyEvent(
            with: .keyDown, location: e.locationInWindow, modifierFlags: e.modifierFlags, timestamp: e.timestamp,
            windowNumber: e.windowNumber, context: nil, characters: e.characters ?? "",
            charactersIgnoringModifiers: e.charactersIgnoringModifiers ?? "", isARepeat: true, keyCode: e.keyCode)
        seen = CACurrentMediaTime()
        patience = e.isARepeat ? 3 * own + 0.1 : NSEvent.keyRepeatDelay + 3 * own
        let every = min(own, Self.interval)
        CursorView.repeatInterval = every
        let t = Timer(
            fire: Date() + (e.isARepeat ? every : min(NSEvent.keyRepeatDelay, Self.delay)), interval: every,
            repeats: true
        ) { [weak self] _ in
            guard let self, let event else { return }
            if CACurrentMediaTime() - seen > patience { stop() } else { step(event) }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        return false
    }
    func stop() {
        guard event != nil else { return }
        timer?.invalidate()
        timer = nil
        event = nil
        CursorView.repeatInterval = nil
    }
}
