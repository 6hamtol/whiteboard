import ServiceManagement

/// Thin wrapper around SMAppService for the menu's "로그인 시 시작" toggle.
enum LoginItem {
    static var isEnabled: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                NSLog("Whiteboard: login item toggle failed: \(error)")
            }
        }
    }
}
