import AppKit

// Checks pasteboard format metadata only without reading clipboard payload bytes.
protocol PasteboardMetadataChecking {
    func hasPinImageType() -> Bool
}

extension NSPasteboard: PasteboardMetadataChecking {
    func hasPinImageType() -> Bool {
        availableType(from: [.png, .tiff]) != nil
    }
}

enum StatusCapturePhase: Equatable {
    case idle
    case capturing(String)
    case committing
    case editing(unsaved: Bool)
}

struct PinMenuCounts: Equatable {
    let open: Int
    let hidden: Int
    var visible: Int { max(0, open - hidden) }
}

// Native AppKit status bar menu controller (v1.7 §3.2 & §12.3 UX02).
// Keeps Start Capture first when idle, removes permanent Ready/debug rows,
// validates clipboard metadata without reading content, and groups Pin management.
final class StatusMenuController: NSObject, NSMenuDelegate {
    enum ItemID {
        static let startCapture = "capture.start"
        static let phaseStatus = "status.phase"
        static let cancelCapture = "capture.cancel"
        static let returnEditor = "editor.return"
        static let issueHint = "status.issue"
        static let openEditable = "file.openEditable"
        static let pinClipboard = "pin.clipboard"
        static let managePins = "pin.manage"
        static let showAllPins = "pin.showAll"
        static let hideAllPins = "pin.hideAll"
        static let closeAllPins = "pin.closeAll"
        static let doubleClickPin = "pin.doubleClick"
        static let about = "app.about"
        static let quit = "app.quit"
    }

    let menu = NSMenu()
    private let managePinsMenu = NSMenu()
    private let doubleClickMenu = NSMenu()
    private let pasteboardChecker: PasteboardMetadataChecking

    private let startCaptureItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let phaseStatusItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let cancelCaptureItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let returnEditorItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let issueHintItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let contextSeparator = NSMenuItem.separator()
    private let openEditableItem = NSMenuItem(title: "", action: nil, keyEquivalent: "o")
    private let pinSectionSeparator = NSMenuItem.separator()
    private let pinClipboardItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let managePinsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let showAllPinsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let hideAllPinsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let closeAllPinsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let doubleClickItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var doubleClickEntries: [PinDoubleClickAction: NSMenuItem] = [:]
    private let aboutItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let quitItem = NSMenuItem(title: "", action: nil, keyEquivalent: "q")

    private(set) var phase: StatusCapturePhase = .idle
    private(set) var pinCounts = PinMenuCounts(open: 0, hidden: 0)
    private(set) var doubleClickAction: PinDoubleClickAction = .close
    private(set) var hotkeyActive = true
    private(set) var permissionIssue = false
    private(set) var transientIssue: String?
    private(set) var clipboardHasPinImage = false

    var onStartCapture: (() -> Void)?
    var onCancelCapture: (() -> Void)?
    var onReturnToEditor: (() -> Void)?
    var onOpenEditableCopy: (() -> Void)?
    var onPinClipboard: (() -> Void)?
    var onShowAllPins: (() -> Void)?
    var onHideAllPins: (() -> Void)?
    var onCloseAllPins: (() -> Void)?
    var onSelectDoubleClick: ((PinDoubleClickAction) -> Void)?
    var onAbout: (() -> Void)?
    var onQuit: (() -> Void)?
    var onWillOpenRefresh: (() -> Void)?

    // Exposed for deterministic tests (never mutates pasteboard).
    var visibleTopLevelItems: [NSMenuItem] {
        menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }
    }

    func item(id: String) -> NSMenuItem? {
        for top in menu.items {
            if top.identifier?.rawValue == id { return top }
            if let sub = top.submenu {
                for child in sub.items where child.identifier?.rawValue == id {
                    return child
                }
            }
        }
        return nil
    }

    init(pasteboardChecker: PasteboardMetadataChecking = NSPasteboard.general) {
        self.pasteboardChecker = pasteboardChecker
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        managePinsMenu.autoenablesItems = false
        doubleClickMenu.autoenablesItems = false
        configureItems()
        refresh()
    }

    private func configureItems() {
        startCaptureItem.identifier = NSUserInterfaceItemIdentifier(ItemID.startCapture)
        startCaptureItem.target = self
        startCaptureItem.action = #selector(startCaptureClicked)

        phaseStatusItem.identifier = NSUserInterfaceItemIdentifier(ItemID.phaseStatus)
        phaseStatusItem.isEnabled = false

        cancelCaptureItem.identifier = NSUserInterfaceItemIdentifier(ItemID.cancelCapture)
        cancelCaptureItem.target = self
        cancelCaptureItem.action = #selector(cancelCaptureClicked)

        returnEditorItem.identifier = NSUserInterfaceItemIdentifier(ItemID.returnEditor)
        returnEditorItem.target = self
        returnEditorItem.action = #selector(returnEditorClicked)

        issueHintItem.identifier = NSUserInterfaceItemIdentifier(ItemID.issueHint)
        issueHintItem.isEnabled = false

        openEditableItem.identifier = NSUserInterfaceItemIdentifier(ItemID.openEditable)
        openEditableItem.keyEquivalentModifierMask = [.command]
        openEditableItem.target = self
        openEditableItem.action = #selector(openEditableClicked)

        pinClipboardItem.identifier = NSUserInterfaceItemIdentifier(ItemID.pinClipboard)
        pinClipboardItem.target = self
        pinClipboardItem.action = #selector(pinClipboardClicked)

        managePinsItem.identifier = NSUserInterfaceItemIdentifier(ItemID.managePins)
        showAllPinsItem.identifier = NSUserInterfaceItemIdentifier(ItemID.showAllPins)
        showAllPinsItem.target = self
        showAllPinsItem.action = #selector(showAllPinsClicked)

        hideAllPinsItem.identifier = NSUserInterfaceItemIdentifier(ItemID.hideAllPins)
        hideAllPinsItem.target = self
        hideAllPinsItem.action = #selector(hideAllPinsClicked)

        closeAllPinsItem.identifier = NSUserInterfaceItemIdentifier(ItemID.closeAllPins)
        closeAllPinsItem.target = self
        closeAllPinsItem.action = #selector(closeAllPinsClicked)

        managePinsMenu.addItem(showAllPinsItem)
        managePinsMenu.addItem(hideAllPinsItem)
        managePinsMenu.addItem(.separator())
        managePinsMenu.addItem(closeAllPinsItem)
        managePinsItem.submenu = managePinsMenu

        doubleClickItem.identifier = NSUserInterfaceItemIdentifier(ItemID.doubleClickPin)
        for action in [PinDoubleClickAction.close, .reEdit, .resetZoom] {
            let entry = NSMenuItem(title: "", action: #selector(selectDoubleClickClicked(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = action.rawValue
            doubleClickMenu.addItem(entry)
            doubleClickEntries[action] = entry
        }
        doubleClickItem.submenu = doubleClickMenu

        aboutItem.identifier = NSUserInterfaceItemIdentifier(ItemID.about)
        aboutItem.target = self
        aboutItem.action = #selector(aboutClicked)

        quitItem.identifier = NSUserInterfaceItemIdentifier(ItemID.quit)
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        quitItem.action = #selector(quitClicked)

        // Assemble grouped top-level menu:
        // [Start Capture] -> [Contextual Status/Cancel/Return/Issue] -> [Open] -> [Pin] -> [About] -> [Quit]
        menu.addItem(startCaptureItem)
        menu.addItem(phaseStatusItem)
        menu.addItem(cancelCaptureItem)
        menu.addItem(returnEditorItem)
        menu.addItem(issueHintItem)
        menu.addItem(contextSeparator)
        menu.addItem(openEditableItem)
        menu.addItem(pinSectionSeparator)
        menu.addItem(pinClipboardItem)
        menu.addItem(managePinsItem)
        menu.addItem(doubleClickItem)
        menu.addItem(.separator())
        menu.addItem(aboutItem)
        menu.addItem(.separator())
        menu.addItem(quitItem)
    }

    func setPhase(_ next: StatusCapturePhase) {
        phase = next
        refresh()
    }

    func setPinCounts(_ counts: PinMenuCounts) {
        pinCounts = counts
        refresh()
    }

    func setDoubleClickAction(_ action: PinDoubleClickAction) {
        doubleClickAction = action
        refresh()
    }

    func setHotkeyActive(_ active: Bool) {
        hotkeyActive = active
        refresh()
    }

    func setPermissionIssue(_ missing: Bool) {
        permissionIssue = missing
        refresh()
    }

    func setTransientIssue(_ message: String?) {
        transientIssue = message
        refresh()
    }

    func clearIssues() {
        permissionIssue = false
        transientIssue = nil
        refresh()
    }

    func refreshClipboardAvailability() {
        clipboardHasPinImage = pasteboardChecker.hasPinImageType()
        updateClipboardItem()
    }

    func menuWillOpen(_ menu: NSMenu) {
        onWillOpenRefresh?()
        refreshClipboardAvailability()
        refresh()
    }

    func refresh() {
        // 1. Primary capture item — always first when idle; native shortcut column only when hotkey active.
        startCaptureItem.title = L10n.menuStartCapture
        if hotkeyActive {
            startCaptureItem.keyEquivalent = "s"
            startCaptureItem.keyEquivalentModifierMask = [.control, .option]
        } else {
            startCaptureItem.keyEquivalent = ""
            startCaptureItem.keyEquivalentModifierMask = []
        }

        switch phase {
        case .idle:
            startCaptureItem.isEnabled = true
            startCaptureItem.toolTip = L10n.tooltip(L10n.menuStartCapture, shortcut: hotkeyActive ? "⌃⌥S" : nil)
            phaseStatusItem.isHidden = true
            cancelCaptureItem.isHidden = true
            returnEditorItem.isHidden = true
        case .capturing(let detail):
            startCaptureItem.isEnabled = false
            startCaptureItem.toolTip = L10n.tooltip(L10n.menuStartCapture, reason: L10n.reasonBusyCapture)
            phaseStatusItem.title = detail
            phaseStatusItem.isHidden = false
            cancelCaptureItem.title = L10n.menuCancelCapture
            cancelCaptureItem.isEnabled = true
            cancelCaptureItem.isHidden = false
            cancelCaptureItem.toolTip = L10n.tooltip(L10n.menuCancelCapture, shortcut: "Esc")
            returnEditorItem.isHidden = true
        case .committing:
            startCaptureItem.isEnabled = false
            startCaptureItem.toolTip = L10n.tooltip(L10n.menuStartCapture, reason: L10n.reasonCommitting)
            phaseStatusItem.title = L10n.statusFinishing
            phaseStatusItem.isHidden = false
            cancelCaptureItem.isEnabled = false
            cancelCaptureItem.isHidden = true
            returnEditorItem.isHidden = true
        case .editing(let unsaved):
            startCaptureItem.isEnabled = false
            startCaptureItem.toolTip = L10n.tooltip(L10n.menuStartCapture, reason: L10n.reasonEditorOpen)
            phaseStatusItem.title = unsaved ? L10n.statusEditingUnsaved : L10n.statusEditing
            phaseStatusItem.isHidden = false
            cancelCaptureItem.isHidden = true
            returnEditorItem.title = L10n.menuReturnToEditor
            returnEditorItem.isEnabled = true
            returnEditorItem.isHidden = false
        }

        // 2. Actionable conflict / permission / error hint (hidden when healthy & idle).
        let activeIssue: String?
        if permissionIssue {
            activeIssue = L10n.issuePermissionMissing
        } else if !hotkeyActive {
            activeIssue = L10n.issueHotkeyUnavailable
        } else {
            activeIssue = transientIssue
        }
        if let activeIssue {
            issueHintItem.title = activeIssue
            issueHintItem.isHidden = false
        } else {
            issueHintItem.title = ""
            issueHintItem.isHidden = true
        }
        contextSeparator.isHidden = false

        // 3. Open Editable Copy (⌘O)
        openEditableItem.title = L10n.menuOpenEditableCopy
        if case .idle = phase {
            openEditableItem.isEnabled = true
            openEditableItem.toolTip = L10n.tooltip(L10n.menuOpenEditableCopy, shortcut: "⌘O")
        } else if case .editing = phase {
            openEditableItem.isEnabled = true
            openEditableItem.toolTip = L10n.menuReturnToEditor
        } else {
            openEditableItem.isEnabled = false
            openEditableItem.toolTip = L10n.tooltip(L10n.menuOpenEditableCopy, reason: L10n.reasonBusyCapture)
        }

        // 4. Pin group (metadata-only clipboard check + Manage Pins submenu + Double-Click Pin until UX05)
        updateClipboardItem()

        managePinsItem.title = L10n.menuManagePins
        managePinsItem.isEnabled = pinCounts.open > 0
        managePinsItem.toolTip = pinCounts.open > 0 ? nil : L10n.reasonNoOpenPins

        showAllPinsItem.title = L10n.menuShowAllPins
        showAllPinsItem.isEnabled = pinCounts.hidden > 0
        showAllPinsItem.toolTip = pinCounts.hidden > 0 ? nil : L10n.reasonNoHiddenPins

        hideAllPinsItem.title = L10n.menuHideAllPins
        hideAllPinsItem.isEnabled = pinCounts.visible > 0
        hideAllPinsItem.toolTip = pinCounts.visible > 0 ? nil : L10n.reasonNoVisiblePins

        closeAllPinsItem.title = L10n.menuCloseAllPins
        closeAllPinsItem.isEnabled = pinCounts.open > 0
        closeAllPinsItem.toolTip = pinCounts.open > 0 ? nil : L10n.reasonNoOpenPins

        doubleClickItem.title = L10n.menuDoubleClickPin
        doubleClickItem.isEnabled = true
        doubleClickEntries[.close]?.title = L10n.menuDoubleClickClose
        doubleClickEntries[.reEdit]?.title = L10n.menuDoubleClickReedit
        doubleClickEntries[.resetZoom]?.title = L10n.menuDoubleClickReset
        for (action, entry) in doubleClickEntries {
            entry.state = (action == doubleClickAction) ? .on : .off
        }

        // 5. About & Quit
        aboutItem.title = L10n.menuAbout
        aboutItem.isEnabled = true
        quitItem.title = L10n.menuQuit
        quitItem.isEnabled = true
    }

    private func updateClipboardItem() {
        pinClipboardItem.title = L10n.menuPinFromClipboard
        pinClipboardItem.isEnabled = clipboardHasPinImage
        pinClipboardItem.toolTip = clipboardHasPinImage
            ? L10n.menuPinFromClipboard
            : L10n.tooltip(L10n.menuPinFromClipboard, reason: L10n.reasonNoClipboardImage)
    }

    // Dispatch asynchronously so the status menu finishes closing before ScreenCaptureKit takes a frame.
    @objc private func startCaptureClicked() {
        DispatchQueue.main.async { [weak self] in
            self?.onStartCapture?()
        }
    }

    @objc private func cancelCaptureClicked() { onCancelCapture?() }
    @objc private func returnEditorClicked() { onReturnToEditor?() }
    @objc private func openEditableClicked() { onOpenEditableCopy?() }
    @objc private func pinClipboardClicked() { onPinClipboard?() }
    @objc private func showAllPinsClicked() { onShowAllPins?() }
    @objc private func hideAllPinsClicked() { onHideAllPins?() }
    @objc private func closeAllPinsClicked() { onCloseAllPins?() }

    @objc private func selectDoubleClickClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let action = PinDoubleClickAction(rawValue: raw) else { return }
        doubleClickAction = action
        refresh()
        onSelectDoubleClick?(action)
    }

    @objc private func aboutClicked() { onAbout?() }
    @objc private func quitClicked() {
        if let onQuit { onQuit() } else { NSApp.terminate(nil) }
    }
}
