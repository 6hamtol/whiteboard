import AppKit
import WhiteboardCore

protocol CanvasViewDelegate: AnyObject {
    func canvasDidRequestDismiss()
    func canvasDidRequestModeToggle()
    func canvasDidRequestScreenshot()
}

enum DrawingTool {
    case pen
    case eraser
}

final class CanvasView: NSView {
    weak var canvasDelegate: CanvasViewDelegate?
    /// Fires whenever color/width/tool change from the keyboard, so the
    /// toolbar's highlight can stay truthful regardless of which input drove
    /// the change.
    var onToolChanged: (() -> Void)?

    private let store = StrokeStore()
    private(set) var strokeColor: NSColor = .white
    private(set) var strokeWidth: CGFloat = 4
    private(set) var currentTool: DrawingTool = .pen
    private(set) var currentBrush: Brush = .chalk

    private let toastLabel = NSTextField(labelWithString: "")

    /// Committed strokes flattened into one bitmap, so a redraw only has to
    /// composite one image plus the in-progress stroke instead of restamping
    /// every chalk dab of every stroke on every mouse-move. Rebuilt wholesale
    /// on undo/clear/resize (rare, and bounded by stroke count); grown
    /// incrementally by one stroke on every `mouseUp`.
    private var strokeCache: NSImage?
    private var cachedSize: NSSize = .zero

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setUpToast()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // MARK: - Tool state (driven by the toolbar or the keyboard)

    func setColor(_ color: NSColor) {
        strokeColor = color
        // Picking a color implies "I want to draw," same as every other
        // drawing app — exits eraser mode automatically.
        currentTool = .pen
        onToolChanged?()
    }

    func setWidth(_ width: CGFloat) {
        strokeWidth = max(1, min(40, width))
        onToolChanged?()
    }

    func toggleEraserTool() {
        currentTool = (currentTool == .eraser) ? .pen : .eraser
        onToolChanged?()
    }

    func toggleBrush() {
        currentBrush = (currentBrush == .chalk) ? .pen : .chalk
        onToolChanged?()
    }

    func undoLast() {
        store.undo()
        invalidateCache()
    }

    func clearAll() {
        store.clear()
        invalidateCache()
    }

    private func rgbTuple(from color: NSColor) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        // Catalog colors (e.g. .white, .black) throw if you read redComponent
        // directly; converting through sRGB first makes this safe for any
        // source, including colors picked from the wheel.
        let converted = color.usingColorSpace(.sRGB) ?? color
        return (converted.redComponent, converted.greenComponent, converted.blueComponent)
    }

    // MARK: - Toast (screenshot save confirmation)

    private func setUpToast() {
        toastLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.backgroundColor = NSColor.black.withAlphaComponent(0.7)
        toastLabel.isBezeled = false
        toastLabel.drawsBackground = true
        toastLabel.alignment = .center
        toastLabel.alphaValue = 0
        addSubview(toastLabel)
    }

    func showToast(_ text: String) {
        toastLabel.stringValue = text
        toastLabel.sizeToFit()
        layoutChrome()
        toastLabel.alphaValue = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.4
                self.toastLabel.animator().alphaValue = 0
            }
        }
    }

    /// Hides chrome instantly (no fade) so it never lands in a screenshot.
    func hideChromeForCapture() {
        toastLabel.alphaValue = 0
    }

    override func layout() {
        super.layout()
        layoutChrome()
        if bounds.size != cachedSize {
            invalidateCache()
        }
    }

    private func layoutChrome() {
        let toastSize = toastLabel.fittingSize
        toastLabel.frame = NSRect(x: (bounds.width - toastSize.width) / 2, y: bounds.height - toastSize.height - 40, width: toastSize.width, height: toastSize.height)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        if strokeCache == nil {
            rebuildCache()
        }
        strokeCache?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
        if let current = store.currentStroke() {
            // isLive: true — this is the one stroke still being dragged, so
            // its chalk tip blooms brighter until it settles into the cache
            // at `mouseUp` (see `ChalkRenderer.draw`).
            drawStroke(current, isLive: true)
        }
    }

    /// Draws one stroke into whatever `NSGraphicsContext.current` is at call
    /// time — the view itself while live-drawing the in-progress stroke, or
    /// `strokeCache`'s bitmap context when baking a just-committed one in.
    private func drawStroke(_ stroke: Stroke, isLive: Bool = false) {
        guard stroke.points.count > 0 else { return }
        if !stroke.isEraser, stroke.brush == .chalk {
            ChalkRenderer.draw(stroke, isLive: isLive)
            return
        }

        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.lineWidth = stroke.width
        path.move(to: stroke.points[0])
        for point in stroke.points.dropFirst() {
            path.line(to: point)
        }
        if stroke.points.count == 1 {
            // A tap with no drag: draw a dot so it isn't invisible.
            path.appendOval(in: NSRect(x: stroke.points[0].x - stroke.width / 2, y: stroke.points[0].y - stroke.width / 2, width: stroke.width, height: stroke.width))
        }

        NSGraphicsContext.current?.saveGraphicsState()
        if stroke.isEraser {
            // Punches a transparent hole instead of laying down color, which
            // reveals whatever's underneath (the board or, in overlay mode,
            // the real desktop) — strokes replay in commit order each redraw,
            // so this composites correctly against ink drawn either before or
            // after it with no separate bitmap/undo bookkeeping needed. Kept
            // clean regardless of brush — a chalky eraser would look like it
            // left residue instead of actually erasing.
            NSGraphicsContext.current?.compositingOperation = .clear
            NSColor.black.setStroke()
        } else {
            NSColor(calibratedRed: stroke.color.r, green: stroke.color.g, blue: stroke.color.b, alpha: 1).setStroke()
        }
        path.stroke()
        NSGraphicsContext.current?.restoreGraphicsState()
    }

    private func invalidate(around a: CGPoint, _ b: CGPoint, width: CGFloat) {
        // Padded beyond the raw segment bounds to cover chalk's dab jitter:
        // stamps can scale up to 1.3x the stroke width and drift sideways by
        // the jitter radius, both centered off the resampled centerline.
        let pad = width * 1.5 + 8
        let minX = min(a.x, b.x) - pad
        let minY = min(a.y, b.y) - pad
        let maxX = max(a.x, b.x) + pad
        let maxY = max(a.y, b.y) + pad
        setNeedsDisplay(NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
    }

    // MARK: - Stroke cache

    private func invalidateCache() {
        strokeCache = nil
        needsDisplay = true
    }

    /// Rebuilds the whole cache from `store.strokes` — used after undo/clear/
    /// resize, where a full replay is the honest thing to do (there's no
    /// cheap way to "subtract" a stroke from an already-flattened bitmap).
    private func rebuildCache() {
        cachedSize = bounds.size
        guard let image = makeCacheImage() else { return }
        strokeCache = image
        withCacheContext(image) {
            for stroke in store.strokes {
                drawStroke(stroke)
            }
        }
    }

    /// Bakes exactly the just-committed stroke into the existing cache
    /// instead of replaying everything — the incremental path that keeps
    /// `mouseUp` cheap regardless of how many strokes came before it.
    private func appendToCache(_ stroke: Stroke) {
        if strokeCache == nil {
            cachedSize = bounds.size
            strokeCache = makeCacheImage()
        }
        guard let image = strokeCache else { return }
        withCacheContext(image) {
            drawStroke(stroke)
        }
    }

    /// Backed by an explicit `NSBitmapImageRep` sized in device pixels (not
    /// just points) so chalk's fine particle texture stays sharp on Retina —
    /// an `NSImage` drawn into with plain `lockFocus()` doesn't reliably
    /// pick up the screen's backing scale.
    private func makeCacheImage() -> NSImage? {
        let scale = window?.backingScaleFactor ?? (NSScreen.main?.backingScaleFactor ?? 2)
        let pixelWidth = Int(bounds.width * scale)
        let pixelHeight = Int(bounds.height * scale)
        guard pixelWidth > 0, pixelHeight > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size // point size — must be set before a context is created from this rep (see ColorWheelView.WheelCanvas.renderWheel)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }

    private func withCacheContext(_ image: NSImage, _ body: () -> Void) {
        guard let rep = image.representations.first as? NSBitmapImageRep,
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        body()
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Mouse input

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        store.begin(at: point, color: rgbTuple(from: strokeColor), width: strokeWidth, isEraser: currentTool == .eraser, brush: currentBrush)
        invalidate(around: point, point, width: strokeWidth)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let previous = store.currentStroke()?.points.last ?? point
        store.extend(to: point)
        invalidate(around: previous, point, width: strokeWidth)
    }

    override func mouseUp(with event: NSEvent) {
        if let committed = store.end() {
            appendToCache(committed)
        }
    }

    // MARK: - Keyboard input

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Escape
            canvasDelegate?.canvasDidRequestDismiss()
        case 48: // Tab
            canvasDelegate?.canvasDidRequestModeToggle()
        case 14: // 'e'
            clearAll()
        case 11: // 'b' — toggle chalk/pen brush
            toggleBrush()
        case 33: // '['
            setWidth(strokeWidth - 2)
        case 30: // ']'
            setWidth(strokeWidth + 2)
        default:
            if event.modifierFlags.contains(.command), let chars = event.charactersIgnoringModifiers {
                switch chars {
                case "z":
                    undoLast()
                case "s":
                    canvasDelegate?.canvasDidRequestScreenshot()
                default:
                    super.keyDown(with: event)
                }
                return
            }
            super.keyDown(with: event)
        }
    }
}
