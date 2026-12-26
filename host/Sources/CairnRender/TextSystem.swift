import CairnFrame
import CoreText
import Foundation

/// One run of glyphs in a single (possibly fallback) font, positioned relative to the line's
/// baseline origin in logical points, y up as Core Text reports it.
struct GlyphRun: @unchecked Sendable {
    let font: FontKey
    let isColor: Bool
    let glyphs: [CGGlyph]
    let positions: [CGPoint]
    let advances: [CGSize]
    let utf16Indices: [CFIndex]
}

/// A shaped single line: what the renderer draws and what Lean lays out with, from one CTLine.
public struct ShapedLine: @unchecked Sendable {
    let runs: [GlyphRun]
    /// Caret offset before each Unicode scalar, plus one for the end: `scalars + 1` entries,
    /// starting at 0, nondecreasing, whole logical points (see `TextSystem.round`).
    public let offsets: [Int32]
    /// The line's width: the last offset.
    public var width: Int32 { offsets.last ?? 0 }
    /// Whole points above and below the baseline (per font, not per string).
    public let ascent: Int32
    public let descent: Int32
}

/// Core Text shaping with a cache. Thread-safe: the Lean thread asks for metrics while the render
/// thread draws, and both get the same `ShapedLine` for the same (font, string).
public final class TextSystem: @unchecked Sendable {
    public static let shared = TextSystem()

    private let lock = NSLock()
    private var fonts: [Font: CTFont] = [:]
    private var lines: [LineKey: ShapedLine] = [:]
    /// The cache is cleared (not evicted piecemeal) when it reaches this many lines.
    static let lineCapacity = 8192

    // Swift String equality folds equivalent spellings with different scalar
    // counts. A line contains offsets for one exact sequence of scalars.
    private struct LineKey: Hashable {
        let font: Font
        let string: String
        static func == (a: Self, b: Self) -> Bool {
            a.font == b.font && a.string.utf8.elementsEqual(b.string.utf8)
        }
    }

    func ctFont(_ f: Font) -> CTFont {
        lock.lock(); defer { lock.unlock() }
        return ctFontLocked(f)
    }

    private func ctFontLocked(_ f: Font) -> CTFont {
        if let ct = fonts[f] { return ct }
        let ct = Fonts.make(f)
        fonts[f] = ct
        return ct
    }

    public func shape(_ font: Font, _ string: String) -> ShapedLine {
        let key = LineKey(font: font, string: string)
        lock.lock(); defer { lock.unlock() }
        if let line = lines[key] { return line }
        let line = Self.shape(ctFontLocked(font), string, tracking: font.tracking)
        if lines.count >= Self.lineCapacity { lines.removeAll(keepingCapacity: true) }
        lines[key] = line
        return line
    }

    /// Ascent and descent of a font, without shaping anything.
    public func vertical(_ font: Font) -> (ascent: Int32, descent: Int32) {
        let ct = ctFont(font)
        return (Self.round(CTFontGetAscent(ct)), Self.round(CTFontGetDescent(ct)))
    }

    /// The rounding rule for every length Lean sees: up to a whole point, except that values
    /// within 1/256 pt above a whole point snap down to it (so 20.000001 is 20, not 21).
    /// Monotone: x ≤ y implies round(x) ≤ round(y). round(0) = 0. Never below x - 1/256.
    static func round(_ x: CGFloat) -> Int32 {
        guard x.isFinite else { return 0 }
        let r = (x - 1.0 / 256).rounded(.up)
        return Int32(clamping: Int64(max(r, 0)))
    }

    /// `tracking` is in hundredths of a point (Core Text's tracking attribute, SwiftUI's
    /// `tracking(_:)`): it widens every glyph's advance, so carets and the width include it.
    static func shape(_ ct: CTFont, _ string: String, tracking: Int32 = 0) -> ShapedLine {
        var attrs: [NSAttributedString.Key: Any] = [.font: ct]
        if tracking != 0 { attrs[NSAttributedString.Key(kCTTrackingAttributeName as String)] = CGFloat(tracking) / 100 }
        let attr = NSAttributedString(string: string, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attr)
        let ctRuns = CTLineGetGlyphRuns(line) as! [CTRun]

        var runs: [GlyphRun] = []
        // Where each glyph starts, by the UTF-16 index of the text it draws (for `caret` below).
        var glyphStarts: [(index: Int, x: CGFloat)] = []
        // Where the pen is after each glyph (its position plus its advance, tracking included),
        // by the same index: the carets of a tracked line (below).
        var penEnds: [(index: Int, x: CGFloat)] = []
        for r in ctRuns {
            let n = CTRunGetGlyphCount(r)
            guard n > 0 else { continue }
            let attrs = CTRunGetAttributes(r) as NSDictionary
            let runFont = attrs[kCTFontAttributeName] as! CTFont
            var glyphs = [CGGlyph](repeating: 0, count: n)
            var pos = [CGPoint](repeating: .zero, count: n)
            var adv = [CGSize](repeating: .zero, count: n)
            let all = CFRange(location: 0, length: 0)
            CTRunGetGlyphs(r, all, &glyphs)
            CTRunGetPositions(r, all, &pos)
            CTRunGetAdvances(r, all, &adv)
            var indices = [CFIndex](repeating: 0, count: n)
            CTRunGetStringIndices(r, all, &indices)
            for k in 0..<n {
                glyphStarts.append((indices[k], pos[k].x))
                penEnds.append((indices[k], pos[k].x + adv[k].width))
            }
            let color = CTFontGetSymbolicTraits(runFont).contains(.traitColorGlyphs)
            runs.append(GlyphRun(font: FontKey(font: runFont), isColor: color,
                                 glyphs: glyphs, positions: pos, advances: adv, utf16Indices: indices))
        }

        // Every caret offset comes from this one line (never from measuring prefixes, which
        // kerning makes disagree). Scalar boundaries become UTF-16 indices by summing each
        // scalar's UTF-16 length, so no query lands inside a surrogate pair (Core Text answers
        // 0 there). Boundaries inside a grapheme cluster report the cluster's end; we keep that.
        // Text is left-to-right in M1: a running max makes RTL or bidi lines nondecreasing
        // (and wrong as carets), so `TextMetrics.Valid` holds whatever Core Text returns.
        //
        // Core Text answers 0 for some real caret positions: after a scalar with no glyph at the
        // end of a line ("a\u{0}": 0 before the NUL) and for the rest of a line after some
        // fallback runs ("\u{93F}\u{1F3FB}\\x": 0 before the backslash and the x). Found by
        // cairn-fuzz-trusted. There the caret is where the first glyph drawn for the text at or
        // after it starts, or the line's end when no glyph follows.
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        glyphStarts.sort { ($0.index, $0.x) < ($1.index, $1.x) }
        // CTLineGetOffsetForStringIndex walks the line on every call, so asking it at every
        // boundary is quadratic (60 ms for a 5,500-scalar paragraph). On a line with no
        // right-to-left run, CTLineEnumerateCaretOffsets's leading edge at index u is the same
        // number (equal on 158,000 random strings across fonts, sizes, clusters and fallback
        // runs), in one pass; boundaries it doesn't report (inside clusters) and every caret of
        // a line with a right-to-left run still ask CTLineGetOffsetForStringIndex.
        let utf16Count = string.utf16.count
        var leading = [CGFloat?](repeating: nil, count: utf16Count + 1)
        if tracking == 0, !ctRuns.contains(where: { CTRunGetStatus($0).contains(.rightToLeft) }) {
            CTLineEnumerateCaretOffsets(line) { off, idx, isLeading, _ in
                if isLeading, idx >= 0, idx <= utf16Count, leading[idx] == nil { leading[idx] = off }
            }
        }
        // A tracked line's carets don't come from Core Text. It puts each caret half the tracking
        // short of the next glyph (the middle of the gap tracking adds: "abc" at 20 pt with
        // tracking 5 has glyphs at 0, 17.4 and 34.7 and carets 14.9, 32.2 and 47.1), and next to a
        // control character it is simply wrong: after a tab or newline whose glyph advance is the
        // (negative) tracking, the caret after the next letter lands in that letter's middle, and
        // the one before the control after it ("ab\there", 312 pt, tracking -1.56: after the h
        // 1226, the h painted to 1322). Found by text.metrics.carets (^907). There the caret is
        // where the pen is after every glyph drawn for the text before it: the furthest
        // position + advance among glyphs whose index is below u, so the caret is right of
        // everything painted before it even when large negative tracking runs glyphs backwards.
        // Untracked lines keep Core Text's carets.
        penEnds.sort { $0.index < $1.index }
        var penMax: [CGFloat] = []  // penMax[i]: the furthest pen end among penEnds[0...i]
        penMax.reserveCapacity(penEnds.count)
        for e in penEnds { penMax.append(max(penMax.last ?? 0, e.x)) }
        func pen(_ u: Int) -> CGFloat {
            var lo = 0, hi = penEnds.count  // the first glyph whose index is ≥ u
            while lo < hi { let m = (lo + hi) / 2; if penEnds[m].index < u { lo = m + 1 } else { hi = m } }
            return lo > 0 ? penMax[lo - 1] : 0
        }
        func caret(_ u: Int) -> CGFloat {
            if tracking != 0 { return pen(u) }
            let x = leading[u] ?? CTLineGetOffsetForStringIndex(line, u, nil)
            guard x == 0, u > 0 else { return x }
            var lo = 0, hi = glyphStarts.count  // the first glyph whose index is ≥ u
            while lo < hi { let m = (lo + hi) / 2; if glyphStarts[m].index < u { lo = m + 1 } else { hi = m } }
            return lo < glyphStarts.count ? glyphStarts[lo].x : width
        }
        var offsets: [Int32] = [0]
        offsets.reserveCapacity(string.unicodeScalars.count + 1)
        var u = 0
        var running: Int32 = 0
        for s in string.unicodeScalars {
            u += s.utf16.count
            running = max(running, round(caret(u)))
            offsets.append(running)
        }
        // The box must cover the whole advance even if a caret offset undershoots it.
        offsets[offsets.count - 1] = max(running, round(width))
        return ShapedLine(runs: runs, offsets: offsets,
                          ascent: round(CTFontGetAscent(ct)), descent: round(CTFontGetDescent(ct)))
    }
}
