import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

// Non-fatal checks let one harness run collect every regression result and
// still fail the suite when any single required item is false.
var swiftCheckFailures: [String] = []

func check(_ condition: Bool, _ message: String, line: UInt = #line) {
    if !condition {
        swiftCheckFailures.append("line \(line): \(message)")
        print("CHECK FAILED: \(message)")
        fflush(stdout)
    }
}

func flushChecks(_ context: String) {
    precondition(swiftCheckFailures.isEmpty,
                 "\(context): \(swiftCheckFailures.count) failed checks: " + swiftCheckFailures.joined(separator: " | "))
}

private final class SpyPasteboardMetadata: PasteboardMetadataChecking {
    var hasImage = false
    var hasText = false
    var metadataChecks = 0

    func hasPinImageType() -> Bool {
        metadataChecks += 1
        return hasImage
    }
    func hasPinTextType() -> Bool { hasText }
}

private func containsCJK(_ s: String) -> Bool {
    s.unicodeScalars.contains { scalar in
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }
}

private func assertSingleLanguage(_ text: String, language: AppLanguage, context: String) {
    precondition(!text.isEmpty, "Empty localized string for \(context)")
    switch language {
    case .en:
        precondition(!containsCJK(text), "Unexpected CJK in English string (\(context)): \(text)")
    case .zhHans:
        precondition(containsCJK(text), "Expected Simplified Chinese in zh-Hans string (\(context)): \(text)")
        // Ensure old mixed bilingual strings like "Cancel · 取消" or "Assuming sRGB ... · 按 sRGB" are gone.
        precondition(!text.contains("Assuming sRGB"), "Mixed English phrase in zh-Hans (\(context)): \(text)")
        precondition(!text.contains("Drag to select"), "Mixed English phrase in zh-Hans (\(context)): \(text)")
        precondition(!text.contains("Leave at least"), "Mixed English phrase in zh-Hans (\(context)): \(text)")
        precondition(!text.contains("Save Editable Copy retains"), "Mixed English phrase in zh-Hans (\(context)): \(text)")
    }
}

private func makeSyntheticUX02Frame(width: Int, height: Int, assumedSRGB: Bool) throws -> Frozen {
    let size = try PixelSize(width, height)
    var rgba = Data(count: size.bytes)
    rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                raw[i] = UInt8((x * 3 + y * 5) & 0xFF)
                raw[i + 1] = UInt8((x * 7 + y * 2) & 0xFF)
                raw[i + 2] = UInt8(((x ^ y) * 11) & 0xFF)
                raw[i + 3] = 255
            }
        }
    }
    let space: CGColorSpace = assumedSRGB ? CGColorSpaceCreateDeviceRGB() : CGColorSpace(name: CGColorSpace.sRGB)!
    let bmp = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    let img = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: size.stride, space: space, bitmapInfo: CGBitmapInfo(rawValue: bmp),
        provider: CGDataProvider(data: rgba as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent
    )!
    let cfg: SCStreamConfiguration?
    if assumedSRGB {
        let c = SCStreamConfiguration()
        if #available(macOS 15.0, *) { c.captureDynamicRange = .SDR }
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        c.width = width
        c.height = height
        cfg = c
    } else {
        cfg = nil
    }
    return try Frozen(img, size: size, lease: Lease(size.bytes), configuration: cfg)
}

private func ux02Mouse(_ type: NSEvent.EventType, at pt: CGPoint) -> NSEvent {
    NSEvent.mouseEvent(
        with: type, location: pt, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1
    )!
}

private func ux02Key(_ code: UInt16, chars: String = "", flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
        context: nil, characters: chars, charactersIgnoringModifiers: chars,
        isARepeat: false, keyCode: code
    )!
}

private func ux02Drag(_ view: SelectionView, from a: CGPoint, to b: CGPoint) {
    view.mouseDown(with: ux02Mouse(.leftMouseDown, at: a))
    view.mouseDragged(with: ux02Mouse(.leftMouseDragged, at: b))
    view.mouseUp(with: ux02Mouse(.leftMouseUp, at: b))
}

private func testLanguageResolutionAndCatalog() {
    precondition(AppLanguage.resolve(["zh-Hans-CN", "en-US"]) == .zhHans)
    precondition(AppLanguage.resolve(["zh-CN"]) == .zhHans)
    precondition(AppLanguage.resolve(["en-US", "zh-Hans-CN"]) == .en)
    precondition(AppLanguage.resolve(["ja-JP"]) == .en)

    for lang in AppLanguage.allCases {
        L10n.withLanguage(lang) {
            assertSingleLanguage(L10n.menuStartCapture, language: lang, context: "menuStartCapture")
            assertSingleLanguage(L10n.menuCancelCapture, language: lang, context: "menuCancelCapture")
            assertSingleLanguage(L10n.menuReturnToEditor, language: lang, context: "menuReturnToEditor")
            assertSingleLanguage(L10n.menuOpenEditableCopy, language: lang, context: "menuOpenEditableCopy")
            assertSingleLanguage(L10n.menuPinFromClipboard, language: lang, context: "menuPinFromClipboard")
            assertSingleLanguage(L10n.menuManagePins, language: lang, context: "menuManagePins")
            assertSingleLanguage(L10n.menuShowAllPins, language: lang, context: "menuShowAllPins")
            assertSingleLanguage(L10n.menuHideAllPins, language: lang, context: "menuHideAllPins")
            assertSingleLanguage(L10n.menuCloseAllPins, language: lang, context: "menuCloseAllPins")
            assertSingleLanguage(L10n.noticeAssumedSrgb, language: lang, context: "noticeAssumedSrgb")
            assertSingleLanguage(L10n.reasonNoInlineUndo, language: lang, context: "reasonNoInlineUndo")
            assertSingleLanguage(L10n.reasonNoInlineRedo, language: lang, context: "reasonNoInlineRedo")
            assertSingleLanguage(L10n.reasonNoSelectedObject, language: lang, context: "reasonNoSelectedObject")
            assertSingleLanguage(L10n.actionDeleteAnnotation, language: lang, context: "actionDeleteAnnotation")
            assertSingleLanguage(L10n.inlineEditFailed("detail"), language: lang, context: "inlineEditFailed")
            assertSingleLanguage(L10n.inlineCopyFailed("detail"), language: lang, context: "inlineCopyFailed")
            assertSingleLanguage(L10n.inlineSaveFailed("detail"), language: lang, context: "inlineSaveFailed")
            assertSingleLanguage(L10n.inlineCanvasAccessibility, language: lang, context: "inlineCanvasAccessibility")
            assertSingleLanguage(L10n.noticePreSelection(coord: "(10, 20)", canRestore: true, multiDisplay: true, assumedSRGB: true),
                                 language: lang, context: "noticePreSelection")
            assertSingleLanguage(L10n.scrollRejectMargin(verticalPt: 76, horizontalPt: 768),
                                 language: lang, context: "scrollRejectMargin")
            assertSingleLanguage(L10n.scrollCancelButton, language: lang, context: "scrollCancelButton")
            assertSingleLanguage(L10n.scrollStartingStatus, language: lang, context: "scrollStartingStatus")
            assertSingleLanguage(L10n.editorSaveEditableMessage, language: lang, context: "editorSaveEditableMessage")
            assertSingleLanguage(L10n.permissionTitle, language: lang, context: "permissionTitle")
            assertSingleLanguage(L10n.permissionMessage, language: lang, context: "permissionMessage")
            assertSingleLanguage(ScreenError.permission.localizedDescription, language: lang, context: "ScreenError.permission")
            assertSingleLanguage(CaptureFailure(Int32(SP_COLOR)).localizedDescription, language: lang, context: "SP_COLOR")
            assertSingleLanguage(CaptureFailure(Int32(SP_STITCH_AMBIGUOUS)).localizedDescription, language: lang, context: "SP_STITCH_AMBIGUOUS")
        }
    }
}

private func testStatusMenuStateMatrix() {
    for lang in AppLanguage.allCases {
        L10n.withLanguage(lang) {
            let spy = SpyPasteboardMetadata()
            spy.hasImage = false
            let ctrl = StatusMenuController(pasteboardChecker: spy)

            var startCount = 0
            var busySim = false
            var returnEditorCount = 0
            ctrl.onStartCapture = {
                guard !busySim else { return }
                busySim = true
                startCount += 1
            }
            ctrl.onReturnToEditor = { returnEditorCount += 1 }

            // 1. Idle state: Start Capture is the first visible item; NO permanent Ready/debug status row.
            ctrl.menuWillOpen(ctrl.menu)
            precondition(spy.metadataChecks == 1)
            let idleItems = ctrl.visibleTopLevelItems
            precondition(idleItems.first?.identifier?.rawValue == StatusMenuController.ItemID.startCapture)
            let startItem = ctrl.item(id: StatusMenuController.ItemID.startCapture)!
            precondition(startItem.isEnabled)
            precondition(startItem.keyEquivalent == "s" && startItem.keyEquivalentModifierMask == [.control, .option])
            precondition(!startItem.title.contains("⌃⌥S") && !startItem.title.contains("   "))
            precondition(ctrl.item(id: StatusMenuController.ItemID.phaseStatus)!.isHidden)
            precondition(ctrl.item(id: StatusMenuController.ItemID.cancelCapture)!.isHidden)
            precondition(ctrl.item(id: StatusMenuController.ItemID.returnEditor)!.isHidden)
            precondition(ctrl.item(id: StatusMenuController.ItemID.issueHint)!.isHidden)
            assertSingleLanguage(startItem.title, language: lang, context: "startItem.title")

            // Preferences is now a real UX05 command; unimplemented open-image candidates still must NOT appear.
            precondition(idleItems.contains { $0.identifier?.rawValue == StatusMenuController.ItemID.preferences })
            precondition(idleItems.allSatisfy {
                !$0.title.contains("Open Image") && !$0.title.contains("打开图片")
                && !$0.title.contains("Open from Clipboard") && !$0.title.contains("从剪贴板打开")
            })

            // Clipboard metadata check without payload read: empty clipboard dims Pin from Clipboard with reason.
            let pinClip = ctrl.item(id: StatusMenuController.ItemID.pinClipboard)!
            precondition(!pinClip.isEnabled && (pinClip.toolTip ?? "").contains(L10n.reasonNoClipboardImage))
            spy.hasImage = true
            ctrl.menuWillOpen(ctrl.menu)
            precondition(spy.metadataChecks == 2 && pinClip.isEnabled)

            // 2. Capturing state: shows status and Cancel Capture.
            ctrl.setPhase(.capturing(L10n.statusSelecting))
            precondition(!startItem.isEnabled)
            precondition(!ctrl.item(id: StatusMenuController.ItemID.phaseStatus)!.isHidden)
            let cancelItem = ctrl.item(id: StatusMenuController.ItemID.cancelCapture)!
            precondition(!cancelItem.isHidden && cancelItem.isEnabled)

            // 3. Committing state: shows Finishing… and hides/disables Cancel Capture.
            ctrl.setPhase(.committing)
            precondition(ctrl.item(id: StatusMenuController.ItemID.phaseStatus)!.title == L10n.statusFinishing)
            precondition(cancelItem.isHidden && !cancelItem.isEnabled)

            // 4. Editor open with unsaved changes: shows Return to Annotation Window, disables Start Capture with reason.
            ctrl.setPhase(.editing(unsaved: true))
            let retItem = ctrl.item(id: StatusMenuController.ItemID.returnEditor)!
            precondition(!retItem.isHidden && retItem.isEnabled)
            precondition(ctrl.item(id: StatusMenuController.ItemID.phaseStatus)!.title == L10n.statusEditingUnsaved)
            precondition(!startItem.isEnabled && (startItem.toolTip ?? "").contains(L10n.reasonEditorOpen))
            _ = retItem.target?.perform(retItem.action, with: retItem)
            precondition(returnEditorCount == 1)

            // 5. Hotkey conflict & recovery.
            ctrl.setPhase(.idle)
            ctrl.setHotkeyActive(false)
            precondition(startItem.isEnabled && startItem.keyEquivalent == "" && startItem.keyEquivalentModifierMask == [])
            let issueItem = ctrl.item(id: StatusMenuController.ItemID.issueHint)!
            precondition(!issueItem.isHidden && issueItem.title == L10n.issueHotkeyUnavailable)
            ctrl.setHotkeyActive(true)
            precondition(startItem.keyEquivalent == "s" && startItem.keyEquivalentModifierMask == [.control, .option])
            precondition(issueItem.isHidden)

            // 6. Permission issue & recovery.
            ctrl.setPermissionIssue(true)
            precondition(!issueItem.isHidden && issueItem.title == L10n.issuePermissionMissing)
            ctrl.setPermissionIssue(false)
            precondition(issueItem.isHidden)

            // 7. Pin submenu states (no pins, all visible, partially hidden, all hidden) + toggle + separator before Close All.
            let manage = ctrl.item(id: StatusMenuController.ItemID.managePins)!
            let showAll = ctrl.item(id: StatusMenuController.ItemID.showAllPins)!
            let hideAll = ctrl.item(id: StatusMenuController.ItemID.hideAllPins)!
            let closeAll = ctrl.item(id: StatusMenuController.ItemID.closeAllPins)!
            let toggleAll = ctrl.item(id: StatusMenuController.ItemID.toggleAllPins)!
            let subItems = manage.submenu!.items
            precondition(subItems.count == 5 && subItems[2] === toggleAll && subItems[3].isSeparatorItem && subItems[4] === closeAll)

            // 7a. No pins
            ctrl.setPinCounts(PinMenuCounts(open: 0, hidden: 0))
            precondition(!manage.isEnabled && !showAll.isEnabled && !hideAll.isEnabled && !closeAll.isEnabled)
            // 7b. All visible (2 open, 0 hidden)
            ctrl.setPinCounts(PinMenuCounts(open: 2, hidden: 0))
            precondition(manage.isEnabled && !showAll.isEnabled && hideAll.isEnabled && closeAll.isEnabled)
            // 7c. Partially hidden (2 open, 1 hidden)
            ctrl.setPinCounts(PinMenuCounts(open: 2, hidden: 1))
            precondition(manage.isEnabled && showAll.isEnabled && hideAll.isEnabled && closeAll.isEnabled)
            // 7d. All hidden (2 open, 2 hidden)
            ctrl.setPinCounts(PinMenuCounts(open: 2, hidden: 2))
            precondition(manage.isEnabled && showAll.isEnabled && !hideAll.isEnabled && closeAll.isEnabled)

            // 8. Menu closes before triggering capture (async dispatch) and double trigger (menu + keyboard) fires once.
            ctrl.menu.performActionForItem(at: 0)
            precondition(startCount == 0, "Menu trigger must dispatch asynchronously after menu closes")
            ctrl.onStartCapture?() // Simulated simultaneous hotkey trigger while menu dispatch is queued
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            precondition(startCount == 1, "Menu + hotkey must never trigger duplicate capture")
        }
    }
}

private func testSelectionToolbarLayoutGroupsAppearanceAndAccessibility() throws {
    let light = NSAppearance(named: .aqua)!
    let dark = NSAppearance(named: .darkAqua)!

    for lang in AppLanguage.allCases {
        try L10n.withLanguage(lang) {
            for assumed in [false, true] {
                try autoreleasepool {
                    let viewSize = CGSize(width: 1280, height: 720)
                    let frozen = try makeSyntheticUX02Frame(width: 2560, height: 1440, assumedSRGB: assumed)
                    let spec = try DesktopLayout.normalize([
                        DesktopLayout.RawScreen(id: 1, appKitFrame: CGRect(origin: .zero, size: viewSize),
                                                uprightWidth: 2560, uprightHeight: 1440, rotationDegrees: 0)
                    ])[0]
                    let display = Display(id: 1, size: spec.nativePixels, frame: spec.appKitFrame, spec: spec, totalDisplays: 1)

                    let view = SelectionView(frame: CGRect(origin: .zero, size: viewSize))
                    view.appearance = light
                    var confirms = [(CGRect, Destination)]()
                    var cancels = 0
                    view.confirm = { confirms.append(($0, $1)) }
                    view.cancel = { cancels += 1 }
                    view.install(frozen, scale: 2, scrollPrecheck: { px in
                        if case .rejected(let msg) = ScrollCapturePrecheck.validate(
                            selectionPixels: px, display: display, usableFrame: CGRect(origin: .zero, size: viewSize)
                        ) { return msg }
                        return nil
                    })

                    // Pre-selection notice is single-language and preserves assumed_srgb.
                    let preNotice = view.noticeTextDisplayed!
                    assertSingleLanguage(preNotice, language: lang, context: "preNotice")
                    if assumed { precondition(preNotice.contains(L10n.noticeAssumedSrgb)) }

                    // 1. Fig 2.4-1 narrow 217 x 148 pt selection at center:
                    // regular toolbar wider than 217 pt, centered horizontally below selection, 0 overlap.
                    ux02Drag(view, from: CGPoint(x: 530, y: 286), to: CGPoint(x: 747, y: 434))
                    view.layoutSubtreeIfNeeded()
                    let selCenter = view.selectedViewRect!
                    let barCenter = view.toolbarFrame!
                    let pinCenter = view.pinButtonFrame!
                    let badgeCenter = view.dimensionBadgeFrame
                    precondition(view.toolbarDensity == .regular)
                    precondition(barCenter.width > selCenter.width)
                    precondition(abs(barCenter.midX - selCenter.midX) <= 1.0)
                    precondition(barCenter.maxY < selCenter.minY)
                    precondition(!barCenter.intersects(selCenter) && !barCenter.intersects(pinCenter) && !barCenter.intersects(badgeCenter))
                    precondition(!pinCenter.intersects(selCenter) && !pinCenter.intersects(badgeCenter))

                    // Group ordering: Tools 1-4 | Annotate | Undo/Redo (disabled in place) | Cancel | Scroll | Color | Save | Copy
                    let ids = view.toolbarActionIdentifiers
                    if assumed {
                        precondition(ids == ["toolRect", "toolLine", "toolArrow", "toolPen", "toolEllipse", "toolMosaic", "toolText", "toolStep", "toolHighlight", "annotate", "undo", "redo", "cancel", "scroll", "colorDisabled", "save", "copy"])
                    } else {
                        precondition(ids == ["toolRect", "toolLine", "toolArrow", "toolPen", "toolEllipse", "toolMosaic", "toolText", "toolStep", "toolHighlight", "annotate", "undo", "redo", "cancel", "scroll", "copyHex", "copyRgb", "save", "copy"])
                    }
                    let undoBtn = view.toolbarButton(id: "undo")!
                    let redoBtn = view.toolbarButton(id: "redo")!
                    let cancelBtn = view.toolbarButton(id: "cancel")!
                    let copyBtn = view.toolbarButton(id: "copy")!
                    precondition(!undoBtn.isEnabled && (undoBtn.toolTip ?? "").contains(L10n.reasonNoInlineUndo))
                    precondition(!redoBtn.isEnabled && (redoBtn.toolTip ?? "").contains(L10n.reasonNoInlineRedo))
                    precondition(view.toolbarButton(id: "toolArrow")!.buttonRole == .toolToggle(selected: false))
                    precondition(cancelBtn.buttonRole == .cancelAction && copyBtn.buttonRole == .primaryCopy)
                    precondition(copyBtn.frame.minX > cancelBtn.frame.maxX && copyBtn.frame.width > cancelBtn.frame.width)
                    for id in ids {
                        let b = view.toolbarButton(id: id)!
                        precondition(!(b.toolTip ?? "").isEmpty, "Missing tooltip on \(id)")
                        precondition(!(b.accessibilityLabel() ?? "").isEmpty, "Missing accessibility label on \(id)")
                        precondition(!(b.accessibilityHelp() ?? "").isEmpty, "Missing accessibility help on \(id)")
                        assertSingleLanguage(b.accessibilityLabel()!, language: lang, context: "toolbar.\(id)")
                    }
                    if assumed {
                        let colorDis = view.toolbarButton(id: "colorDisabled")!
                        precondition(!colorDis.isEnabled && (colorDis.toolTip ?? "").contains(L10n.reasonAssumedSrgbColorDisabled))
                    }

                    // Light vs Dark dynamic surface color check.
                    let lightSurface = view.toolbarSurfaceRGBA()!
                    view.appearance = dark
                    view.viewDidChangeEffectiveAppearance()
                    let darkSurface = view.toolbarSurfaceRGBA()!
                    precondition(lightSurface.0 > 0.85 && darkSurface.0 < 0.25, "Toolbar must adapt between Light and Dark")

                    // Keyboard focus order (Tab chain excludes disabled Undo and flows left-to-right).
                    let focusChain = view.focusOrderControls()
                    precondition(focusChain.first === view && focusChain.count >= 5)
                    precondition(!focusChain.contains(where: { ($0 as? ToolbarActionButton)?.actionIdentifier == "undo" }))
                    for i in 0..<focusChain.count {
                        precondition(focusChain[i].nextKeyView === focusChain[(i + 1) % focusChain.count])
                    }

                    // 2. Narrow 217 x 148 pt at left edge -> clamps horizontally into safe area, 0 overlap.
                    ux02Drag(view, from: CGPoint(x: 10, y: 280), to: CGPoint(x: 227, y: 428))
                    let barLeft = view.toolbarFrame!
                    precondition(view.toolbarDensity == .regular && view.bounds.insetBy(dx: 8, dy: 8).contains(barLeft))
                    precondition(!barLeft.intersects(view.selectedViewRect!) && barLeft.minX >= 8)

                    // 3. Narrow 217 x 148 pt at right edge -> clamps horizontally into safe area, 0 overlap.
                    ux02Drag(view, from: CGPoint(x: 1050, y: 280), to: CGPoint(x: 1267, y: 428))
                    let barRight = view.toolbarFrame!
                    precondition(view.toolbarDensity == .regular && view.bounds.insetBy(dx: 8, dy: 8).contains(barRight))
                    precondition(!barRight.intersects(view.selectedViewRect!) && barRight.maxX <= 1272)

                    // 4. Narrow 217 x 148 pt at bottom edge -> flips ABOVE selection; badge & pin stay non-overlapping!
                    ux02Drag(view, from: CGPoint(x: 530, y: 0), to: CGPoint(x: 747, y: 148))
                    let selBot = view.selectedViewRect!
                    let barBot = view.toolbarFrame!
                    precondition(view.toolbarDensity == .regular && barBot.minY >= selBot.maxY)
                    precondition(!barBot.intersects(selBot) && !barBot.intersects(view.dimensionBadgeFrame))
                    if let pinBot = view.pinButtonFrame {
                        precondition(!pinBot.intersects(selBot) && !pinBot.intersects(barBot) && !pinBot.intersects(view.dimensionBadgeFrame))
                    }

                    // 5. Tight narrow viewport (320 x 240 pt): regular bar doesn't fit -> folds low-frequency items into ⋯!
                    let narrowFrozen = try makeSyntheticUX02Frame(width: 640, height: 480, assumedSRGB: assumed)
                    let narrowView = SelectionView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
                    narrowView.appearance = light
                    narrowView.install(narrowFrozen, scale: 2)
                    ux02Drag(narrowView, from: CGPoint(x: 50, y: 70), to: CGPoint(x: 267, y: 200))
                    precondition(narrowView.toolbarDensity == .folded, "Expected folded toolbar on narrow 320pt canvas, got \(narrowView.toolbarDensity)")
                    precondition(narrowView.toolbarButton(id: "more") != nil)
                    precondition(narrowView.toolbarButton(id: "toolArrow") != nil)
                    precondition(narrowView.toolbarButton(id: "undo") != nil && !narrowView.toolbarButton(id: "undo")!.isEnabled)
                    precondition(narrowView.toolbarButton(id: "redo") != nil && !narrowView.toolbarButton(id: "redo")!.isEnabled)
                    precondition(!narrowView.toolbarFrame!.intersects(narrowView.selectedViewRect!))
                    precondition(narrowView.toolbarFrame!.width <= 304)
                    // Check folded More (⋯) menu enforces assumed_srgb color refusal.
                    let moreMenu = narrowView.overflowMenu()
                    let hex = moreMenu.items.first { $0.title == L10n.actionCopyHex }
                    let rgb = moreMenu.items.first { $0.title == L10n.actionCopyRgb }
                    if assumed {
                        precondition(narrowView.noticeTextDisplayed == L10n.noticeAssumedSrgb)
                        precondition(hex != nil && rgb != nil && !hex!.isEnabled && !rgb!.isEnabled)
                        precondition(moreMenu.items.contains { !$0.isEnabled && $0.title == L10n.reasonAssumedSrgbColorDisabled })
                    } else {
                        precondition(hex?.isEnabled == true && rgb?.isEnabled == true)
                    }
                    narrowView.reset()

                    // 6. Clicking Cancel button fires cancel once; clicking Copy fires copy once.
                    view.toolbarButton(id: "cancel")!.performClick(nil)
                    precondition(cancels == 1 && confirms.isEmpty)
                    view.toolbarButton(id: "copy")!.performClick(nil)
                    precondition(confirms.count == 1 && confirms[0].1 == .copy)

                    // Return activates Copy from the native toolbar button.
                    view.reset()
                    view.confirm = { confirms.append(($0, $1)) }
                    view.cancel = { cancels += 1 }
                    view.install(frozen, scale: 2, scrollPrecheck: { px in
                        if case .rejected(let message) = ScrollCapturePrecheck.validate(
                            selectionPixels: px, display: display, usableFrame: CGRect(origin: .zero, size: viewSize)
                        ) { return message }
                        return nil
                    })
                    ux02Drag(view, from: CGPoint(x: 530, y: 286), to: CGPoint(x: 747, y: 434))
                    view.layoutSubtreeIfNeeded()
                    let keyboardCancel = view.toolbarButton(id: "cancel")!
                    let keyboardCopy = view.toolbarButton(id: "copy")!
                    keyboardCancel.keyDown(with: ux02Key(49, chars: " "))
                    precondition(cancels == 2 && confirms.count == 1)
                    keyboardCopy.keyDown(with: ux02Key(36, chars: "\r"))
                    precondition(confirms.count == 2 && confirms[1].1 == .copy)

                    view.reset()
                }
            }
        }
    }
    precondition(capture_budget_used() == 0)
}

private func testEditorStyleStripAndUndoStability() throws {
    let worker = CaptureWorker()
    let sem = DispatchSemaphore(value: 0)
    var gen: UInt64 = 0

    for lang in AppLanguage.allCases {
        L10n.withLanguage(lang) {
            let win = EditorWindow(worker: worker, next: { gen += 1; return (gen, 1) }, finished: { _ in
                sem.signal()
            })
            defer {
                win.close()
                let deadline = Date(timeIntervalSinceNow: 5)
                var finished = false
                while !finished && Date() < deadline {
                    finished = sem.wait(timeout: .now()) == .success
                    if !finished {
                        _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
                    }
                }
                precondition(finished)
            }
            win.layoutIfNeeded()
            assertSingleLanguage(win.title, language: lang, context: "editor.title")

            // Verify all 9 active drawing tools (1-9), color swatches (6), and stroke widths (4).
            let tools = win.toolButtonsForTest
            precondition(tools.count == 9 && win.selectedToolIndex == 2)
            for (idx, btn) in tools.enumerated() {
                assertSingleLanguage(btn.accessibilityLabel() ?? "", language: lang, context: "editor.tool.\(idx)")
                precondition((btn.toolTip ?? "").contains("\(idx + 1)"))
                let val = (btn.accessibilityValue() as? String) ?? ""
                precondition((idx == 2) ? (val == L10n.accessibilitySelected) : val.isEmpty)
            }
            win.selectTool(0)
            precondition(win.selectedToolIndex == 0 && win.canvas.tool == 1)
            precondition(((tools[0].accessibilityValue() as? String) ?? "") == L10n.accessibilitySelected)

            precondition(win.colorSwatchBar.swatchButtons.count == 6)
            win.colorSwatchBar.select(1)
            precondition(win.selectedColorIndex == 1)
            assertSingleLanguage(win.colorSwatchBar.swatchButtons[1].accessibilityLabel() ?? "", language: lang, context: "swatch.1")
            precondition(((win.colorSwatchBar.swatchButtons[1].accessibilityValue() as? String) ?? "") == L10n.accessibilitySelected)

            precondition(win.strokeWidthBar.widthButtons.count == 4)
            win.strokeWidthBar.select(2)
            precondition(win.selectedWidthIndex == 2 && win.strokeWidthBar.selectedWidth16 == 96)
            precondition(((win.strokeWidthBar.widthButtons[2].accessibilityValue() as? String) ?? "") == L10n.accessibilitySelected)

            // Undo & Redo start disabled in place with stable non-empty frames and explanatory tooltips.
            let undoFrame = win.undoButtonFrame
            let redoFrame = win.redoButtonFrame
            precondition(!win.isUndoEnabled && !win.isRedoEnabled)
            precondition(undoFrame.width >= 28 && redoFrame.width >= 28 && redoFrame.minX > undoFrame.maxX)

            // Verify Light & Dark appearance switch on editor controls preserves layout stability.
            win.appearance = NSAppearance(named: .darkAqua)
            win.layoutIfNeeded()
            precondition(win.undoButtonFrame == undoFrame && win.redoButtonFrame == redoFrame)
            win.appearance = NSAppearance(named: .aqua)
            win.layoutIfNeeded()
            precondition(win.undoButtonFrame == undoFrame && win.redoButtonFrame == redoFrame)
        }
    }

    worker.shutdown { error in precondition(error == nil); sem.signal() }
    precondition(sem.wait(timeout: .now() + 5) == .success && capture_budget_used() == 0)
}

// MARK: - UX03 inline annotation test host

private final class FakeInlineHost {
    private(set) var version: UInt64 = 0
    private(set) var states: [[InlineAnnotation]] = [[]]
    private var cursor = 0
    private var size: PixelSize?
    private var source = Data()
    private var pendingOpen: (() -> Void)?
    private(set) var openRequests = 0
    private(set) var editDrawings: [Drawing] = []
    var autoCompleteOpen = true
    // Queue and failure injection for output-revocation and callback-timing tests.
    var deferEdits = false
    private(set) var pendingEdits: [(version: UInt64, drawing: Drawing, completion: (Result<InlineSnapshot, Error>) -> Void)] = []
    private var failNextEdit: Error?
    var editRequests = 0

    var annotations: [InlineAnnotation] { states[cursor] }

    private func snapshot() -> InlineSnapshot {
        let current = states[cursor]
        let frame = EditorFrame(
            size: size!, version: version, pixels: source,
            layers: current.map { UInt8($0.kind.command) }, assumedSRGB: false
        )
        return InlineSnapshot(frame: frame, annotations: current)
    }

    private func reindexed(_ items: [InlineAnnotation]) -> [InlineAnnotation] {
        items.enumerated().map { i, a in
            InlineAnnotation(index: i, kind: a.kind, rgba: a.rgba, width16: a.width16,
                             start: a.start, end: a.end, points: a.points,
                             fillRGBA: a.fillRGBA, aux: a.aux, text: a.text,
                             maskWidth: a.maskWidth, maskHeight: a.maskHeight, maskData: a.maskData)
        }
    }

    private func record(_ next: [InlineAnnotation]) {
        if cursor + 1 < states.count { states.removeSubrange((cursor + 1)...) }
        states.append(reindexed(next))
        cursor = states.count - 1
        version += 1
    }

    private func annotation(_ drawing: Drawing, kind: InlineTool, index: Int,
                            rgba: UInt32, width16: UInt32) -> InlineAnnotation? {
        let pts = drawing.points.map { InlinePoint($0) }
        switch kind {
        case .rectangle, .ellipse, .mosaic, .highlight, .step:
            guard pts.count == 2 else { return nil }
            let minX = min(pts[0].x16, pts[1].x16), maxX = max(pts[0].x16, pts[1].x16)
            let minY = min(pts[0].y16, pts[1].y16), maxY = max(pts[0].y16, pts[1].y16)
            guard maxX > minX, maxY > minY else { return nil }
            if kind == .step {
                guard maxX - minX == maxY - minY, (1...999).contains(drawing.aux) else { return nil }
            }
            if kind == .mosaic {
                guard (2...128).contains(drawing.aux) else { return nil }
            }
            return InlineAnnotation(index: index, kind: kind, rgba: rgba, width16: width16,
                                    start: InlinePoint(x16: minX, y16: minY),
                                    end: InlinePoint(x16: maxX, y16: maxY), points: [],
                                    fillRGBA: kind == .highlight ? drawing.fillRGBA : nil,
                                    aux: drawing.aux)
        case .line, .arrow:
            guard pts.count == 2, pts[0] != pts[1] else { return nil }
            return InlineAnnotation(index: index, kind: kind, rgba: rgba, width16: width16,
                                    start: pts[0], end: pts[1], points: [])
        case .pen:
            guard pts.count >= 2, zip(pts, pts.dropFirst()).allSatisfy({ $0 != $1 }) else { return nil }
            return InlineAnnotation(index: index, kind: .pen, rgba: rgba, width16: width16,
                                    start: pts.first!, end: pts.last!, points: pts)
        case .text:
            guard pts.count == 2, let text = drawing.text, !text.isEmpty,
                  let mask = drawing.mask, drawing.maskWidth > 0, drawing.maskHeight > 0,
                  mask.count == Int(drawing.maskWidth * drawing.maskHeight * 4),
                  (128...8192).contains(drawing.aux) else { return nil }
            let minX = min(pts[0].x16, pts[1].x16), maxX = max(pts[0].x16, pts[1].x16)
            let minY = min(pts[0].y16, pts[1].y16), maxY = max(pts[0].y16, pts[1].y16)
            guard maxX > minX, maxY > minY, minX % 16 == 0, minY % 16 == 0,
                  maxX - minX == Int64(drawing.maskWidth) * 16,
                  maxY - minY == Int64(drawing.maskHeight) * 16 else { return nil }
            return InlineAnnotation(index: index, kind: .text, rgba: rgba, width16: width16,
                                    start: InlinePoint(x16: minX, y16: minY),
                                    end: InlinePoint(x16: maxX, y16: maxY),
                                    points: [InlinePoint(x16: minX, y16: minY),
                                             InlinePoint(x16: maxX, y16: maxY)],
                                    fillRGBA: nil, aux: drawing.aux, text: text,
                                    maskWidth: Int(drawing.maskWidth), maskHeight: Int(drawing.maskHeight),
                                    maskData: mask)
        }
    }

    func open(rect: CGRect, completion: @escaping (Result<InlineSnapshot, Error>) -> Void) {
        openRequests += 1
        do {
            let pixelSize = try PixelSize(Int(rect.width), Int(rect.height))
            size = pixelSize
            var data = Data(count: pixelSize.bytes)
            data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                let pattern: [UInt8] = [90, 140, 190, 255]
                for i in 0..<raw.count { raw[i] = pattern[i % 4] }
            }
            source = data
            version = 0
            states = [[]]
            cursor = 0
            let ready = snapshot()
            if autoCompleteOpen {
                completion(.success(ready))
            } else {
                pendingOpen = { completion(.success(ready)) }
            }
        } catch {
            completion(.failure(error))
        }
    }

    func completeOpen() {
        let run = pendingOpen
        pendingOpen = nil
        run?()
    }

    func edit(version expected: UInt64, drawing: Drawing,
              completion: @escaping (Result<InlineSnapshot, Error>) -> Void) {
        editRequests += 1
        if deferEdits {
            pendingEdits.append((expected, drawing, completion))
            return
        }
        completeEdit(version: expected, drawing: drawing, completion: completion)
    }

    @discardableResult
    func completeNextEdit(fail: Error? = nil) -> Bool {
        guard !pendingEdits.isEmpty else { return false }
        let next = pendingEdits.removeFirst()
        failNextEdit = fail
        completeEdit(version: next.version, drawing: next.drawing, completion: next.completion)
        return true
    }

    func flushEdits(fail: Error? = nil) {
        deferEdits = false
        while completeNextEdit(fail: fail) {}
    }

    private func completeEdit(version expected: UInt64, drawing: Drawing,
                              completion: (Result<InlineSnapshot, Error>) -> Void) {
        editDrawings.append(drawing)
        if let error = failNextEdit {
            failNextEdit = nil
            completion(.failure(error))
            return
        }
        guard expected == version else {
            completion(.failure(CaptureFailure(Int32(SP_STALE))))
            return
        }
        switch drawing.command {
        case UInt32(SP_UNDO):
            guard cursor > 0 else {
                completion(.failure(CaptureFailure(Int32(SP_INVALID))))
                return
            }
            cursor -= 1
            version += 1
        case UInt32(SP_REDO):
            guard cursor + 1 < states.count else {
                completion(.failure(CaptureFailure(Int32(SP_INVALID))))
                return
            }
            cursor += 1
            version += 1
        case UInt32(SP_REMOVE):
            var next = states[cursor]
            guard Int(drawing.index) < next.count else {
                completion(.failure(CaptureFailure(Int32(SP_INVALID))))
                return
            }
            next.remove(at: Int(drawing.index))
            record(next)
        default:
            guard let kind = InlineTool(command: drawing.command) else {
                completion(.failure(CaptureFailure(Int32(SP_INVALID))))
                return
            }
            if drawing.index == UInt32.max {
                guard let item = annotation(drawing, kind: kind, index: states[cursor].count,
                                            rgba: drawing.rgba, width16: drawing.width16) else {
                    completion(.failure(CaptureFailure(Int32(SP_INVALID))))
                    return
                }
                record(states[cursor] + [item])
            } else {
                var next = states[cursor]
                let idx = Int(drawing.index)
                guard idx < next.count, next[idx].kind == kind else {
                    completion(.failure(CaptureFailure(Int32(SP_INVALID))))
                    return
                }
                var effective = drawing
                if kind == .text, effective.mask == nil {
                    // mask_len == 0 reuse path: moving text keeps the stored mask.
                    guard next[idx].text == effective.text,
                          Int64(next[idx].maskWidth) * 16 == max(effective.points[0].x16, effective.points[1].x16)
                            - min(effective.points[0].x16, effective.points[1].x16),
                          Int64(next[idx].maskHeight) * 16 == max(effective.points[0].y16, effective.points[1].y16)
                            - min(effective.points[0].y16, effective.points[1].y16) else {
                        completion(.failure(CaptureFailure(Int32(SP_INVALID))))
                        return
                    }
                    effective.mask = next[idx].maskData
                    effective.maskWidth = UInt32(next[idx].maskWidth)
                    effective.maskHeight = UInt32(next[idx].maskHeight)
                }
                guard let item = annotation(effective, kind: kind, index: idx,
                                            rgba: drawing.rgba, width16: drawing.width16) else {
                    completion(.failure(CaptureFailure(Int32(SP_INVALID))))
                    return
                }
                next[idx] = item
                record(next)
            }
        }
        completion(.success(snapshot()))
    }
}

private func inlineMouse(_ type: NSEvent.EventType, at pt: CGPoint,
                         flags: NSEvent.ModifierFlags = [], clickCount: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(
        with: type, location: pt, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
        context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1
    )!
}

private func inlineClick(_ view: SelectionView, at pt: CGPoint, clickCount: Int = 1) {
    view.mouseDown(with: inlineMouse(.leftMouseDown, at: pt, clickCount: clickCount))
    view.mouseUp(with: inlineMouse(.leftMouseUp, at: pt, clickCount: clickCount))
}

private func inlineDrag(_ view: SelectionView, from a: CGPoint, to b: CGPoint,
                        flags: NSEvent.ModifierFlags = [], steps: Int = 2) {
    view.mouseDown(with: inlineMouse(.leftMouseDown, at: a, flags: flags))
    for i in 1...max(1, steps) {
        let t = CGFloat(i) / CGFloat(max(1, steps))
        let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        view.mouseDragged(with: inlineMouse(.leftMouseDragged, at: p, flags: flags))
    }
    view.mouseUp(with: inlineMouse(.leftMouseUp, at: b, flags: flags))
}

private func makeInlineView(assumed: Bool = false) throws -> (SelectionView, FakeInlineHost, Display) {
    let viewSize = CGSize(width: 1280, height: 720)
    let frozen = try makeSyntheticUX02Frame(width: 2560, height: 1440, assumedSRGB: assumed)
    let spec = try DesktopLayout.normalize([
        DesktopLayout.RawScreen(id: 1, appKitFrame: CGRect(origin: .zero, size: viewSize),
                                uprightWidth: 2560, uprightHeight: 1440, rotationDegrees: 0)
    ])[0]
    let display = Display(id: 1, size: spec.nativePixels, frame: spec.appKitFrame, spec: spec, totalDisplays: 1)
    let view = SelectionView(frame: CGRect(origin: .zero, size: viewSize))
    let host = FakeInlineHost()
    view.install(frozen, scale: 2, scrollPrecheck: { px in
        if case .rejected(let msg) = ScrollCapturePrecheck.validate(
            selectionPixels: px, display: display, usableFrame: CGRect(origin: .zero, size: viewSize)
        ) { return msg }
        return nil
    })
    view.inlineOpen = { rect, completion in host.open(rect: rect, completion: completion) }
    view.inlineEdit = { version, drawing, completion in
        host.edit(version: version, drawing: drawing, completion: completion)
    }
    return (view, host, display)
}

private func expectedInlinePoint(_ p: CGPoint, in sel: CGRect, cropW: Int, cropH: Int) -> InlinePoint {
    let fx = Double((p.x - sel.minX) / sel.width)
    let fy = Double((sel.maxY - p.y) / sel.height)
    return InlinePoint(x16: Int64((fx * Double(cropW) * 16).rounded()),
                       y16: Int64((fy * Double(cropH) * 16).rounded()))
}

private func viewPoint(of p: InlinePoint, in sel: CGRect, cropW: Int, cropH: Int) -> CGPoint {
    CGPoint(
        x: sel.minX + CGFloat(Double(p.x16) / 16.0) / CGFloat(cropW) * sel.width,
        y: sel.maxY - CGFloat(Double(p.y16) / 16.0) / CGFloat(cropH) * sel.height
    )
}

private func testInlineToolbarAndFirstStroke() throws {
    let light = NSAppearance(named: .aqua)!
    for lang in AppLanguage.allCases {
        try L10n.withLanguage(lang) {
            try autoreleasepool {
                let (view, _, _) = try makeInlineView()
                view.appearance = light
                var picks = [(CGRect, Destination)]()
                view.confirmInline = { picks.append(($0, $1)) }
                view.confirm = { picks.append(($0, $1)) }
                ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
                let sel = view.selectedViewRect!
                let px = view.selectedPixels!
                precondition(px == CGRect(x: 840, y: 624, width: 434, height: 296))
                precondition(view.toolbarColorBar == nil && view.toolbarWidthBar == nil)

                // Selecting a tool shows its properties and keeps selection handles adjustable before the first stroke.
                view.keyDown(with: ux02Key(UInt16(kVK_ANSI_3), chars: "3"))
                precondition(view.activeToolForTest == .arrow)
                precondition(view.toolbarColorBar != nil && view.toolbarWidthBar != nil)
                precondition(view.toolbarButton(id: "toolArrow")!.buttonRole == .toolToggle(selected: true))
                precondition(view.selectedViewRect == sel)
                let se = CGPoint(x: sel.maxX, y: sel.minY)
                inlineDrag(view, from: se, to: CGPoint(x: se.x + 10, y: se.y + 10), steps: 1)
                precondition(view.selectedPixels != px)
                precondition(view.activeToolForTest == .arrow)
                view.reset()

                // First stroke: waiting for the async worker handoff keeps the frozen frame until the snapshot arrives.
                let (view2, host2, _) = try makeInlineView(assumed: true)
                var picks2 = [(CGRect, Destination)]()
                view2.confirmInline = { picks2.append(($0, $1)) }
                host2.autoCompleteOpen = false
                ux02Drag(view2, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
                let sel2 = view2.selectedViewRect!
                precondition(view2.selectedPixels == px)
                view2.keyDown(with: ux02Key(UInt16(kVK_ANSI_3), chars: "3"))
                let bar2 = view2.toolbarFrame!
                let start = CGPoint(x: 470, y: 370)
                let end = CGPoint(x: 600, y: 320)
                view2.mouseDown(with: inlineMouse(.leftMouseDown, at: start))
                view2.mouseDragged(with: inlineMouse(.leftMouseDragged, at: CGPoint(x: 520, y: 350)))
                view2.mouseDragged(with: inlineMouse(.leftMouseDragged, at: end))
                view2.mouseUp(with: inlineMouse(.leftMouseUp, at: end))
                precondition(host2.openRequests == 1)
                precondition(view2.inlineActiveForTest && !view2.inlineReadyForTest)
                precondition(view2.hasFrozenReferenceForTest, "Frozen frame must live until the compact handoff succeeds")
                // Return before completion is deferred until the pending stroke commits.
                view2.keyDown(with: ux02Key(36, chars: "\r"))
                precondition(picks2.isEmpty)

                host2.completeOpen()
                precondition(view2.inlineReadyForTest)
                precondition(!view2.hasFrozenReferenceForTest, "Full-screen frozen reference must be released on entering inline annotation")
                precondition(view2.inlinePreviewImageForTest != nil && view2.inlineBaseImageForTest != nil)
                precondition(view2.inlineAnnotationsForTest.count == 1)
                let arrow = view2.inlineAnnotationsForTest[0]
                precondition(arrow.kind == .arrow && arrow.index == 0)
                // No first-stroke jump: pointer coordinates map exactly to crop-local 1/16 px and geometry/selection stay put.
                precondition(arrow.start == expectedInlinePoint(start, in: sel2, cropW: 434, cropH: 296))
                precondition(arrow.end == expectedInlinePoint(end, in: sel2, cropW: 434, cropH: 296))
                precondition(view2.selectedViewRect == sel2)
                precondition(view2.toolbarFrame == bar2, "Toolbar position must stay stable through the first stroke")
                precondition(view2.inlineSelectedIndexForTest == 0)
                precondition(view2.inlineHistoryCounts.undo == 1 && view2.inlineHistoryCounts.redo == 0)
                precondition(picks2.count == 1 && picks2[0].1 == .copy && picks2[0].0 == px)
                // Simulate a copy failure: objects stay and editing resumes for retry.
                view2.inlineOutputFailed(L10n.inlineCopyFailed("simulated-copy"))
                precondition(view2.inlineAnnotationsForTest.count == 1)
                // Undo/redo reuse the shared history and keep buttons enabled in place.
                let undoBtn = view2.toolbarButton(id: "undo")!
                let redoBtn = view2.toolbarButton(id: "redo")!
                precondition(undoBtn.isEnabled && !redoBtn.isEnabled)
                undoBtn.performClick(nil)
                precondition(view2.inlineAnnotationsForTest.isEmpty)
                precondition(view2.inlineHistoryCounts == (0, 1))
                precondition(!view2.toolbarButton(id: "undo")!.isEnabled && view2.toolbarButton(id: "redo")!.isEnabled)
                view2.toolbarButton(id: "redo")!.performClick(nil)
                precondition(view2.inlineAnnotationsForTest.count == 1)
                precondition(view2.inlineHistoryCounts == (1, 0))

                // After locking, selection resize/move gestures no longer alter the crop.
                view2.keyDown(with: ux02Key(53)) // deselect object
                view2.keyDown(with: ux02Key(53)) // deactivate tool -> pointer mode
                precondition(view2.activeToolForTest == nil)
                let beforePx = view2.selectedPixels!
                inlineDrag(view2, from: CGPoint(x: 540, y: 290), to: CGPoint(x: 500, y: 340), steps: 1)
                precondition(view2.selectedPixels == beforePx)
                precondition(view2.inlineAnnotationsForTest.count == 1)

                // Assumed-sRGB notice is never hidden, including retry notices.
                view2.inlineOutputFailed(L10n.inlineCopyFailed("simulated"))
                let notice = view2.noticeTextDisplayed ?? ""
                assertSingleLanguage(notice, language: lang, context: "inlineFailureNotice")
                precondition(notice.contains(L10n.noticeAssumedSrgb))
                precondition(notice.contains("simulated"))
                precondition(view2.inlineAnnotationsForTest.count == 1)
                // Failure resets confirmation so Return retries with preserved objects.
                view2.keyDown(with: ux02Key(36, chars: "\r"))
                precondition(picks2.count == 2 && picks2[1].1 == .copy)
                view2.reset()
            }
        }
    }
    precondition(capture_budget_used() == 0)
}

private func testInlineObjectEditingAndConstraints() throws {
    let (view, host, _) = try makeInlineView()
    var picks = [(CGRect, Destination)]()
    view.confirmInline = { picks.append(($0, $1)) }
    ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
    let sel = view.selectedViewRect!
    view.keyDown(with: ux02Key(UInt16(kVK_ANSI_3), chars: "3"))
    let a = CGPoint(x: 470, y: 370), b = CGPoint(x: 600, y: 330)
    inlineDrag(view, from: a, to: b)
    precondition(view.inlineAnnotationsForTest.count == 1)
    let arrow0 = view.inlineAnnotationsForTest[0]
    precondition(host.annotations.count == 1)

    // Endpoint drag with Shift snaps the arrow to a horizontal direction and fixes the opposite endpoint.
    let endView = viewPoint(of: arrow0.end, in: sel, cropW: 434, cropH: 296)
    let endTarget = CGPoint(x: endView.x + 60, y: endView.y + 18)
    inlineDrag(view, from: endView, to: endTarget, flags: .shift)
    precondition(view.inlineAnnotationsForTest.count == 1)
    let arrow1 = view.inlineAnnotationsForTest[0]
    precondition(arrow1.start == arrow0.start)
    precondition(arrow1.end != arrow0.end)
    precondition(arrow1.end.y16 == arrow1.start.y16, "Shift endpoint drag must snap to 45-degree increments")
    precondition(view.inlineHistoryCounts.undo == 2)

    // Undo restores the endpoint; redo reapplies it (button and keyboard paths).
    view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
    precondition(view.inlineAnnotationsForTest[0].end == arrow0.end)
    precondition(view.inlineHistoryCounts == (1, 1))
    view.keyDown(with: ux02Key(6, chars: "z", flags: [.command, .shift]))
    precondition(view.inlineAnnotationsForTest[0].end == arrow1.end)

    // Moving the start endpoint keeps the end fixed.
    let startView = viewPoint(of: arrow1.start, in: sel, cropW: 434, cropH: 296)
    inlineDrag(view, from: startView, to: CGPoint(x: startView.x + 18, y: startView.y - 12))
    let arrow2 = view.inlineAnnotationsForTest[0]
    precondition(arrow2.start != arrow1.start && arrow2.end == arrow1.end)

    // Dragging the body with Shift constrains movement to one axis.
    let mid0 = CGPoint(x: (viewPoint(of: arrow2.start, in: sel, cropW: 434, cropH: 296).x
                         + viewPoint(of: arrow2.end, in: sel, cropW: 434, cropH: 296).x) / 2,
                       y: (viewPoint(of: arrow2.start, in: sel, cropW: 434, cropH: 296).y
                         + viewPoint(of: arrow2.end, in: sel, cropW: 434, cropH: 296).y) / 2)
    inlineDrag(view, from: mid0, to: CGPoint(x: mid0.x - 24, y: mid0.y + 12), flags: .shift)
    let arrow3 = view.inlineAnnotationsForTest[0]
    let dx = arrow3.start.x16 - arrow2.start.x16
    let dy = arrow3.start.y16 - arrow2.start.y16
    precondition((dx == 0) != (dy == 0), "Shift body drag must constrain to a single axis")
    precondition(arrow3.end.x16 - arrow2.end.x16 == dx && arrow3.end.y16 - arrow2.end.y16 == dy)

    // Switching tools still lets clicks select existing objects instead of creating new ones.
    view.keyDown(with: ux02Key(UInt16(kVK_ANSI_2), chars: "2")) // line tool
    precondition(view.activeToolForTest == .line)
    let mid3 = CGPoint(x: (viewPoint(of: arrow3.start, in: sel, cropW: 434, cropH: 296).x
                         + viewPoint(of: arrow3.end, in: sel, cropW: 434, cropH: 296).x) / 2,
                       y: (viewPoint(of: arrow3.start, in: sel, cropW: 434, cropH: 296).y
                         + viewPoint(of: arrow3.end, in: sel, cropW: 434, cropH: 296).y) / 2)
    view.mouseDown(with: inlineMouse(.leftMouseDown, at: mid3))
    view.mouseUp(with: inlineMouse(.leftMouseUp, at: mid3))
    precondition(view.inlineAnnotationsForTest.count == 1 && view.inlineSelectedIndexForTest == 0)

    // Blank area with an active tool creates a new object.
    inlineDrag(view, from: CGPoint(x: 445, y: 285), to: CGPoint(x: 500, y: 285))
    precondition(view.inlineAnnotationsForTest.count == 2)
    precondition(view.inlineAnnotationsForTest[1].kind == .line && view.inlineSelectedIndexForTest == 1)

    // Rectangle corner resize with Shift creates a square; Delete removes; undo restores.
    view.keyDown(with: ux02Key(UInt16(kVK_ANSI_1), chars: "1"))
    inlineDrag(view, from: CGPoint(x: 450, y: 330), to: CGPoint(x: 520, y: 380))
    precondition(view.inlineAnnotationsForTest.count == 3)
    let rectIndex = view.inlineSelectedIndexForTest!
    let rect = view.inlineAnnotationsForTest.first { $0.index == rectIndex }!
    precondition(rect.kind == .rectangle)
    let tl = viewPoint(of: InlinePoint(x16: rect.bounds.minX, y16: rect.bounds.minY),
                       in: sel, cropW: 434, cropH: 296)
    let beforeRect = host.annotations.first { $0.index == rectIndex }!
    inlineDrag(view, from: tl, to: CGPoint(x: tl.x + 24, y: tl.y - 10), flags: .shift)
    let resized = view.inlineAnnotationsForTest.first { $0.index == rectIndex }!
    precondition(resized.end.x16 - resized.start.x16 == resized.end.y16 - resized.start.y16)
    precondition(resized != beforeRect)
    view.keyDown(with: ux02Key(51)) // delete
    precondition(view.inlineAnnotationsForTest.count == 2)
    precondition(view.inlineSelectedIndexForTest == nil)
    precondition(view.toolbarButton(id: "delete")!.isEnabled == false)
    view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
    precondition(view.inlineAnnotationsForTest.count == 3)
    precondition(view.inlineAnnotationsForTest.first { $0.index == rectIndex }!.end == resized.end)

    // reset releases all inline state and a fresh capture never inherits old objects.
    view.reset()
    precondition(!view.inlineActiveForTest && view.inlineAnnotationsForTest.isEmpty)
    precondition(view.inlineBaseImageForTest == nil && view.inlinePreviewImageForTest == nil)
    precondition(view.activeToolForTest == nil)

    let (view2, host2, _) = try makeInlineView()
    ux02Drag(view2, from: CGPoint(x: 500, y: 260), to: CGPoint(x: 717, y: 408))
    view2.keyDown(with: ux02Key(UInt16(kVK_ANSI_3), chars: "3"))
    inlineDrag(view2, from: CGPoint(x: 540, y: 360), to: CGPoint(x: 650, y: 330))
    precondition(view2.inlineAnnotationsForTest.count == 1)
    precondition(host2.annotations.count == 1 && host2.annotations[0].kind == .arrow)
    // Old fake host state was not touched by the fresh capture.
    view2.reset()
    precondition(capture_budget_used() == 0)
}

private func testInlineUX04Tools() throws {
    // Native text mask: system font fallback for Chinese, LastResort missing glyph, size guard.
    let zhMask = try TextMask.make(text: "中文 A", fontSize: 20)
    precondition(zhMask.width > 0 && zhMask.height > 0 && zhMask.data.count == zhMask.width * zhMask.height * 4)
    precondition(zhMask.data.withUnsafeBytes { raw in
        let b = raw.bindMemory(to: UInt8.self)
        var covered = false, clean = true
        for i in stride(from: 0, to: b.count, by: 4) {
            if b[i + 3] > 0 { covered = true } else if b[i] != 0 || b[i + 1] != 0 || b[i + 2] != 0 { clean = false }
        }
        return covered && clean
    })
    do {
        _ = try TextMask.make(text: String(UnicodeScalar(0x10FFFF)!), fontSize: 20)
        preconditionFailure("unassigned scalar must be rejected as missing glyph, not tofu")
    } catch TextMaskFailure.missingGlyph {} catch { preconditionFailure("unexpected error \(error)") }
    do {
        _ = try TextMask.make(text: String(repeating: "M", count: 200), fontSize: 512)
        preconditionFailure("oversized text must be rejected")
    } catch TextMaskFailure.tooLarge {} catch { preconditionFailure("unexpected error \(error)") }
    precondition(!TextMask.fontName(size: 20).isEmpty)

    // Ellipse, highlighter, and mosaic creation / move / resize / undo-redo.
    try autoreleasepool {
        let (view, _, _) = try makeInlineView()
        view.confirmInline = { _, _ in }
        ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
        let sel = view.selectedViewRect!
        // Ellipse (tool 5): drag, move, shift-resize, undo/redo.
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_5), chars: "5"))
        precondition(view.activeToolForTest == .ellipse)
        inlineDrag(view, from: CGPoint(x: 450, y: 360), to: CGPoint(x: 520, y: 310))
        precondition(view.inlineAnnotationsForTest.count == 1)
        let ell0 = view.inlineAnnotationsForTest[0]
        precondition(ell0.kind == .ellipse && ell0.fillRGBA == nil)
        let ellCenter = viewPoint(of: InlinePoint(x16: (ell0.start.x16 + ell0.end.x16) / 2,
                                                   y16: (ell0.start.y16 + ell0.end.y16) / 2),
                                  in: sel, cropW: 434, cropH: 296)
        inlineDrag(view, from: ellCenter, to: CGPoint(x: ellCenter.x - 24, y: ellCenter.y + 16))
        let ell1 = view.inlineAnnotationsForTest[0]
        precondition(ell1.start != ell0.start && ell1.kind == .ellipse)
        let corner = viewPoint(of: InlinePoint(x16: ell1.bounds.minX, y16: ell1.bounds.minY),
                               in: sel, cropW: 434, cropH: 296)
        inlineDrag(view, from: corner, to: CGPoint(x: corner.x + 30, y: corner.y - 12), flags: .shift)
        let ell2 = view.inlineAnnotationsForTest[0]
        precondition(ell2 != ell1 && ell2.end.x16 - ell2.start.x16 == ell2.end.y16 - ell2.start.y16)
        view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
        precondition(view.inlineAnnotationsForTest[0].end == ell1.end)
        view.keyDown(with: ux02Key(6, chars: "z", flags: [.command, .shift]))
        precondition(view.inlineAnnotationsForTest[0].end == ell2.end)
        // Edge clipping: dragging far outside clamps to the crop.
        let ellCenter2 = viewPoint(of: InlinePoint(x16: (ell2.start.x16 + ell2.end.x16) / 2,
                                                    y16: (ell2.start.y16 + ell2.end.y16) / 2),
                                   in: sel, cropW: 434, cropH: 296)
        inlineDrag(view, from: ellCenter2, to: CGPoint(x: sel.maxX + 300, y: sel.maxY + 200))
        let ell3 = view.inlineAnnotationsForTest[0]
        precondition(ell3.bounds.maxX <= 434 * 16 && ell3.bounds.maxY <= 296 * 16)
        precondition(ell3.bounds.minX >= 0 && ell3.bounds.minY >= 0)
        view.reset()
        precondition(view.inlineAnnotationsForTest.isEmpty)
    }
    try autoreleasepool {
        let (view, _, _) = try makeInlineView()
        view.confirmInline = { _, _ in }
        ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
        let sel = view.selectedViewRect!
        // Highlighter (tool 9): translucent fill/stroke and optional stroke, preserved through edits.
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_9), chars: "9"))
        precondition(view.activeToolForTest == .highlight)
        inlineDrag(view, from: CGPoint(x: 450, y: 350), to: CGPoint(x: 560, y: 300))
        let hl0 = view.inlineAnnotationsForTest[0]
        precondition(hl0.kind == .highlight && hl0.fillRGBA != nil)
        precondition((hl0.rgba & 0xff) == 0xb3 && (hl0.fillRGBA! & 0xff) == 0x66)
        let hc = viewPoint(of: InlinePoint(x16: (hl0.start.x16 + hl0.end.x16) / 2,
                                           y16: (hl0.start.y16 + hl0.end.y16) / 2),
                           in: sel, cropW: 434, cropH: 296)
        inlineDrag(view, from: hc, to: CGPoint(x: hc.x + 20, y: hc.y + 20))
        let hl1 = view.inlineAnnotationsForTest[0]
        precondition(hl1.fillRGBA == hl0.fillRGBA && hl1.rgba == hl0.rgba)
        view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
        precondition(view.inlineAnnotationsForTest[0].start == hl0.start)
        view.keyDown(with: ux02Key(6, chars: "z", flags: [.command, .shift]))
        precondition(view.inlineAnnotationsForTest[0].start == hl1.start)
        // Mosaic (tool 6): explicit non-redaction warning and aligned block size.
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_6), chars: "6"))
        precondition(view.activeToolForTest == .mosaic)
        precondition((view.inlineNoticeForTest ?? "").contains(L10n.mosaicNotRedaction))
        inlineDrag(view, from: CGPoint(x: 455, y: 285), to: CGPoint(x: 520, y: 275))
        let mos = view.inlineAnnotationsForTest.first { $0.kind == .mosaic }!
        precondition(mos.aux == 12)
        precondition((view.inlineNoticeForTest ?? "").contains(L10n.mosaicNotRedaction))
        view.reset()
    }

    // Step numbering: continuous placement, undo/redo derivation, move, double-click edit, 999 limit.
    try autoreleasepool {
        let (view, _, _) = try makeInlineView()
        var picks: [(CGRect, Destination)] = []
        view.confirmInline = { picks.append(($0, $1)) }
        ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
        let sel = view.selectedViewRect!
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_8), chars: "8"))
        precondition(view.activeToolForTest == .step)
        let p1 = CGPoint(x: 480, y: 350), p2 = CGPoint(x: 540, y: 340), p3 = CGPoint(x: 600, y: 330)
        inlineClick(view, at: p1)
        inlineClick(view, at: p2)
        inlineClick(view, at: p3)
        precondition(view.inlineAnnotationsForTest.map(\.aux) == [1, 2, 3])
        precondition(view.inlineNextStepForTest() == 4)
        view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
        precondition(view.inlineAnnotationsForTest.map(\.aux) == [1, 2])
        precondition(view.inlineNextStepForTest() == 3)
        view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
        precondition(view.inlineAnnotationsForTest.map(\.aux) == [1])
        precondition(view.inlineNextStepForTest() == 2)
        view.keyDown(with: ux02Key(6, chars: "z", flags: [.command, .shift]))
        precondition(view.inlineAnnotationsForTest.map(\.aux) == [1, 2])
        precondition(view.inlineNextStepForTest() == 3)
        view.keyDown(with: ux02Key(6, chars: "z", flags: [.command, .shift]))
        precondition(view.inlineAnnotationsForTest.map(\.aux) == [1, 2, 3])
        precondition(view.inlineNextStepForTest() == 4)

        // Moving a step does not consume or change a number.
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_1), chars: "1")) // switch tool so clicks select/move existing step
        let step2 = view.inlineAnnotationsForTest[1]
        let c2 = viewPoint(of: InlinePoint(x16: (step2.start.x16 + step2.end.x16) / 2,
                                           y16: (step2.start.y16 + step2.end.y16) / 2),
                           in: sel, cropW: 434, cropH: 296)
        inlineDrag(view, from: c2, to: CGPoint(x: c2.x + 18, y: c2.y - 10))
        precondition(view.inlineAnnotationsForTest.map(\.aux) == [1, 2, 3])
        precondition(view.inlineAnnotationsForTest[1].start != step2.start)
        precondition(view.inlineNextStepForTest() == 4)

        // Double-click edits only that step and never triggers pin.
        let c2m = viewPoint(of: InlinePoint(x16: (view.inlineAnnotationsForTest[1].start.x16 + view.inlineAnnotationsForTest[1].end.x16) / 2,
                                            y16: (view.inlineAnnotationsForTest[1].start.y16 + view.inlineAnnotationsForTest[1].end.y16) / 2),
                            in: sel, cropW: 434, cropH: 296)
        inlineClick(view, at: c2m, clickCount: 2)
        precondition(view.inlineEditorActiveForTest)
        view.inlineCommitEditorForTest("7")
        precondition(view.inlineAnnotationsForTest.map(\.aux) == [1, 7, 3])
        precondition(view.inlineNextStepForTest() == 8)
        precondition(picks.isEmpty, "double-click step must not trigger pin")

        // 999 is accepted; >999 is explicitly rejected without wrap.
        let c1 = viewPoint(of: InlinePoint(x16: (view.inlineAnnotationsForTest[0].start.x16 + view.inlineAnnotationsForTest[0].end.x16) / 2,
                                           y16: (view.inlineAnnotationsForTest[0].start.y16 + view.inlineAnnotationsForTest[0].end.y16) / 2),
                           in: sel, cropW: 434, cropH: 296)
        inlineClick(view, at: c1, clickCount: 2)
        precondition(view.inlineEditorActiveForTest)
        view.inlineCommitEditorForTest("999")
        precondition(view.inlineAnnotationsForTest.map(\.aux) == [999, 7, 3])
        precondition(view.inlineNextStepForTest() == nil)
        let before = view.inlineAnnotationsForTest.count
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_8), chars: "8")) // step tool: adding at 999 must be rejected
        inlineClick(view, at: CGPoint(x: 460, y: 320))
        precondition(view.inlineAnnotationsForTest.count == before)
        precondition((view.inlineNoticeForTest ?? "").contains(L10n.stepLimitReached))
        let c999 = viewPoint(of: InlinePoint(x16: (view.inlineAnnotationsForTest[0].start.x16 + view.inlineAnnotationsForTest[0].end.x16) / 2,
                                             y16: (view.inlineAnnotationsForTest[0].start.y16 + view.inlineAnnotationsForTest[0].end.y16) / 2),
                             in: sel, cropW: 434, cropH: 296)
        inlineClick(view, at: c999, clickCount: 2)
        precondition(view.inlineEditorActiveForTest)
        view.inlineCommitEditorForTest("1000")
        precondition(view.inlineAnnotationsForTest.map(\.aux) == [999, 7, 3])
        precondition((view.inlineNoticeForTest ?? "").contains(L10n.stepLimitReached))
        // Invalid non-numeric/zero step number is rejected too.
        inlineClick(view, at: c999, clickCount: 2)
        precondition(view.inlineEditorActiveForTest)
        view.inlineCommitEditorForTest("0")
        precondition(view.inlineAnnotationsForTest.map(\.aux) == [999, 7, 3])
        precondition((view.inlineNoticeForTest ?? "").contains(L10n.stepInvalid))
        precondition(picks.isEmpty)
        view.reset()
    }

    // Text with Chinese input, mask persistence through undo/redo, double-click re-edit, move, clamp, overlong/missing glyph rejection.
    try autoreleasepool {
        let (view, host, _) = try makeInlineView()
        var picks: [(CGRect, Destination)] = []
        view.confirmInline = { picks.append(($0, $1)) }
        ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
        let sel = view.selectedViewRect!
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_7), chars: "7"))
        precondition(view.activeToolForTest == .text)
        let textPoint = CGPoint(x: 470, y: 360)
        inlineClick(view, at: textPoint)
        precondition(view.inlineEditorActiveForTest, "clicking with text tool opens the native text field")
        view.inlineCommitEditorForTest("你好 A")
        precondition(view.inlineAnnotationsForTest.count == 1)
        let t0 = view.inlineAnnotationsForTest[0]
        precondition(t0.kind == .text && t0.text == "你好 A" && t0.aux == 320)
        precondition(t0.maskWidth > 0 && t0.maskHeight > 0 && t0.maskData != nil)
        precondition(t0.start.x16 % 16 == 0 && t0.start.y16 % 16 == 0)
        precondition(t0.end.x16 - t0.start.x16 == Int64(t0.maskWidth) * 16)
        precondition(t0.end.y16 - t0.start.y16 == Int64(t0.maskHeight) * 16)
        let mask0 = t0.maskData!
        view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
        precondition(view.inlineAnnotationsForTest.isEmpty)
        view.keyDown(with: ux02Key(6, chars: "z", flags: [.command, .shift]))
        precondition(view.inlineAnnotationsForTest.count == 1)
        precondition(view.inlineAnnotationsForTest[0].maskData == mask0)
        let t1 = view.inlineAnnotationsForTest[0]

        // Double-click re-edits text in place without triggering pin.
        let center = viewPoint(of: InlinePoint(x16: (t1.start.x16 + t1.end.x16) / 2,
                                               y16: (t1.start.y16 + t1.end.y16) / 2),
                               in: sel, cropW: 434, cropH: 296)
        inlineClick(view, at: center, clickCount: 2)
        precondition(view.inlineEditorActiveForTest)
        view.inlineCommitEditorForTest("世界")
        precondition(view.inlineAnnotationsForTest.count == 1)
        let t2 = view.inlineAnnotationsForTest[0]
        precondition(t2.text == "世界" && t2.kind == .text && t2.maskData != nil)
        view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
        precondition(view.inlineAnnotationsForTest[0].text == "你好 A"
                     && view.inlineAnnotationsForTest[0].maskData == mask0)
        view.keyDown(with: ux02Key(6, chars: "z", flags: [.command, .shift]))
        precondition(view.inlineAnnotationsForTest[0].text == "世界")

        // Moving snaps to whole pixels, reuses the mask, and clamps at crop edges.
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_1), chars: "1")) // rectangle tool: clicking text selects/moves it
        let t2now = view.inlineAnnotationsForTest[0]
        let center2 = viewPoint(of: InlinePoint(x16: (t2now.start.x16 + t2now.end.x16) / 2,
                                                y16: (t2now.start.y16 + t2now.end.y16) / 2),
                                in: sel, cropW: 434, cropH: 296)
        inlineDrag(view, from: center2, to: CGPoint(x: center2.x + 23, y: center2.y + 13))
        let t3 = view.inlineAnnotationsForTest[0]
        precondition(t3.text == "世界" && t3.start.x16 != t2now.start.x16)
        precondition(t3.start.x16 % 16 == 0 && t3.start.y16 % 16 == 0, "moved text stays whole-pixel aligned")
        precondition((t3.maskData == t2now.maskData) || t3.maskWidth == t2now.maskWidth)
        let drawCount = host.editDrawings.count
        inlineDrag(view, from: viewPoint(of: InlinePoint(x16: (t3.start.x16 + t3.end.x16) / 2,
                                                        y16: (t3.start.y16 + t3.end.y16) / 2),
                                        in: sel, cropW: 434, cropH: 296),
                   to: CGPoint(x: sel.maxX + 400, y: sel.maxY + 300))
        let t4 = view.inlineAnnotationsForTest[0]
        precondition(t4.bounds.maxX <= 434 * 16 && t4.bounds.maxY <= 296 * 16)
        precondition(t4.bounds.minX >= 0 && t4.bounds.minY >= 0)
        if host.editDrawings.count > drawCount {
            precondition(host.editDrawings.last?.mask == nil, "move reuses mask instead of uploading a new one")
        }

        // Overlong text and missing glyphs reject commit without adding layers.
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_7), chars: "7"))
        inlineClick(view, at: CGPoint(x: 500, y: 300))
        precondition(view.inlineEditorActiveForTest)
        view.inlineCommitEditorForTest(String(repeating: "a", count: 257))
        precondition(view.inlineAnnotationsForTest.count == 1)
        precondition((view.inlineNoticeForTest ?? "").contains(L10n.textTooLong))
        inlineClick(view, at: CGPoint(x: 500, y: 300))
        precondition(view.inlineEditorActiveForTest)
        view.inlineCommitEditorForTest(String(UnicodeScalar(0x10FFFF)!))
        precondition(view.inlineAnnotationsForTest.count == 1)
        precondition((view.inlineNoticeForTest ?? "").contains(L10n.textMissingGlyph))
        inlineClick(view, at: CGPoint(x: 500, y: 300))
        precondition(view.inlineEditorActiveForTest)
        view.inlineCancelEditorForTest()
        precondition(!view.inlineEditorActiveForTest && view.inlineAnnotationsForTest.count == 1)
        precondition(picks.isEmpty, "text double-click must not trigger pin")
        view.reset()
    }

    // Fresh capture after reset never inherits old objects; new tools are in overflow menus.
    try autoreleasepool {
        let (view, _, _) = try makeInlineView()
        ux02Drag(view, from: CGPoint(x: 500, y: 260), to: CGPoint(x: 717, y: 408))
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_5), chars: "5"))
        inlineDrag(view, from: CGPoint(x: 560, y: 350), to: CGPoint(x: 650, y: 310))
        precondition(view.inlineAnnotationsForTest.count == 1 && view.inlineAnnotationsForTest[0].kind == .ellipse)
        let menu = view.overflowMenu()
        for tool in InlineTool.allCases {
            precondition(menu.items.contains {
                tool == .step ? $0.title.hasPrefix(L10n.toolStep) : $0.title == tool.title
            })
        }
        view.reset()
        let (fresh, freshHost, _) = try makeInlineView()
        precondition(fresh.inlineAnnotationsForTest.isEmpty)
        ux02Drag(fresh, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
        fresh.keyDown(with: ux02Key(UInt16(kVK_ANSI_8), chars: "8"))
        inlineClick(fresh, at: CGPoint(x: 520, y: 340))
        precondition(fresh.inlineAnnotationsForTest.count == 1)
        precondition(fresh.inlineAnnotationsForTest[0].kind == .step && fresh.inlineAnnotationsForTest[0].aux == 1)
        precondition(freshHost.annotations.count == 1)
        fresh.reset()
    }
    for lang in AppLanguage.allCases {
        L10n.withLanguage(lang) {
            assertSingleLanguage(L10n.toolEllipse, language: lang, context: "toolEllipse")
            assertSingleLanguage(L10n.toolMosaic, language: lang, context: "toolMosaic")
            assertSingleLanguage(L10n.toolText, language: lang, context: "toolText")
            assertSingleLanguage(L10n.toolStep, language: lang, context: "toolStep")
            assertSingleLanguage(L10n.toolHighlighter, language: lang, context: "toolHighlighter")
            assertSingleLanguage(L10n.mosaicNotRedaction, language: lang, context: "mosaicNotRedaction")
            assertSingleLanguage(L10n.textMissingGlyph, language: lang, context: "textMissingGlyph")
            assertSingleLanguage(L10n.textTooLarge, language: lang, context: "textTooLarge")
            assertSingleLanguage(L10n.textTooLong, language: lang, context: "textTooLong")
            assertSingleLanguage(L10n.stepLimitReached, language: lang, context: "stepLimitReached")
            assertSingleLanguage(L10n.stepInvalid, language: lang, context: "stepInvalid")
            assertSingleLanguage(L10n.editorTextHint, language: lang, context: "editorTextHint")
            assertSingleLanguage(L10n.toolName(12), language: lang, context: "toolName12")
        }
    }
    precondition(capture_budget_used() == 0)
}

private func testInlineFoldedToolbarAndMenus() throws {
    let viewH: CGFloat = 240, viewW: CGFloat = 320
    var frozen: Frozen? = try makeSyntheticUX02Frame(width: 640, height: 480, assumedSRGB: false)
    let view = SelectionView(frame: CGRect(x: 0, y: 0, width: viewW, height: viewH))
    view.install(frozen!, scale: 2)
    frozen = nil
    ux02Drag(view, from: CGPoint(x: 50, y: 70), to: CGPoint(x: 267, y: 200))
    view.keyDown(with: ux02Key(UInt16(kVK_ANSI_3), chars: "3"))
    precondition(view.toolbarDensity == .folded)
    precondition(view.toolbarIsFolded && view.toolbarColorBar == nil && view.toolbarWidthBar == nil)
    precondition(view.toolbarButton(id: "more") != nil)
    precondition(view.toolbarButton(id: "toolArrow")!.buttonRole == .toolToggle(selected: true))
    precondition(view.toolbarFrame!.width <= 304)
    let menu = view.overflowMenu()
    let lineItem = menu.items.first { $0.title == L10n.toolLine }!
    precondition(lineItem.state == .off)
    precondition(menu.items.contains { $0.title == L10n.editorColorGroupLabel })
    precondition(menu.items.contains { $0.title == L10n.editorWidthGroupLabel })
    let deleteItem = menu.items.first { $0.title == L10n.actionDeleteAnnotation }!
    precondition(!deleteItem.isEnabled && (deleteItem.toolTip ?? "").contains(L10n.reasonNoSelectedObject))
    _ = lineItem.target?.perform(lineItem.action, with: lineItem)
    precondition(view.activeToolForTest == .line)
    precondition(view.overflowMenu().items.first { $0.title == L10n.toolLine }!.state == .on)
    let colorItems = view.overflowMenu().items.filter { L10n.colorNames.contains($0.title) }
    precondition(colorItems.count == 6)
    _ = colorItems[2].target?.perform(colorItems[2].action, with: colorItems[2])
    precondition(view.overflowMenu().items.first { $0.title == L10n.colorNames[2] }!.state == .on)
    view.reset()
    precondition(capture_budget_used() == 0)
}

// MARK: - UX04.1 interaction regressions

private final class InlinePickBox {
    var picks: [(CGRect, Destination)] = []
}

private func commitCurrentInlineEditor(_ view: SelectionView) {
    // Simulates Return/blur without typing: the field's current value is committed.
    view.inlineCommitEditorForTest(view.inlineEditorValueForTest ?? "")
}

private func testInlineAnnotationShortcutMapping() throws {
    // Independent SDK constants: ANSI 5/6/7/8/9/equal are 23/22/26/28/25/24.
    check(kVK_ANSI_5 == 23 && kVK_ANSI_6 == 22 && kVK_ANSI_7 == 26 && kVK_ANSI_8 == 28
          && kVK_ANSI_9 == 25 && kVK_ANSI_Equal == 24, "ANSI SDK key code constants")
    let mapping: [(Int, InlineTool, String)] = [
        (kVK_ANSI_1, .rectangle, "toolRect"), (kVK_ANSI_2, .line, "toolLine"),
        (kVK_ANSI_3, .arrow, "toolArrow"), (kVK_ANSI_4, .pen, "toolPen"),
        (kVK_ANSI_5, .ellipse, "toolEllipse"), (kVK_ANSI_6, .mosaic, "toolMosaic"),
        (kVK_ANSI_7, .text, "toolText"), (kVK_ANSI_8, .step, "toolStep"),
        (kVK_ANSI_9, .highlight, "toolHighlight")
    ]
    for (code, expected, identifier) in mapping {
        try autoreleasepool {
            let (view, _, _) = try makeInlineView()
            ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
            view.keyDown(with: ux02Key(UInt16(code)))
            check(view.activeToolForTest == expected,
                  "key code \(code) selects \(expected), got \(String(describing: view.activeToolForTest))")
            let button = view.toolbarButton(id: identifier)
            check(button?.buttonRole == .toolToggle(selected: true), "toolbar \(identifier) selected")
            check(button?.toolTip?.contains("(\(expected.rawValue))") == true,
                  "toolbar tooltip shortcut for \(identifier): \(button?.toolTip ?? "nil")")
            let label = button?.accessibilityLabel() ?? ""
            if expected == .step {
                check(label.hasPrefix(expected.title) && label.contains("1"),
                      "toolbar accessibility label for toolStep: \(label)")
            } else {
                check(label == expected.title, "toolbar accessibility label for \(identifier): \(label)")
            }
            let menu = view.overflowMenu()
            let item = menu.items.first {
                expected == .step ? $0.title.hasPrefix(expected.title) : $0.title == expected.title
            }
            check(item?.state == .on, "overflow menu marks \(expected.title)")
            check(item?.keyEquivalent == "\(expected.rawValue)", "overflow menu shortcut for \(expected.title)")
            // Same key toggles off; "=" never switches tools.
            view.keyDown(with: ux02Key(UInt16(code)))
            check(view.activeToolForTest == nil, "same key toggles \(expected.title) off")
            view.keyDown(with: ux02Key(UInt16(code)))
            view.keyDown(with: ux02Key(UInt16(kVK_ANSI_Equal), chars: "="))
            check(view.activeToolForTest == expected, "= must not switch tools")
            view.reset()
        }
    }
    for (code, expected, _) in mapping {
        try autoreleasepool {
            let (view, host, _) = try makeInlineView()
            ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
            let previous: InlineTool = expected == .rectangle ? .arrow : .rectangle
            let previousCode = expected == .rectangle ? kVK_ANSI_3 : kVK_ANSI_1
            view.keyDown(with: ux02Key(UInt16(previousCode), chars: "\(previous.rawValue)"))
            check(view.activeToolForTest == previous, "\(previous) selected before switching")
            view.keyDown(with: ux02Key(UInt16(code)))
            check(view.activeToolForTest == expected, "switch \(previous) -> \(expected) via key code \(code)")
            if expected == .text {
                inlineClick(view, at: CGPoint(x: 470, y: 350))
                check(view.inlineEditorActiveForTest, "text key opens text editor")
                view.inlineCommitEditorForTest("A")
            } else if expected == .step {
                inlineClick(view, at: CGPoint(x: 520, y: 340))
            } else {
                let dx = CGFloat(code - kVK_ANSI_1) * 4
                inlineDrag(view, from: CGPoint(x: 450 + dx, y: 360), to: CGPoint(x: 470 + dx, y: 330))
            }
            check(view.inlineAnnotationsForTest.last?.kind == expected,
                  "key code \(code) draws \(expected), got \(String(describing: view.inlineAnnotationsForTest.last?.kind))")
            check(host.annotations.last?.kind == expected, "host received \(expected)")
            view.reset()
        }
    }
    check(AnnotationShortcut.tool(forKeyCode: UInt16(kVK_ANSI_Equal)) == nil, "= has no tool")
    check(AnnotationShortcut.tool(forKeyCode: UInt16(kVK_ANSI_5)) == .ellipse, "shared mapping 5 -> ellipse")
}

private func testInlineTextEditorProtectsOriginal() throws {
    let (view, _, _) = try makeInlineView()
    let box = InlinePickBox()
    view.confirmInline = { box.picks.append(($0, $1)) }
    ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
    let sel = view.selectedViewRect!
    view.keyDown(with: ux02Key(UInt16(kVK_ANSI_7), chars: "7"))
    check(view.activeToolForTest == .text, "7 selects text")
    inlineClick(view, at: CGPoint(x: 470, y: 360))
    check(view.inlineEditorActiveForTest, "text click opens editor")
    check(view.inlineEditorValueForTest == "", "new text field starts empty")
    check(view.inlineEditorAccessibilityLabelForTest == L10n.textEditorAccessibility,
          "new text field accessibility label")
    view.inlineCommitEditorForTest("你好 UX04")
    check(view.inlineAnnotationsForTest.count == 1, "text annotation added")
    guard let t0 = view.inlineAnnotationsForTest.first(where: { $0.kind == .text }) else {
        check(false, "text annotation missing")
        return
    }
    check(t0.text == "你好 UX04" && t0.aux == 320 && t0.maskData != nil, "text stored with mask and font size 320")
    let mask0 = t0.maskData
    let version0 = view.inlineVersionForTest
    let undo0 = view.inlineHistoryCounts.undo
    let redo0 = view.inlineHistoryCounts.redo
    // Switch to rectangle so the first click selects instead of opening the editor.
    view.keyDown(with: ux02Key(UInt16(kVK_ANSI_1), chars: "1"))
    let center = viewPoint(of: InlinePoint(x16: (t0.start.x16 + t0.end.x16) / 2,
                                           y16: (t0.start.y16 + t0.end.y16) / 2),
                           in: sel, cropW: 434, cropH: 296)
    // Full double-click sequence: click count 1 then click count 2.
    inlineClick(view, at: center, clickCount: 1)
    check(!view.inlineEditorActiveForTest, "single click only selects text")
    inlineClick(view, at: center, clickCount: 2)
    check(view.inlineEditorActiveForTest, "double-click opens text editor")
    check(view.inlineEditorValueForTest == "你好 UX04",
          "text editor starts with original text, got \(view.inlineEditorValueForTest ?? "nil")")
    check(view.inlineEditorValueForTest != "320", "text editor must not show the font-size number")
    check(view.inlineEditorAccessibilityLabelForTest == L10n.textEditorAccessibility,
          "text editor uses the text accessibility label, got \(view.inlineEditorAccessibilityLabelForTest ?? "nil")")
    // Digits, Return and Esc belong to the field/input method, never to tool shortcuts.
    for code in [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_Equal] {
        view.keyDown(with: ux02Key(UInt16(code)))
    }
    check(view.activeToolForTest == .rectangle, "digits while editing text must not switch tools")
    check(!view.performKeyEquivalent(with: ux02Key(6, chars: "z", flags: .command)),
          "command-Z while editing text stays with the field editor")
    view.keyDown(with: ux02Key(36, chars: "\r"))
    view.keyDown(with: ux02Key(53))
    check(view.inlineEditorActiveForTest, "overlay keyDown keeps the field open for Return/Esc")
    // Unchanged Return.
    commitCurrentInlineEditor(view)
    check(!view.inlineEditorActiveForTest, "Return closes the field")
    check(view.inlineAnnotationsForTest.first?.text == "你好 UX04"
          && view.inlineAnnotationsForTest.first?.maskData == mask0, "unchanged Return keeps text and mask")
    check(view.inlineVersionForTest == version0, "unchanged Return keeps document version")
    check(view.inlineHistoryCounts.undo == undo0 && view.inlineHistoryCounts.redo == redo0,
          "unchanged Return keeps undo depth")
    // Esc while editing.
    inlineClick(view, at: center, clickCount: 2)
    check(view.inlineEditorActiveForTest, "reopen text editor")
    view.inlineCancelEditorForTest()
    check(!view.inlineEditorActiveForTest, "Esc closes the field")
    check(view.inlineAnnotationsForTest.first?.text == "你好 UX04" && view.inlineVersionForTest == version0,
          "Esc keeps text and version")
    // Focus loss commits the unchanged value as a no-op.
    inlineClick(view, at: center, clickCount: 2)
    if let field = view.inlineEditorFieldForTest {
        view.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
    } else {
        check(false, "text field missing on blur")
    }
    check(!view.inlineEditorActiveForTest, "blur closes the field")
    check(view.inlineAnnotationsForTest.first?.text == "你好 UX04"
          && view.inlineAnnotationsForTest.first?.maskData == mask0
          && view.inlineVersionForTest == version0, "blur keeps text, mask and version")
    check(view.inlineHistoryCounts.undo == undo0 && view.inlineHistoryCounts.redo == redo0,
          "blur keeps undo depth")
    // Edit one character: one undo restores the original, redo restores the edit.
    inlineClick(view, at: center, clickCount: 2)
    view.inlineCommitEditorForTest("你好 UX05")
    check(view.inlineAnnotationsForTest.first?.text == "你好 UX05", "edited text committed")
    check(view.inlineHistoryCounts.undo == undo0 + 1, "edit increments undo depth once")
    view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
    check(view.inlineAnnotationsForTest.first?.text == "你好 UX04"
          && view.inlineAnnotationsForTest.first?.maskData == mask0, "one undo restores original text and mask")
    view.keyDown(with: ux02Key(6, chars: "z", flags: [.command, .shift]))
    check(view.inlineAnnotationsForTest.first?.text == "你好 UX05", "redo restores edited text")
    check(box.picks.isEmpty, "text editing must not trigger pin or output")
    view.reset()
}

private func testInlineStepDoubleClickAndPreview() throws {
    let (view, _, _) = try makeInlineView()
    let box = InlinePickBox()
    view.confirmInline = { box.picks.append(($0, $1)) }
    ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
    let sel = view.selectedViewRect!
    view.keyDown(with: ux02Key(UInt16(kVK_ANSI_8), chars: "8"))
    check(view.activeToolForTest == .step, "8 selects step")
    let freshLabel = view.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? ""
    check(freshLabel.contains("1"), "step preview starts at 1, got \(freshLabel)")
    let p1 = CGPoint(x: 480, y: 350), p2 = CGPoint(x: 540, y: 340)
    inlineClick(view, at: p1)
    check(view.inlineAnnotationsForTest.map(\.aux) == [1], "first step placed")
    let label2 = view.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? ""
    check(label2.contains("2"), "step preview shows 2 after placing 1, got \(label2)")
    let icon2 = view.toolbarButton(id: "toolStep")?.image?.tiffRepresentation
    inlineClick(view, at: p2)
    check(view.inlineAnnotationsForTest.map(\.aux) == [1, 2], "second step placed")
    let label3 = view.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? ""
    check(label3.contains("3"), "step preview shows 3 after placing 1,2, got \(label3)")
    let icon3 = view.toolbarButton(id: "toolStep")?.image?.tiffRepresentation
    check(icon2 != nil && icon3 != nil && icon2 != icon3, "step tool icon reflects the next number")
    let menuTitle = view.overflowMenu().items.first { $0.title.hasPrefix(L10n.toolStep) }?.title ?? ""
    check(menuTitle.contains("3"), "overflow menu shows the next number, got \(menuTitle)")
    view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
    check(view.inlineAnnotationsForTest.map(\.aux) == [1], "undo leaves [1]")
    check((view.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("2"),
          "step preview shows 2 after undo")
    view.keyDown(with: ux02Key(6, chars: "z", flags: [.command, .shift]))
    check(view.inlineAnnotationsForTest.map(\.aux) == [1, 2], "redo restores [1,2]")
    check((view.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("3"),
          "step preview shows 3 after redo")

    // Keep the step tool active: hit an existing marker first, edit with click count 1 then 2.
    guard let step1 = view.inlineAnnotationsForTest.first(where: { $0.kind == .step && $0.aux == 1 }) else {
        check(false, "step 1 missing before double-click checks")
        view.reset()
        return
    }
    let c1 = viewPoint(of: InlinePoint(x16: (step1.start.x16 + step1.end.x16) / 2,
                                       y16: (step1.start.y16 + step1.end.y16) / 2),
                       in: sel, cropW: 434, cropH: 296)
    inlineClick(view, at: c1, clickCount: 1)
    check(view.inlineAnnotationsForTest.count == 2, "single click with step tool does not add a step")
    check(view.inlineSelectedIndexForTest == step1.index, "single click selects the existing step")
    inlineClick(view, at: c1, clickCount: 2)
    check(view.inlineEditorActiveForTest, "double-click opens the step editor")
    check(view.inlineEditorValueForTest == "1", "step editor starts with 1, got \(view.inlineEditorValueForTest ?? "nil")")
    check(view.inlineEditorAccessibilityLabelForTest == L10n.stepEditorAccessibility,
          "step editor accessibility label")
    for code in [kVK_ANSI_1, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_Equal] {
        view.keyDown(with: ux02Key(UInt16(code)))
    }
    check(view.activeToolForTest == .step, "digits while renumbering must not switch tools")
    view.inlineCommitEditorForTest("7")
    check(view.inlineAnnotationsForTest.map(\.aux) == [7, 2],
          "renumber yields [7,2], got \(view.inlineAnnotationsForTest.map(\.aux))")
    check(view.inlineAnnotationsForTest.count == 2, "renumber does not add a layer")
    check(box.picks.isEmpty, "renumber does not pin")
    check((view.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("8"),
          "step preview follows the renumber to 8")
    view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
    check(view.inlineAnnotationsForTest.map(\.aux) == [1, 2], "one undo restores [1,2]")
    check((view.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("3"),
          "step preview returns to 3 after undo")
    view.keyDown(with: ux02Key(6, chars: "z", flags: [.command, .shift]))
    check(view.inlineAnnotationsForTest.map(\.aux) == [7, 2], "redo restores [7,2]")

    // 999 is accepted, the preview shows the ceiling and overflow is rejected without wrapping.
    guard let step7 = view.inlineAnnotationsForTest.first(where: { $0.aux == 7 }) else {
        check(false, "step 7 missing before ceiling checks")
        view.reset()
        return
    }
    let c7 = viewPoint(of: InlinePoint(x16: (step7.start.x16 + step7.end.x16) / 2,
                                       y16: (step7.start.y16 + step7.end.y16) / 2),
                       in: sel, cropW: 434, cropH: 296)
    inlineClick(view, at: c7, clickCount: 1)
    inlineClick(view, at: c7, clickCount: 2)
    check(view.inlineEditorActiveForTest, "double-click opens the step editor for 7")
    view.inlineCommitEditorForTest("999")
    check(view.inlineAnnotationsForTest.map(\.aux) == [999, 2],
          "renumber yields [999,2], got \(view.inlineAnnotationsForTest.map(\.aux))")
    check(view.inlineNextStepForTest() == nil, "no next number at 999")
    let limitLabel = view.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? ""
    check(limitLabel.contains("999"), "step preview shows the 999 ceiling, got \(limitLabel)")
    let countBefore = view.inlineAnnotationsForTest.count
    inlineClick(view, at: CGPoint(x: 460, y: 320))
    check(view.inlineAnnotationsForTest.count == countBefore, "999 rejects new steps without wrapping")
    check((view.inlineNoticeForTest ?? "").contains(L10n.stepLimitReached), "999 limit notice shown")
    // Invalid numbers are rejected without changing the layer.
    guard let step999 = view.inlineAnnotationsForTest.first(where: { $0.aux == 999 }) else {
        check(false, "step 999 missing before invalid-number checks")
        view.reset()
        return
    }
    let c999 = viewPoint(of: InlinePoint(x16: (step999.start.x16 + step999.end.x16) / 2,
                                         y16: (step999.start.y16 + step999.end.y16) / 2),
                         in: sel, cropW: 434, cropH: 296)
    inlineClick(view, at: c999, clickCount: 1)
    inlineClick(view, at: c999, clickCount: 2)
    check(view.inlineEditorActiveForTest, "double-click opens the step editor for 999")
    view.inlineCommitEditorForTest("1000")
    check(view.inlineAnnotationsForTest.map(\.aux) == [999, 2], "1000 rejected without wrap")
    check((view.inlineNoticeForTest ?? "").contains(L10n.stepLimitReached), "1000 limit notice")
    view.keyDown(with: ux02Key(6, chars: "z", flags: .command))
    check(view.inlineAnnotationsForTest.map(\.aux) == [7, 2], "undo returns [7,2]")

    // Moving and deleting with the step tool active never adds or consumes numbers.
    guard let step2 = view.inlineAnnotationsForTest.first(where: { $0.aux == 2 }) else {
        check(false, "step 2 missing before move/delete checks")
        view.reset()
        return
    }
    let c2 = viewPoint(of: InlinePoint(x16: (step2.start.x16 + step2.end.x16) / 2,
                                       y16: (step2.start.y16 + step2.end.y16) / 2),
                       in: sel, cropW: 434, cropH: 296)
    inlineDrag(view, from: c2, to: CGPoint(x: c2.x + 18, y: c2.y - 10))
    check(view.inlineAnnotationsForTest.count == 2, "dragging a step with the step tool does not add a step")
    check(view.inlineAnnotationsForTest.map(\.aux) == [7, 2], "dragging keeps numbers")
    check(view.inlineAnnotationsForTest.count > 1 && view.inlineAnnotationsForTest[1].start != step2.start,
          "dragging moved the existing step")
    guard view.inlineAnnotationsForTest.count > 1 else { view.reset(); return }
    let moved2 = view.inlineAnnotationsForTest[1]
    let c2m = viewPoint(of: InlinePoint(x16: (moved2.start.x16 + moved2.end.x16) / 2,
                                        y16: (moved2.start.y16 + moved2.end.y16) / 2),
                        in: sel, cropW: 434, cropH: 296)
    inlineClick(view, at: c2m, clickCount: 1)
    check(view.inlineSelectedIndexForTest == moved2.index, "click selects the moved step")
    view.keyDown(with: ux02Key(51))
    check(view.inlineAnnotationsForTest.map(\.aux) == [7], "delete removes only the selected step")
    check((view.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("8"),
          "preview follows deletion (max 7 -> next 8)")
    view.reset()

    // Undo branch and deferred callback timing.
    try autoreleasepool {
        let (branchView, branchHost, _) = try makeInlineView()
        ux02Drag(branchView, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
        branchView.keyDown(with: ux02Key(UInt16(kVK_ANSI_8), chars: "8"))
        let b1 = CGPoint(x: 480, y: 350), b2 = CGPoint(x: 540, y: 340), b3 = CGPoint(x: 600, y: 330)
        inlineClick(branchView, at: b1)
        inlineClick(branchView, at: b2)
        check(branchView.inlineAnnotationsForTest.map(\.aux) == [1, 2], "branch steps 1,2")
        branchView.keyDown(with: ux02Key(6, chars: "z", flags: .command))
        check(branchView.inlineAnnotationsForTest.map(\.aux) == [1], "branch undo to [1]")
        check((branchView.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("2"),
              "branch preview shows 2 after undo")
        inlineClick(branchView, at: b3)
        check(branchView.inlineAnnotationsForTest.map(\.aux) == [1, 2], "branch derives 2")
        // Click count 1 and 2 arrive before the first placement completion.
        branchHost.deferEdits = true
        let p4 = CGPoint(x: 470, y: 300)
        inlineClick(branchView, at: p4, clickCount: 1)
        check(branchHost.pendingEdits.count == 1, "placement queued")
        inlineClick(branchView, at: p4, clickCount: 2)
        check(branchHost.pendingEdits.count == 1,
              "second click while placement is pending does not queue another step")
        check(branchView.inlineAnnotationsForTest.count == 2, "no confirmed layer before completion")
        branchHost.flushEdits()
        check(branchView.inlineAnnotationsForTest.map(\.aux) == [1, 2, 3],
              "delayed placement adds step 3, got \(branchView.inlineAnnotationsForTest.map(\.aux))")
        check(branchView.inlineEditorActiveForTest, "double-click on pending marker opens the editor after acceptance")
        check(branchView.inlineEditorValueForTest == "3",
              "pending marker editor shows 3, got \(branchView.inlineEditorValueForTest ?? "nil")")
        if branchView.inlineEditorActiveForTest {
            branchView.inlineCommitEditorForTest("5")
        }
        check(branchView.inlineAnnotationsForTest.map(\.aux) == [1, 2, 5], "edited pending marker to 5")
        // Clicks arriving before the inline document finishes opening.
        let (openView, openHost, _) = try makeInlineView()
        openHost.autoCompleteOpen = false
        ux02Drag(openView, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
        openView.keyDown(with: ux02Key(UInt16(kVK_ANSI_8), chars: "8"))
        let p = CGPoint(x: 520, y: 340)
        inlineClick(openView, at: p, clickCount: 1)
        check(openHost.openRequests == 1, "inline open started")
        inlineClick(openView, at: p, clickCount: 2)
        openHost.completeOpen()
        check(openView.inlineAnnotationsForTest.count == 1, "pending clicks place exactly one step")
        if openView.inlineEditorActiveForTest {
            openView.inlineCommitEditorForTest("4")
        }
        check(openView.inlineAnnotationsForTest.map(\.aux) == [4],
              "pending double-click places and edits one step, got \(openView.inlineAnnotationsForTest.map(\.aux))")
        branchView.reset()
        openView.reset()
    }
}

private func testInlineOutputRevokedOnFailure() throws {
    func freshView() throws -> (SelectionView, FakeInlineHost, InlinePickBox, CGRect) {
        let (view, host, _) = try makeInlineView()
        let box = InlinePickBox()
        view.confirmInline = { box.picks.append(($0, $1)) }
        ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
        return (view, host, box, view.selectedViewRect!)
    }
    // Copy: mosaic in flight, Return, then SP_LIMIT revokes the deferred output.
    do {
        let (view, host, box, _) = try freshView()
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_6), chars: "6"))
        check(view.activeToolForTest == .mosaic, "6 selects mosaic")
        host.deferEdits = true
        inlineDrag(view, from: CGPoint(x: 455, y: 340), to: CGPoint(x: 520, y: 300))
        check(host.pendingEdits.count == 1, "mosaic edit queued")
        view.keyDown(with: ux02Key(36, chars: "\r"))
        check(box.picks.isEmpty, "Return defers output while an edit is pending")
        host.completeNextEdit(fail: CaptureFailure(Int32(SP_LIMIT)))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.isEmpty, "failed edit revokes the deferred copy output")
        check(view.inlineNoticeForTest == L10n.inlineEditFailed(CaptureFailure(Int32(SP_LIMIT)).localizedDescription),
              "localized failure notice, got \(view.inlineNoticeForTest ?? "nil")")
        check(view.inlineAnnotationsForTest.isEmpty, "failed mosaic adds no layer")
        check(view.inlineReadyForTest, "document stays ready for retry")
        host.deferEdits = false
        inlineDrag(view, from: CGPoint(x: 455, y: 340), to: CGPoint(x: 520, y: 300))
        check(view.inlineAnnotationsForTest.contains { $0.kind == .mosaic }, "retry mosaic accepted")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.isEmpty, "a later success must not re-arm the revoked output")
        view.keyDown(with: ux02Key(36, chars: "\r"))
        check(box.picks.count == 1 && box.picks.first?.1 == .copy, "re-confirmed Return outputs once")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.count == 1, "no duplicate output after re-confirmation")
        view.reset()
    }
    // Save and editor transfer share the same deferred path.
    for destination in [Destination.save, .edit] {
        let (view, host, box, _) = try freshView()
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_6), chars: "6"))
        host.deferEdits = true
        inlineDrag(view, from: CGPoint(x: 455, y: 340), to: CGPoint(x: 520, y: 300))
        if destination == .save {
            _ = view.performKeyEquivalent(with: ux02Key(1, chars: "s", flags: .command))
        } else {
            view.keyDown(with: ux02Key(14, chars: "e"))
        }
        check(box.picks.isEmpty, "\(destination) deferred while an edit is pending")
        host.completeNextEdit(fail: CaptureFailure(Int32(SP_LIMIT)))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.isEmpty, "failed edit revokes deferred \(destination)")
        host.deferEdits = false
        inlineDrag(view, from: CGPoint(x: 455, y: 340), to: CGPoint(x: 520, y: 300))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.isEmpty, "success must not re-fire revoked \(destination)")
        if destination == .save {
            _ = view.performKeyEquivalent(with: ux02Key(1, chars: "s", flags: .command))
        } else {
            view.keyDown(with: ux02Key(14, chars: "e"))
        }
        check(box.picks.count == 1 && box.picks.first?.1 == destination,
              "re-confirmed \(destination) outputs exactly once")
        view.reset()
    }
    // Esc cancels a deferred output even while the mosaic notice is visible.
    do {
        let (view, host, box, _) = try freshView()
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_6), chars: "6"))
        check((view.inlineNoticeForTest ?? "").contains(L10n.mosaicNotRedaction), "mosaic notice visible")
        host.deferEdits = true
        inlineDrag(view, from: CGPoint(x: 455, y: 340), to: CGPoint(x: 520, y: 300))
        view.keyDown(with: ux02Key(36, chars: "\r"))
        check(box.picks.isEmpty, "Return deferred with notice visible")
        view.keyDown(with: ux02Key(53))
        host.completeNextEdit()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.isEmpty, "Esc cancels deferred output even when a notice is visible")
        check(view.inlineAnnotationsForTest.contains { $0.kind == .mosaic }, "accepted edit stays after Esc")
        view.reset()
    }
    // Mid-queue failure: first op succeeds, second fails; output stays revoked.
    do {
        let (view, host, box, _) = try freshView()
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_1), chars: "1"))
        host.deferEdits = true
        inlineDrag(view, from: CGPoint(x: 450, y: 370), to: CGPoint(x: 490, y: 330))
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_5), chars: "5"))
        inlineDrag(view, from: CGPoint(x: 520, y: 370), to: CGPoint(x: 570, y: 320))
        check(host.pendingEdits.count == 1, "second op waits in the overlay queue")
        view.keyDown(with: ux02Key(36, chars: "\r"))
        host.completeNextEdit()
        check(host.pendingEdits.count == 1, "second op dispatched after the first succeeds")
        host.completeNextEdit(fail: CaptureFailure(Int32(SP_LIMIT)))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.isEmpty, "mid-queue failure revokes deferred output")
        check(view.inlineAnnotationsForTest.map(\.kind) == [.rectangle], "first layer kept, failed draft removed")
        check(view.inlineHistoryCounts.undo == 1, "history counts only the accepted edit")
        host.deferEdits = false
        inlineDrag(view, from: CGPoint(x: 520, y: 370), to: CGPoint(x: 570, y: 320))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.isEmpty, "later success must not re-arm the revoked output")
        view.reset()
    }
    // Preview installation failure after an accepted edit.
    do {
        let (view, host, box, _) = try freshView()
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_6), chars: "6"))
        host.deferEdits = true
        inlineDrag(view, from: CGPoint(x: 455, y: 340), to: CGPoint(x: 520, y: 300))
        view.keyDown(with: ux02Key(36, chars: "\r"))
        var failOnce = true
        view.inlinePreviewBuilder = { snapshot in
            if failOnce {
                failOnce = false
                throw CaptureFailure(11)
            }
            return try InlineImage.make(pixels: snapshot.frame.pixels, size: snapshot.frame.size)
        }
        host.completeNextEdit()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.isEmpty, "preview install failure revokes deferred output")
        check(view.inlinePreviewStaleForTest, "preview marked stale after install failure")
        check(view.inlinePreviewLayerHiddenForTest && !view.inlinePreviewLayerHasContentsForTest,
              "stale preview layer hidden")
        check(view.inlinePreviewImageForTest == nil, "stale preview pixels released")
        check(view.inlineAnnotationsForTest.contains { $0.kind == .mosaic }, "accepted edit kept in document state")
        check(view.inlineVersionForTest == 1, "version follows the accepted edit")
        check(view.inlineNoticeForTest == L10n.inlineEditFailed(CaptureFailure(11).localizedDescription),
              "preview failure notice, got \(view.inlineNoticeForTest ?? "nil")")
        // Re-confirming refreshes the preview and outputs exactly once.
        view.keyDown(with: ux02Key(36, chars: "\r"))
        check(!view.inlinePreviewStaleForTest, "re-confirm refreshes the stale preview")
        check(box.picks.count == 1, "after refresh the confirmation outputs exactly once")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.count == 1, "single output after refresh")
        view.reset()
    }
    // Initial inline open failure also clears a queued output.
    do {
        let (view, host, box, _) = try freshView()
        host.autoCompleteOpen = false
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_7), chars: "7"))
        inlineClick(view, at: CGPoint(x: 470, y: 340))
        check(host.openRequests == 1, "inline open pending")
        view.keyDown(with: ux02Key(36, chars: "\r"))
        check(box.picks.isEmpty, "Return deferred while inline opens")
        view.inlinePreviewBuilder = { _ in throw CaptureFailure(11) }
        host.completeOpen()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(box.picks.isEmpty, "initial preview install failure revokes queued output")
        check(!view.inlineReadyForTest, "failed initial open leaves no ready document")
        check(view.inlineNoticeForTest == L10n.inlineEditFailed(CaptureFailure(11).localizedDescription),
              "initial preview failure notice")
        view.reset()
    }
}


// MARK: - UX05 preferences, hotkeys, save paths and window candidates

private final class UX05FakeRegistrar: HotkeyRegistering {
    final class Token {
        let spec: HotkeySpec
        let id: UInt32
        var onRelease: (() -> Void)?
        init(spec: HotkeySpec, id: UInt32) { self.spec = spec; self.id = id }
        deinit { onRelease?() }
    }
    var failNext = false
    private(set) var registerCalls = 0
    private(set) var liveTokens = 0
    private(set) var callbacks: [UInt32: () -> Void] = [:]
    private(set) var specs: [UInt32: HotkeySpec] = [:]

    func register(_ spec: HotkeySpec, id: UInt32, action: @escaping () -> Void) -> AnyObject? {
        registerCalls += 1
        if failNext {
            failNext = false
            return nil
        }
        let token = Token(spec: spec, id: id)
        liveTokens += 1
        token.onRelease = { [weak self] in self?.liveTokens -= 1 }
        callbacks[id] = action
        specs[id] = spec
        return token
    }
    func fire(_ spec: HotkeySpec) { callbacks[spec.registrationID]?() }
}

private final class UX05FakeLogin: LoginItemControlling {
    private var stored = false
    var failNext = false
    var setCalls: [Bool] = []
    var readCount = 0
    var isEnabled: Bool {
        get { readCount += 1; return stored }
        set { stored = newValue }
    }
    func setEnabled(_ enabled: Bool) throws {
        setCalls.append(enabled)
        if failNext {
            failNext = false
            throw NSError(domain: "sp.ux05.login", code: 1, userInfo: [NSLocalizedDescriptionKey: "isolated failure"])
        }
        stored = enabled
    }
}

private func ux05Trigger(_ control: NSControl) {
    if let button = control as? NSButton {
        _ = button.sendAction(button.action, to: button.target)
    } else {
        _ = control.sendAction(control.action, to: control.target)
    }
}

private func testUX05PreferencesStoreAndHotkeys() throws {
    let defaults = InMemoryPreferencesDefaults()
    let otherDefaults = InMemoryPreferencesDefaults()
    let store = PreferencesStore(defaults: defaults)
    let otherStore = PreferencesStore(defaults: otherDefaults)
    var changed: [String] = []
    store.onChange = { changed.append($0) }

    precondition(store.language == .system && store.appearance == .system)
    precondition(!store.completionSound && !store.completionHaptic)
    precondition(store.showMagnifier && store.restoreLastSelection && store.toolMemory)
    precondition(store.saveDirectoryPath == nil && store.fileNameRule == .timestamp)
    precondition(store.pinDoubleClickAction == .close && store.pinWheelZoom && store.pinAutoFitClipboard)
    precondition(store.resolvedHotkey(for: .capture) == .defaultCapture)
    precondition(HotkeySpec.defaultCapture.display == "⌃⌥S")
    precondition(store.resolvedHotkey(for: .pinClipboard) == .defaultPinClipboard)
    precondition(store.resolvedHotkey(for: .toggleAllPins) == .defaultToggleAllPins)
    precondition(store.toolStyle(for: Int(InlineTool.arrow.command)) == .defaultStyle)
    precondition(!store.hasToolStyle(for: Int(InlineTool.arrow.command)))

    store.language = .en
    store.applyLanguage()
    precondition(L10n.language == .en && L10n.preferencesTabGeneral == "General")
    store.language = .zhHans
    store.applyLanguage()
    precondition(L10n.language == .zhHans && L10n.preferencesTabGeneral == "通用")
    store.language = .system
    store.applyLanguage()
    store.appearance = .dark
    store.applyAppearance()
    precondition(NSApp.appearance?.name == .darkAqua)
    store.appearance = .light
    store.applyAppearance()
    precondition(NSApp.appearance?.name == .aqua)
    store.appearance = .system
    store.applyAppearance()
    precondition(NSApp.appearance == nil)

    store.completionSound = true
    store.completionHaptic = true
    store.showMagnifier = false
    store.restoreLastSelection = false
    store.toolMemory = false
    store.saveDirectoryPath = "/tmp/ux05-isolated"
    store.fileNameRule = .sequence
    store.pinDoubleClickAction = .reEdit
    store.pinWheelZoom = false
    store.pinAutoFitClipboard = false
    store.setToolStyle(ToolStyle(colorIndex: 4, widthIndex: 2), for: Int(InlineTool.arrow.command))
    store.setToolStyle(ToolStyle(colorIndex: 1, widthIndex: 0), for: Int(InlineTool.rectangle.command))
    let custom = HotkeySpec(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(cmdKey | shiftKey))
    store.setHotkey(custom, for: .capture)
    store.setHotkey(nil, for: .pinClipboard)
    store.resetHotkey(for: .toggleAllPins)
    precondition(!changed.isEmpty)

    // Isolated second domain does not observe these values; a fresh store on the same domain reads them back.
    precondition(otherStore.language == .system && otherStore.resolvedHotkey(for: .capture) == .defaultCapture)
    let reopened = PreferencesStore(defaults: defaults)
    precondition(reopened.completionSound && reopened.completionHaptic)
    precondition(!reopened.showMagnifier && !reopened.restoreLastSelection && !reopened.toolMemory)
    precondition(reopened.saveDirectoryPath == "/tmp/ux05-isolated" && reopened.fileNameRule == .sequence)
    precondition(reopened.pinDoubleClickAction == .reEdit && !reopened.pinWheelZoom && !reopened.pinAutoFitClipboard)
    precondition(reopened.toolStyle(for: Int(InlineTool.arrow.command)) == ToolStyle(colorIndex: 4, widthIndex: 2))
    precondition(reopened.hotkeySetting(for: .capture) == .custom(custom))
    precondition(reopened.resolvedHotkey(for: .pinClipboard) == nil)
    precondition(reopened.resolvedHotkey(for: .toggleAllPins) == .defaultToggleAllPins)

    // Per-item resets leave the other tool and unrelated preferences intact.
    reopened.resetToolStyle(for: Int(InlineTool.arrow.command))
    precondition(!reopened.hasToolStyle(for: Int(InlineTool.arrow.command)))
    precondition(reopened.toolStyle(for: Int(InlineTool.rectangle.command)) == ToolStyle(colorIndex: 1, widthIndex: 0))
    reopened.resetToolStyle(for: Int(InlineTool.rectangle.command))
    reopened.setToolStyle(ToolStyle(colorIndex: 2, widthIndex: 1), for: Int(InlineTool.pen.command))
    reopened.resetAllToolStyles()
    precondition(!reopened.hasToolStyle(for: Int(InlineTool.pen.command)))
    reopened.resetFeedback()
    precondition(!reopened.completionSound && !reopened.completionHaptic)
    reopened.resetSave()
    precondition(reopened.saveDirectoryPath == nil && reopened.fileNameRule == .timestamp)
    reopened.resetPins()
    precondition(reopened.pinDoubleClickAction == .close && reopened.pinWheelZoom && reopened.pinAutoFitClipboard)
    reopened.resetCapture()
    precondition(reopened.showMagnifier && reopened.restoreLastSelection && reopened.toolMemory)
    reopened.resetHotkey(for: .capture)
    precondition(reopened.resolvedHotkey(for: .capture) == .defaultCapture)
    reopened.resetAll()
    precondition(reopened.language == .system && reopened.appearance == .system
                 && reopened.resolvedHotkey(for: .capture) == .defaultCapture
                 && reopened.saveDirectoryPath == nil && !reopened.hasToolStyle(for: Int(InlineTool.arrow.command)))

    // Hotkey spec usability: bare/shift-only typing keys are rejected; Cmd/Option/Ctrl or function keys pass.
    let bare = HotkeySpec(keyCode: UInt32(kVK_ANSI_A), modifiers: 0)
    let shifted = HotkeySpec(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey))
    let controlA = HotkeySpec(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey))
    let f13 = HotkeySpec(keyCode: UInt32(kVK_F13), modifiers: 0)
    precondition(!bare.isUsable && !shifted.isUsable && controlA.isUsable && f13.isUsable)
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                 context: nil, characters: "s", charactersIgnoringModifiers: "s",
                                 isARepeat: false, keyCode: UInt16(kVK_ANSI_S))!
    precondition(HotkeySpec.from(event: event) == .defaultCapture)
    let menuSpec = HotkeySpec.defaultCapture.menuKeyEquivalent
    precondition(menuSpec?.key == "s" && menuSpec?.modifiers == [.control, .option])

    // Hotkey manager: success, conflict retains old key, replace releases old token, clear/unregister releases all.
    let registrar = UX05FakeRegistrar()
    var fired: [HotkeyAction] = []
    let manager = HotkeyManager(registrar: registrar, handlers: [
        .capture: { fired.append(.capture) },
        .pinClipboard: { fired.append(.pinClipboard) },
        .toggleAllPins: { fired.append(.toggleAllPins) }
    ])
    precondition(manager.configure(.capture, spec: .defaultCapture))
    precondition(manager.configure(.pinClipboard, spec: .defaultPinClipboard))
    precondition(registrar.liveTokens == 2)
    registrar.fire(.defaultCapture)
    registrar.fire(.defaultPinClipboard)
    precondition(fired == [.capture, .pinClipboard])
    registrar.failNext = true
    precondition(!manager.configure(.capture, spec: custom))
    precondition(manager.activeSpec(for: .capture) == .defaultCapture
                 && manager.hasFailure(for: .capture) && registrar.liveTokens == 2)
    registrar.fire(.defaultCapture)
    precondition(fired.last == .capture && fired.count == 3, "conflict must keep the old callback")
    precondition(manager.configure(.capture, spec: custom))
    precondition(manager.activeSpec(for: .capture) == custom && !manager.hasFailure(for: .capture)
                 && registrar.liveTokens == 2)
    registrar.fire(custom)
    precondition(fired.last == .capture && fired.count == 4)
    registrar.failNext = true
    precondition(!manager.restoreDefault(.capture))
    precondition(manager.activeSpec(for: .capture) == custom && manager.hasFailure(for: .capture))
    precondition(manager.configure(.capture, spec: nil))
    precondition(manager.activeSpec(for: .capture) == nil && registrar.liveTokens == 1 && !manager.hasFailure(for: .capture))
    precondition(manager.restoreDefault(.capture) && manager.activeSpec(for: .capture) == .defaultCapture)
    precondition(registrar.liveTokens == 2)
    manager.unregisterAll()
    precondition(registrar.liveTokens == 0 && manager.activeSpec(for: .capture) == nil
                 && manager.activeSpec(for: .pinClipboard) == nil)

    // Status menu reflects effective keys, cleared shortcuts (no conflict hint), and conflicts.
    let spy = SpyPasteboardMetadata()
    spy.hasImage = true
    let menu = StatusMenuController(pasteboardChecker: spy)
    menu.menuWillOpen(menu.menu)
    menu.setHotkeySpecs(capture: .defaultCapture, pinClipboard: .defaultPinClipboard, toggleAllPins: .defaultToggleAllPins)
    let start = menu.item(id: StatusMenuController.ItemID.startCapture)!
    let pinItem = menu.item(id: StatusMenuController.ItemID.pinClipboard)!
    let toggleItem = menu.item(id: StatusMenuController.ItemID.toggleAllPins)!
    let issue = menu.item(id: StatusMenuController.ItemID.issueHint)!
    precondition(start.keyEquivalent == "s" && start.keyEquivalentModifierMask == [.control, .option])
    precondition(pinItem.keyEquivalent == "p" && pinItem.keyEquivalentModifierMask == [.control, .option])
    precondition(toggleItem.keyEquivalent == "h" && toggleItem.keyEquivalentModifierMask == [.control, .option])
    precondition(issue.isHidden && start.isEnabled && pinItem.isEnabled)
    menu.setHotkeySpecs(capture: custom, pinClipboard: nil, toggleAllPins: nil, conflict: false)
    precondition(start.keyEquivalent == "g" && start.keyEquivalentModifierMask == [.command, .shift])
    precondition(pinItem.keyEquivalent == "" && toggleItem.keyEquivalent == "")
    precondition(issue.isHidden, "clearing a shortcut must not show a conflict issue")
    menu.setHotkeySpecs(capture: nil, pinClipboard: nil, toggleAllPins: nil, conflict: true)
    precondition(start.keyEquivalent == "" && start.isEnabled)
    precondition(!issue.isHidden && issue.title == L10n.issueHotkeyUnavailable(shortcut: HotkeySpec.defaultCapture.display))
    menu.setHotkeyActive(true)
    precondition(start.keyEquivalent == "s" && issue.isHidden)
}

private func testUX05PreferencesWindow() throws {
    let defaults = InMemoryPreferencesDefaults()
    defer {
        NSApp.appearance = nil
        L10n.overrideLanguage = nil
        NSApp.keyWindow?.orderOut(nil)
        NSApp.windows.filter { $0.title == L10n.preferencesWindowTitle }.forEach { $0.orderOut(nil) }
    }
    let store = PreferencesStore(defaults: defaults)
    let login = UX05FakeLogin()
    let registrar = UX05FakeRegistrar()
    let manager = HotkeyManager(registrar: registrar)
    precondition(manager.configure(.capture, spec: .defaultCapture))
    precondition(manager.configure(.pinClipboard, spec: .defaultPinClipboard))
    precondition(manager.configure(.toggleAllPins, spec: .defaultToggleAllPins))
    let controller = PreferencesWindowController(store: store, loginItem: login, hotkeyManager: manager)
    var permissionReads = 0
    var privacyOpened = 0
    var prefsChanged = 0
    var languageChanged = 0
    var appearanceChanged = 0
    var hotkeysChanged = 0
    controller.permissionStatus = { permissionReads += 1; return false }
    controller.onOpenPrivacySettings = { privacyOpened += 1 }
    controller.onPreferencesChanged = { prefsChanged += 1 }
    controller.onLanguageChanged = { languageChanged += 1 }
    controller.onAppearanceChanged = { appearanceChanged += 1 }
    controller.onHotkeysChanged = { hotkeysChanged += 1 }
    controller.refresh()
    precondition(permissionReads > 0 && privacyOpened == 0)
    precondition(controller.tabView.numberOfTabViewItems == 6)
    precondition(controller.window.isReleasedWhenClosed == false)
    precondition(controller.toolColorPopUps.count == AnnotationToolCatalog.all.count
                 && controller.toolWidthPopUps.count == AnnotationToolCatalog.all.count)
    let windowBefore = controller.window
    controller.show()
    controller.show()
    precondition(controller.window === windowBefore && controller.openCountForTest == 2)
    precondition(privacyOpened == 0, "opening preferences must never trigger permission/settings action")

    // Launch-at-login uses only the injected controller; reads on refresh never write; failure reverts the checkbox.
    let setBefore = login.setCalls.count
    controller.refresh()
    precondition(login.setCalls.count == setBefore && login.readCount > 0)
    controller.launchCheck.state = .on
    ux05Trigger(controller.launchCheck)
    precondition(login.setCalls == [true] && login.isEnabled && controller.launchCheck.state == .on)
    let setAfterEnable = login.setCalls.count
    controller.refresh()
    precondition(login.setCalls.count == setAfterEnable, "refresh must not toggle login item")
    login.failNext = true
    controller.launchCheck.state = .off
    ux05Trigger(controller.launchCheck)
    precondition(login.setCalls.count == setAfterEnable + 1 && login.isEnabled
                 && controller.launchCheck.state == .on
                 && controller.conflictLabel.stringValue.contains("isolated failure"))

    // Completion feedback settings + injected feedback counters.
    controller.soundCheck.state = .on
    ux05Trigger(controller.soundCheck)
    controller.hapticCheck.state = .on
    ux05Trigger(controller.hapticCheck)
    precondition(store.completionSound && store.completionHaptic)
    var soundPlays = 0
    var haptics = 0
    let feedback = CompletionFeedback(store: store, playSound: { soundPlays += 1 }, performHaptic: { haptics += 1 })
    feedback.outputCompleted(success: false)
    precondition(soundPlays == 0 && haptics == 0)
    feedback.outputCompleted(success: true)
    precondition(soundPlays == 1 && haptics == 1)
    store.completionSound = false
    feedback.outputCompleted(success: true)
    precondition(soundPlays == 1 && haptics == 2)
    controller.resetFeedbackButton?.sendAction(controller.resetFeedbackButton?.action,
                                                to: controller.resetFeedbackButton?.target)
    precondition(!store.completionSound && !store.completionHaptic)

    // Language/appearance popups apply immediately, survive rebuild, and reset to follow-system.
    controller.languagePopUp.selectItem(at: PreferenceLanguage.allCases.firstIndex(of: .en)!)
    ux05Trigger(controller.languagePopUp)
    precondition(store.language == .en && L10n.language == .en && languageChanged > 0 && prefsChanged > 0)
    precondition(controller.window.title == L10n.preferencesWindowTitle)
    controller.languagePopUp.selectItem(at: PreferenceLanguage.allCases.firstIndex(of: .zhHans)!)
    ux05Trigger(controller.languagePopUp)
    precondition(store.language == .zhHans && L10n.language == .zhHans)
    controller.languagePopUp.selectItem(at: PreferenceLanguage.allCases.firstIndex(of: .system)!)
    ux05Trigger(controller.languagePopUp)
    precondition(store.language == .system && L10n.overrideLanguage == nil)
    controller.appearancePopUp.selectItem(at: PreferenceAppearance.allCases.firstIndex(of: .dark)!)
    ux05Trigger(controller.appearancePopUp)
    precondition(store.appearance == .dark && NSApp.appearance?.name == .darkAqua && appearanceChanged > 0)
    controller.appearancePopUp.selectItem(at: PreferenceAppearance.allCases.firstIndex(of: .light)!)
    ux05Trigger(controller.appearancePopUp)
    precondition(store.appearance == .light && NSApp.appearance?.name == .aqua)
    controller.appearancePopUp.selectItem(at: PreferenceAppearance.allCases.firstIndex(of: .system)!)
    ux05Trigger(controller.appearancePopUp)
    precondition(store.appearance == .system && NSApp.appearance == nil)

    // Per-tool default controls write defaults and single-tool reset keeps other tools intact.
    let rect = InlineTool.rectangle.command
    let line = InlineTool.line.command
    controller.toolColorPopUps[rect]!.selectItem(at: 4)
    ux05Trigger(controller.toolColorPopUps[rect]!)
    controller.toolWidthPopUps[rect]!.selectItem(at: 2)
    ux05Trigger(controller.toolWidthPopUps[rect]!)
    precondition(store.toolStyle(for: Int(rect)) == ToolStyle(colorIndex: 4, widthIndex: 2))
    controller.toolColorPopUps[line]!.selectItem(at: 1)
    ux05Trigger(controller.toolColorPopUps[line]!)
    controller.toolWidthPopUps[line]!.selectItem(at: 3)
    ux05Trigger(controller.toolWidthPopUps[line]!)
    controller.toolResetButtons[rect]!.sendAction(controller.toolResetButtons[rect]!.action,
                                                   to: controller.toolResetButtons[rect]!.target)
    precondition(!store.hasToolStyle(for: Int(rect))
                 && store.toolStyle(for: Int(rect)) == .defaultStyle
                 && store.toolStyle(for: Int(line)) == ToolStyle(colorIndex: 1, widthIndex: 3))

    // Save directory and filename example; clearing does not delete existing files.
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ux05-prefs-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let existing = tempDir.appendingPathComponent("SightParcel-001.png")
    try Data("sentinel".utf8).write(to: existing)
    store.saveDirectoryPath = tempDir.path
    store.fileNameRule = .sequence
    controller.refresh()
    precondition(controller.saveDirectoryLabel.stringValue == tempDir.path)
    precondition(controller.fileNameExampleLabel.stringValue.contains("SightParcel-001.png"))
    controller.fileNameRulePopUp.selectItem(at: PreferenceFileNameRule.allCases.firstIndex(of: .timestamp)!)
    ux05Trigger(controller.fileNameRulePopUp)
    precondition(store.fileNameRule == .timestamp
                 && controller.fileNameExampleLabel.stringValue.contains("SightParcel-"))
    controller.resetSaveButton?.sendAction(controller.resetSaveButton?.action, to: controller.resetSaveButton?.target)
    let existingAfterClear = try Data(contentsOf: existing)
    precondition(store.saveDirectoryPath == nil && store.fileNameRule == .timestamp
                 && FileManager.default.fileExists(atPath: existing.path)
                 && existingAfterClear == Data("sentinel".utf8))

    // Window candidate / pin history list in preferences is provider-driven and actions call back.
    var historyItems = ["Text: candidate", "Image: 32 × 24"]
    var switchedIndex = -1
    var clearedHistory = 0
    controller.pinHistoryProvider = { historyItems }
    controller.onPinHistorySwitch = { switchedIndex = $0 }
    controller.onPinHistoryClear = { clearedHistory += 1; historyItems = [] }
    controller.refresh()
    precondition(controller.pinHistoryPopUp.isEnabled && controller.pinHistoryPopUp.numberOfItems == 2)
    controller.pinHistoryPopUp.selectItem(at: 1)
    controller.pinHistorySwitchButton?.sendAction(controller.pinHistorySwitchButton?.action,
                                                   to: controller.pinHistorySwitchButton?.target)
    precondition(switchedIndex == 1)
    controller.pinHistoryClearButton?.sendAction(controller.pinHistoryClearButton?.action,
                                                  to: controller.pinHistoryClearButton?.target)
    precondition(clearedHistory == 1 && !controller.pinHistoryPopUp.isEnabled)

    // Shortcut recorder UI: record, conflict retains old key, clear keeps menu entry without shortcut, reset restores.
    let captureRecorder = controller.shortcutButtons[.capture]!
    let oldSpec = HotkeySpec.defaultCapture
    let newSpec = HotkeySpec(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(cmdKey | shiftKey))
    captureRecorder.onRecorded?(newSpec)
    precondition(manager.activeSpec(for: .capture) == newSpec
                 && store.hotkeySetting(for: .capture) == .custom(newSpec)
                 && captureRecorder.spec == newSpec && controller.conflictLabel.stringValue.isEmpty)
    let hotkeyChangesBeforeConflict = hotkeysChanged
    registrar.failNext = true
    let conflictSpec = HotkeySpec(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey))
    captureRecorder.onRecorded?(conflictSpec)
    precondition(manager.activeSpec(for: .capture) == newSpec
                 && store.hotkeySetting(for: .capture) == .custom(newSpec)
                 && captureRecorder.spec == newSpec
                 && controller.conflictLabel.stringValue.contains(conflictSpec.display)
                 && hotkeysChanged == hotkeyChangesBeforeConflict)
    controller.clearShortcutButtons[.capture]!.sendAction(controller.clearShortcutButtons[.capture]!.action,
                                                           to: controller.clearShortcutButtons[.capture]!.target)
    precondition(manager.activeSpec(for: .capture) == nil
                 && store.resolvedHotkey(for: .capture) == nil
                 && captureRecorder.spec == nil && controller.conflictLabel.stringValue.isEmpty)
    controller.resetShortcutButtons[.capture]!.sendAction(controller.resetShortcutButtons[.capture]!.action,
                                                           to: controller.resetShortcutButtons[.capture]!.target)
    precondition(manager.activeSpec(for: .capture) == oldSpec
                 && store.resolvedHotkey(for: .capture) == oldSpec
                 && captureRecorder.spec == oldSpec)

    // Recorder key handling: inactive recorder does not capture keys; recording accepts valid chords, rejects bare keys, Esc cancels.
    let recorder = ShortcutRecorderButton(spec: .defaultCapture)
    var recorded: HotkeySpec?
    var cancelled = 0
    recorder.onRecorded = { recorded = $0 }
    recorder.onCancelled = { cancelled += 1 }
    recorder.keyDown(with: ux02Key(UInt16(kVK_ANSI_A), chars: "a"))
    precondition(recorded == nil && recorder.spec == .defaultCapture && !recorder.isRecording)
    precondition(!recorder.performKeyEquivalent(with: ux02Key(UInt16(kVK_ANSI_A), chars: "a", flags: [.command])))
    recorder.beginRecording()
    precondition(recorder.isRecording && recorder.title == L10n.preferencesRecordingShortcut)
    recorder.keyDown(with: ux02Key(UInt16(kVK_ANSI_A), chars: "a"))
    precondition(recorder.isRecording && recorded == nil)
    recorder.keyDown(with: ux02Key(53, chars: "\u{1b}"))
    precondition(!recorder.isRecording && cancelled == 1 && recorded == nil)
    recorder.beginRecording()
    recorder.keyDown(with: ux02Key(UInt16(kVK_ANSI_S), chars: "s", flags: [.control, .option]))
    precondition(!recorder.isRecording && recorded == .defaultCapture)

    // All controls reset back to defaults and close the synthetic preferences window.
    controller.resetAllForTest()
    precondition(store.language == .system && store.appearance == .system
                 && store.saveDirectoryPath == nil && store.resolvedHotkey(for: .capture) == .defaultCapture)
    controller.window.orderOut(nil)
}

private func testUX05SavePathAndWindowCandidates() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ux05-save-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
    let timestamp = SavePathResolver.timestamp(for: baseDate, calendar: Calendar(identifier: .gregorian))
    let expectedTimestamp = SavePathResolver.timestamp(for: baseDate)
    precondition(timestamp == expectedTimestamp && timestamp.hasPrefix("SightParcel-"))
    precondition(SavePathResolver.sequenceBase(1) == "SightParcel-001")
    precondition(SavePathResolver.example(rule: .sequence) == "SightParcel-001.png")
    precondition(SavePathResolver.usableDirectory(nil) == nil)
    precondition(SavePathResolver.usableDirectory("/definitely/not/here/\(UUID().uuidString)") == nil)
    precondition(SavePathResolver.usableDirectory(dir.path)?.path == dir.path)
    let filePath = dir.appendingPathComponent("not-a-dir")
    try Data("x".utf8).write(to: filePath)
    precondition(SavePathResolver.usableDirectory(filePath.path) == nil)

    let baseName = SavePathResolver.timestamp(for: baseDate) + ".png"
    let first = dir.appendingPathComponent(baseName)
    try Data("existing".utf8).write(to: first)
    let second = SavePathResolver.uniqueURL(in: dir, rule: .timestamp, date: baseDate)!
    precondition(second.lastPathComponent == baseName.replacingOccurrences(of: ".png", with: "-2.png"))
    try Data("existing2".utf8).write(to: second)
    let third = SavePathResolver.uniqueURL(in: dir, rule: .timestamp, date: baseDate)!
    precondition(third.lastPathComponent == baseName.replacingOccurrences(of: ".png", with: "-3.png"))
    let firstContents = try Data(contentsOf: first)
    precondition(firstContents == Data("existing".utf8), "resolver must never overwrite existing files")

    let seq1 = dir.appendingPathComponent("SightParcel-001.png")
    let seq5 = dir.appendingPathComponent("SightParcel-005.png")
    try Data("one".utf8).write(to: seq1)
    try Data("five".utf8).write(to: seq5)
    let nextSeq = SavePathResolver.uniqueURL(in: dir, rule: .sequence)!
    precondition(nextSeq.lastPathComponent == "SightParcel-006.png")
    try Data("six".utf8).write(to: nextSeq)
    let afterSeq = SavePathResolver.uniqueURL(in: dir, rule: .sequence)!
    precondition(afterSeq.lastPathComponent == "SightParcel-007.png")
    let seq1Contents = try Data(contentsOf: seq1)
    let seq5Contents = try Data(contentsOf: seq5)
    precondition(seq1Contents == Data("one".utf8) && seq5Contents == Data("five".utf8))

    // Credible window filter: layer 0, on-screen, size >= 64, >= 90% inside the display; stable area sort; bounded.
    let displayFrame = CGRect(x: 0, y: 0, width: 1280, height: 720)
    let pixels = try PixelSize(2560, 1440)
    let descriptors: [WindowBoundaryDescriptor] = [
        WindowBoundaryDescriptor(id: 10, processID: 900, layer: 0, frame: CGRect(x: 100, y: 100, width: 100, height: 100), onScreen: true),
        WindowBoundaryDescriptor(id: 5, processID: 900, layer: 0, frame: CGRect(x: 200, y: 200, width: 200, height: 200), onScreen: true),
        WindowBoundaryDescriptor(id: 3, processID: 900, layer: 0, frame: CGRect(x: 400, y: 200, width: 200, height: 200), onScreen: true),
        WindowBoundaryDescriptor(id: 20, processID: 900, layer: 1, frame: CGRect(x: 50, y: 50, width: 500, height: 500), onScreen: true),
        WindowBoundaryDescriptor(id: 21, processID: 900, layer: 0, frame: CGRect(x: 50, y: 50, width: 63, height: 500), onScreen: true),
        WindowBoundaryDescriptor(id: 22, processID: 900, layer: 0, frame: CGRect(x: -200, y: 50, width: 500, height: 300), onScreen: true),
        WindowBoundaryDescriptor(id: 23, processID: 900, layer: 0, frame: CGRect(x: 50, y: 50, width: 300, height: 300), onScreen: false),
        WindowBoundaryDescriptor(id: 24, processID: 42, layer: 0, frame: CGRect(x: 50, y: 50, width: 400, height: 400), onScreen: true),
        WindowBoundaryDescriptor(id: 25, processID: 900, layer: 0, frame: CGRect(x: CGFloat.nan, y: 0, width: 300, height: 300), onScreen: true),
        WindowBoundaryDescriptor(id: 26, processID: 900, layer: 0, frame: CGRect(x: -50, y: 250, width: 1000, height: 300), onScreen: true)
    ]
    let candidates = WindowCandidateFilter.credible(descriptors, displayFrame: displayFrame,
                                                    displayPixels: pixels, ownPID: 42,
                                                    excludedIDs: [10])
    precondition(candidates.map(\.id) == [26, 3, 5],
                 "credible candidate order/filter got \(candidates.map(\.id))")
    // Pixel mapping flips AppKit y to top-left pixels: id 5 frame (200,200,200,200) -> px (400,640,400,400).
    precondition(candidates.first { $0.id == 5 }?.boundaryPixels == CGRect(x: 400, y: 640, width: 400, height: 400))
    // Partially clipped credible window id 26 maps only its >=90% visible region inside the display.
    precondition(candidates.first { $0.id == 26 }?.boundaryPixels == CGRect(x: 0, y: 340, width: 1900, height: 600))
    let includedOwn = WindowCandidateFilter.credible(descriptors, displayFrame: displayFrame,
                                                    displayPixels: pixels, ownPID: 42,
                                                    excludedIDs: [], includeOwnID: 24)
    precondition(includedOwn.contains { $0.id == 24 } && !candidates.contains { $0.id == 24 })
    let limited = WindowCandidateFilter.credible(descriptors, displayFrame: displayFrame,
                                                 displayPixels: pixels, ownPID: 42,
                                                 maxCount: 1)
    precondition(limited.map(\.id) == [26])
    precondition(WindowCandidateFilter.credible([], displayFrame: displayFrame, displayPixels: pixels, ownPID: 42).isEmpty)
    let refused = WindowCandidateFilter.credible([
        WindowBoundaryDescriptor(id: 1, processID: 900, layer: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 400), onScreen: true),
        WindowBoundaryDescriptor(id: 2, processID: 900, layer: 0, frame: CGRect(x: -500, y: 0, width: 400, height: 400), onScreen: true)
    ], displayFrame: displayFrame, displayPixels: pixels, ownPID: 42)
    precondition(refused.isEmpty, "no credible candidate falls back to manual selection")
}

private func testUX05OverlayMagnifierMemoryAndCandidates() throws {
    try autoreleasepool {
        let viewSize = CGSize(width: 1280, height: 720)
        let frozen1 = try makeSyntheticUX02Frame(width: 2560, height: 1440, assumedSRGB: false)
        let offView = SelectionView(frame: CGRect(origin: .zero, size: viewSize))
        offView.install(frozen1, scale: 2, showsMagnifier: false)
        offView.mouseMoved(with: inlineMouse(.mouseMoved, at: CGPoint(x: 24, y: 24)))
        precondition(offView.loupeFrame == nil, "magnifier off hides loupe")
        offView.reset()

        let frozen2 = try makeSyntheticUX02Frame(width: 2560, height: 1440, assumedSRGB: false)
        var defaults: [Int: ToolStyle] = [
            Int(InlineTool.arrow.command): ToolStyle(colorIndex: 4, widthIndex: 0),
            Int(InlineTool.rectangle.command): ToolStyle(colorIndex: 2, widthIndex: 3)
        ]
        var setDefaultCalls: [(Int, ToolStyle)] = []
        let view = SelectionView(frame: CGRect(origin: .zero, size: viewSize))
        let host = FakeInlineHost()
        view.install(frozen2, scale: 2, showsMagnifier: true,
                     toolDefaults: { defaults[$0] ?? .defaultStyle }, rememberToolStyles: true,
                     onSetDefaultStyle: { command, style in
                         setDefaultCalls.append((command, style))
                         defaults[command] = style
                     })
        view.inlineOpen = { rect, completion in host.open(rect: rect, completion: completion) }
        view.inlineEdit = { version, drawing, completion in
            host.edit(version: version, drawing: drawing, completion: completion)
        }
        view.mouseMoved(with: inlineMouse(.mouseMoved, at: CGPoint(x: 24, y: 24)))
        precondition(view.loupeFrame != nil)
        ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_3)))
        precondition(view.activeToolForTest == .arrow)
        // Arrow starts with the injected default style (white, thinnest).
        let colorBar = view.toolbarColorBar!
        let widthBar = view.toolbarWidthBar!
        colorBar.swatchButtons[4].performClick(nil)
        precondition(colorBar.selectedIndex == 4 && widthBar.selectedIndex == 0)
        inlineDrag(view, from: CGPoint(x: 470, y: 370), to: CGPoint(x: 600, y: 320))
        precondition(view.inlineAnnotationsForTest.count == 1)
        let arrow0 = view.inlineAnnotationsForTest[0]
        precondition(arrow0.kind == .arrow && arrow0.rgba == 0xffffffff
                     && arrow0.width16 == StrokeWidthBar.defaultOptions[0].width16)

        // Change the current arrow style; it is remembered for this arrow tool only.
        colorBar.swatchButtons[1].performClick(nil)
        widthBar.widthButtons[2].performClick(nil)
        precondition(colorBar.selectedIndex == 1 && widthBar.selectedIndex == 2)
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_1)))
        precondition(view.activeToolForTest == .rectangle)
        let rectColor = view.toolbarColorBar!.selectedIndex
        let rectWidth = view.toolbarWidthBar!.selectedIndex
        precondition(rectColor == 2 && rectWidth == 3, "rectangle uses its own default, not arrow's session style")
        inlineDrag(view, from: CGPoint(x: 460, y: 350), to: CGPoint(x: 560, y: 300))
        let rect = view.inlineAnnotationsForTest.last!
        precondition(rect.kind == .rectangle && rect.rgba == 0x20b86bff
                     && rect.width16 == StrokeWidthBar.defaultOptions[3].width16)
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_3)))
        precondition(view.toolbarColorBar!.selectedIndex == 1 && view.toolbarWidthBar!.selectedIndex == 2,
                     "returning to arrow restores its session-remembered style")
        inlineDrag(view, from: CGPoint(x: 480, y: 380), to: CGPoint(x: 610, y: 330))
        let arrow1 = view.inlineAnnotationsForTest.last!
        precondition(arrow1.kind == .arrow && arrow1.rgba == 0x007affff
                     && arrow1.width16 == StrokeWidthBar.defaultOptions[2].width16)

        // "Set as default" invokes the injected preference callback using the current tool style.
        let defaultItem = view.overflowMenu().items.first { $0.title == L10n.editorSetDefaultStyle }!
        _ = defaultItem.target?.perform(defaultItem.action, with: defaultItem)
        precondition(setDefaultCalls.count == 1 && setDefaultCalls[0].0 == Int(InlineTool.arrow.command)
                     && setDefaultCalls[0].1 == ToolStyle(colorIndex: 1, widthIndex: 2))
        view.reset()
    }

    // rememberToolStyles=false: changing current style never leaks to another tool or to a later selection.
    try autoreleasepool {
        let viewSize = CGSize(width: 1280, height: 720)
        let frozen = try makeSyntheticUX02Frame(width: 2560, height: 1440, assumedSRGB: false)
        let defaultArrow = ToolStyle(colorIndex: 4, widthIndex: 0)
        let view = SelectionView(frame: CGRect(origin: .zero, size: viewSize))
        let host = FakeInlineHost()
        view.install(frozen, scale: 2, toolDefaults: { command in
            command == Int(InlineTool.arrow.command) ? defaultArrow : .defaultStyle
        }, rememberToolStyles: false)
        view.inlineOpen = { rect, completion in host.open(rect: rect, completion: completion) }
        view.inlineEdit = { version, drawing, completion in
            host.edit(version: version, drawing: drawing, completion: completion)
        }
        ux02Drag(view, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_3)))
        view.toolbarColorBar!.swatchButtons[1].performClick(nil)
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_1)))
        view.keyDown(with: ux02Key(UInt16(kVK_ANSI_3)))
        precondition(view.toolbarColorBar!.selectedIndex == 4 && view.toolbarWidthBar!.selectedIndex == 0,
                     "tool memory disabled restores defaults per tool")
        view.reset()
    }

    // Window candidates: install auto-selects the first credible candidate; W cycles; manual drag falls back.
    try autoreleasepool {
        let viewSize = CGSize(width: 1280, height: 720)
        let frozen = try makeSyntheticUX02Frame(width: 2560, height: 1440, assumedSRGB: false)
        let candidates = [
            WindowCandidate(id: 101, boundaryPixels: CGRect(x: 100, y: 120, width: 600, height: 400)),
            WindowCandidate(id: 202, boundaryPixels: CGRect(x: 800, y: 200, width: 500, height: 300))
        ]
        let view = SelectionView(frame: CGRect(origin: .zero, size: viewSize))
        view.install(frozen, scale: 2, windowCandidates: candidates)
        precondition(view.windowCandidatesForTest == candidates)
        precondition(view.windowCandidateIndexForTest == 0 && view.selectedPixels == candidates[0].boundaryPixels)
        precondition(view.noticeTextDisplayed?.contains("1") == true)
        view.keyDown(with: ux02Key(13, chars: "w"))
        precondition(view.windowCandidateIndexForTest == 1 && view.selectedPixels == candidates[1].boundaryPixels)
        view.keyDown(with: ux02Key(13, chars: "w"))
        precondition(view.windowCandidateIndexForTest == 0 && view.selectedPixels == candidates[0].boundaryPixels)
        // Manual drag outside the window boundary replaces the candidate selection and clears candidate state.
        ux02Drag(view, from: CGPoint(x: 30, y: 30), to: CGPoint(x: 300, y: 200))
        precondition(view.windowCandidateIndexForTest == nil)
        let manual = view.selectedPixels!
        precondition(manual != candidates[0].boundaryPixels && manual != candidates[1].boundaryPixels)
        // W resumes cycling from the first credible candidate after manual fallback.
        view.keyDown(with: ux02Key(13, chars: "w"))
        precondition(view.windowCandidateIndexForTest == 0 && view.selectedPixels == candidates[0].boundaryPixels)
        // Arrow nudge also abandons candidate state.
        view.keyDown(with: ux02Key(123))
        precondition(view.windowCandidateIndexForTest == nil && view.selectedPixels != candidates[0].boundaryPixels)
        // Late-async candidate metadata must not overwrite an existing manual selection.
        let manualLate = view.selectedPixels
        view.setWindowCandidates(candidates)
        precondition(view.selectedPixels == manualLate && view.windowCandidateIndexForTest == nil)
        // Empty candidate list leaves manual selection intact and W is a no-op.
        let manualBefore = view.selectedPixels
        view.setWindowCandidates([])
        view.keyDown(with: ux02Key(13, chars: "w"))
        precondition(view.windowCandidatesForTest.isEmpty && view.windowCandidateIndexForTest == nil
                     && view.selectedPixels == manualBefore)
        view.reset()
    }
}

func menuToolbarTests() throws {
    _ = NSApplication.shared
    testLanguageResolutionAndCatalog()
    testStatusMenuStateMatrix()
    try testUX05PreferencesStoreAndHotkeys()
    try testUX05PreferencesWindow()
    try testUX05SavePathAndWindowCandidates()
    try testUX05OverlayMagnifierMemoryAndCandidates()
    try testSelectionToolbarLayoutGroupsAppearanceAndAccessibility()
    try testEditorStyleStripAndUndoStability()
    try testInlineToolbarAndFirstStroke()
    try testInlineObjectEditingAndConstraints()
    try testInlineFoldedToolbarAndMenus()
    try testInlineUX04Tools()
    try testInlineAnnotationShortcutMapping()
    try testInlineTextEditorProtectsOriginal()
    try testInlineStepDoubleClickAndPreview()
    try testInlineOutputRevokedOnFailure()
    flushChecks("UX04.1 inline interaction")
    precondition(capture_budget_used() == 0)
    print("Swift UX02/UX03 status menu, adaptive toolbar, inline annotation, L10n (zh-Hans/en), Light/Dark and accessibility checks passed")
}
