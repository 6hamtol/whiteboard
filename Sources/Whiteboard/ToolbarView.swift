import AppKit
import QuartzCore
import WhiteboardCore

/// Borderless button that runs a closure instead of target/action boilerplate
/// at every call site.
///
/// Overrides `acceptsFirstMouse` so a click works immediately even on the very
/// first click after the overlay window becomes key — AppKit controls default
/// that to false, which means "first click just activates the window, the
/// second click actually does something." Our window becomes key the instant
/// it appears, so without this override every toolbar click looked like a
/// dead button.
private final class ActionButton: NSButton {
    private var handler: (() -> Void)?

    /// Highlighted background for toggle-style buttons (currently just the
    /// eraser). Plain one-shot buttons never set this.
    var isActive: Bool = false {
        didSet {
            layer?.backgroundColor = isActive ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor
        }
    }

    /// Comfortable native-toolbar footprint — a real click target, not just
    /// whatever the content happens to fit.
    private static let dimension: CGFloat = 32

    /// Text-label button (used for the width readout and the chalk/pen
    /// toggle, which have no fitting SF Symbol). Height matches the icon
    /// buttons; width stays intrinsic to the text.
    convenience init(glyph: String, toolTip: String, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        title = glyph
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.dimension).isActive = true
        commonInit(toolTip: toolTip, handler: handler)
    }

    /// SF Symbol icon button — the same system icon language this app's menu
    /// bar item already uses (`NSImage(systemSymbolName:)` in `main.swift`),
    /// now extended to the toolbar instead of the unicode glyphs it used to
    /// draw with. A plain `systemSymbolName` image renders at a small
    /// default point size — `withSymbolConfiguration` is what actually makes
    /// it read as a toolbar icon rather than a caption glyph.
    convenience init(symbol: String, toolTip: String, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        let base = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)
        image = base?.withSymbolConfiguration(.init(pointSize: 18, weight: .medium))
        imageScaling = .scaleProportionallyDown
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.dimension).isActive = true
        heightAnchor.constraint(equalToConstant: Self.dimension).isActive = true
        commonInit(toolTip: toolTip, handler: handler)
    }

    private func commonInit(toolTip: String, handler: @escaping () -> Void) {
        self.toolTip = toolTip
        isBordered = false
        font = .systemFont(ofSize: 13, weight: .medium)
        contentTintColor = .labelColor
        wantsLayer = true
        layer?.cornerRadius = 8
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func fire() {
        flashPress()
        handler?()
    }

    /// One-shot buttons (undo, clear, screenshot, mode, close) have no
    /// persistent `isActive` state to show a press in, so a brief neutral
    /// highlight stands in for tactile feedback — the same idea as a native
    /// toolbar icon's momentary press tint.
    private func flashPress() {
        let flash = CABasicAnimation(keyPath: "backgroundColor")
        flash.fromValue = NSColor.labelColor.withAlphaComponent(0.16).cgColor
        flash.toValue = (isActive ? NSColor.controlAccentColor : NSColor.clear).cgColor
        flash.duration = 0.15
        layer?.add(flash, forKey: "press")
    }
}

/// Small circular swatch showing the currently selected color; clicking it
/// opens the color wheel popup (wired via ordinary target/action by the
/// caller, same as any other control here).
private final class ColorButton: NSButton {
    init(size: CGFloat = 30) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        toolTip = "색상 선택"
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = size / 2
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.white.withAlphaComponent(0.6).cgColor
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setDisplayedColor(_ color: NSColor) {
        layer?.backgroundColor = color.cgColor
    }
}

/// NSSlider defaults to the same "first click just activates the window"
/// behavior as buttons — see `ActionButton` above for why that matters here.
/// Shared with `ColorWheelView.swift`'s brightness slider.
final class ClickableSlider: NSSlider {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A frosted-glass panel: an outer plain view carries the drop shadow
/// (un-clipped), an inner `NSVisualEffectView` carries the actual vibrancy,
/// and a translucent `tint` sits on top of the vibrancy, all clipped to the
/// panel's rounded shape. Splitting shadow from clipped content is necessary
/// — a layer that clips its bounds (`masksToBounds = true`, needed so the
/// blur respects the rounded corners) also clips its own shadow, so the
/// shadow has to live one layer up, unclipped. Shared by the toolbar and its
/// popups so all of them read as the same native material.
///
/// The tint exists because `BoardWindow` is an unusually transparent host —
/// board mode's own dark fill sits behind this panel within the same window,
/// but overlay mode's canvas is transparent, and this window sits above
/// everything on screen. Plain vibrancy with nothing solid behind it reads as
/// almost pure glass, letting whatever's on screen underneath (real desktop
/// content in overlay mode) show through essentially unobscured — which once
/// looked like a mysterious "circle" floating behind the color wheel popup
/// that was actually just background content bleeding through, not anything
/// this app draws. Real macOS HUD panels (Now Playing, Control Center) read
/// as frosted and present, not as a bare pane of glass; the tint gets this
/// panel to that same felt density.
final class GlassPanel: NSView {
    let effect = NSVisualEffectView()
    private let tint = NSView()

    init(material: NSVisualEffectView.Material) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        effect.material = material
        // .withinWindow rather than .behindWindow: this window is an
        // always-on-top, borderless, mostly-transparent overlay (see
        // `BoardWindow`), an unusual enough configuration that true
        // see-through vibrancy sampling the real desktop isn't guaranteed to
        // composite the way it would in an ordinary app window. This still
        // gives the frosted-material look without depending on that.
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        addSubview(effect)

        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.45).cgColor
        addSubview(tint)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    /// Call once the panel's final size is known, so the corner radius can
    /// make a true pill (or the popover-style 12pt used elsewhere).
    func applyCornerRadius(_ radius: CGFloat) {
        effect.frame = bounds
        effect.layer?.cornerRadius = radius
        effect.layer?.masksToBounds = true
        tint.frame = bounds
        tint.layer?.cornerRadius = radius
        tint.layer?.masksToBounds = true
    }

    override func layout() {
        super.layout()
        effect.frame = bounds
        tint.frame = bounds
    }
}

/// Always-on bottom-center toolbar: a color swatch that opens a color wheel,
/// a width slider, undo/eraser/clear, screenshot, mode toggle, close. Added as
/// a sibling ABOVE the canvas view in z-order, so AppKit's hit-testing (which
/// walks subviews back-to-front) gives the toolbar first crack at clicks —
/// no manual "is this click over my chrome" bookkeeping needed.
///
/// The color wheel and width popups are NOT kept as children of this view —
/// see `installPopups(into:)`.
final class ToolbarView: NSView {
    var onColorChange: ((NSColor) -> Void)?
    var onWidthChange: ((CGFloat) -> Void)?
    var onUndo: (() -> Void)?
    var onToggleEraser: (() -> Void)?
    var onToggleBrush: (() -> Void)?
    var onToggleText: (() -> Void)?
    var onTextSizeChange: ((CGFloat) -> Void)?
    var onEraserSizeChange: ((CGFloat) -> Void)?
    var onClear: (() -> Void)?
    var onScreenshot: (() -> Void)?
    var onToggleMode: (() -> Void)?
    var onClose: (() -> Void)?

    private let glass = GlassPanel(material: .hudWindow)
    private let colorButton = ColorButton()
    private let widthButton: ActionButton
    private let brushButton = ActionButton(glyph: "분필", toolTip: "분필/펜 전환 (B)", handler: {})
    private let textButton = ActionButton(glyph: "글자", toolTip: "글자 입력 (T)", handler: {})
    private let textSizeButton: ActionButton
    private let eraserButton = ActionButton(symbol: "eraser", toolTip: "지우개 (드래그로 부분 지우기)", handler: {})
    private let eraserSizeButton: ActionButton
    private let colorWheelPopup = ColorWheelPopup(frame: NSRect(x: 0, y: 0, width: 224, height: 268))
    private let widthPopup = GlassPanel(material: .hudWindow)
    private let widthSlider = ClickableSlider(value: 4, minValue: 1, maxValue: 40, target: nil, action: nil)
    private let textSizePopup = GlassPanel(material: .hudWindow)
    private let textSizeSlider = ClickableSlider(value: 32, minValue: 12, maxValue: 96, target: nil, action: nil)
    private let eraserSizePopup = GlassPanel(material: .hudWindow)
    private let eraserSizeSlider = ClickableSlider(value: 40, minValue: 8, maxValue: 120, target: nil, action: nil)

    /// The popups are homed here instead of `self` — see `installPopups(into:)`.
    private weak var popupHost: NSView?

    override init(frame frameRect: NSRect) {
        widthButton = ActionButton(glyph: "● 4", toolTip: "굵기 조절", handler: {})
        textSizeButton = ActionButton(glyph: "T 32", toolTip: "글자 크기", handler: {})
        eraserSizeButton = ActionButton(glyph: "◯ 40", toolTip: "지우개 크기", handler: {})
        super.init(frame: frameRect)

        addSubview(glass)
        buildContent()
        buildPopups()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Building

    private func buildContent() {
        colorButton.setDisplayedColor(.white)

        widthButton.target = self
        widthButton.action = #selector(toggleWidthPopup)

        brushButton.target = self
        brushButton.action = #selector(toggleBrush)

        textButton.target = self
        textButton.action = #selector(toggleText)

        textSizeButton.target = self
        textSizeButton.action = #selector(toggleTextSizePopup)

        eraserButton.target = self
        eraserButton.action = #selector(toggleEraser)

        eraserSizeButton.target = self
        eraserSizeButton.action = #selector(toggleEraserSizePopup)

        let undoButton = ActionButton(symbol: "arrow.uturn.backward", toolTip: "되돌리기 (⌘Z)") { [weak self] in self?.onUndo?() }
        let clearButton = ActionButton(symbol: "trash", toolTip: "전체 지우기 (E)") { [weak self] in self?.onClear?() }
        let screenshotButton = ActionButton(symbol: "camera.viewfinder", toolTip: "스크린샷 저장 (⌘S)") { [weak self] in self?.onScreenshot?() }
        let toggleButton = ActionButton(symbol: "arrow.triangle.2.circlepath", toolTip: "모드 전환 (Tab)") { [weak self] in self?.onToggleMode?() }
        let closeButton = ActionButton(symbol: "xmark", toolTip: "닫기 (Esc)") { [weak self] in self?.onClose?() }

        let stack = NSStackView(views: [
            colorButton, separator(),
            widthButton, separator(),
            brushButton, separator(),
            textButton, textSizeButton, separator(),
            undoButton, eraserButton, eraserSizeButton, clearButton, separator(),
            screenshotButton, separator(),
            toggleButton, closeButton,
        ])
        stack.orientation = .horizontal
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = true
        stack.autoresizingMask = []
        addSubview(stack)

        // Frame-based sizing (matches the rest of the app): size to fit once,
        // no ongoing Auto Layout tug-of-war with the manual window layout.
        stack.layoutSubtreeIfNeeded()
        let fitted = stack.fittingSize
        stack.frame = NSRect(origin: .zero, size: fitted)
        frame.size = fitted
        glass.frame = bounds
        glass.applyCornerRadius(fitted.height / 2) // a true pill, like the system HUD bars this borrows from

        colorButton.target = self
        colorButton.action = #selector(toggleColorWheel)
    }

    private func separator() -> NSView {
        let line = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 24))
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.separatorColor.cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return line
    }

    private func buildPopups() {
        colorWheelPopup.isHidden = true
        colorWheelPopup.onPick = { [weak self] color in
            self?.colorButton.setDisplayedColor(color)
            self?.onColorChange?(color)
        }

        widthPopup.isHidden = true
        widthPopup.frame.size = NSSize(width: 180, height: 56)
        widthPopup.applyCornerRadius(12) // popover-style radius, not a full pill
        widthSlider.frame = NSRect(x: 14, y: 16, width: widthPopup.bounds.width - 28, height: 20)
        widthSlider.target = self
        widthSlider.action = #selector(widthSliderChanged)
        widthPopup.addSubview(widthSlider)

        textSizePopup.isHidden = true
        textSizePopup.frame.size = NSSize(width: 180, height: 56)
        textSizePopup.applyCornerRadius(12)
        textSizeSlider.frame = NSRect(x: 14, y: 16, width: textSizePopup.bounds.width - 28, height: 20)
        textSizeSlider.target = self
        textSizeSlider.action = #selector(textSizeSliderChanged)
        textSizePopup.addSubview(textSizeSlider)

        eraserSizePopup.isHidden = true
        eraserSizePopup.frame.size = NSSize(width: 180, height: 56)
        eraserSizePopup.applyCornerRadius(12)
        eraserSizeSlider.frame = NSRect(x: 14, y: 16, width: eraserSizePopup.bounds.width - 28, height: 20)
        eraserSizeSlider.target = self
        eraserSizeSlider.action = #selector(eraserSizeSliderChanged)
        eraserSizePopup.addSubview(eraserSizeSlider)
    }

    /// Popups must live in a view whose OWN bounds cover the area they're
    /// drawn in — AppKit's default `hitTest(_:)` bails out before checking
    /// subviews at all if the click point falls outside the receiver's own
    /// bounds. Our toolbar bar is small and the popups float above it, so as
    /// children of the toolbar they rendered fine but never received a click.
    /// `hostView` (the full-screen container) has no such limit.
    func installPopups(into hostView: NSView) {
        popupHost = hostView
        hostView.addSubview(colorWheelPopup)
        hostView.addSubview(widthPopup)
        hostView.addSubview(textSizePopup)
        hostView.addSubview(eraserSizePopup)
        positionPopups()
    }

    private func positionPopups() {
        guard let host = popupHost else { return }
        let colorCenter = convert(NSPoint(x: colorButton.frame.midX, y: 0), to: host)
        colorWheelPopup.frame.origin = CGPoint(x: colorCenter.x - colorWheelPopup.frame.width / 2, y: frame.maxY + 10)

        let widthCenter = convert(NSPoint(x: widthButton.frame.midX, y: 0), to: host)
        widthPopup.frame.origin = CGPoint(x: widthCenter.x - widthPopup.frame.width / 2, y: frame.maxY + 10)

        let textSizeCenter = convert(NSPoint(x: textSizeButton.frame.midX, y: 0), to: host)
        textSizePopup.frame.origin = CGPoint(x: textSizeCenter.x - textSizePopup.frame.width / 2, y: frame.maxY + 10)

        let eraserSizeCenter = convert(NSPoint(x: eraserSizeButton.frame.midX, y: 0), to: host)
        eraserSizePopup.frame.origin = CGPoint(x: eraserSizeCenter.x - eraserSizePopup.frame.width / 2, y: frame.maxY + 10)
    }

    // MARK: - Actions

    @objc private func toggleColorWheel() {
        widthPopup.isHidden = true
        textSizePopup.isHidden = true
        eraserSizePopup.isHidden = true
        positionPopups()
        if colorWheelPopup.isHidden {
            reveal(colorWheelPopup)
        } else {
            colorWheelPopup.isHidden = true
        }
    }

    @objc private func toggleWidthPopup() {
        colorWheelPopup.isHidden = true
        textSizePopup.isHidden = true
        eraserSizePopup.isHidden = true
        positionPopups()
        if widthPopup.isHidden {
            reveal(widthPopup)
        } else {
            widthPopup.isHidden = true
        }
    }

    @objc private func toggleTextSizePopup() {
        colorWheelPopup.isHidden = true
        widthPopup.isHidden = true
        eraserSizePopup.isHidden = true
        positionPopups()
        if textSizePopup.isHidden {
            reveal(textSizePopup)
        } else {
            textSizePopup.isHidden = true
        }
    }

    @objc private func toggleEraserSizePopup() {
        colorWheelPopup.isHidden = true
        widthPopup.isHidden = true
        textSizePopup.isHidden = true
        positionPopups()
        if eraserSizePopup.isHidden {
            reveal(eraserSizePopup)
        } else {
            eraserSizePopup.isHidden = true
        }
    }

    /// A small scale+fade reveal instead of an instant `isHidden = false` pop
    /// — the same idea a native `NSPopover` animates in with. Hiding stays
    /// instant — `closeAllPopups()` needs a popup gone with no lag before a
    /// screenshot.
    private func reveal(_ popup: NSView) {
        popup.isHidden = false
        popup.wantsLayer = true
        popup.layer?.transform = CATransform3DMakeScale(0.92, 0.92, 1)
        popup.alphaValue = 0
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.14)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        popup.layer?.transform = CATransform3DIdentity
        popup.animator().alphaValue = 1
        CATransaction.commit()
    }

    @objc private func toggleEraser() {
        onToggleEraser?()
    }

    @objc private func toggleBrush() {
        onToggleBrush?()
    }

    @objc private func toggleText() {
        onToggleText?()
    }

    @objc private func widthSliderChanged() {
        onWidthChange?(CGFloat(widthSlider.doubleValue))
    }

    @objc private func textSizeSliderChanged() {
        onTextSizeChange?(CGFloat(textSizeSlider.doubleValue))
    }

    @objc private func eraserSizeSliderChanged() {
        onEraserSizeChange?(CGFloat(eraserSizeSlider.doubleValue))
    }

    /// Called by the owner when tool state changes from the keyboard, so the
    /// toolbar's highlight stays truthful regardless of which input drove it.
    func reflect(color: NSColor, width: CGFloat, tool: DrawingTool, brush: Brush, textSize: CGFloat, eraserWidth: CGFloat) {
        colorButton.setDisplayedColor(color)
        widthButton.title = "● \(Int(width))"
        widthSlider.doubleValue = Double(width)
        eraserButton.isActive = tool == .eraser
        textButton.isActive = tool == .text
        brushButton.title = brush == .chalk ? "분필" : "펜"
        textSizeButton.title = "T \(Int(textSize))"
        textSizeSlider.doubleValue = Double(textSize)
        eraserSizeButton.title = "◯ \(Int(eraserWidth))"
        eraserSizeSlider.doubleValue = Double(eraserWidth)
    }

    /// Hides any open popup — used before a screenshot so it never gets
    /// captured, and lets the caller not worry about which popup was open.
    func closeAllPopups() {
        colorWheelPopup.isHidden = true
        widthPopup.isHidden = true
        textSizePopup.isHidden = true
        eraserSizePopup.isHidden = true
    }
}
