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
    case text
}

/// Single-line editor for the text tool. Overrides `acceptsFirstMouse` for
/// the same reason every other interactive control in this app does — see
/// `ActionButton` in `ToolbarView.swift` — the borderless overlay window
/// becomes key the instant it appears, so without this a field placed by an
/// already-in-progress click would eat its own first click.
private final class TextEntryField: NSTextField {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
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
    private(set) var textSize: CGFloat = 32
    /// Independent from `strokeWidth` — the eraser used to silently borrow
    /// the pen's width (often 4pt), which is why erasing anything took
    /// forever. Deliberately larger by default.
    private(set) var eraserWidth: CGFloat = 40
    /// Last known mouse position while the eraser is active, for the ring
    /// preview drawn in `drawEraserRing()`. `nil` whenever the cursor isn't
    /// known to be over the canvas (before first move, after `mouseExited`,
    /// or hidden for a screenshot).
    private var hoverPoint: CGPoint?

    private let toastLabel = NSTextField(labelWithString: "")

    // MARK: - Text tool state
    //
    // Exactly one of these is non-nil at a time (enforced by usage, not the
    // type system): `textEditor` while composing (an IME-capable field owns
    // first responder so Hangul composition works — see `beginTextEditing`),
    // `pendingText` once Enter commits it and it's waiting for its one
    // allowed reposition drag. Neither survives most other operations — see
    // `finishTextInteraction()`.
    private var textEditor: TextEntryField?
    private var editingAnchor: CGPoint = .zero
    private var pendingText: Stroke?
    private var dragOrigin: CGPoint?

    /// Committed strokes flattened into one bitmap, so a redraw only has to
    /// composite one image plus the in-progress stroke instead of restamping
    /// every chalk dab of every stroke on every mouse-move. Rebuilt wholesale
    /// on undo/clear/resize (rare, and bounded by stroke count); grown
    /// incrementally by one stroke on every `mouseUp`.
    private var strokeCache: NSImage?
    private var cachedSize: NSSize = .zero

    private var trackingArea: NSTrackingArea?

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
        finishTextInteraction() // a pending label keeps the color it was typed with
        strokeColor = color
        // Picking a color implies "I want to draw," same as every other
        // drawing app — exits eraser mode automatically. Narrowed to the
        // eraser only: unlike eraser, the text tool needs to survive a color
        // change (requirement: color follows the current stroke color).
        if currentTool == .eraser {
            currentTool = .pen
        }
        onToolChanged?()
    }

    func setWidth(_ width: CGFloat) {
        finishTextInteraction()
        strokeWidth = max(1, min(40, width))
        onToolChanged?()
    }

    func toggleEraserTool() {
        finishTextInteraction()
        currentTool = (currentTool == .eraser) ? .pen : .eraser
        // The ring only paints while `currentTool == .eraser`; leaving it on
        // screen a frame after switching away would look like a stuck cursor.
        needsDisplay = true
        onToolChanged?()
    }

    func setEraserWidth(_ width: CGFloat) {
        finishTextInteraction()
        let old = eraserWidth
        eraserWidth = max(8, min(120, width))
        if let hoverPoint {
            invalidate(around: hoverPoint, hoverPoint, width: max(old, eraserWidth))
        }
        onToolChanged?()
    }

    /// The width actually used for the in-progress stroke and its dirty-rect
    /// math — the pen's, unless the eraser is the active tool.
    private var activeWidth: CGFloat {
        currentTool == .eraser ? eraserWidth : strokeWidth
    }

    func toggleBrush() {
        finishTextInteraction()
        currentBrush = (currentBrush == .chalk) ? .pen : .chalk
        onToolChanged?()
    }

    func setTextSize(_ size: CGFloat) {
        finishTextInteraction()
        textSize = max(12, min(96, size))
        onToolChanged?()
    }

    func toggleTextTool() {
        finishTextInteraction()
        currentTool = (currentTool == .text) ? .pen : .text
        onToolChanged?()
    }

    func undoLast() {
        // ⌘Z only ever reaches here while canvasView is first responder,
        // which excludes `.editing` (the field editor owns first responder
        // then, so typing gets the field's own native undo for free). A
        // pending label discards rather than becoming permanent ink — undo
        // is never "confirm this."
        if pendingText != nil {
            discardPendingText()
            return
        }
        store.undo()
        invalidateCache()
    }

    func clearAll() {
        if let editor = textEditor {
            cancelTextEntry(editor)
        }
        discardPendingText()
        store.clear()
        invalidateCache()
    }

    /// Funnels every tool-state change and every "something else happened"
    /// path through one rule: an in-progress edit commits, and a pending
    /// (not-yet-locked) label locks in place. Keeping this as the single
    /// entry point is what stops "what happens to pending text if the user
    /// does X" from growing a special case at every call site. Also called
    /// by `BoardWindow` before mode toggle and screenshot capture — not
    /// `private` for that reason.
    func finishTextInteraction() {
        if let editor = textEditor {
            commitTextEntry(editor)
        }
        lockPendingText()
    }

    private func lockPendingText() {
        guard let pending = pendingText else { return }
        store.commit(pending)
        appendToCache(pending)
        pendingText = nil
        dragOrigin = nil
        needsDisplay = true
    }

    private func discardPendingText() {
        guard pendingText != nil else { return }
        pendingText = nil
        dragOrigin = nil
        needsDisplay = true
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
        // The eraser ring is drawn straight into this view, so a full-screen
        // capture would otherwise catch it too.
        hoverPoint = nil
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutChrome()
        if bounds.size != cachedSize {
            invalidateCache()
        }
    }

    /// No tracking area exists until this is overridden — required for
    /// `mouseMoved`/`mouseEntered`/`mouseExited` to fire at all, which the
    /// eraser ring preview depends on. `.inVisibleRect` keeps it correct
    /// across resizes without recomputing a rect by hand.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoverPoint(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        updateHoverPoint(nil)
    }

    private func updateHoverPoint(_ point: CGPoint?) {
        guard currentTool == .eraser else {
            hoverPoint = point
            return
        }
        let old = hoverPoint
        hoverPoint = point
        if let old {
            invalidate(around: old, old, width: eraserWidth)
        }
        if let point {
            invalidate(around: point, point, width: eraserWidth)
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
        if let pending = pendingText {
            drawStroke(pending)
            drawPlacingOutline(for: pending)
        }
        if currentTool == .eraser, let hoverPoint {
            drawEraserRing(at: hoverPoint)
        }
    }

    /// Device pixel scale for `TextRenderer`'s bitmaps — matches the scale
    /// `makeCacheImage()` uses for the stroke cache, so a text item's baked
    /// grain is exactly as sharp as everything else on Retina.
    private var deviceScale: CGFloat {
        window?.backingScaleFactor ?? (NSScreen.main?.backingScaleFactor ?? 2)
    }

    /// A dashed box around a not-yet-locked label — the only visual cue that
    /// it can still be dragged once, and that a drag anywhere on the canvas
    /// will move it rather than start a new stroke.
    private func drawPlacingOutline(for stroke: Stroke) {
        guard let box = TextRenderer.bounds(for: stroke, scale: deviceScale) else { return }
        let path = NSBezierPath(rect: box.insetBy(dx: -4, dy: -4))
        path.lineWidth = 1
        path.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(0.85).setStroke()
        path.stroke()
    }

    /// Shows exactly how much the next erase will cover — a circle the same
    /// diameter as `eraserWidth`, since that's the eraser stroke's actual
    /// round-capped width (see `drawStroke`). Two-tone outline (dark under
    /// light) so it stays legible over both the dark board background and
    /// whatever's on the real desktop in overlay mode.
    private func drawEraserRing(at point: CGPoint) {
        let rect = NSRect(x: point.x - eraserWidth / 2, y: point.y - eraserWidth / 2, width: eraserWidth, height: eraserWidth)
        NSGraphicsContext.current?.saveGraphicsState()
        NSColor.black.withAlphaComponent(0.45).setStroke()
        let outer = NSBezierPath(ovalIn: rect)
        outer.lineWidth = 3
        outer.stroke()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let inner = NSBezierPath(ovalIn: rect)
        inner.lineWidth = 1
        inner.stroke()
        NSGraphicsContext.current?.restoreGraphicsState()
    }

    /// Draws one stroke into whatever `NSGraphicsContext.current` is at call
    /// time — the view itself while live-drawing the in-progress stroke, or
    /// `strokeCache`'s bitmap context when baking a just-committed one in.
    private func drawStroke(_ stroke: Stroke, isLive: Bool = false) {
        guard stroke.points.count > 0 else { return }
        if stroke.text != nil {
            TextRenderer.draw(stroke, scale: deviceScale)
            return
        }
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
        hoverPoint = point

        if let editor = textEditor {
            // Same effect as pressing Enter, but this click is consumed here
            // and never treated as the start of the one-shot reposition drag
            // — otherwise ending an edit by clicking elsewhere would also
            // silently move the label that click just committed.
            commitTextEntry(editor)
            return
        }

        if pendingText != nil {
            dragOrigin = point
            return
        }

        if currentTool == .text {
            beginTextEditing(at: point)
            return
        }

        store.begin(at: point, color: rgbTuple(from: strokeColor), width: activeWidth, isEraser: currentTool == .eraser, brush: currentBrush)
        invalidate(around: point, point, width: activeWidth)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hoverPoint = point

        if var pending = pendingText, let origin = dragOrigin {
            let oldBox = TextRenderer.bounds(for: pending, scale: deviceScale)
            pending.points[0].x += point.x - origin.x
            pending.points[0].y += point.y - origin.y
            pendingText = pending
            dragOrigin = point
            let newBox = TextRenderer.bounds(for: pending, scale: deviceScale)
            if let oldBox, let newBox {
                setNeedsDisplay(oldBox.union(newBox).insetBy(dx: -12, dy: -12))
            } else {
                needsDisplay = true
            }
            return
        }

        let previous = store.currentStroke()?.points.last ?? point
        store.extend(to: point)
        invalidate(around: previous, point, width: activeWidth)
    }

    override func mouseUp(with event: NSEvent) {
        if pendingText != nil {
            // Exactly one drag, whether it moved or not — releasing always
            // locks. A click with no drag still locks in place.
            lockPendingText()
            // One-shot text tool: placing a label returns to the pen,
            // otherwise the next canvas click would open another input field
            // instead of drawing. Not folded into `lockPendingText()` itself
            // — that's also reached via `finishTextInteraction()`, which
            // every setter (color, width, text size, ...) calls first, and
            // `setColor` deliberately keeps the text tool active across a
            // color change.
            if currentTool == .text {
                currentTool = .pen
                onToolChanged?()
            }
            return
        }
        if let committed = store.end() {
            appendToCache(committed)
        }
    }

    // MARK: - Keyboard input

    override func keyDown(with event: NSEvent) {
        // Never reached while `textEditor` is first responder — Hangul
        // composition needs a real NSTextInputContext, which is exactly why
        // typing goes through a field instead of these raw keyCodes. See
        // `beginTextEditing`.
        switch event.keyCode {
        case 53: // Escape
            // A pending (not yet locked) label takes priority: cancels the
            // label without touching the window, matching the requirement
            // that Esc during text entry never closes the board.
            if pendingText != nil {
                discardPendingText()
            } else {
                canvasDelegate?.canvasDidRequestDismiss()
            }
        case 48: // Tab
            canvasDelegate?.canvasDidRequestModeToggle()
        case 14: // 'e'
            clearAll()
        case 11: // 'b' — toggle chalk/pen brush
            toggleBrush()
        case 17: // 't' — toggle text tool
            toggleTextTool()
        case 33: // '['
            if currentTool == .eraser {
                setEraserWidth(eraserWidth - 8)
            } else {
                setWidth(strokeWidth - 2)
            }
        case 30: // ']'
            if currentTool == .eraser {
                setEraserWidth(eraserWidth + 8)
            } else {
                setWidth(strokeWidth + 2)
            }
        default:
            if event.modifierFlags.contains(.command), let chars = event.charactersIgnoringModifiers {
                switch chars {
                case "z":
                    undoLast()
                default:
                    super.keyDown(with: event)
                }
                return
            }
            super.keyDown(with: event)
        }
    }

    // MARK: - Text editor lifecycle

    /// Places a real `NSTextField` at the click point and hands it first
    /// responder. A real text field (not raw `keyDown` handling) is what
    /// gives Hangul composition an `NSTextInputContext` for free, and as a
    /// side effect nothing here needs to suppress the bare-letter shortcuts
    /// ('e'/'b'/'['/']') — `CanvasView.keyDown` simply never fires while this
    /// field is first responder.
    private func beginTextEditing(at point: CGPoint) {
        let font = TextRenderer.font(fontSize: textSize, brush: currentBrush)
        let field = TextEntryField(frame: .zero)
        field.font = font
        field.textColor = strokeColor
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.delegate = self
        field.stringValue = ""

        // A generous fixed width from the start, instead of growing it as
        // the user types: growing during editing didn't visually take
        // effect (attempted via `controlTextDidChange`, since removed) —
        // whatever the exact AppKit mechanism, a field that's already wide
        // enough never needs that resize path at all. Invisible either way
        // (no border, no background), so an empty margin past the text
        // costs nothing to look at.
        let height = font.ascender - font.descender
        let width = max(200, min(480, bounds.width - point.x - 20))
        field.frame = NSRect(x: point.x, y: point.y + font.descender, width: width, height: height)
        addSubview(field)
        textEditor = field
        editingAnchor = point
        window?.makeFirstResponder(field)
    }

    /// Ends composition and, for non-empty text, produces the pending label
    /// waiting for its one reposition drag. Reached from Enter, from a
    /// canvas click elsewhere, and from `finishTextInteraction()`.
    private func commitTextEntry(_ field: TextEntryField) {
        guard textEditor === field else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let anchor = editingAnchor
        endTextEditing(field)
        guard !text.isEmpty else { return }
        pendingText = Stroke.text(text, at: anchor, size: textSize, color: rgbTuple(from: strokeColor), brush: currentBrush)
        needsDisplay = true
    }

    /// Ends composition with nothing kept — Esc only.
    private func cancelTextEntry(_ field: TextEntryField) {
        guard textEditor === field else { return }
        endTextEditing(field)
    }

    private func endTextEditing(_ field: TextEntryField) {
        // Clearing the delegate before handing focus back is what keeps this
        // idempotent: `makeFirstResponder(self)` ends the field's editing
        // session, which would otherwise re-fire `controlTextDidEndEditing`
        // right back into `commitTextEntry`. Order matters beyond that too —
        // reassigning first responder before removing the view from the
        // hierarchy avoids leaving `window.firstResponder` pointing at the
        // window itself, which would silently break ⌘Z/E/Esc afterward.
        field.delegate = nil
        textEditor = nil
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
    }
}

extension CanvasView: NSTextFieldDelegate {
    /// The precise hook for Enter/Esc/Tab while composing — see the field
    /// editor's `doCommandBySelector:` forwarding. Returning `true` means
    /// "handled," which is what keeps Esc from ever becoming a bubbled
    /// `cancelOperation:` that some ancestor could act on, and keeps Tab
    /// from moving focus anywhere via the key-view loop.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let field = control as? TextEntryField, field === textEditor else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            // If Hangul composition is still marked, let the IME consume
            // this Enter to commit the syllable first — the user's next
            // Enter then reaches here. This is ordinary two-Enter Korean
            // input behavior (e.g. Safari's address bar), not a bug.
            if textView.hasMarkedText() { return false }
            commitTextEntry(field)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelTextEntry(field)
            return true
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            return true // swallow — Tab must never move focus off this field
        default:
            return false
        }
    }

    /// Focus loss (not just Enter) commits — clicking a toolbar button while
    /// typing shouldn't discard what was typed. Esc never reaches here: it's
    /// intercepted above as `cancelOperation:`.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? TextEntryField, field === textEditor else { return }
        commitTextEntry(field)
    }
}
