import AppKit
import CoreText
import WhiteboardCore

/// Renders a text `Stroke` (see `StrokeStore.Stroke.text`) into a bitmap and
/// blits it — the same "render into a bitmap once, blit forever" shape as
/// `ChalkRenderer`. Baking to a bitmap (rather than recomputing chalk grain
/// on every draw) is what lets the chalk fill use ordinary `CGFloat.random`
/// safely: the randomness runs once at bake time and the result is cached,
/// exactly how `ChalkRenderer.renderStamp` already gets away with per-pixel
/// `random()`. Recomputing per-draw would shimmer on every unrelated
/// `CanvasView.rebuildCache()` replay — the failure mode `ChalkBrush`'s
/// deterministic dab jitter exists to avoid for ink.
enum TextRenderer {
    private struct Key: Hashable {
        let text: String
        let size: Int
        let r, g, b: Int
        let isChalk: Bool
        let scale: Int
    }

    private static var cache: [Key: (image: NSImage, offset: CGVector)] = [:]

    /// Minimum chalk font size — below this, particle grain eats more of a
    /// glyph's stem than it leaves, so chalk mode clamps up instead of
    /// rendering mush. Pen mode has no such floor.
    static let minimumChalkSize: CGFloat = 20

    /// The point size actually used to render `stroke`, after the chalk
    /// floor. Callers that need to reason about layout (e.g. the live text
    /// field) should ask this rather than reading `stroke.width` directly.
    static func effectiveFontSize(_ size: CGFloat, brush: Brush) -> CGFloat {
        brush == .chalk ? max(size, minimumChalkSize) : size
    }

    static func font(fontSize: CGFloat, brush: Brush) -> NSFont {
        let size = effectiveFontSize(fontSize, brush: brush)
        // Chalk needs stem width to hold grain without eroding away; pen
        // stays at the system's normal reading weight.
        let weight: NSFont.Weight = brush == .chalk ? .semibold : .regular
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    /// Renders (or returns the cached render of) `stroke.text` as an image,
    /// plus the offset from `stroke.points[0]` (the baseline anchor) to the
    /// image's bottom-left origin.
    static func image(for stroke: Stroke, scale: CGFloat) -> (image: NSImage, offset: CGVector)? {
        guard let text = stroke.text, !text.isEmpty else { return nil }
        let key = Key(text: text, size: Int(stroke.width.rounded()),
                      r: Int((stroke.color.r * 255).rounded()), g: Int((stroke.color.g * 255).rounded()), b: Int((stroke.color.b * 255).rounded()),
                      isChalk: stroke.brush == .chalk, scale: Int(scale.rounded()))
        if let cached = cache[key] { return cached }
        guard let rendered = render(text: text, fontSize: stroke.width, color: stroke.color, brush: stroke.brush, scale: scale) else { return nil }
        cache[key] = rendered
        return rendered
    }

    /// Draws `stroke` into whatever `NSGraphicsContext.current` is — the
    /// view while previewing a not-yet-locked label, or the cache bitmap
    /// context when baking a committed one in. Mirrors
    /// `CanvasView.drawStroke`'s call shape for ink.
    static func draw(_ stroke: Stroke, scale: CGFloat) {
        guard let (image, offset) = image(for: stroke, scale: scale) else { return }
        let anchor = stroke.points[0]
        // Snap to whole device pixels before blitting — a fractional anchor
        // otherwise resamples the baked-in grain into mush, the same
        // nearest-neighbor concern `ChalkRenderer.draw` already documents.
        let origin = CGPoint(x: ((anchor.x + offset.dx) * scale).rounded() / scale,
                              y: ((anchor.y + offset.dy) * scale).rounded() / scale)
        NSGraphicsContext.current?.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .none
        image.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.current?.restoreGraphicsState()
    }

    /// The ink-only bounding box (view points, relative to the anchor) —
    /// used to show the movable outline while a label is still `.placing`
    /// and to compute the invalidation rect while dragging it.
    static func bounds(for stroke: Stroke, scale: CGFloat) -> NSRect? {
        guard let (image, offset) = image(for: stroke, scale: scale) else { return nil }
        let anchor = stroke.points[0]
        return NSRect(x: anchor.x + offset.dx, y: anchor.y + offset.dy, width: image.size.width, height: image.size.height)
    }

    // MARK: - Rendering

    private static func render(text: String, fontSize: CGFloat, color: (r: CGFloat, g: CGFloat, b: CGFloat), brush: Brush, scale: CGFloat) -> (image: NSImage, offset: CGVector)? {
        let font = font(fontSize: fontSize, brush: brush)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)

        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let advance = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

        // Padding beyond typographic bounds: room for chalk grain to bleed
        // past the glyph edge without clipping, same idea as
        // `ChalkRenderer.renderStamp`'s stamp headroom.
        let pad: CGFloat = brush == .chalk ? 6 : 2
        let width = advance + pad * 2
        let height = ascent + descent + pad * 2
        guard width > 0, height > 0 else { return nil }

        let pixelWidth = max(Int((width * scale).rounded()), 1)
        let pixelHeight = max(Int((height * scale).rounded()), 1)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        // Must be set before a context is created from this rep — see the
        // same fix documented in CanvasView.makeCacheImage.
        rep.size = NSSize(width: width, height: height)
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // Baseline sits `pad` in from the left and `pad + descent` up from
        // the bottom — both contexts here (an unflipped NSView and a
        // fresh NSBitmapImageRep context) are y-up, so no flip is needed.
        let baseline = CGPoint(x: pad, y: pad + descent)

        if brush == .chalk {
            drawChalkGlyphs(line: line, at: baseline, text: text, fontSize: fontSize, color: color, boxSize: NSSize(width: width, height: height))
        } else {
            let nsColor = NSColor(calibratedRed: color.r, green: color.g, blue: color.b, alpha: 1)
            NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: nsColor]).draw(at: baseline)
        }

        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        // Offset from the anchor (which callers treat as the same
        // bottom-left-of-baseline point CanvasView already uses for ink) to
        // this image's bottom-left corner.
        let offset = CGVector(dx: -pad, dy: -pad - descent)
        return (image, offset)
    }

    /// Fills the glyph outlines with chalk: a solid-ish body plus scattered
    /// specks for grain, clipped to the glyph path so it never bleeds
    /// outside the letterforms. "Solid core, scattered rim" — the same
    /// recipe `ChalkRenderer.renderStamp` uses for dabs, applied at glyph
    /// scale instead of dab scale.
    private static func drawChalkGlyphs(line: CTLine, at baseline: CGPoint, text: String, fontSize: CGFloat, color: (r: CGFloat, g: CGFloat, b: CGFloat), boxSize: NSSize) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let outline = CGMutablePath()

        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return }
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            // The run's OWN font (not the requested one) — Hangul commonly
            // falls back to a different face than a Latin-first system font,
            // and that substituted font is what the run's glyph IDs are
            // valid against.
            let attrs = CTRunGetAttributes(run) as NSDictionary
            guard let runFont = attrs[kCTFontAttributeName as String] as? NSFont else { continue }

            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)

            for i in 0..<count {
                guard let glyphPath = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) else { continue } // nil for spaces/emoji — skip
                let transform = CGAffineTransform(translationX: baseline.x + positions[i].x, y: baseline.y + positions[i].y)
                outline.addPath(glyphPath, transform: transform)
            }
        }

        guard !outline.isEmpty else { return }
        let glyphBox = outline.boundingBoxOfPath

        ctx.saveGState()
        ctx.addPath(outline)
        ctx.clip()

        let baseColor = NSColor(calibratedRed: color.r, green: color.g, blue: color.b, alpha: 1)
        // Solid-ish body first — guarantees legibility even before grain.
        baseColor.withAlphaComponent(0.95).setFill()
        ctx.fill(CGRect(origin: .zero, size: boxSize))

        // Scattered specks for grain, seeded from the text content (not the
        // anchor, which moves during the one-drag reposition) so replays
        // never shimmer.
        let seed = ChalkBrush.seed(for: text)
        let area = glyphBox.width * glyphBox.height
        let count = ChalkBrush.speckCount(fontSize: fontSize, area: area)
        for index in 0..<count {
            let speck = ChalkBrush.speck(seed: seed, index: index, in: glyphBox.size)
            let point = CGPoint(x: glyphBox.minX + speck.point.x, y: glyphBox.minY + speck.point.y)
            let rect = CGRect(x: point.x - speck.radius, y: point.y - speck.radius, width: speck.radius * 2, height: speck.radius * 2)
            // Alternate lighter fleck / punched void so the fill reads as
            // rough grain rather than a flat tint.
            if index % 2 == 0 {
                baseColor.withAlphaComponent(speck.alpha).setFill()
                ctx.fill(rect)
            } else {
                ctx.clear(rect)
            }
        }

        // Rough rim: a dashed nibble along the glyph edge so the outline
        // itself isn't mathematically clean, echoing the "solid core, rough
        // rim" rationale in ChalkRenderer.renderStamp.
        ctx.setBlendMode(.clear)
        ctx.setLineWidth(0.8)
        ctx.setLineDash(phase: CGFloat(seed % 5), lengths: [1.1, 2.1])
        ctx.addPath(outline)
        ctx.strokePath()

        ctx.restoreGState()
    }
}
