//
//  GlyphPainter.swift
//  CodeEditTextView
//

import AppKit
import CoreText

/// Draws laid out text.
///
/// `CTLineDraw` looks up the current shade of a colour again for every coloured word, which took longer than drawing
/// the letters. This looks each one up once a line, and leaves out what isn't seen.
enum GlyphPainter {
    private static let underlineStyle = NSAttributedString.Key.underlineStyle.rawValue as CFString
    private static let foregroundColor = NSAttributedString.Key.foregroundColor.rawValue as CFString

    /// Asks the run itself, since turning its attributes into a Swift dictionary takes longer than drawing it.
    private static func value(_ key: CFString, of run: CTRun) -> AnyObject? {
        CFDictionaryGetValue(CTRunGetAttributes(run), Unmanaged.passUnretained(key).toOpaque())
            .map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Draws a line at the context's text position.
    /// - Parameters:
    ///   - minX: Where the part to draw starts, from the start of the line.
    ///   - maxX: Where it ends.
    static func draw(_ line: CTLine, in context: CGContext, from minX: CGFloat, to maxX: CGFloat) {
        let origin = context.textPosition
        let runs = CTLineGetGlyphRuns(line), runCount = CFArrayGetCount(runs)
        func run(_ number: Int) -> CTRun { unsafeBitCast(CFArrayGetValueAtIndex(runs, number), to: CTRun.self) }
        func start(of run: CTRun) -> CGFloat {
            var first = CGPoint.zero
            if CTRunGetGlyphCount(run) > 0 { CTRunGetPositions(run, CFRange(location: 0, length: 1), &first) }
            return first.x
        }

        // Runs are in the order they are seen in, so the first one in sight is found by halving.
        var firstRun = 0, high = runCount
        while firstRun < high {
            let middle = (firstRun + high) / 2
            if start(of: run(middle)) <= minX { firstRun = middle + 1 } else { high = middle }
        }
        firstRun = max(0, firstRun - 1)
        var lastRun = firstRun
        while lastRun < runCount, start(of: run(lastRun)) <= maxX {
            // Only a whole line gets its underlines.
            if value(underlineStyle, of: run(lastRun)) != nil {
                CTLineDraw(line, context)
                return
            }
            lastRun += 1
        }

        var colors: [ObjectIdentifier: CGColor] = [:]
        var current: CGColor?
        context.saveGState()
        defer { context.restoreGState() }

        for number in firstRun..<lastRun {
            let run = run(number)
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            guard let font = value(kCTFontAttributeName, of: run) as? NSFont,
                  let color = value(foregroundColor, of: run) as? NSColor,
                  let glyphs = CTRunGetGlyphsPtr(run), let positions = CTRunGetPositionsPtr(run),
                  !CTRunGetStatus(run).contains(.hasNonIdentityMatrix) else {
                context.textPosition = origin
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
                current = nil
                continue
            }

            // Of a long run only the part in sight.
            var start = 0, end = count
            if count > 256 {
                while start < end, positions[start].x < minX { start += 64 }
                start = max(0, min(start, count) - 64)
                end = start
                while end < count, positions[end].x <= maxX { end += 64 }
                end = min(end + 1, count)
            }

            let id = ObjectIdentifier(color)
            let shade = colors[id] ?? color.cgColor
            colors[id] = shade
            if current !== shade {
                context.setFillColor(shade)
                current = shade
            }
            context.textPosition = origin
            CTFontDrawGlyphs(font, glyphs + start, positions + start, end - start, context)
        }
    }
}
