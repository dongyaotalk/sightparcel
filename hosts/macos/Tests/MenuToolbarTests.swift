import AppKit
import ScreenCaptureKit

private final class SpyPasteboardMetadata: PasteboardMetadataChecking {
    var hasImage = false
    var metadataChecks = 0

    func hasPinImageType() -> Bool {
        metadataChecks += 1
        return hasImage
    }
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

            // Unimplemented candidate commands (Open Image, Open from Clipboard, Preferences) must NOT appear.
            precondition(idleItems.allSatisfy {
                !$0.title.contains("Preferences") && !$0.title.contains("偏好设置")
                && !$0.title.contains("Open Image") && !$0.title.contains("打开图片")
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

            // 7. Four Pin submenu states (no pins, all visible, partially hidden, all hidden) + separator before Close All.
            let manage = ctrl.item(id: StatusMenuController.ItemID.managePins)!
            let showAll = ctrl.item(id: StatusMenuController.ItemID.showAllPins)!
            let hideAll = ctrl.item(id: StatusMenuController.ItemID.hideAllPins)!
            let closeAll = ctrl.item(id: StatusMenuController.ItemID.closeAllPins)!
            let subItems = manage.submenu!.items
            precondition(subItems.count == 4 && subItems[2].isSeparatorItem && subItems[3] === closeAll)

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

                    // Group ordering: Annotate | Undo (disabled in place) | Cancel | Scroll | Color | Save | Copy (rightmost)
                    let ids = view.toolbarActionIdentifiers
                    if assumed {
                        precondition(ids == ["annotate", "undo", "cancel", "scroll", "colorDisabled", "save", "copy"])
                    } else {
                        precondition(ids == ["annotate", "undo", "cancel", "scroll", "copyHex", "copyRgb", "save", "copy"])
                    }
                    let undoBtn = view.toolbarButton(id: "undo")!
                    let cancelBtn = view.toolbarButton(id: "cancel")!
                    let copyBtn = view.toolbarButton(id: "copy")!
                    precondition(!undoBtn.isEnabled && (undoBtn.toolTip ?? "").contains(L10n.reasonNoInlineUndo))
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
                    precondition(narrowView.toolbarButton(id: "undo") != nil && !narrowView.toolbarButton(id: "undo")!.isEnabled)
                    precondition(!narrowView.toolbarFrame!.intersects(narrowView.selectedViewRect!))
                    // Check folded More (⋯) menu enforces assumed_srgb color refusal.
                    let moreMenu = narrowView.moreColorMenu()
                    if assumed {
                        precondition(narrowView.noticeTextDisplayed == L10n.noticeAssumedSrgb)
                        precondition(moreMenu.items.count == 3 && !moreMenu.items[1].isEnabled && !moreMenu.items[2].isEnabled)
                    } else {
                        precondition(moreMenu.items.count == 2 && moreMenu.items[0].isEnabled && moreMenu.items[1].isEnabled)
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

            // Verify 4 active drawing tools (1-4), color swatches (6), and stroke widths (4).
            let tools = win.toolButtonsForTest
            precondition(tools.count == 4 && win.selectedToolIndex == 2)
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

func menuToolbarTests() throws {
    _ = NSApplication.shared
    testLanguageResolutionAndCatalog()
    testStatusMenuStateMatrix()
    try testSelectionToolbarLayoutGroupsAppearanceAndAccessibility()
    try testEditorStyleStripAndUndoStability()
    precondition(capture_budget_used() == 0)
    print("Swift UX02 status menu, adaptive toolbar, L10n (zh-Hans/en), Light/Dark and accessibility checks passed")
}
