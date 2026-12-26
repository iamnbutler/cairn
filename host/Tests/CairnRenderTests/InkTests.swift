import CairnFrame
@testable import CairnRender
import Foundation
import Testing

/// Ink bounds of everything painted (alpha > `threshold`) in device pixels, half-open.
func inkBounds(_ img: Image, threshold: UInt8 = 0) -> PixelRect? {
    var b: PixelRect?
    for y in 0..<img.height {
        for x in 0..<img.width where img.bgra[(y * img.width + x) * 4 + 3] > threshold {
            if let c = b {
                b = PixelRect(x0: min(c.x0, x), y0: min(c.y0, y), x1: max(c.x1, x + 1), y1: max(c.y1, y + 1))
            } else {
                b = PixelRect(x0: x, y0: y, x1: x + 1, y1: y + 1)
            }
        }
    }
    return b
}

/// How far (logical points) the painted ink of one text draw extends past the box Lean computes
/// from the metrics: x from the origin to origin + last offset, y from baseline − ascent to
/// baseline + descent. Zero or negative means inside.
func overhang(_ f: Font, _ s: String, scale: Float) throws -> (left: Double, right: Double, top: Double, bottom: Double)? {
    let line = TextSystem.shared.shape(f, s)
    let pad: Int32 = 20
    let origin = P(pad, pad + line.ascent)
    let fr = frame(line.width + 2 * pad, line.ascent + line.descent + 2 * pad, [text(origin.x, origin.y, s, font: f)])
    let img = try withRenderer { r -> Image in
        let saved = r.clearColor
        r.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        defer { r.clearColor = saved }
        return try r.image(fr, scale: scale)
    }
    // Alpha above 8/255: ignore the faintest antialiasing fringe.
    guard let ink = inkBounds(img, threshold: 8) else { return nil }
    let sc = Double(scale)
    return (left: Double(origin.x) - Double(ink.x0) / sc,
            right: Double(ink.x1) / sc - Double(origin.x + line.width),
            top: Double(origin.y - line.ascent) - Double(ink.y0) / sc,
            bottom: Double(ink.y1) / sc - Double(origin.y + line.descent))
}

@Suite struct InkTests {
    @Test func exactScalarCache() {
        for (a, b) in [("é", "e\u{301}"), ("각", "각"), ("😀+é", "😀+e\u{301}")] {
            for order in [[a,b], [b,a]] {
                let cache = TextSystem()
                for word in order {
                    let text = "=" + word + "+12"
                    let line = cache.shape(Font(), text)
                    #expect(line.offsets.count == text.unicodeScalars.count + 1)
                    #expect(line.offsets == TextSystem().shape(Font(), text).offsets)
                }
            }
        }
    }

    @Test(arguments: [Float(1), 2]) func scalarColors(_ scale: Float) throws {
        let s = "😀e\u{301} + AV"
        let font = Font(size: 24)
        let draw = text(4, 32, s, font: font, color: rgb(0))
        let blue = Draw.textColor(start: 6, stop: 8, color: rgb(0x0000ff))
        let red = Draw.textColor(start: 7, stop: 8, color: rgb(0x800000))
        func renderLine(_ draws: [Draw]) throws -> Image {
            try render(frame(200, 44, draws), scale: scale)
        }
        let plain = try renderLine([draw])
        let tinted = try renderLine([blue, red, draw])
        let x = TextSystem.shared.shape(font, s).offsets
        let start = Int((4 + x[6]) * Int32(scale))
        let split = Int((4 + x[7]) * Int32(scale))
        var blueInk = 0, redInk = 0, drift = 0
        for y in 0..<plain.height {
            for i in 0..<plain.width {
                let p = plain.pixel(i, y), q = tinted.pixel(i, y)
                if i < start - 2 && p != q || p.g != q.g { drift += 1 }
                if i >= start && i < split && q.b > q.r { blueInk += 1 }
                if i > split && q.r > q.b { redInk += 1 }
            }
        }
        #expect(blueInk > 8 && redInk > 8 && drift == 0)
        for prefix: [Draw] in [[blue, text(0,0,"")], [blue, .pushClip(R(0,0,1,1)), .popClip],
            [.pushClip(R(0,0,0,0)), blue, draw, .popClip],
            [.textColor(start: 0, stop: .max, color: rgb(0xff0000))], [blue, .popClip]] {
            let next = try renderLine(prefix + [draw, red])
            #expect(next.bgra == plain.bgra)
        }
        #expect(try renderLine([draw]).bgra == plain.bgra)
    }

    static let rtl: Set<String> = ["abאבc", "عربي"]

    /// Upright left-to-right text (Latin, accents, CJK, Hangul, emoji, at 11–40 pt, both
    /// families): every painted pixel lies inside Lean's box, at 1x and 2x.
    @Test(arguments: [Float(1), 2]) func uprightInkInsideLeanBox(_ scale: Float) throws {
        for f in sampleFonts where !f.italic {
            for s in sampleStrings where !s.isEmpty && !Self.rtl.contains(s) {
                guard let o = try overhang(f, s, scale: scale) else { continue }
                #expect(o.left <= 0 && o.right <= 0 && o.top <= 0 && o.bottom <= 0,
                        "\(f) \(s.debugDescription) @\(scale)x overhangs \(o)")
            }
        }
    }

    /// Italic glyphs lean past their advance and RTL scripts sit lower; the overhang is at most
    /// 1 pt on any side (measured: 1 pt left/right for semibold italic 17, 1 pt below for Arabic).
    /// Layout that must contain such text pads by 1 pt.
    @Test(arguments: [Float(1), 2]) func italicAndRTLOverhangAtMostOnePoint(_ scale: Float) throws {
        for f in sampleFonts {
            for s in sampleStrings where !s.isEmpty && (f.italic || Self.rtl.contains(s)) {
                guard let o = try overhang(f, s, scale: scale) else { continue }
                #expect(max(o.left, o.right, o.top, o.bottom) <= 1,
                        "\(f) \(s.debugDescription) @\(scale)x overhangs \(o)")
            }
        }
    }
}
