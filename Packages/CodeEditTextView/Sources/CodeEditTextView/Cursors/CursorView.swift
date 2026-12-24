//
//  CursorView.swift
//  CodeEditTextView
//
//  Changed for Pluto: the cursor glides between positions and can stick to the pointer.
//

import AppKit

/// Animates a cursor like an NSTextView does.
open class CursorView: NSView {
    /// Time constant of a single move: the cursor covers 95% of the distance in three of these.
    public static var glide: TimeInterval = 0.015
    /// How often the held key repeats, if not as often as macOS repeats it.
    public static var repeatInterval: TimeInterval?

    public var color: NSColor {
        didSet { needsDisplay = true }
    }

    private let width: CGFloat
    private var target = CGPoint.zero
    private var speed: CGFloat?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    /// While dragging, the cursor stays on the pointer instead of the nearest character.
    private(set) var isHeld = false

    open override var isFlipped: Bool { true }
    open override var wantsUpdateLayer: Bool { true }
    open override func updateLayer() { layer?.backgroundColor = color.cgColor }
    override open func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(color: NSColor = NSColor.labelColor, width: CGFloat = 2.0) {
        self.color = color
        self.width = width
        super.init(frame: .zero)
        frame.size.width = width
        wantsLayer = true
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func blinkTimer(_ shouldHideCursor: Bool) {
        isHidden = shouldHideCursor && !isHeld && link == nil
    }

    /// Moves to a character's position. Single moves ease in; while a key repeats the cursor travels at the repeat
    /// rate, so successive characters join into one continuous motion.
    func move(to rect: CGRect, animated: Bool, repeating: Bool) {
        let size = CGSize(width: width, height: rect.height)
        if frame.size != size { setFrameSize(size) }
        target = rect.origin
        guard !isHeld else { return }
        guard animated, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            stop()
            setFrameOrigin(target)
            return
        }
        let origin = frame.origin
        speed = repeating
            ? hypot(target.x - origin.x, target.y - origin.y) / CGFloat(max(Self.repeatInterval ?? NSEvent.keyRepeatInterval, 0.01) * 1.1)
            : nil
        if link == nil {
            last = 0
            link = displayLink(target: self, selector: #selector(tick(_:)))
            link?.add(to: .main, forMode: .common)
        }
    }

    func hold(at point: CGPoint) {
        isHeld = true
        isHidden = false
        stop()
        setFrameOrigin(CGPoint(x: point.x - width / 2, y: point.y - frame.height / 2))
    }

    func release() {
        guard isHeld else { return }
        isHeld = false
        move(to: CGRect(origin: target, size: frame.size), animated: true, repeating: false)
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ sender: CADisplayLink) {
        let elapsed = last == 0 ? sender.duration : sender.timestamp - last
        last = sender.timestamp
        let origin = frame.origin
        let deltaX = target.x - origin.x, deltaY = target.y - origin.y
        let distance = hypot(deltaX, deltaY)
        let part = speed.map { distance == 0 ? 1 : min(1, $0 * CGFloat(elapsed) / distance) }
            ?? CGFloat(1 - exp(-elapsed / Self.glide))
        if distance * (1 - part) < 0.25 || window == nil {
            setFrameOrigin(target)
            stop()
        } else {
            setFrameOrigin(CGPoint(x: origin.x + deltaX * part, y: origin.y + deltaY * part))
        }
    }
}
