import AppKit
import Carbon.HIToolbox

// Checks pasteboard format metadata only without reading clipboard payload bytes.
protocol PasteboardMetadataChecking {
    func hasPinImageType() -> Bool
    func hasPinTextType() -> Bool
}

extension NSPasteboard: PasteboardMetadataChecking {
    func hasPinImageType() -> Bool {
        availableType(from: [.png, .tiff]) != nil
    }
    func hasPinTextType() -> Bool {
        availableType(from: [.string]) != nil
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
        static let toggleAllPins = "pin.toggleAll"
        static let closeAllPins = "pin.closeAll"
        static let preferences = "app.preferences"
        static let about = "app.about"
        static let quit = "app.quit"
    }

    let menu = NSMenu()
    private let managePinsMenu = NSMenu()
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
    private let toggleAllPinsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let closeAllPinsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let preferencesItem = NSMenuItem(title: "", action: nil, keyEquivalent: ",")
    private let aboutItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let quitItem = NSMenuItem(title: "", action: nil, keyEquivalent: "q")

    private(set) var phase: StatusCapturePhase = .idle
    private(set) var pinCounts = PinMenuCounts(open: 0, hidden: 0)
    private(set) var doubleClickAction: PinDoubleClickAction = .close
    private(set) var hotkeyActive = true
    private(set) var hotkeyConflict = false
    private(set) var captureHotkey: HotkeySpec? = .defaultCapture
    private(set) var pinClipboardHotkey: HotkeySpec? = .defaultPinClipboard
    private(set) var toggleAllPinsHotkey: HotkeySpec? = .defaultToggleAllPins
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
    var onToggleAllPins: (() -> Void)?
    var onSelectDoubleClick: ((PinDoubleClickAction) -> Void)?
    var onOpenPreferences: (() -> Void)?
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

        toggleAllPinsItem.identifier = NSUserInterfaceItemIdentifier(ItemID.toggleAllPins)
        toggleAllPinsItem.target = self
        toggleAllPinsItem.action = #selector(toggleAllPinsClicked)

        closeAllPinsItem.identifier = NSUserInterfaceItemIdentifier(ItemID.closeAllPins)
        closeAllPinsItem.target = self
        closeAllPinsItem.action = #selector(closeAllPinsClicked)

        managePinsMenu.addItem(showAllPinsItem)
        managePinsMenu.addItem(hideAllPinsItem)
        managePinsMenu.addItem(toggleAllPinsItem)
        managePinsMenu.addItem(.separator())
        managePinsMenu.addItem(closeAllPinsItem)
        managePinsItem.submenu = managePinsMenu

        preferencesItem.identifier = NSUserInterfaceItemIdentifier(ItemID.preferences)
        preferencesItem.keyEquivalentModifierMask = [.command]
        preferencesItem.target = self
        preferencesItem.action = #selector(preferencesClicked)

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
        menu.addItem(.separator())
        menu.addItem(preferencesItem)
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
        hotkeyConflict = !active
        captureHotkey = active ? .defaultCapture : nil
        refresh()
    }

    func setHotkeySpecs(capture: HotkeySpec?, pinClipboard: HotkeySpec?, toggleAllPins: HotkeySpec?,
                        conflict: Bool = false) {
        captureHotkey = capture
        pinClipboardHotkey = pinClipboard
        toggleAllPinsHotkey = toggleAllPins
        hotkeyActive = capture != nil
        hotkeyConflict = conflict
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
        clipboardHasPinImage = pasteboardChecker.hasPinImageType() || pasteboardChecker.hasPinTextType()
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
        applyShortcut(captureHotkey, to: startCaptureItem)

        switch phase {
        case .idle:
            startCaptureItem.isEnabled = true
            startCaptureItem.toolTip = L10n.tooltip(L10n.menuStartCapture, shortcut: captureHotkey?.display)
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
        } else if hotkeyConflict {
            activeIssue = L10n.issueHotkeyUnavailable(shortcut: captureHotkey?.display ?? HotkeySpec.defaultCapture.display)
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

        toggleAllPinsItem.title = L10n.menuToggleAllPins
        toggleAllPinsItem.isEnabled = pinCounts.open > 0
        toggleAllPinsItem.toolTip = pinCounts.open > 0 ? nil : L10n.reasonNoOpenPins

        closeAllPinsItem.title = L10n.menuCloseAllPins
        closeAllPinsItem.isEnabled = pinCounts.open > 0
        closeAllPinsItem.toolTip = pinCounts.open > 0 ? nil : L10n.reasonNoOpenPins

        // 5. Preferences, About & Quit
        preferencesItem.title = L10n.menuPreferences
        preferencesItem.isEnabled = true
        aboutItem.title = L10n.menuAbout
        aboutItem.isEnabled = true
        quitItem.title = L10n.menuQuit
        quitItem.isEnabled = true
    }

    private func applyShortcut(_ spec: HotkeySpec?, to item: NSMenuItem) {
        if let spec, let menu = spec.menuKeyEquivalent {
            item.keyEquivalent = menu.key
            item.keyEquivalentModifierMask = menu.modifiers
        } else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
        }
    }

    private func updateClipboardItem() {
        pinClipboardItem.title = L10n.menuPinFromClipboard
        pinClipboardItem.isEnabled = clipboardHasPinImage
        pinClipboardItem.toolTip = clipboardHasPinImage
            ? L10n.tooltip(L10n.menuPinFromClipboard, shortcut: pinClipboardHotkey?.display)
            : L10n.tooltip(L10n.menuPinFromClipboard, reason: L10n.reasonNoClipboardContent)
        applyShortcut(pinClipboardHotkey, to: pinClipboardItem)
        applyShortcut(toggleAllPinsHotkey, to: toggleAllPinsItem)
        if let spec = toggleAllPinsHotkey {
            toggleAllPinsItem.toolTip = L10n.tooltip(L10n.menuToggleAllPins, shortcut: spec.display,
                reason: pinCounts.open > 0 ? nil : L10n.reasonNoOpenPins)
        }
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
    @objc private func toggleAllPinsClicked() { onToggleAllPins?() }
    @objc private func closeAllPinsClicked() { onCloseAllPins?() }
    @objc private func preferencesClicked() { onOpenPreferences?() }

    @objc private func aboutClicked() { onAbout?() }
    @objc private func quitClicked() {
        if let onQuit { onQuit() } else { NSApp.terminate(nil) }
    }
}

// MARK: - UX05 preferences, shortcuts and window-candidate support

enum HotkeyAction: String, CaseIterable, Codable {
    case capture
    case pinClipboard
    case toggleAllPins

    var defaultSpec: HotkeySpec {
        switch self {
        case .capture: return .defaultCapture
        case .pinClipboard: return .defaultPinClipboard
        case .toggleAllPins: return .defaultToggleAllPins
        }
    }
}

struct HotkeySpec: Equatable, Codable {
    let keyCode: UInt32
    let modifiers: UInt32

    static let allowedModifiers = UInt32(cmdKey | shiftKey | optionKey | controlKey)

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.allowedModifiers
    }

    static let defaultCapture = HotkeySpec(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey))
    static let defaultPinClipboard = HotkeySpec(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(controlKey | optionKey))
    static let defaultToggleAllPins = HotkeySpec(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(controlKey | optionKey))

    // One Carbon registration per physical chord, independent of the action it currently invokes.
    var registrationID: UInt32 { (keyCode << 16) | modifiers }
    var isUsable: Bool {
        // A bare or Shift-only typing key would steal text/IME input globally.
        let hasCommandModifier = modifiers & UInt32(cmdKey | optionKey | controlKey) != 0
        return hasCommandModifier || HotkeySpec.isFunctionKey(keyCode)
    }

    private static func isFunctionKey(_ code: UInt32) -> Bool {
        [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
         kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
            .contains { UInt32($0) == code }
    }

    private static let names: [UInt32: (display: String, menu: String?)] = {
        var t: [UInt32: (String, String?)] = [:]
        let letters: [(Int, String)] = [
            (kVK_ANSI_A, "a"), (kVK_ANSI_B, "b"), (kVK_ANSI_C, "c"), (kVK_ANSI_D, "d"),
            (kVK_ANSI_E, "e"), (kVK_ANSI_F, "f"), (kVK_ANSI_G, "g"), (kVK_ANSI_H, "h"),
            (kVK_ANSI_I, "i"), (kVK_ANSI_J, "j"), (kVK_ANSI_K, "k"), (kVK_ANSI_L, "l"),
            (kVK_ANSI_M, "m"), (kVK_ANSI_N, "n"), (kVK_ANSI_O, "o"), (kVK_ANSI_P, "p"),
            (kVK_ANSI_Q, "q"), (kVK_ANSI_R, "r"), (kVK_ANSI_S, "s"), (kVK_ANSI_T, "t"),
            (kVK_ANSI_U, "u"), (kVK_ANSI_V, "v"), (kVK_ANSI_W, "w"), (kVK_ANSI_X, "x"),
            (kVK_ANSI_Y, "y"), (kVK_ANSI_Z, "z")
        ]
        for (code, name) in letters {
            t[UInt32(code)] = (name.uppercased(), name)
        }
        let digits: [(Int, String)] = [
            (kVK_ANSI_0, "0"), (kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"),
            (kVK_ANSI_4, "4"), (kVK_ANSI_5, "5"), (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"),
            (kVK_ANSI_8, "8"), (kVK_ANSI_9, "9")
        ]
        for (code, name) in digits {
            t[UInt32(code)] = (name, name)
        }
        let punctuation: [(Int, String, String)] = [
            (kVK_ANSI_Minus, "-", "-"), (kVK_ANSI_Equal, "=", "="),
            (kVK_ANSI_LeftBracket, "[", "["), (kVK_ANSI_RightBracket, "]", "]"),
            (kVK_ANSI_Backslash, "\\", "\\"), (kVK_ANSI_Semicolon, ";", ";"),
            (kVK_ANSI_Quote, "'", "'"), (kVK_ANSI_Comma, ",", ","),
            (kVK_ANSI_Period, ".", "."), (kVK_ANSI_Slash, "/", "/"),
            (kVK_ANSI_Grave, "`", "`")
        ]
        for (code, display, menu) in punctuation {
            t[UInt32(code)] = (display, menu)
        }
        t[UInt32(kVK_Space)] = ("Space", " ")
        t[UInt32(kVK_Return)] = ("Return", "\r")
        t[UInt32(kVK_Tab)] = ("Tab", "\t")
        t[UInt32(kVK_Escape)] = ("Esc", nil)
        t[UInt32(kVK_Delete)] = ("⌫", nil)
        t[UInt32(kVK_ForwardDelete)] = ("⌦", nil)
        t[UInt32(kVK_LeftArrow)] = ("←", nil)
        t[UInt32(kVK_RightArrow)] = ("→", nil)
        t[UInt32(kVK_UpArrow)] = ("↑", nil)
        t[UInt32(kVK_DownArrow)] = ("↓", nil)
        let functions: [(Int, String)] = [
            (kVK_F1, "F1"), (kVK_F2, "F2"), (kVK_F3, "F3"), (kVK_F4, "F4"),
            (kVK_F5, "F5"), (kVK_F6, "F6"), (kVK_F7, "F7"), (kVK_F8, "F8"),
            (kVK_F9, "F9"), (kVK_F10, "F10"), (kVK_F11, "F11"), (kVK_F12, "F12"),
            (kVK_F13, "F13"), (kVK_F14, "F14"), (kVK_F15, "F15"), (kVK_F16, "F16"),
            (kVK_F17, "F17"), (kVK_F18, "F18"), (kVK_F19, "F19"), (kVK_F20, "F20")
        ]
        for (code, name) in functions {
            t[UInt32(code)] = (name, nil)
        }
        return t
    }()

    var keyName: String? { Self.names[keyCode]?.display }
    var display: String {
        var out = ""
        if modifiers & UInt32(controlKey) != 0 { out += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { out += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { out += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { out += "⌘" }
        return out + (keyName ?? "Key \(keyCode)")
    }

    var menuKeyEquivalent: (key: String, modifiers: NSEvent.ModifierFlags)? {
        guard let menu = Self.names[keyCode]?.menu else { return nil }
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return (menu, flags)
    }

    static func from(event: NSEvent) -> HotkeySpec? {
        guard let chars = event.charactersIgnoringModifiers, !chars.isEmpty,
              names[UInt32(event.keyCode)] != nil else { return nil }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        return HotkeySpec(keyCode: UInt32(event.keyCode), modifiers: mods)
    }
}

protocol HotkeyRegistering {
    func register(_ spec: HotkeySpec, id: UInt32, action: @escaping () -> Void) -> AnyObject?
}

final class HotkeyManager {
    private let registrar: HotkeyRegistering
    private let handlers: [HotkeyAction: () -> Void]
    private var active: [HotkeyAction: (spec: HotkeySpec, token: AnyObject)] = [:]
    private(set) var effective: [HotkeyAction: HotkeySpec] = [:]
    private(set) var failedActions: Set<HotkeyAction> = []
    var onEffectiveChanged: ((HotkeyAction, HotkeySpec?) -> Void)?

    init(registrar: HotkeyRegistering, handlers: [HotkeyAction: () -> Void] = [:]) {
        self.registrar = registrar
        self.handlers = handlers
    }

    private func acquire(_ spec: HotkeySpec) -> AnyObject? {
        guard UInt16(exactly: spec.keyCode) != nil, spec.modifiers & ~HotkeySpec.allowedModifiers == 0,
              spec.isUsable else { return nil }
        return registrar.register(spec, id: spec.registrationID) { [weak self] in
            guard let self, let action = self.active.first(where: { $0.value.spec == spec })?.key else { return }
            self.handlers[action]?()
        }
    }

    func configure(_ action: HotkeyAction, spec: HotkeySpec?) -> Bool {
        if let spec {
            if active[action]?.spec == spec {
                failedActions.remove(action)
                effective[action] = spec
                return true
            }
            guard !active.values.contains(where: { $0.spec == spec }), let token = acquire(spec) else {
                failedActions.insert(action)
                return false
            }
            failedActions.remove(action)
            active[action] = (spec, token)
            effective[action] = spec
            onEffectiveChanged?(action, spec)
            return true
        }
        failedActions.remove(action)
        active[action] = nil
        effective[action] = nil
        onEffectiveChanged?(action, nil)
        return true
    }

    @discardableResult
    func restoreDefault(_ action: HotkeyAction) -> Bool {
        configure(action, spec: action.defaultSpec)
    }

    // Stage any missing chords without dropping the previous registrations. Already-owned
    // chords may simply change actions (even cyclic swaps). A failed reservation releases
    // only staged tokens; callbacks keep using the old complete map until commit.
    func restoreAllDefaults() -> HotkeyAction? {
        var next: [HotkeyAction: (spec: HotkeySpec, token: AnyObject)] = [:]
        for action in HotkeyAction.allCases {
            let spec = action.defaultSpec
            guard let token = active.values.first(where: { $0.spec == spec })?.token ?? acquire(spec) else {
                failedActions.insert(action)
                return action
            }
            next[action] = (spec, token)
        }
        active = next
        effective = next.mapValues { $0.spec }
        failedActions.removeAll()
        for action in HotkeyAction.allCases { onEffectiveChanged?(action, effective[action]) }
        return nil
    }

    func activeSpec(for action: HotkeyAction) -> HotkeySpec? {
        effective[action]
    }

    func unregisterAll() {
        active.removeAll()
        effective.removeAll()
        failedActions.removeAll()
    }
    func hasFailure(for action: HotkeyAction) -> Bool { failedActions.contains(action) }
}

enum PreferenceLanguage: String, CaseIterable {
    case system
    case zhHans = "zh-Hans"
    case en

    var title: String {
        switch self {
        case .system: return L10n.preferencesFollowSystem
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }

    var override: AppLanguage? {
        switch self {
        case .system: return nil
        case .zhHans: return .zhHans
        case .en: return .en
        }
    }
}

enum PreferenceAppearance: String, CaseIterable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: return L10n.preferencesFollowSystem
        case .light: return L10n.preferencesAppearanceLight
        case .dark: return L10n.preferencesAppearanceDark
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum PreferenceFileNameRule: String, CaseIterable {
    case timestamp
    case sequence

    var title: String {
        switch self {
        case .timestamp: return L10n.preferencesRuleTimestamp
        case .sequence: return L10n.preferencesRuleSequence
        }
    }
}

struct ToolStyle: Equatable {
    var colorIndex: Int
    var widthIndex: Int

    static let defaultStyle = ToolStyle(colorIndex: 0, widthIndex: 1)
    static let colorCount = 6
    static let widthCount = 4

    init(colorIndex: Int, widthIndex: Int) {
        self.colorIndex = min(max(0, colorIndex), Self.colorCount - 1)
        self.widthIndex = min(max(0, widthIndex), Self.widthCount - 1)
    }
}

enum HotkeySetting: Equatable {
    case notSet
    case cleared
    case custom(HotkeySpec)
}

protocol PreferencesDefaults: AnyObject {
    func object(forKey defaultName: String) -> Any?
    func bool(forKey defaultName: String) -> Bool
    func string(forKey defaultName: String) -> String?
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
    func dictionaryRepresentation() -> [String: Any]
}

extension UserDefaults: PreferencesDefaults {}

// Test/device-test isolation only: never touches user preference domains.
final class InMemoryPreferencesDefaults: PreferencesDefaults {
    private var storage: [String: Any] = [:]
    func object(forKey defaultName: String) -> Any? { storage[defaultName] }
    func bool(forKey defaultName: String) -> Bool { (storage[defaultName] as? Bool) ?? false }
    func string(forKey defaultName: String) -> String? { storage[defaultName] as? String }
    func set(_ value: Any?, forKey defaultName: String) {
        if let value { storage[defaultName] = value } else { storage.removeValue(forKey: defaultName) }
    }
    func removeObject(forKey defaultName: String) { storage.removeValue(forKey: defaultName) }
    func dictionaryRepresentation() -> [String: Any] { storage }
}

final class PreferencesStore {
    let defaults: PreferencesDefaults
    private let prefix: String
    var onChange: ((String) -> Void)?

    init(defaults: PreferencesDefaults = UserDefaults.standard, prefix: String = "ux05.") {
        self.defaults = defaults
        self.prefix = prefix
    }

    private func key(_ name: String) -> String { prefix + name }
    private func bool(_ name: String, default fallback: Bool) -> Bool {
        defaults.object(forKey: key(name)) == nil ? fallback : defaults.bool(forKey: key(name))
    }
    private func setBool(_ value: Bool, _ name: String) {
        defaults.set(value, forKey: key(name))
        onChange?(name)
    }

    var language: PreferenceLanguage {
        get { PreferenceLanguage(rawValue: defaults.string(forKey: key("language")) ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: key("language")); onChange?("language") }
    }
    var appearance: PreferenceAppearance {
        get { PreferenceAppearance(rawValue: defaults.string(forKey: key("appearance")) ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: key("appearance")); onChange?("appearance") }
    }
    var completionSound: Bool {
        get { bool("completionSound", default: false) }
        set { setBool(newValue, "completionSound") }
    }
    var completionHaptic: Bool {
        get { bool("completionHaptic", default: false) }
        set { setBool(newValue, "completionHaptic") }
    }
    var showMagnifier: Bool {
        get { bool("showMagnifier", default: true) }
        set { setBool(newValue, "showMagnifier") }
    }
    var restoreLastSelection: Bool {
        get { bool("restoreLastSelection", default: true) }
        set { setBool(newValue, "restoreLastSelection") }
    }
    var toolMemory: Bool {
        get { bool("toolMemory", default: true) }
        set { setBool(newValue, "toolMemory") }
    }
    var saveDirectoryPath: String? {
        get {
            let path = defaults.string(forKey: key("saveDirectory"))
            return (path?.isEmpty ?? true) ? nil : path
        }
        set {
            if let newValue, !newValue.isEmpty { defaults.set(newValue, forKey: key("saveDirectory")) }
            else { defaults.removeObject(forKey: key("saveDirectory")) }
            onChange?("saveDirectory")
        }
    }
    var fileNameRule: PreferenceFileNameRule {
        get { PreferenceFileNameRule(rawValue: defaults.string(forKey: key("fileNameRule")) ?? "") ?? .timestamp }
        set { defaults.set(newValue.rawValue, forKey: key("fileNameRule")); onChange?("fileNameRule") }
    }
    var pinDoubleClickAction: PinDoubleClickAction {
        get {
            let raw = defaults.string(forKey: key("pinDoubleClick")) ?? ""
            return PinDoubleClickAction(rawValue: raw) ?? .close
        }
        set { defaults.set(newValue.rawValue, forKey: key("pinDoubleClick")); onChange?("pinDoubleClick") }
    }
    var pinWheelZoom: Bool {
        get { bool("pinWheelZoom", default: true) }
        set { setBool(newValue, "pinWheelZoom") }
    }
    var pinAutoFitClipboard: Bool {
        get { bool("pinAutoFitClipboard", default: true) }
        set { setBool(newValue, "pinAutoFitClipboard") }
    }

    func toolStyle(for command: Int) -> ToolStyle {
        let color = defaults.object(forKey: key("tool.\(command).color")) as? Int ?? ToolStyle.defaultStyle.colorIndex
        let width = defaults.object(forKey: key("tool.\(command).width")) as? Int ?? ToolStyle.defaultStyle.widthIndex
        return ToolStyle(colorIndex: color, widthIndex: width)
    }
    func hasToolStyle(for command: Int) -> Bool {
        defaults.object(forKey: key("tool.\(command).color")) != nil
            || defaults.object(forKey: key("tool.\(command).width")) != nil
    }
    func setToolStyle(_ style: ToolStyle, for command: Int) {
        defaults.set(style.colorIndex, forKey: key("tool.\(command).color"))
        defaults.set(style.widthIndex, forKey: key("tool.\(command).width"))
        onChange?("toolStyle")
    }
    func resetToolStyle(for command: Int) {
        defaults.removeObject(forKey: key("tool.\(command).color"))
        defaults.removeObject(forKey: key("tool.\(command).width"))
        onChange?("toolStyle")
    }
    func resetAllToolStyles() {
        for command in 1...12 {
            defaults.removeObject(forKey: key("tool.\(command).color"))
            defaults.removeObject(forKey: key("tool.\(command).width"))
        }
        onChange?("toolStyle")
    }

    func hotkeySetting(for action: HotkeyAction) -> HotkeySetting {
        guard let raw = defaults.string(forKey: key("hotkey.\(action.rawValue)")) else { return .notSet }
        if raw == "cleared" { return .cleared }
        guard let data = raw.data(using: .utf8),
              let spec = try? JSONDecoder().decode(HotkeySpec.self, from: data) else { return .notSet }
        return .custom(spec)
    }
    func resolvedHotkey(for action: HotkeyAction) -> HotkeySpec? {
        switch hotkeySetting(for: action) {
        case .notSet: return action.defaultSpec
        case .cleared: return nil
        case .custom(let spec): return spec
        }
    }
    func setHotkey(_ spec: HotkeySpec?, for action: HotkeyAction) {
        if let spec, let data = try? JSONEncoder().encode(spec),
           let raw = String(data: data, encoding: .utf8) {
            defaults.set(raw, forKey: key("hotkey.\(action.rawValue)"))
        } else {
            defaults.set("cleared", forKey: key("hotkey.\(action.rawValue)"))
        }
        onChange?("hotkey")
    }
    func resetHotkey(for action: HotkeyAction) {
        defaults.removeObject(forKey: key("hotkey.\(action.rawValue)"))
        onChange?("hotkey")
    }

    func resetFeedback() {
        defaults.removeObject(forKey: key("completionSound"))
        defaults.removeObject(forKey: key("completionHaptic"))
        onChange?("feedback")
    }
    func resetCapture() {
        defaults.removeObject(forKey: key("showMagnifier"))
        defaults.removeObject(forKey: key("restoreLastSelection"))
        defaults.removeObject(forKey: key("toolMemory"))
        resetAllToolStyles()
        onChange?("capture")
    }
    func resetSave() {
        defaults.removeObject(forKey: key("saveDirectory"))
        defaults.removeObject(forKey: key("fileNameRule"))
        onChange?("save")
    }
    func resetPins() {
        defaults.removeObject(forKey: key("pinDoubleClick"))
        defaults.removeObject(forKey: key("pinWheelZoom"))
        defaults.removeObject(forKey: key("pinAutoFitClipboard"))
        onChange?("pins")
    }
    func resetAll(preservingHotkeys: Bool = false) {
        let shortcutPrefix = key("hotkey.")
        let keys = defaults.dictionaryRepresentation().keys.filter {
            $0.hasPrefix(prefix) && !(preservingHotkeys && $0.hasPrefix(shortcutPrefix))
        }
        for key in keys { defaults.removeObject(forKey: key) }
        onChange?("all")
    }

    func applyLanguage() {
        L10n.overrideLanguage = language.override
    }
    func applyAppearance() {
        NSApp.appearance = appearance.appearance
    }
}

protocol LoginItemControlling: AnyObject {
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

struct SavePathResolver {
    static func timestamp(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "SightParcel-%04d%02d%02d-%02d%02d%02d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
    static func sequenceBase(_ number: Int) -> String {
        let digits = String(max(1, number))
        return "SightParcel-" + String(repeating: "0", count: max(0, 3 - digits.count)) + digits
    }
    static func example(rule: PreferenceFileNameRule, date: Date = Date(), calendar: Calendar = .current) -> String {
        switch rule {
        case .timestamp: return timestamp(for: date, calendar: calendar) + ".png"
        case .sequence: return sequenceBase(1) + ".png"
        }
    }
    static func usableDirectory(_ path: String?, fileManager: FileManager = .default) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
              fileManager.isWritableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    static func uniqueURL(in directory: URL, rule: PreferenceFileNameRule,
                          date: Date = Date(), calendar: Calendar = .current,
                          fileManager: FileManager = .default) -> URL? {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue,
              fileManager.isWritableFile(atPath: directory.path) else { return nil }
        switch rule {
        case .timestamp:
            let base = timestamp(for: date, calendar: calendar)
            var candidate = directory.appendingPathComponent(base + ".png")
            var suffix = 2
            while fileManager.fileExists(atPath: candidate.path) {
                candidate = directory.appendingPathComponent("\(base)-\(suffix).png")
                suffix += 1
            }
            return candidate
        case .sequence:
            guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return nil }
            let prefix = "SightParcel-"
            var largest = 0
            for name in names {
                guard name.hasPrefix(prefix), name.lowercased().hasSuffix(".png") else { continue }
                let digits = name.dropFirst(prefix.count).dropLast(4)
                guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
                // A numeric sequence already beyond Int.max is exhausted, not an ignorable filename.
                guard let value = Int(digits) else { return nil }
                largest = max(largest, value)
            }
            // Another writer may claim a name after enumeration. Bound probes and use
            // the normal save-panel fallback on exhaustion; the writer still uses no-overwrite.
            for _ in 0..<128 {
                let (next, overflow) = largest.addingReportingOverflow(1)
                guard !overflow else { return nil }
                let candidate = directory.appendingPathComponent(sequenceBase(next) + ".png")
                if !fileManager.fileExists(atPath: candidate.path) { return candidate }
                largest = next
            }
            return nil
        }
    }
}

final class CompletionFeedback {
    let store: PreferencesStore
    var playSound: () -> Void
    var performHaptic: () -> Void
    private(set) var soundCount = 0
    private(set) var hapticCount = 0

    init(store: PreferencesStore,
         playSound: @escaping () -> Void = { NSSound(named: NSSound.Name("Glass"))?.play() },
         performHaptic: @escaping () -> Void = {
             NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
         }) {
        self.store = store
        self.playSound = playSound
        self.performHaptic = performHaptic
    }

    func outputCompleted(success: Bool) {
        guard success else { return }
        if store.completionSound {
            soundCount += 1
            playSound()
        }
        if store.completionHaptic {
            hapticCount += 1
            performHaptic()
        }
    }
}

final class ShortcutRecorderButton: NSButton {
    var spec: HotkeySpec? { didSet { updateTitle() } }
    private(set) var isRecording = false
    var onRecorded: ((HotkeySpec) -> Void)?
    var onCancelled: (() -> Void)?

    init(spec: HotkeySpec?) {
        self.spec = spec
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(toggleRecording)
        setAccessibilityRole(.button)
        updateTitle()
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    private func updateTitle() {
        title = isRecording ? L10n.preferencesRecordingShortcut : (spec?.display ?? L10n.preferencesShortcutNone)
        toolTip = L10n.preferencesShortcutRecorderTip
        setAccessibilityLabel(L10n.preferencesShortcutRecorder)
        setAccessibilityValue(title)
    }
    @objc func toggleRecording() {
        if isRecording { cancelRecording() } else { beginRecording() }
    }
    func beginRecording() {
        isRecording = true
        updateTitle()
        window?.makeFirstResponder(self)
    }
    func cancelRecording() {
        isRecording = false
        updateTitle()
        onCancelled?()
    }
    override func keyDown(with event: NSEvent) {
        guard isRecording else { super.keyDown(with: event); return }
        if event.keyCode == UInt16(kVK_Escape) {
            cancelRecording()
            return
        }
        guard let next = HotkeySpec.from(event: event), next.isUsable else {
            NSSound.beep()
            return
        }
        isRecording = false
        spec = next
        onRecorded?(next)
    }
}

final class PreferencesWindowController: NSObject {
    let store: PreferencesStore
    let loginItem: LoginItemControlling
    let hotkeyManager: HotkeyManager
    let window: NSWindow
    let tabView = NSTabView()

    var permissionStatus: () -> Bool = { false }
    var onOpenPrivacySettings: () -> Void = {}
    var onPreferencesChanged: (() -> Void)?
    var onLanguageChanged: (() -> Void)?
    var onAppearanceChanged: (() -> Void)?
    var onHotkeysChanged: (() -> Void)?
    var pinHistoryProvider: () -> [String] = { [] }
    var onPinHistorySwitch: ((Int) -> Void)?
    var onPinHistoryClear: (() -> Void)?

    private(set) var languagePopUp = NSPopUpButton()
    private(set) var appearancePopUp = NSPopUpButton()
    private(set) var launchCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private(set) var soundCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private(set) var hapticCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private(set) var magnifierCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private(set) var restoreSelectionCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private(set) var toolMemoryCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private(set) var saveDirectoryLabel = NSTextField(labelWithString: "")
    private(set) var fileNameRulePopUp = NSPopUpButton()
    private(set) var fileNameExampleLabel = NSTextField(labelWithString: "")
    private(set) var pinDoubleClickPopUp = NSPopUpButton()
    private(set) var pinWheelCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private(set) var pinFitCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private(set) var pinHistoryPopUp = NSPopUpButton()
    private(set) var permissionLabel = NSTextField(labelWithString: "")
    private(set) var conflictLabel = NSTextField(labelWithString: "")
    private(set) var resetConflictLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var shortcutButtons: [HotkeyAction: ShortcutRecorderButton] = [:]
    private(set) var resetShortcutButtons: [HotkeyAction: NSButton] = [:]
    private(set) var toolColorPopUps: [UInt32: NSPopUpButton] = [:]
    private(set) var toolWidthPopUps: [UInt32: NSPopUpButton] = [:]
    private(set) var toolResetButtons: [UInt32: NSButton] = [:]
    private(set) var toolDefaultButtons: [UInt32: NSButton] = [:]
    private(set) var clearShortcutButtons: [HotkeyAction: NSButton] = [:]
    private(set) var resetFeedbackButton: NSButton?
    private(set) var resetSaveButton: NSButton?
    private(set) var pinHistorySwitchButton: NSButton?
    private(set) var pinHistoryClearButton: NSButton?
    private(set) var openCountForTest = 0
    private(set) var permissionStatusReadCount = 0
    private var lastLanguage: PreferenceLanguage = .system

    init(store: PreferencesStore, loginItem: LoginItemControlling, hotkeyManager: HotkeyManager) {
        self.store = store
        self.loginItem = loginItem
        self.hotkeyManager = hotkeyManager
        self.window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 560),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable],
                               backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 440)
        window.center()
        window.contentView = tabView
        lastLanguage = store.language
        rebuildPages()
    }

    func show() {
        openCountForTest += 1
        NSApp.activate(ignoringOtherApps: true)
        window.title = L10n.preferencesWindowTitle
        refreshDynamicLabels()
        window.makeKeyAndOrderFront(nil)
    }

    func refresh() {
        if lastLanguage != store.language {
            lastLanguage = store.language
            rebuildPages()
        }
        refreshDynamicLabels()
    }

    private func refreshDynamicLabels() {
        window.title = L10n.preferencesWindowTitle
        saveDirectoryLabel.stringValue = store.saveDirectoryPath ?? L10n.preferencesNoSaveDirectory
        fileNameExampleLabel.stringValue = L10n.preferencesFileNameExample(
            SavePathResolver.example(rule: store.fileNameRule))
        permissionStatusReadCount += 1
        permissionLabel.stringValue = permissionStatus()
            ? L10n.preferencesPermissionGranted
            : L10n.preferencesPermissionNeeded
        launchCheck.state = loginItem.isEnabled ? .on : .off
        refreshPinHistory()
    }

    private func refreshPinHistory() {
        pinHistoryPopUp.removeAllItems()
        let items = pinHistoryProvider()
        if items.isEmpty {
            pinHistoryPopUp.addItem(withTitle: L10n.preferencesPinHistoryEmpty)
            pinHistoryPopUp.isEnabled = false
        } else {
            pinHistoryPopUp.addItems(withTitles: items)
            pinHistoryPopUp.isEnabled = true
            pinHistoryPopUp.selectItem(at: 0)
        }
    }

    private func label(_ text: String, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = bold ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 12)
        l.lineBreakMode = .byWordWrapping
        l.maximumNumberOfLines = 0
        return l
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    private func page(_ title: String, rows: [NSView]) -> NSTabViewItem {
        let item = NSTabViewItem(identifier: title)
        item.label = title
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let doc = NSView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor)
        ])
        item.view = scroll
        return item
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = 8
        return s
    }

    private func rebuildPages() {
        let selected = tabView.selectedTabViewItem?.identifier
        tabView.tabViewType = .topTabsBezelBorder
        for item in tabView.tabViewItems { tabView.removeTabViewItem(item) }
        shortcutButtons.removeAll()
        resetShortcutButtons.removeAll()
        toolColorPopUps.removeAll()
        toolWidthPopUps.removeAll()
        toolResetButtons.removeAll()
        toolDefaultButtons.removeAll()
        clearShortcutButtons.removeAll()

        // General page: capture shortcut, save location, feedback first.
        languagePopUp = NSPopUpButton()
        languagePopUp.addItems(withTitles: PreferenceLanguage.allCases.map(\.title))
        languagePopUp.selectItem(at: PreferenceLanguage.allCases.firstIndex(of: store.language) ?? 0)
        languagePopUp.target = self
        languagePopUp.action = #selector(languageChanged(_:))
        languagePopUp.setAccessibilityLabel(L10n.preferencesLanguage)

        appearancePopUp = NSPopUpButton()
        appearancePopUp.addItems(withTitles: PreferenceAppearance.allCases.map(\.title))
        appearancePopUp.selectItem(at: PreferenceAppearance.allCases.firstIndex(of: store.appearance) ?? 0)
        appearancePopUp.target = self
        appearancePopUp.action = #selector(appearanceChanged(_:))
        appearancePopUp.setAccessibilityLabel(L10n.preferencesAppearance)

        launchCheck = NSButton(checkboxWithTitle: L10n.preferencesLaunchAtLogin,
                               target: self, action: #selector(launchChanged(_:)))
        launchCheck.state = loginItem.isEnabled ? .on : .off
        soundCheck = NSButton(checkboxWithTitle: L10n.preferencesCompletionSound,
                              target: self, action: #selector(soundChanged(_:)))
        soundCheck.state = store.completionSound ? .on : .off
        hapticCheck = NSButton(checkboxWithTitle: L10n.preferencesCompletionHaptic,
                               target: self, action: #selector(hapticChanged(_:)))
        hapticCheck.state = store.completionHaptic ? .on : .off

        let capture = ShortcutRecorderButton(spec: hotkeyManager.activeSpec(for: .capture))
        capture.onRecorded = { [weak self] spec in self?.record(.capture, spec: spec) }
        shortcutButtons[.capture] = capture
        saveDirectoryLabel = label(store.saveDirectoryPath ?? L10n.preferencesNoSaveDirectory)
        let chooseDir = button(L10n.preferencesChooseDirectory, #selector(chooseDirectory))
        let clearDir = button(L10n.preferencesClearDirectory, #selector(clearDirectory))
        let resetFeedback = button(L10n.preferencesResetFeedback, #selector(resetFeedback))
        resetFeedbackButton = resetFeedback
        let generalRows: [NSView] = [
            label(L10n.preferencesGeneralHeader, bold: true),
            row([label(L10n.preferencesCaptureShortcut), capture]),
            row([label(L10n.preferencesSaveDirectory), saveDirectoryLabel, chooseDir, clearDir]),
            row([soundCheck, hapticCheck, resetFeedback]),
            row([label(L10n.preferencesLanguage), languagePopUp, label(L10n.preferencesAppearance), appearancePopUp]),
            row([launchCheck, label(L10n.preferencesLaunchNote)]),
            conflictLabel,
        ]
        tabView.addTabViewItem(page(L10n.preferencesTabGeneral, rows: generalRows))

        // Capture & annotations page.
        magnifierCheck = NSButton(checkboxWithTitle: L10n.preferencesShowMagnifier,
                                  target: self, action: #selector(magnifierChanged(_:)))
        magnifierCheck.state = store.showMagnifier ? .on : .off
        restoreSelectionCheck = NSButton(checkboxWithTitle: L10n.preferencesRestoreSelection,
                                         target: self, action: #selector(restoreSelectionChanged(_:)))
        restoreSelectionCheck.state = store.restoreLastSelection ? .on : .off
        toolMemoryCheck = NSButton(checkboxWithTitle: L10n.preferencesToolMemory,
                                   target: self, action: #selector(toolMemoryChanged(_:)))
        toolMemoryCheck.state = store.toolMemory ? .on : .off
        let resetCapture = button(L10n.preferencesResetCapture, #selector(resetCapturePreferences))
        var toolRows: [NSView] = [
            label(L10n.preferencesCaptureHeader, bold: true),
            magnifierCheck, restoreSelectionCheck, toolMemoryCheck, resetCapture,
            label(L10n.preferencesToolDefaultsHeader, bold: true),
            label(L10n.preferencesToolDefaultsNote),
        ]
        for (index, tool) in AnnotationToolCatalog.all.enumerated() {
            let style = store.toolStyle(for: Int(tool.command))
            let name = L10n.toolName(Int(tool.command))
            let color = NSPopUpButton()
            color.addItems(withTitles: L10n.colorNames)
            color.selectItem(at: style.colorIndex)
            color.tag = Int(tool.command) * 10
            color.target = self
            color.action = #selector(toolDefaultColorChanged(_:))
            color.setAccessibilityLabel("\(name) \(L10n.editorColorGroupLabel)")
            let width = NSPopUpButton()
            width.addItems(withTitles: StrokeWidthBar.defaultOptions.map(\.label))
            width.selectItem(at: style.widthIndex)
            width.tag = Int(tool.command) * 10 + 1
            width.target = self
            width.action = #selector(toolDefaultWidthChanged(_:))
            width.setAccessibilityLabel("\(name) \(L10n.editorWidthGroupLabel)")
            let setDefault = button(L10n.preferencesSetDefaultStyle, #selector(setToolStyleFromUI(_:)))
            setDefault.tag = index
            let resetOne = button(L10n.preferencesResetThisTool, #selector(resetOneToolStyle(_:)))
            resetOne.tag = index
            toolColorPopUps[tool.command] = color
            toolWidthPopUps[tool.command] = width
            toolDefaultButtons[tool.command] = setDefault
            toolResetButtons[tool.command] = resetOne
            toolRows.append(row([label(name), color, width, setDefault, resetOne]))
        }
        let resetToolsButton = button(L10n.preferencesResetToolDefaults, #selector(resetToolDefaults))
        toolRows.append(resetToolsButton)
        tabView.addTabViewItem(page(L10n.preferencesTabCapture, rows: toolRows))

        // Save & filename page.
        fileNameRulePopUp = NSPopUpButton()
        fileNameRulePopUp.addItems(withTitles: PreferenceFileNameRule.allCases.map(\.title))
        fileNameRulePopUp.selectItem(at: PreferenceFileNameRule.allCases.firstIndex(of: store.fileNameRule) ?? 0)
        fileNameRulePopUp.target = self
        fileNameRulePopUp.action = #selector(fileNameRuleChanged(_:))
        fileNameRulePopUp.setAccessibilityLabel(L10n.preferencesFileNameRule)
        fileNameExampleLabel = label(SavePathResolver.example(rule: store.fileNameRule))
        saveDirectoryLabel = label(store.saveDirectoryPath ?? L10n.preferencesNoSaveDirectory)
        let saveRows: [NSView] = [
            label(L10n.preferencesSaveHeader, bold: true),
            row([label(L10n.preferencesSaveDirectory), saveDirectoryLabel,
                 button(L10n.preferencesChooseDirectory, #selector(chooseDirectory)),
                 button(L10n.preferencesClearDirectory, #selector(clearDirectory))]),
            row([label(L10n.preferencesFileNameRule), fileNameRulePopUp]),
            row([label(L10n.preferencesFileNameExample), fileNameExampleLabel]),
            label(L10n.preferencesSaveNote),
            {
                let b = button(L10n.preferencesResetSave, #selector(resetSavePreferences))
                resetSaveButton = b
                return b
            }(),
        ]
        tabView.addTabViewItem(page(L10n.preferencesTabSave, rows: saveRows))

        // Pins page.
        pinDoubleClickPopUp = NSPopUpButton()
        let actions: [PinDoubleClickAction] = [.close, .reEdit, .resetZoom]
        pinDoubleClickPopUp.addItems(withTitles: [
            L10n.menuDoubleClickClose, L10n.menuDoubleClickReedit, L10n.menuDoubleClickReset
        ])
        pinDoubleClickPopUp.selectItem(at: actions.firstIndex(of: store.pinDoubleClickAction) ?? 0)
        pinDoubleClickPopUp.target = self
        pinDoubleClickPopUp.action = #selector(pinDoubleClickChanged(_:))
        pinDoubleClickPopUp.setAccessibilityLabel(L10n.preferencesPinDoubleClick)
        pinWheelCheck = NSButton(checkboxWithTitle: L10n.preferencesPinWheelZoom,
                                 target: self, action: #selector(pinWheelChanged(_:)))
        pinWheelCheck.state = store.pinWheelZoom ? .on : .off
        pinFitCheck = NSButton(checkboxWithTitle: L10n.preferencesPinAutoFit,
                               target: self, action: #selector(pinFitChanged(_:)))
        pinFitCheck.state = store.pinAutoFitClipboard ? .on : .off
        pinHistoryPopUp = NSPopUpButton()
        refreshPinHistory()
        let switchHistory = button(L10n.preferencesPinHistorySwitch, #selector(switchPinHistory))
        let clearHistory = button(L10n.preferencesPinHistoryClear, #selector(clearPinHistory))
        pinHistorySwitchButton = switchHistory
        pinHistoryClearButton = clearHistory
        let pinRows: [NSView] = [
            label(L10n.preferencesPinsHeader, bold: true),
            row([label(L10n.preferencesPinDoubleClick), pinDoubleClickPopUp]),
            row([pinWheelCheck, pinFitCheck]),
            label(L10n.preferencesPinSelectionNote),
            label(L10n.preferencesPinHistoryHeader, bold: true),
            row([pinHistoryPopUp, switchHistory, clearHistory]),
            label(L10n.preferencesPinHistoryNote),
            button(L10n.preferencesResetPins, #selector(resetPins)),
        ]
        tabView.addTabViewItem(page(L10n.preferencesTabPins, rows: pinRows))

        // Shortcuts page.
        var shortcutRows: [NSView] = [
            label(L10n.preferencesShortcutsHeader, bold: true),
            label(L10n.preferencesShortcutNote),
        ]
        for action in HotkeyAction.allCases {
            let recorder = ShortcutRecorderButton(spec: hotkeyManager.activeSpec(for: action))
            recorder.onRecorded = { [weak self] spec in self?.record(action, spec: spec) }
            recorder.onCancelled = { [weak self] in self?.conflictLabel.stringValue = "" }
            shortcutButtons[action] = recorder
            let clear = button(L10n.preferencesShortcutClear, #selector(clearShortcut(_:)))
            clear.tag = HotkeyAction.allCases.firstIndex(of: action) ?? 0
            clearShortcutButtons[action] = clear
            let reset = button(L10n.preferencesShortcutRestoreDefault, #selector(restoreShortcut(_:)))
            reset.tag = HotkeyAction.allCases.firstIndex(of: action) ?? 0
            resetShortcutButtons[action] = reset
            shortcutRows.append(row([label(L10n.preferencesShortcutName(action)), recorder, clear, reset]))
        }
        tabView.addTabViewItem(page(L10n.preferencesTabShortcuts, rows: shortcutRows))

        // Privacy & About page.
        permissionStatusReadCount += 1
        permissionLabel = label(permissionStatus() ? L10n.preferencesPermissionGranted : L10n.preferencesPermissionNeeded)
        let privacyRows: [NSView] = [
            label(L10n.preferencesPrivacyHeader, bold: true),
            permissionLabel,
            button(L10n.preferencesOpenPrivacySettings, #selector(openPrivacySettings)),
            label(L10n.preferencesPrivacyRetention),
            button(L10n.preferencesResetAll, #selector(resetAll)),
            resetConflictLabel,
            label(L10n.preferencesAboutHeader, bold: true),
            label(versionLine()),
            label(L10n.preferencesLicenseLine),
        ]
        tabView.addTabViewItem(page(L10n.preferencesTabPrivacy, rows: privacyRows))
        if let selected = selected as? String,
           let match = tabView.tabViewItems.first(where: { ($0.identifier as? String) == selected }) {
            tabView.selectTabViewItem(match)
        }
    }

    private func versionLine() -> String {
        let version = (Bundle.main.object(forInfoDictionaryKey: "SightParcelVersion") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? "0.1.0-preview.1"
        return L10n.preferencesVersion(version)
    }

    private func applyLanguageAndRebuild() {
        store.applyLanguage()
        lastLanguage = store.language
        rebuildPages()
        refreshDynamicLabels()
        onLanguageChanged?()
        onPreferencesChanged?()
    }

    @objc private func languageChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard index >= 0, index < PreferenceLanguage.allCases.count else { return }
        store.language = PreferenceLanguage.allCases[index]
        applyLanguageAndRebuild()
    }
    @objc private func appearanceChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard index >= 0, index < PreferenceAppearance.allCases.count else { return }
        store.appearance = PreferenceAppearance.allCases[index]
        store.applyAppearance()
        onAppearanceChanged?()
        onPreferencesChanged?()
    }
    @objc private func launchChanged(_ sender: NSButton) {
        let desired = sender.state == .on
        do {
            try loginItem.setEnabled(desired)
            refreshDynamicLabels()
        } catch {
            sender.state = loginItem.isEnabled ? .on : .off
            conflictLabel.stringValue = L10n.preferencesLaunchFailed(error.localizedDescription)
        }
        onPreferencesChanged?()
    }
    @objc private func soundChanged(_ sender: NSButton) {
        store.completionSound = sender.state == .on
        onPreferencesChanged?()
    }
    @objc private func hapticChanged(_ sender: NSButton) {
        store.completionHaptic = sender.state == .on
        onPreferencesChanged?()
    }
    @objc private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.preferencesChooseDirectory
        if panel.runModal() == .OK, let url = panel.url {
            store.saveDirectoryPath = url.path
            refresh()
            onPreferencesChanged?()
        }
    }
    @objc private func clearDirectory() {
        store.saveDirectoryPath = nil
        refresh()
        onPreferencesChanged?()
    }
    @objc private func fileNameRuleChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard index >= 0, index < PreferenceFileNameRule.allCases.count else { return }
        store.fileNameRule = PreferenceFileNameRule.allCases[index]
        refreshDynamicLabels()
        onPreferencesChanged?()
    }
    @objc private func magnifierChanged(_ sender: NSButton) {
        store.showMagnifier = sender.state == .on
        onPreferencesChanged?()
    }
    @objc private func restoreSelectionChanged(_ sender: NSButton) {
        store.restoreLastSelection = sender.state == .on
        onPreferencesChanged?()
    }
    @objc private func toolMemoryChanged(_ sender: NSButton) {
        store.toolMemory = sender.state == .on
        onPreferencesChanged?()
    }
    @objc private func toolDefaultColorChanged(_ sender: NSPopUpButton) {
        let command = sender.tag / 10
        var style = store.toolStyle(for: command)
        style.colorIndex = sender.indexOfSelectedItem
        store.setToolStyle(style, for: command)
        onPreferencesChanged?()
    }
    @objc private func toolDefaultWidthChanged(_ sender: NSPopUpButton) {
        let command = sender.tag / 10
        var style = store.toolStyle(for: command)
        style.widthIndex = sender.indexOfSelectedItem
        store.setToolStyle(style, for: command)
        onPreferencesChanged?()
    }
    @objc private func setToolStyleFromUI(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < AnnotationToolCatalog.all.count else { return }
        let tool = AnnotationToolCatalog.all[sender.tag]
        let command = Int(tool.command)
        let color = toolColorPopUps[tool.command]?.indexOfSelectedItem
            ?? store.toolStyle(for: command).colorIndex
        let width = toolWidthPopUps[tool.command]?.indexOfSelectedItem
            ?? store.toolStyle(for: command).widthIndex
        store.setToolStyle(ToolStyle(colorIndex: color, widthIndex: width), for: command)
        onPreferencesChanged?()
    }
    @objc private func resetOneToolStyle(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < AnnotationToolCatalog.all.count else { return }
        store.resetToolStyle(for: Int(AnnotationToolCatalog.all[sender.tag].command))
        rebuildPages()
        onPreferencesChanged?()
    }
    @objc private func resetToolDefaults() {
        store.resetAllToolStyles()
        rebuildPages()
        onPreferencesChanged?()
    }
    @objc private func resetCapturePreferences() {
        store.resetCapture()
        rebuildPages()
        onPreferencesChanged?()
    }
    @objc private func resetFeedback() {
        store.resetFeedback()
        rebuildPages()
        onPreferencesChanged?()
    }
    @objc private func resetSavePreferences() {
        store.resetSave()
        rebuildPages()
        onPreferencesChanged?()
    }
    @objc private func pinDoubleClickChanged(_ sender: NSPopUpButton) {
        let actions: [PinDoubleClickAction] = [.close, .reEdit, .resetZoom]
        let idx = sender.indexOfSelectedItem
        guard idx >= 0, idx < actions.count else { return }
        store.pinDoubleClickAction = actions[idx]
        onPreferencesChanged?()
    }
    @objc private func pinWheelChanged(_ sender: NSButton) {
        store.pinWheelZoom = sender.state == .on
        onPreferencesChanged?()
    }
    @objc private func pinFitChanged(_ sender: NSButton) {
        store.pinAutoFitClipboard = sender.state == .on
        onPreferencesChanged?()
    }
    @objc private func switchPinHistory() {
        guard pinHistoryPopUp.isEnabled else { return }
        let idx = pinHistoryPopUp.indexOfSelectedItem
        if idx >= 0 { onPinHistorySwitch?(idx) }
    }
    @objc private func clearPinHistory() {
        onPinHistoryClear?()
        refreshPinHistory()
        onPreferencesChanged?()
    }
    @objc private func resetPins() {
        store.resetPins()
        rebuildPages()
        onPreferencesChanged?()
    }
    @objc private func openPrivacySettings() {
        onOpenPrivacySettings()
    }
    func resetAllForTest() { resetAll() }

    @objc private func resetAll() {
        let failed = hotkeyManager.restoreAllDefaults()
        store.resetAll(preservingHotkeys: failed != nil)
        store.applyLanguage()
        store.applyAppearance()
        lastLanguage = store.language
        rebuildPages()
        refreshDynamicLabels()
        let message = failed.map { L10n.preferencesHotkeyConflict($0.defaultSpec.display) } ?? ""
        resetConflictLabel.stringValue = message
        conflictLabel.stringValue = message
        onHotkeysChanged?()
        onLanguageChanged?()
        onAppearanceChanged?()
        onPreferencesChanged?()
    }
    @objc private func clearShortcut(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < HotkeyAction.allCases.count else { return }
        let action = HotkeyAction.allCases[sender.tag]
        if hotkeyManager.configure(action, spec: nil) {
            store.setHotkey(nil, for: action)
            shortcutButtons[action]?.spec = nil
            conflictLabel.stringValue = ""
            onHotkeysChanged?()
        }
    }
    @objc private func restoreShortcut(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < HotkeyAction.allCases.count else { return }
        let action = HotkeyAction.allCases[sender.tag]
        if hotkeyManager.restoreDefault(action) {
            store.resetHotkey(for: action)
            shortcutButtons[action]?.spec = hotkeyManager.activeSpec(for: action)
            conflictLabel.stringValue = ""
            onHotkeysChanged?()
        } else {
            shortcutButtons[action]?.spec = hotkeyManager.activeSpec(for: action)
            conflictLabel.stringValue = L10n.preferencesHotkeyConflict(action.defaultSpec.display)
        }
    }
    private func record(_ action: HotkeyAction, spec: HotkeySpec) {
        if hotkeyManager.configure(action, spec: spec) {
            store.setHotkey(spec, for: action)
            shortcutButtons[action]?.spec = hotkeyManager.activeSpec(for: action)
            conflictLabel.stringValue = ""
            onHotkeysChanged?()
        } else {
            shortcutButtons[action]?.spec = hotkeyManager.activeSpec(for: action)
            conflictLabel.stringValue = L10n.preferencesHotkeyConflict(spec.display)
        }
    }
}

enum AnnotationToolCatalog {
    static let all: [InlineTool] = [.rectangle, .line, .arrow, .pen, .ellipse, .mosaic, .text, .step, .highlight]
}
