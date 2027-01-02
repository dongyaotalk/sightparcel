import AppKit

enum Permissions {
    private(set) static var requestAttempts = 0
    private static weak var prompt: NSWindow?

    static func cancelPrompt() {
        precondition(Thread.isMainThread)
        if let prompt, NSApp.modalWindow === prompt { NSApp.abortModal() }
    }

    static var allowed: Bool {
        precondition(Thread.isMainThread)
        return CGPreflightScreenCaptureAccess()
    }

    // Explicit user action only: opens the system pane; never requests access.
    static func openPrivacySettings() {
        precondition(Thread.isMainThread)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func requestIfNeeded(stillCurrent: () -> Bool = { true }) -> Bool {
        requestAttempts += 1
        if allowed { return true }
        let alert = NSAlert()
        alert.messageText = L10n.permissionTitle
        alert.informativeText = L10n.permissionMessage
        alert.addButton(withTitle: L10n.permissionContinue)
        alert.addButton(withTitle: L10n.permissionCancel)
        prompt = alert.window
        let response = alert.runModal()
        prompt = nil
        guard response == .alertFirstButtonReturn, stillCurrent() else { return false }
        return CGRequestScreenCaptureAccess() && allowed
    }
}
