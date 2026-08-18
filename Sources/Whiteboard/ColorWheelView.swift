import AppKit
import WhiteboardCore

/// A click-to-pick hue/saturation wheel plus a brightness slider, both
/// self-contained in one popup panel. The wheel is rendered once into a small
/// bitmap using the exact same `ColorWheelGeometry.pick` formula used for hit
/// testing, so the color under the cursor always matches what's drawn there —
/// no separate "does the gradient's angle convention match my math" bookkeeping.
final class ColorWheelPopup: NSView {
    var onPick: ((NSColor) -> Void)?

    private let glass = GlassPanel(material: .hudWindow)
    private let wheel = WheelCanvas()
    private let brightnessSlider = ClickableSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Layer-backed from construction, matching `glass`/`widthPopup` —
        // `ToolbarView.reveal(_:)` used to be the first thing to set
        // `wantsLayer = true` on this view, converting an already-populated
        // subview tree to layer-backing at that late point. Harmless in
        // principle, but every sibling panel is layer-backed from the start;
        // this removes the one asymmetric case.
        wantsLayer = true
        addSubview(glass)
        glass.frame = bounds
        glass.applyCornerRadius(12) // popover-style radius, same as ToolbarView's widthPopup

        wheel.frame = NSRect(x: 20, y: 52, width: frameRect.width - 40, height: frameRect.height - 72)
        wheel.onPick = { [weak self] color in
            self?.onPick?(color)
        }
        addSubview(wheel)

        brightnessSlider.frame = NSRect(x: 20, y: 20, width: frameRect.width - 40, height: 20)
        brightnessSlider.target = self
        brightnessSlider.action = #selector(brightnessChanged)
        addSubview(brightnessSlider)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    @objc private func brightnessChanged() {
        wheel.setBrightness(CGFloat(brightnessSlider.doubleValue))
    }
}

/// The wheel canvas itself: a pre-rendered hue/saturation bitmap plus a black
/// overlay whose opacity encodes brightness, a thin edge to read as a dial
/// rather than a shape floating on the panel, and a marker at the last pick
/// so the current color's position is actually visible instead of only
/// inferable from the toolbar's small swatch.
private final class WheelCanvas: NSView {
    var onPick: ((NSColor) -> Void)?

    private var wheelImage: NSImage?
    private var cachedScale: CGFloat = 0
    private var brightness: CGFloat = 1
    private var lastPick: (hue: CGFloat, saturation: CGFloat) = (0, 0)

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setBrightness(_ b: CGFloat) {
        brightness = b
        onPick?(NSColor(calibratedHue: lastPick.hue, saturation: lastPick.saturation, brightness: brightness, alpha: 1))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let scale = window?.backingScaleFactor ?? (NSScreen.main?.backingScaleFactor ?? 2)
        if wheelImage == nil || wheelImage?.size != bounds.size || cachedScale != scale {
            wheelImage = Self.renderWheel(size: bounds.size, scale: scale)
            cachedScale = scale
        }
        wheelImage?.draw(in: bounds)

        // A true circle inscribed in `bounds` — not `bounds` itself. `wheel`'s
        // frame isn't necessarily square (it's sized to whatever space is
        // left above the brightness slider), and `ColorWheelGeometry`
        // already treats the wheel as a circle of radius `min(w,h)/2`
        // centered in bounds. Stroking/filling the full (non-square) rect
        // instead drew an ellipse that didn't match that circle — the
        // border sat outside the actual gradient at top/bottom, and the
        // brightness overlay didn't line up with it either.
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2
        let circleRect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        if brightness < 1 {
            NSColor.black.withAlphaComponent(1 - brightness).setFill()
            NSBezierPath(ovalIn: circleRect).fill()
        }

        // A defined edge — otherwise the circle just floats on the panel
        // with no boundary, reading as unfinished next to a native dial.
        NSColor.separatorColor.setStroke()
        NSBezierPath(ovalIn: circleRect.insetBy(dx: 0.5, dy: 0.5)).stroke()

        drawSelectionMarker(center: center, radius: radius)
    }

    /// Where the currently picked hue/saturation actually sits on the wheel —
    /// the inverse of `ColorWheelGeometry.pick`. Without this there was no
    /// way to see what you'd selected without looking away at the toolbar's
    /// small swatch.
    private func drawSelectionMarker(center: CGPoint, radius: CGFloat) {
        let distance = lastPick.saturation * radius
        let angle = lastPick.hue * 2 * .pi
        let markerCenter = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
        let markerRadius: CGFloat = 5
        let rect = NSRect(x: markerCenter.x - markerRadius, y: markerCenter.y - markerRadius,
                           width: markerRadius * 2, height: markerRadius * 2)

        // Dark halo behind a white ring so the marker reads against any hue
        // underneath it, light or dark.
        NSColor.black.withAlphaComponent(0.6).setStroke()
        let halo = NSBezierPath(ovalIn: rect.insetBy(dx: -0.75, dy: -0.75))
        halo.lineWidth = 3
        halo.stroke()

        NSColor.white.setStroke()
        let ring = NSBezierPath(ovalIn: rect)
        ring.lineWidth = 1.5
        ring.stroke()
    }

    override func mouseDown(with event: NSEvent) { handle(event) }
    override func mouseDragged(with event: NSEvent) { handle(event) }

    private func handle(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2
        guard let picked = ColorWheelGeometry.pick(at: point, center: center, radius: radius) else { return }
        lastPick = picked
        needsDisplay = true // moves the selection marker to the new pick
        onPick?(NSColor(calibratedHue: picked.hue, saturation: picked.saturation, brightness: brightness, alpha: 1))
    }

    /// Painted once per (size, scale) at popup-open time; small enough
    /// (~180x180 points) that a pixel-by-pixel fill finishes well under a
    /// frame.
    ///
    /// Backed by an explicit `NSBitmapImageRep` at device-pixel resolution —
    /// the same fix `ChalkRenderer.renderStamp` needed. A plain
    /// `NSImage(size:).lockFocus()` bakes the gradient at 1x, so it read
    /// soft/blurry on Retina once scaled into `bounds`.
    private static func renderWheel(size: NSSize, scale: CGFloat) -> NSImage {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) / 2
        let pixelWidth = max(Int((size.width * scale).rounded()), 1)
        let pixelHeight = max(Int((size.height * scale).rounded()), 1)
        let image = NSImage(size: size)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return image }
        // `rep.size` must be set *before* the context is created — NSGraphicsContext
        // bakes its coordinate transform from rep.size at construction time. Setting
        // it after left the context at 1 unit = 1 pixel, so the point-coordinate
        // drawing below only filled the bitmap's bottom-left quarter on Retina.
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        image.addRepresentation(rep)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let step = 1 / scale // walk physical pixels, not whole points
        var y: CGFloat = 0
        while y < size.height {
            var x: CGFloat = 0
            while x < size.width {
                if let picked = ColorWheelGeometry.pick(at: CGPoint(x: x + step / 2, y: y + step / 2), center: center, radius: radius) {
                    NSColor(calibratedHue: picked.hue, saturation: picked.saturation, brightness: 1, alpha: 1).setFill()
                    NSRect(x: x, y: y, width: step, height: step).fill()
                }
                x += step
            }
            y += step
        }
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return image
    }
}
