import AppKit

enum Permissions {
    private static weak var prompt: NSWindow?

    static func cancelPrompt() {
        precondition(Thread.isMainThread)
        if let prompt, NSApp.modalWindow === prompt { NSApp.abortModal() }
    }

    static var allowed: Bool {
        precondition(Thread.isMainThread)
        return CGPreflightScreenCaptureAccess()
    }

    static func requestIfNeeded(stillCurrent: () -> Bool = { true }) -> Bool {
        if allowed { return true }
        let alert = NSAlert()
        alert.messageText = "Allow screen capture?"
        alert.informativeText = "SightParcel freezes one display after you start a capture. Only the selection you choose is copied or saved. Nothing is uploaded."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        prompt = alert.window
        let response = alert.runModal()
        prompt = nil
        guard response == .alertFirstButtonReturn, stillCurrent() else { return false }
        return CGRequestScreenCaptureAccess() && allowed
    }
}
