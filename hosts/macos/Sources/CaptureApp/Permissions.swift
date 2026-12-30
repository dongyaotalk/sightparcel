import AppKit

enum Permissions {
    static var allowed: Bool {
        precondition(Thread.isMainThread)
        return CGPreflightScreenCaptureAccess()
    }

    static func requestIfNeeded() -> Bool {
        if allowed { return true }
        let alert = NSAlert()
        alert.messageText = "Allow screen capture?"
        alert.informativeText = "SightParcel freezes one display after you start a capture. Only the selection you choose is copied or saved. Nothing is uploaded."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        return CGRequestScreenCaptureAccess() && allowed
    }
}
