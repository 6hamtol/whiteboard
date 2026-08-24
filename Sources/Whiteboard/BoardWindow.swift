import AppKit
import QuartzCore

enum BoardMode {
    case board
    case overlay
}

/// Fullscreen borderless window that sits above everything (including a
/// fullscreen Keynote/Zoom presentation) and hosts the drawing canvas.
final class BoardWindow: NSWindow, CanvasViewDelegate {
    private(set) var mode: BoardMode
    private let container = NSView()
    private let boardBackground = NSView()
    private let canvasView = CanvasView(frame: .zero)
    private let toolbarView = ToolbarView(frame: .zero)
    private let onClose: () -> Void

    init(screen: NSScreen, mode: BoardMode, onClose: @escaping () -> Void) {
        self.mode = mode
        self.onClose = onClose
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        configureWindow(screen: screen)
        configureViews()
        canvasView.canvasDelegate = self
        wireToolbar()
    }

    override var canBecomeKey: Bool { true }

    private func configureWindow(screen: NSScreen) {
        setFrame(screen.frame, display: false)
        isOpaque = false
        // Fully transparent (alpha 0) pixels make the window server treat this
        // area as a hole for hit-testing, so clicks pass through to whatever's
        // beneath — that's why overlay mode didn't draw. 1% black is invisible
        // but keeps the whole window clickable. Don't go lower: alpha is
        // quantized to 8 bits, so 0.001 (~0.26/255) rounds back down to 0 and
        // the bug returns; 0.01 (~2.6/255) survives as 3.
        backgroundColor = NSColor.black.withAlphaComponent(0.01)
        hasShadow = false
        // Needed for `CanvasView.mouseMoved` — AppKit doesn't deliver mouse-
        // move events to any view unless the window opts in.
        acceptsMouseMovedEvents = true
        // CGShieldingWindowLevel() sits above fullscreen presentations (Keynote,
        // Zoom screen share); +1 keeps us just above that shield.
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    private func configureViews() {
        container.wantsLayer = true
        container.frame = NSRect(origin: .zero, size: frame.size)
        container.autoresizingMask = [.width, .height]

        boardBackground.wantsLayer = true
        // Plain neutral dark ground — no world-specific tint or texture,
        // matching how a stock macOS dark-mode surface would look.
        boardBackground.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1).cgColor
        boardBackground.frame = container.bounds
        boardBackground.autoresizingMask = [.width, .height]

        canvasView.frame = container.bounds
        canvasView.autoresizingMask = [.width, .height]

        container.addSubview(boardBackground)
        container.addSubview(canvasView)
        // Added after canvasView so it hit-tests first — no manual "is this
        // click over my chrome" bookkeeping needed.
        container.addSubview(toolbarView)
        positionToolbar()
        // Must come after positionToolbar(): the popups compute their spot
        // from the toolbar's frame *origin*, not just its size.
        toolbarView.installPopups(into: container)

        contentView = container
        initialFirstResponder = canvasView
    }

    private func positionToolbar() {
        toolbarView.frame.origin = CGPoint(
            x: (container.bounds.width - toolbarView.frame.width) / 2,
            y: 24
        )
    }

    private func wireToolbar() {
        toolbarView.onColorChange = { [weak self] color in self?.canvasView.setColor(color) }
        toolbarView.onWidthChange = { [weak self] width in self?.canvasView.setWidth(width) }
        toolbarView.onUndo = { [weak self] in self?.canvasView.undoLast() }
        toolbarView.onToggleEraser = { [weak self] in self?.canvasView.toggleEraserTool() }
        toolbarView.onToggleBrush = { [weak self] in self?.canvasView.toggleBrush() }
        toolbarView.onToggleText = { [weak self] in self?.canvasView.toggleTextTool() }
        toolbarView.onTextSizeChange = { [weak self] size in self?.canvasView.setTextSize(size) }
        toolbarView.onEraserSizeChange = { [weak self] size in self?.canvasView.setEraserWidth(size) }
        toolbarView.onClear = { [weak self] in self?.canvasView.clearAll() }
        toolbarView.onScreenshot = { [weak self] in self?.canvasDidRequestScreenshot() }
        toolbarView.onToggleMode = { [weak self] in self?.canvasDidRequestModeToggle() }
        toolbarView.onClose = { [weak self] in self?.canvasDidRequestDismiss() }
        reflectToolState()

        canvasView.onToolChanged = { [weak self] in self?.reflectToolState() }
    }

    private func reflectToolState() {
        toolbarView.reflect(
            color: canvasView.strokeColor,
            width: canvasView.strokeWidth,
            tool: canvasView.currentTool,
            brush: canvasView.currentBrush,
            textSize: canvasView.textSize,
            eraserWidth: canvasView.eraserWidth
        )
    }

    /// ⌘S is otherwise dead while the text field owns first responder:
    /// `CanvasView.keyDown` (where ⌘S used to be handled) never fires for a
    /// first responder other than `canvasView` itself, and the app's main
    /// menu (see `main.swift`) only carries standard editing items, not a
    /// screenshot one. `performKeyEquivalent` runs at the window level
    /// regardless of who's first responder, so it's the one place that
    /// reaches ⌘S in every text-tool state.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "s" {
            canvasDidRequestScreenshot()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    static func screenUnderMouse() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
    }

    // MARK: - Presentation

    func presentAnimated() {
        boardBackground.isHidden = (mode == .overlay)
        container.layer?.borderWidth = 0
        container.alphaValue = mode == .overlay ? 0 : 1

        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        makeFirstResponder(canvasView)

        switch mode {
        case .board:
            animateCurtain(down: true, duration: 0.35, completion: nil)
        case .overlay:
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                container.animator().alphaValue = 1
            }
            showOverlayBorder()
        }
    }

    func switchMode(to newMode: BoardMode) {
        guard newMode != mode else { return }
        let previous = mode
        mode = newMode

        if newMode == .overlay {
            container.layer?.borderWidth = 0
            if previous == .board {
                animateCurtain(down: false, duration: 0.25) { [weak self] in
                    self?.boardBackground.isHidden = true
                    self?.showOverlayBorder()
                }
            } else {
                showOverlayBorder()
            }
        } else {
            hideOverlayBorder()
            animateCurtain(down: true, duration: 0.3, completion: nil)
        }
    }

    func dismissAnimated() {
        let finish = { [weak self] in
            guard let self else { return }
            self.orderOut(nil)
            self.onClose()
        }
        if mode == .board {
            animateCurtain(down: false, duration: 0.25, completion: finish)
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                container.animator().alphaValue = 0
            }, completionHandler: finish)
        }
    }

    private func showOverlayBorder() {
        container.layer?.borderColor = NSColor.controlAccentColor.cgColor
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        container.layer?.borderWidth = 6
        CATransaction.commit()
    }

    private func hideOverlayBorder() {
        container.layer?.borderWidth = 0
    }

    /// Slides `boardBackground` between fully-above-the-screen and its resting
    /// position via a layer transform, so 4K-sized frames don't need to be
    /// re-laid-out every frame the way animating the window frame would.
    private func animateCurtain(down: Bool, duration: TimeInterval, completion: (() -> Void)?) {
        boardBackground.isHidden = false
        let height = boardBackground.bounds.height
        let fromY: CGFloat = down ? height : 0
        let toY: CGFloat = down ? 0 : height
        boardBackground.layer?.transform = CATransform3DMakeTranslation(0, fromY, 0)

        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: down ? .easeOut : .easeIn))
        CATransaction.setCompletionBlock(completion)
        boardBackground.layer?.transform = CATransform3DMakeTranslation(0, toY, 0)
        CATransaction.commit()
    }

    // MARK: - CanvasViewDelegate

    func canvasDidRequestDismiss() {
        dismissAnimated()
    }

    func canvasDidRequestModeToggle() {
        // Reached both from Tab (only while canvasView is first responder,
        // i.e. never mid-edit) and from the toolbar's mode button (which can
        // land here from any text-tool state) — commit/lock so a pending
        // label isn't silently lost across the mode switch.
        canvasView.finishTextInteraction()
        switchMode(to: mode == .board ? .overlay : .board)
    }

    func canvasDidRequestScreenshot() {
        // Commit any in-progress typing and lock any pending label so the
        // capture reflects real, permanent ink — not a live caret or a
        // dashed "still movable" outline that wouldn't mean anything in a
        // saved PNG.
        canvasView.finishTextInteraction()
        canvasView.hideChromeForCapture()
        toolbarView.closeAllPopups()
        toolbarView.isHidden = true
        // One beat so the chrome is actually off-screen before we grab pixels.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            Screenshot.captureFullScreen { result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.toolbarView.isHidden = false
                    switch result {
                    case .success(let path):
                        self.canvasView.showToast("저장됨: \(path.lastPathComponent)")
                    case .failure:
                        self.canvasView.showToast("저장 실패 — 화면 기록 권한을 확인하세요")
                    }
                }
            }
        }
    }
}
