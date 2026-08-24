import AppKit
import Carbon.HIToolbox

// Global hotkeys — Carbon RegisterEventHotKey needs no Accessibility permission,
// unlike NSEvent.addGlobalMonitorForEvents. ⌥⌘W collides with Finder's "Close All",
// so both bindings carry ⌃ too. Change here if you want different keys.
private let hotKeyBoardMode = (keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(controlKey | optionKey | cmdKey))
private let hotKeyOverlayMode = (keyCode: UInt32(kVK_ANSI_E), modifiers: UInt32(controlKey | optionKey | cmdKey))

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var boardWindow: BoardWindow?
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var hotKeyHandler: EventHandlerRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // no Dock icon
        buildMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "pencil.tip.crop.circle", accessibilityDescription: "Whiteboard")
            image?.isTemplate = true
            button.image = image
            if image == nil {
                button.title = "✏️" // fallback if the SF Symbol ever fails to resolve
            }
        }
        statusItem.menu = buildMenu()

        registerHotKeys()
    }

    /// A minimal, never-shown Edit menu. This app has no visible menu bar
    /// (`.accessory` activation policy), but without *some* `NSApp.mainMenu`
    /// present, ⌘C/⌘V/⌘A/⌘Z key equivalents have no path to the text tool's
    /// field editor at all — they're normally dispatched by an Edit menu's
    /// key equivalents, not by the field editor itself. Cut/copy/paste while
    /// typing a label is ordinary text-field behavior users expect for free.
    private func buildMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        appMenuItem.submenu = NSMenu()

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withKeyEquivalent(title: "칠판 열기", key: "w", modifiers: [.control, .option, .command], action: #selector(openBoardMode)))
        menu.addItem(withKeyEquivalent(title: "화면 위에 그리기", key: "e", modifiers: [.control, .option, .command], action: #selector(openOverlayMode)))
        menu.addItem(.separator())
        let loginItem = NSMenuItem(title: "로그인 시 시작", action: #selector(toggleLoginItem(_:)), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    private func withKeyEquivalent(title: String, key: String, modifiers: NSEvent.ModifierFlags, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    @objc private func openBoardMode() {
        showBoard(mode: .board)
    }

    @objc private func openOverlayMode() {
        showBoard(mode: .overlay)
    }

    @objc private func toggleLoginItem(_ sender: NSMenuItem) {
        LoginItem.isEnabled.toggle()
        sender.state = LoginItem.isEnabled ? .on : .off
    }

    private func showBoard(mode: BoardMode) {
        if let window = boardWindow, window.isVisible {
            window.switchMode(to: mode)
            return
        }
        let screen = BoardWindow.screenUnderMouse() ?? NSScreen.main
        guard let screen else { return }
        let window = BoardWindow(screen: screen, mode: mode) { [weak self] in
            self?.boardWindow = nil
        }
        boardWindow = window
        window.presentAnimated()
    }

    // MARK: - Carbon hotkey plumbing

    private func registerHotKeys() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return noErr }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            delegate.handleHotKey(id: hotKeyID.id)
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)

        hotKeyRefs.append(register(hotKeyBoardMode, id: 1))
        hotKeyRefs.append(register(hotKeyOverlayMode, id: 2))
    }

    private func register(_ spec: (keyCode: UInt32, modifiers: UInt32), id: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x57484254 /* "WHBT" */), id: id)
        RegisterEventHotKey(spec.keyCode, spec.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        return ref
    }

    private func handleHotKey(id: UInt32) {
        switch id {
        case 1: showBoard(mode: .board)
        case 2: showBoard(mode: .overlay)
        default: break
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
