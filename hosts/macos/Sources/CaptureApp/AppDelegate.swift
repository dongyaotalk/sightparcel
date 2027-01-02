import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private struct SavedSelection {
        let pixels: CGRect
        let displaySpec: HostDisplaySpec
        let topology: DisplayTopology
    }

    private let worker = CaptureWorker()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let statusMenu = StatusMenuController()
    private var pinManager: PinManager!
    private let preferences: PreferencesStore
    private let loginItemController: LoginItemControlling
    private var hotkeyManager: HotkeyManager!
    private var preferencesWindow: PreferencesWindowController!
    private var feedback: CompletionFeedback!
    private var monitor: Any?
    private var ticket: Ticket?
    private var topology: DisplayTopology?
    private var display: Display?
    private var frame: Frozen?
    private var overlay: Overlay?
    private var lastSelection: SavedSelection?
    private var scrollController: ScrollCaptureController?
    private var editor: EditorWindow?
    private var picker: NSSavePanel?
    private var generation: UInt64 = 0
    private var epoch: UInt64 = 0
    private var busy = false
    private var quitting = false
    private var waitingForFrame = false
    private var starting = false
    private var inlineActive = false
    private var inlineDocumentMayExist = false
    #if DEVICE_TRIALS
    private var probe: DeviceProbe?
    #endif

    #if DEVICE_TRIALS
    private final class DeviceLoginItemController: LoginItemControlling {
        var isEnabled = false
        func setEnabled(_ enabled: Bool) throws { isEnabled = enabled }
    }
    #endif

    override init() {
        #if DEVICE_TRIALS
        preferences = PreferencesStore(defaults: InMemoryPreferencesDefaults())
        loginItemController = DeviceLoginItemController()
        #else
        preferences = PreferencesStore()
        loginItemController = SystemLoginItemController()
        #endif
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        preferences.applyLanguage()
        preferences.applyAppearance()
        feedback = CompletionFeedback(store: preferences)
        pinManager = PinManager(
            worker: worker,
            nextTicket: { [weak self] in self?.nextGeneration() },
            onStatus: { [weak self] text in
                self?.updateTooltip(text)
            },
            onError: { [weak self] error in
                guard let self else { return }
                self.statusMenu.setTransientIssue(error.localizedDescription)
                self.updateTooltip(error.localizedDescription)
                #if DEVICE_TRIALS
                if self.probe != nil { return }
                #endif
                if !self.quitting {
                    let alert = NSAlert()
                    alert.messageText = L10n.appName
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            },
            onReedit: { [weak self] pinId, closePin in
                self?.reeditPin(pinId, closePin: closePin)
            },
            onCountChanged: { [weak self] in self?.refreshPinMenu() },
            wheelZoomEnabled: { [weak self] in self?.preferences.pinWheelZoom ?? true },
            autoFitClipboard: { [weak self] in self?.preferences.pinAutoFitClipboard ?? true },
            resolvePNGURL: { [weak self] in self?.resolvePreferredPNGURL() }
        )
        pinManager.doubleClickAction = preferences.pinDoubleClickAction
        pinManager.onHistoryChanged = { [weak self] in self?.preferencesWindow?.refresh() }

        if let url = Bundle.main.url(forResource: "SightParcelTemplate", withExtension: "svg"),
           let icon = NSImage(contentsOf: url), icon.isValid {
            icon.isTemplate = true
            icon.accessibilityDescription = L10n.appName
            item.button?.image = icon
        } else {
            item.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: L10n.appName)
        }
        item.button?.toolTip = L10n.appName

        statusMenu.onStartCapture = { [weak self] in self?.trigger(hotkey: false) }
        statusMenu.onCancelCapture = { [weak self] in self?.cancel() }
        statusMenu.onReturnToEditor = { [weak self] in self?.bringEditorToFront() }
        statusMenu.onOpenEditableCopy = { [weak self] in self?.openCopy() }
        statusMenu.onPinClipboard = { [weak self] in self?.pinClipboard() }
        statusMenu.onShowAllPins = { [weak self] in self?.showHiddenPins() }
        statusMenu.onHideAllPins = { [weak self] in self?.hideAllPins() }
        statusMenu.onCloseAllPins = { [weak self] in self?.closeAllPins() }
        statusMenu.onToggleAllPins = { [weak self] in self?.toggleAllPins() }
        statusMenu.onOpenPreferences = { [weak self] in self?.openPreferences() }
        statusMenu.onAbout = { [weak self] in self?.showAbout() }
        statusMenu.onQuit = { NSApp.terminate(nil) }
        statusMenu.onWillOpenRefresh = { [weak self] in
            guard let self else { return }
            if self.statusMenu.permissionIssue && Permissions.allowed {
                self.statusMenu.setPermissionIssue(false)
            }
            if let editor = self.editor {
                self.statusMenu.setPhase(.editing(unsaved: editor.isDocumentEdited))
            }
        }

        refreshPinMenu()
        item.menu = statusMenu.menu

        let registrar: HotkeyRegistering
        #if DEVICE_TRIALS
        // The synthetic UX05 preferences fixture must not claim the user's real global shortcuts.
        registrar = Array(CommandLine.arguments.dropFirst().prefix(2)) == ["--device-test", "ux05-fixture"]
            ? DeviceUX05Registrar() : CarbonHotkeyRegistrar()
        #else
        registrar = CarbonHotkeyRegistrar()
        #endif
        hotkeyManager = HotkeyManager(registrar: registrar, handlers: [
            .capture: { [weak self] in self?.trigger(hotkey: true) },
            .pinClipboard: { [weak self] in self?.pinClipboard() },
            .toggleAllPins: { [weak self] in self?.toggleAllPins() }
        ])
        for action in HotkeyAction.allCases {
            if let spec = preferences.resolvedHotkey(for: action) {
                _ = hotkeyManager.configure(action, spec: spec)
            }
        }
        hotkeyManager.onEffectiveChanged = { [weak self] _, _ in
            self?.syncHotkeysToMenu()
        }
        preferencesWindow = PreferencesWindowController(
            store: preferences, loginItem: loginItemController, hotkeyManager: hotkeyManager)
        preferencesWindow.permissionStatus = { Permissions.allowed }
        preferencesWindow.onOpenPrivacySettings = { Permissions.openPrivacySettings() }
        preferencesWindow.onLanguageChanged = { [weak self] in self?.refreshLocalizedUI() }
        preferencesWindow.onAppearanceChanged = { [weak self] in self?.preferences.applyAppearance() }
        preferencesWindow.onHotkeysChanged = { [weak self] in self?.syncHotkeysToMenu() }
        preferencesWindow.onPreferencesChanged = { [weak self] in self?.applyPreferences() }
        preferencesWindow.pinHistoryProvider = { [weak self] in
            self?.pinManager.historyInfos().map(\.summary) ?? []
        }
        preferencesWindow.onPinHistorySwitch = { [weak self] index in
            guard let self, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
            self.pinManager.switchToHistory(at: index, on: screen)
        }
        preferencesWindow.onPinHistoryClear = { [weak self] in self?.pinManager.clearHistory() }
        syncHotkeysToMenu()
        if hotkeyManager.activeSpec(for: .capture) == nil {
            updateTooltip(L10n.issueHotkeyUnavailable(shortcut: HotkeySpec.defaultCapture.display))
        }

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, busy, editor == nil, overlay == nil, event.keyCode == 53 else { return event }
            cancel()
            return nil
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(topologyChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        #if DEVICE_TRIALS
        probe = DeviceProbe(hotkey: hotkeyManager.activeSpec(for: .capture) != nil)
        probe?.openEditor = { [weak self] url in
            guard let self, !self.busy, !self.quitting else { return }
            self.busy = true
            self.presentEditor().open(url)
        }
        probe?.pinManager = pinManager
        probe?.openPinEditor = { [weak self] pinId in
            self?.reeditPin(pinId, closePin: false)
        }
        probe?.worker = worker
        probe?.nextTicket = { [weak self] in self?.nextGeneration() }
        probe?.bumpEpoch = { [weak self] in self?.topologyChanged() }
        probe?.start(menu: statusMenu.menu, cancel: { [weak self] in self?.cancel() })
        #endif
    }

    private func updateTooltip(_ detail: String?) {
        if let detail, !detail.isEmpty, detail != L10n.statusReady {
            item.button?.toolTip = "\(L10n.appName) · \(detail)"
        } else {
            item.button?.toolTip = L10n.appName
        }
    }

    private func nextGeneration() -> (UInt64, UInt64)? {
        guard !quitting, generation < .max else { return nil }
        generation += 1
        return (generation, epoch)
    }

    private func refreshPinMenu() {
        statusMenu.setPinCounts(PinMenuCounts(open: pinManager.openCount, hidden: pinManager.hiddenCount))
        statusMenu.setDoubleClickAction(pinManager.doubleClickAction)
        preferencesWindow?.refresh()
    }

    private func syncHotkeysToMenu() {
        statusMenu.setHotkeySpecs(
            capture: hotkeyManager.activeSpec(for: .capture),
            pinClipboard: hotkeyManager.activeSpec(for: .pinClipboard),
            toggleAllPins: hotkeyManager.activeSpec(for: .toggleAllPins),
            conflict: hotkeyManager.hasFailure(for: .capture))
        if hotkeyManager.activeSpec(for: .capture) != nil {
            statusMenu.setTransientIssue(nil)
        }
    }

    private func refreshLocalizedUI() {
        statusMenu.refresh()
        item.button?.toolTip = L10n.appName
        preferencesWindow?.refresh()
    }

    private func applyPreferences() {
        preferences.applyLanguage()
        preferences.applyAppearance()
        pinManager.doubleClickAction = preferences.pinDoubleClickAction
        syncHotkeysToMenu()
        refreshPinMenu()
    }

    private func openPreferences() {
        // Opening settings reads local preferences only: no capture and no permission request.
        preferencesWindow.refresh()
        preferencesWindow.show()
    }

    private func toggleAllPins() {
        statusMenu.setTransientIssue(nil)
        pinManager.toggleAllVisibility()
    }

    private func resolvePreferredPNGURL() -> URL? {
        guard let directory = SavePathResolver.usableDirectory(preferences.saveDirectoryPath) else {
            return nil
        }
        return SavePathResolver.uniqueURL(in: directory, rule: preferences.fileNameRule)
    }

    private func bringEditorToFront() {
        guard let editor else { return }
        NSApp.activate(ignoringOtherApps: true)
        editor.makeKeyAndOrderFront(nil)
    }

    private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let version = (Bundle.main.object(forInfoDictionaryKey: "SightParcelVersion") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? "0.1.0-preview.1"
        let alert = NSAlert()
        alert.messageText = L10n.appName
        alert.informativeText = L10n.aboutBody(version: version)
        alert.alertStyle = .informational
        alert.runModal()
    }

    private func pinClipboard() {
        guard !quitting, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        statusMenu.setTransientIssue(nil)
        pinManager.pinFromClipboard(on: screen)
    }

    private func showHiddenPins() { pinManager.showAll() }
    private func hideAllPins() { pinManager.hideAll() }
    private func closeAllPins() { pinManager.closeAll() }

    private func reeditPin(_ pinId: UInt64, closePin: Bool) {
        if editor != nil { bringEditorToFront(); return }
        guard !busy, !starting, !quitting else { return }
        busy = true
        NSApp.activate(ignoringOtherApps: true)
        presentEditor().startFromPin(pinId, closePin: closePin)
    }

    @objc private func topologyChanged() {
        if epoch < .max { epoch += 1 }
        lastSelection = nil
        if editor == nil { cancel() }
    }

    private func trigger(hotkey: Bool = false) {
        if editor != nil {
            bringEditorToFront()
            statusMenu.setTransientIssue(L10n.reasonEditorOpen)
            updateTooltip(L10n.reasonEditorOpen)
            return
        }
        guard !busy, !starting, !quitting, generation < .max, epoch < .max else { return }
        #if DEVICE_TRIALS
        guard let probe, probe.acceptsTrigger(hotkey: hotkey) else { return }
        #endif
        generation += 1
        let id = generation
        busy = true
        statusMenu.clearIssues()
        statusMenu.setPhase(.capturing(L10n.statusWaitingCapture))
        updateTooltip(L10n.statusWaitingCapture)
        #if DEVICE_TRIALS
        probe.triggered(hotkey: hotkey)
        #endif
        NSApp.activate(ignoringOtherApps: true)
        // A modal permission request can run a nested event loop. An Esc,
        // topology change or quit must also invalidate this pending attempt.
        starting = true
        let granted = Permissions.requestIfNeeded { self.busy && !self.quitting && self.generation == id }
        starting = false
        guard busy, !quitting, generation == id else { return }
        guard granted else {
            statusMenu.setPermissionIssue(true)
            finish(ScreenError.permission)
            return
        }
        statusMenu.setPermissionIssue(false)
        do {
            let currentTopology = try DisplayTopology.current()
            let source = try currentTopology.activeSingleDisplay(at: NSEvent.mouseLocation)
            topology = currentTopology
            display = source
            let currentEpoch = epoch
            starting = true
            worker.enqueue({ try $0.begin(id, epoch: currentEpoch) }) { result in
                self.starting = false
                if !self.busy || id != self.generation {
                    if case .success(let late) = result { self.retire(late) }
                    return
                }
                do {
                    let token = try result.get()
                    self.ticket = token
                    try self.validate(token)
                    self.waitingForFrame = true
                    ScreenCapture.freeze(source, ticket: token) { result in
                        DispatchQueue.main.async { self.show(result, source, token) }
                    }
                    #if DEVICE_TRIALS
                    self.probe?.acquiring()
                    #endif
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak token] in
                        guard let self, let token, self.ticket === token, self.waitingForFrame else { return }
                        self.finish(ScreenError.frame)
                    }
                } catch { self.finish(error) }
            }
        } catch { finish(error) }
    }

    private func validate(_ token: Ticket) throws {
        guard busy, token === ticket, generation == token.generation,
              epoch == token.epoch, !quitting else { throw CaptureFailure(5) }
        try token.check()
        guard Permissions.allowed else {
            statusMenu.setPermissionIssue(true)
            throw ScreenError.permission
        }
        let currentTopology = try DisplayTopology.current()
        guard currentTopology == topology,
              let display,
              currentTopology.displays.contains(display.spec) else { throw ScreenError.display }
    }

    private func show(_ result: Result<Frozen, Error>, _ source: Display, _ token: Ticket) {
        guard ticket === token, waitingForFrame else {
            #if DEVICE_TRIALS
            probe?.discarded()
            #endif
            return
        }
        waitingForFrame = false
        do {
            try validate(token)
            let frozen = try result.get()
            #if DEVICE_TRIALS
            probe?.received(frozen)
            #endif
            frame = frozen
            statusMenu.setPhase(.capturing(L10n.statusSelecting))
            updateTooltip(L10n.statusSelecting)
            let restorable: CGRect?
            if preferences.restoreLastSelection,
               let saved = lastSelection, saved.topology == topology, saved.displaySpec == source.spec {
                restorable = saved.pixels
            } else {
                restorable = nil
            }
            overlay = Overlay(
                display: source,
                frozen: frozen,
                restorablePixels: restorable,
                showsMagnifier: preferences.showMagnifier,
                toolDefaults: { [weak self] command in
                    self?.preferences.toolStyle(for: command) ?? .defaultStyle
                },
                rememberToolStyles: preferences.toolMemory,
                onSetDefaultStyle: { [weak self] command, style in
                    self?.preferences.setToolStyle(style, for: command)
                    self?.preferencesWindow?.refresh()
                },
                scrollPrecheck: { [weak self] px in
                    guard let self, let currentDisplay = self.display else {
                        return ScreenError.display.localizedDescription
                    }
                    if case .rejected(let message) = ScrollCapturePrecheck.validate(
                        selectionPixels: px,
                        display: currentDisplay
                    ) {
                        return message
                    }
                    return nil
                },
                openInline: { [weak self] rect, completion in
                    self?.openInline(rect, completion: completion)
                },
                editInline: { [weak self] version, drawing, completion in
                    self?.editInline(version: version, drawing: drawing, completion: completion)
                },
                confirm: { [weak self] rect, destination in
                    self?.select(rect, destination, token)
                },
                confirmInline: { [weak self] _, destination in
                    self?.selectInline(destination)
                },
                cancel: { [weak self] in self?.cancel() }
            )
            let createdOverlay = overlay
            ScreenCapture.credibleWindowCandidates(for: source) { [weak self, weak createdOverlay] candidates in
                guard let self, let createdOverlay, self.overlay === createdOverlay,
                      self.ticket === token, !candidates.isEmpty else { return }
                createdOverlay.setWindowCandidates(candidates)
            }
            #if DEVICE_TRIALS
            if let overlay { probe?.presented(overlay) }
            #endif
        } catch { finish(error) }
    }

    private func select(_ rect: CGRect, _ destination: Destination, _ token: Ticket) {
        guard ticket === token, let frozen = frame else { return }
        if destination == .scroll {
            guard let currentDisplay = display, let currentTopology = topology else {
                finish(ScreenError.display)
                return
            }
            let regionTarget: ScreenCapture.RegionTarget
            switch ScrollCapturePrecheck.validate(selectionPixels: rect, display: currentDisplay) {
            case .rejected(let message):
                // Keep frozen overlay and selection alive so the user can adjust margins and retry.
                overlay?.showScrollNotice(message)
                updateTooltip(message)
                return
            case .ok(let validTarget):
                regionTarget = validTarget
            }
            lastSelection = SavedSelection(pixels: rect, displaySpec: currentDisplay.spec, topology: currentTopology)
            #if DEVICE_TRIALS
            probe?.confirmed()
            #endif
            overlay?.detach()
            overlay = nil
            frame = nil
            // Drop full frozen frame and retire the initial selection ticket immediately
            // before launching region-only bounded scrolling capture.
            retire(token)
            ticket = nil
            topology = nil
            display = nil
            guard let controller = ScrollCaptureController(
                target: regionTarget,
                topology: currentTopology,
                worker: worker,
                isPermissionAllowed: { Permissions.allowed },
                nextTicket: { [weak self] in self?.nextGeneration() },
                onStatus: { [weak self] text in
                    self?.statusMenu.setPhase(.capturing(text))
                    self?.updateTooltip(text)
                },
                onEdit: { [weak self] segTicket, assumed in
                    guard let self else { return }
                    self.scrollController = nil
                    self.presentEditor().start(segTicket, assumed: assumed)
                },
                onPin: { [weak self] segTicket, origin, scale, assumed in
                    guard let self else { return }
                    self.scrollController = nil
                    self.busy = false
                    self.statusMenu.setPhase(.idle)
                    self.pinManager.createFromIngest(
                        segTicket,
                        screenOrigin: origin,
                        backingScale: scale,
                        assumed: assumed
                    ) { _ in }
                },
                onComplete: { [weak self] err, msg in
                    guard let self else { return }
                    self.scrollController = nil
                    self.finish(err, message: msg)
                }
            ) else {
                finish(CaptureFailure(Int32(SP_INVALID)), message: L10n.scrollLeaveMarginError)
                return
            }
            scrollController = controller
            controller.start()
            return
        }
        if destination != .copyHex && destination != .copyRgb,
           let currentDisplay = display, let currentTopology = topology {
            lastSelection = SavedSelection(pixels: rect, displaySpec: currentDisplay.spec, topology: currentTopology)
        }
        #if DEVICE_TRIALS
        probe?.confirmed()
        #endif
        overlay?.detach()
        overlay = nil
        frame = nil
        statusMenu.setPhase(.capturing(L10n.statusPreparing))
        updateTooltip(L10n.statusPreparing)
        // Empty the one-shot handoff before scheduling the UI callback. The
        // queue can still hold the completed job when the UI observes it.
        let assumed = frozen.assumedSRGB
        let color = frozen.color
        let startUs = frozen.startUs
        let endUs = frozen.endUs
        let updateKind = frozen.updateKind
        let stampKind = frozen.stampKind
        let stampUs = frozen.stampUs
        var handoff: Frozen? = frozen
        worker.enqueue({ bridge -> String? in
            let bytes = try autoreleasepool {
                guard let source = handoff else { throw ScreenError.frame }
                defer { handoff = nil }
                return try source.compact(rect, ticket: token)
            }
            #if DEVICE_TRIALS
            if DeviceProbe.active {
                if destination == .copyHex || destination == .copyRgb
                    || (Int(rect.width) == 1 && Int(rect.height) == 1) {
                    guard bytes.count == 4 else { throw ScreenError.frame }
                } else {
                    try Grid.verify(bytes, height: (destination == .edit || destination == .pin) ? 1080 : Grid.height)
                }
            }
            #endif
            let w = Int(rect.width)
            let h = Int(rect.height)
            try bridge.stageDisplayFrame(
                token, index: 0, rgba: bytes, width: w, height: h, color: color,
                startUs: startUs, endUs: endUs, update: updateKind,
                stampKind: stampKind, stampUs: stampUs
            )
            let local = try LogicalRect(x: 0, y: 0, width: w, height: h)
            let desc = CaptureDisplay(
                logical_x: 0, logical_y: 0, logical_w: UInt32(w), logical_h: UInt32(h),
                scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0
            )
            _ = try bridge.composeDisplays(
                token, displays: [desc], selection: local,
                filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
            )
            if destination == .copyHex || destination == .copyRgb {
                let fmt: ColorSampleFormat = destination == .copyHex ? .hex : .rgb
                return try bridge.sampleColor(token, x: 0, y: 0, format: fmt, armClipboard: true)
            }
            return nil
        }) { result in
            guard self.ticket === token else { return }
            do {
                let sampledText = try result.get()
                try self.validate(token)
                #if DEVICE_TRIALS
                if let probe = self.probe {
                    try probe.selected()
                    if probe.memoryCheck {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                            guard self.ticket === token else { return }
                            self.prepare(token, path: nil)
                        }
                        return
                    }
                    if let url = probe.saveURL {
                        self.prepare(token, path: url)
                        return
                    }
                }
                #endif
                if let sampledText {
                    self.statusMenu.setPhase(.committing)
                    try Clipboard.publishText(sampledText, ticket: token)
                    self.finish(nil, message: L10n.statusCopiedColor(sampledText))
                    return
                }
                if destination == .edit {
                    self.ticket = nil
                    self.topology = nil
                    self.display = nil
                    self.presentEditor().start(token, assumed: assumed)
                } else if destination == .pin {
                    let currentDisplay = self.display
                    self.ticket = nil
                    self.topology = nil
                    self.display = nil
                    self.busy = false
                    self.statusMenu.setPhase(.idle)
                    let scale = currentDisplay.map { CGFloat($0.size.width) / max(1, $0.frame.width) }
                        ?? (NSScreen.main?.backingScaleFactor ?? 2)
                    let origin: CGPoint
                    if let d = currentDisplay {
                        let sx = d.frame.width / CGFloat(d.size.width)
                        let sy = d.frame.height / CGFloat(d.size.height)
                        origin = CGPoint(x: d.frame.minX + rect.minX * sx,
                                         y: d.frame.maxY - rect.maxY * sy)
                    } else {
                        origin = CGPoint(x: 80, y: 80)
                    }
                    self.pinManager.createFromIngest(
                        token, screenOrigin: origin,
                        backingScale: scale, assumed: assumed
                    ) { pinResult in
                        #if DEVICE_TRIALS
                        self.probe?.pinned(pinResult)
                        #endif
                    }
                } else if destination == .save {
                    self.choosePath(token)
                } else {
                    self.prepare(token, path: nil)
                }
            } catch { self.finish(error) }
        }
    }

    // MARK: - Inline annotation

    private func openInline(_ rect: CGRect, completion: @escaping (Result<InlineSnapshot, Error>) -> Void) {
        guard !quitting, !inlineActive, let token = ticket, let frozen = frame else {
            completion(.failure(CaptureFailure(Int32(SP_STALE))))
            return
        }
        let w = Int(rect.width), h = Int(rect.height)
        guard w > 0, h > 0 else {
            completion(.failure(CaptureFailure(Int32(SP_INVALID))))
            return
        }
        inlineActive = true
        inlineDocumentMayExist = true
        let assumed = frozen.assumedSRGB
        let color = frozen.color
        let startUs = frozen.startUs
        let endUs = frozen.endUs
        let updateKind = frozen.updateKind
        let stampKind = frozen.stampKind
        let stampUs = frozen.stampUs
        var handoff: Frozen? = frozen
        worker.enqueue({ bridge -> InlineSnapshot in
            try token.check()
            guard let src = handoff else { throw ScreenError.frame }
            let compact = try src.compact(rect, ticket: token)
            handoff = nil
            try bridge.stageDisplayFrame(
                token, index: 0, rgba: compact, width: w, height: h, color: color,
                startUs: startUs, endUs: endUs, update: updateKind,
                stampKind: stampKind, stampUs: stampUs
            )
            let local = try LogicalRect(x: 0, y: 0, width: w, height: h)
            let desc = CaptureDisplay(
                logical_x: 0, logical_y: 0, logical_w: UInt32(w), logical_h: UInt32(h),
                scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0
            )
            _ = try bridge.composeDisplays(
                token, displays: [desc], selection: local,
                filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
            )
            return try bridge.startInline(token, assumed: assumed)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let snapshot):
                guard self.inlineActive, self.ticket === token else {
                    self.worker.enqueue({ bridge in try bridge.end(token) }, { _ in })
                    completion(.failure(CaptureFailure(Int32(SP_CANCELLED))))
                    return
                }
                self.ticket = nil
                self.frame = nil
                self.worker.enqueue({ bridge in try bridge.end(token) }, { _ in })
                completion(.success(snapshot))
            case .failure(let error):
                guard self.inlineActive, self.ticket === token else { return }
                self.inlineActive = false
                completion(.failure(error))
                self.finish(error)
            }
        }
    }

    private func editInline(version: UInt64, drawing: Drawing,
                            completion: @escaping (Result<InlineSnapshot, Error>) -> Void) {
        guard inlineActive, !quitting else {
            completion(.failure(CaptureFailure(Int32(SP_STALE))))
            return
        }
        // Retire this edit ticket before delivering the snapshot: the overlay may
        // synchronously start the next queued edit from the completion handler.
        runInlineTask({ bridge, ticket in
            try bridge.edit(ticket, at: version, drawing)
            return try bridge.inlineSnapshot(ticket)
        }, endInTask: true, done: completion)
    }

    private func runInlineTask<T>(_ task: @escaping (Bridge, Ticket) throws -> T,
                                  endInTask: Bool = false,
                                  done: @escaping (Result<T, Error>) -> Void) {
        guard inlineActive, !quitting, let (generation, epoch) = nextGeneration() else {
            done(.failure(CaptureFailure(Int32(SP_STALE))))
            return
        }
        worker.enqueue({ bridge -> Ticket in
            try bridge.begin(generation, epoch: epoch)
        }) { [weak self] beginResult in
            guard let self else { return }
            switch beginResult {
            case .failure(let error):
                if self.inlineActive { done(.failure(error)) }
            case .success(let ticket):
                guard self.inlineActive, !self.quitting else {
                    self.worker.enqueue({ bridge in
                        _ = try? bridge.end(ticket)
                        _ = try? bridge.closeDocument()
                    }, { _ in })
                    return
                }
                self.ticket = ticket
                self.worker.enqueue({ bridge in
                    do {
                        let value = try task(bridge, ticket)
                        if endInTask { try bridge.end(ticket) }
                        return value
                    } catch {
                        if endInTask { _ = try? bridge.end(ticket) }
                        throw error
                    }
                }) { [weak self] result in
                    guard let self else { return }
                    guard self.inlineActive else {
                        self.worker.enqueue({ bridge in
                            _ = try? bridge.end(ticket)
                            _ = try? bridge.closeDocument()
                        }, { _ in })
                        if self.ticket === ticket { self.ticket = nil }
                        return
                    }
                    if endInTask {
                        if self.ticket === ticket { self.ticket = nil }
                        done(result)
                        return
                    }
                    done(result)
                    if self.ticket === ticket {
                        self.worker.enqueue({ bridge in try bridge.end(ticket) }, { _ in })
                        self.ticket = nil
                    }
                }
            }
        }
    }

    private func selectInline(_ destination: Destination) {
        guard inlineActive else { return }
        switch destination {
        case .copy:
            copyInlineOutput()
        case .save:
            saveInlinePanel()
        case .edit:
            transferInlineToEditor()
        default:
            overlay?.inlineOutputCancelled()
        }
    }

    private func copyInlineOutput() {
        runInlineTask({ bridge, ticket -> Data in
            try bridge.renderForOutput(ticket)
            try bridge.prepare(ticket)
            return try bridge.png(ticket)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let data):
                guard let ticket = self.ticket else {
                    self.inlineOutputFailed(CaptureFailure(Int32(SP_STALE)), destination: .copy)
                    return
                }
                self.statusMenu.setPhase(.committing)
                self.updateTooltip(L10n.statusFinishing)
                do {
                    try Clipboard.publish(data, ticket: ticket)
                    self.finish(nil, message: L10n.statusCopiedPng)
                } catch {
                    self.inlineOutputFailed(error, destination: .copy)
                }
            case .failure(let error):
                self.inlineOutputFailed(error, destination: .copy)
            }
        }
    }

    private func saveInlinePanel() {
        guard inlineActive, picker == nil else { return }
        if let url = resolvePreferredPNGURL(), !FileManager.default.fileExists(atPath: url.path) {
            saveInlineOutput(to: url)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Selection.png"
        panel.canCreateDirectories = false
        panel.message = L10n.savePngMessage
        picker = panel
        panel.begin { [weak self, weak panel] response in
            guard let self, let panel, self.picker === panel else { return }
            self.picker = nil
            guard response == .OK, let url = panel.url, self.inlineActive else {
                self.overlay?.inlineOutputCancelled()
                return
            }
            self.saveInlineOutput(to: url)
        }
    }

    private func saveInlineOutput(to url: URL) {
        runInlineTask({ bridge, ticket in
            try bridge.renderForOutput(ticket)
            try bridge.prepare(ticket)
            try bridge.save(ticket, to: url)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.finish(nil, message: L10n.statusSavedPng)
            case .failure(let error):
                self.inlineOutputFailed(error, destination: .save)
            }
        }
    }

    private func inlineOutputFailed(_ error: Error, destination: Destination) {
        let message = destination == .save
            ? L10n.inlineSaveFailed(error.localizedDescription)
            : L10n.inlineCopyFailed(error.localizedDescription)
        overlay?.inlineOutputFailed(message)
        statusMenu.setPhase(.capturing(L10n.statusSelecting))
        updateTooltip(L10n.statusSelecting)
    }

    private func transferInlineToEditor() {
        guard inlineActive, let view = overlay?.contentView as? SelectionView else { return }
        let counts = view.inlineHistoryCounts
        overlay?.detach()
        overlay = nil
        inlineActive = false
        inlineDocumentMayExist = false
        ticket = nil
        topology = nil
        display = nil
        NSApp.activate(ignoringOtherApps: true)
        presentEditor().startExisting(undoCount: counts.undo, redoCount: counts.redo)
    }

    private func openCopy() {
        if editor != nil { bringEditorToFront(); return }
        guard !busy, !starting, !quitting else { return }
        busy = true
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        panel.message = L10n.openEditableMessage
        picker = panel
        panel.begin { [weak self, weak panel] response in
            guard let self, let panel, self.picker === panel else { return }
            self.picker = nil
            guard response == .OK, let url = panel.url else { self.finish(nil); return }
            self.presentEditor().open(url)
        }
    }

    private func presentEditor() -> EditorWindow {
        statusMenu.setPhase(.editing(unsaved: false))
        updateTooltip(L10n.statusEditing)
        let window = EditorWindow(worker: worker, next: { [weak self] in
            self?.nextGeneration()
        }, finished: { [weak self] error in
            guard let self else { return }
            self.editor = nil
            self.busy = false
            self.statusMenu.setPhase(.idle)
            if let error {
                self.statusMenu.setTransientIssue(error.localizedDescription)
                self.updateTooltip(error.localizedDescription)
            } else {
                self.updateTooltip(nil)
            }
            #if DEVICE_TRIALS
            self.probe?.editorClosed(error)
            #endif
        }, toolDefaults: { [weak self] command in
            self?.preferences.toolStyle(for: command) ?? .defaultStyle
        }, rememberToolStyles: preferences.toolMemory, onSetDefaultStyle: { [weak self] command, style in
            self?.preferences.setToolStyle(style, for: command)
            self?.preferencesWindow?.refresh()
        }, resolvePNGDestination: { [weak self] in
            self?.resolvePreferredPNGURL()
        })
        window.onEditedChanged = { [weak self] unsaved in
            self?.statusMenu.setPhase(.editing(unsaved: unsaved))
        }
        window.onPinned = { [weak self, weak window] snap, image, replaced in
            let scale = window?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            self?.pinManager.installFromEditor(snapshot: snap, image: image,
                                               backingScale: scale, replaced: replaced)
        }
        editor = window
        #if DEVICE_TRIALS
        probe?.editing(window)
        #endif
        return window
    }

    private func choosePath(_ token: Ticket) {
        if let url = resolvePreferredPNGURL(), !FileManager.default.fileExists(atPath: url.path) {
            prepare(token, path: url)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Selection.png"
        panel.canCreateDirectories = false
        panel.message = L10n.savePngMessage
        picker = panel
        panel.begin { [weak self, weak panel] response in
            guard let self, self.ticket === token else { return }
            let url = panel?.url
            self.picker = nil
            guard response == .OK, let url else { self.cancel(); return }
            self.prepare(token, path: url)
        }
    }

    private func prepare(_ token: Ticket, path: URL?) {
        worker.enqueue({ bridge -> Data? in
            try bridge.prepare(token)
            return path == nil ? try bridge.png(token) : nil
        }) { result in
            guard self.ticket === token else { return }
            do {
                let data = try result.get()
                try self.validate(token)
                #if DEVICE_TRIALS
                if let probe = self.probe {
                    probe.prepared(copyBytes: data?.count)
                    if probe.cancelBeforeCommit { self.cancel(); return }
                }
                #endif
                if let path {
                    self.statusMenu.setPhase(.committing)
                    self.updateTooltip(L10n.statusFinishing)
                    self.worker.enqueue({ try $0.save(token, to: path) }) { saved in
                        guard self.ticket === token else { return }
                        do { try saved.get(); self.finish(nil, message: L10n.statusSavedPng) }
                        catch { self.finish(error) }
                    }
                } else if let data {
                    self.statusMenu.setPhase(.committing)
                    self.updateTooltip(L10n.statusFinishing)
                    try Clipboard.publish(data, ticket: token)
                    self.finish(nil, message: L10n.statusCopiedPng)
                }
            } catch { self.finish(error) }
        }
    }

    private func cancel() {
        guard busy else { return }
        if let scrollController {
            scrollController.cancel()
            return
        }
        if let editor {
            if quitting { editor.shutDown() } else { editor.escape() }
            return
        }
        Permissions.cancelPrompt()
        if let ticket, !ticket.cancel() {
            statusMenu.setPhase(.committing)
            updateTooltip(L10n.statusFinishing)
            return
        }
        finish(nil, message: L10n.statusCancelled)
    }

    private func retire(_ token: Ticket) {
        worker.submit { result in
            do { try result.get().end(token) }
            catch {
                DispatchQueue.main.async {
                    self.statusMenu.setTransientIssue(L10n.statusWorkerUnavailable)
                    self.updateTooltip(L10n.statusWorkerUnavailable)
                }
            }
        }
    }

    private func finish(_ error: Error?, message: String = "") {
        busy = false
        waitingForFrame = false
        #if DEVICE_TRIALS
        probe?.completed(error: error, message: message, token: ticket)
        #endif
        if error == nil, !message.isEmpty, message != L10n.statusCancelled {
            feedback?.outputCompleted(success: true)
        }
        let hadInlineDocument = inlineDocumentMayExist
        inlineDocumentMayExist = false
        inlineActive = false
        if let token = ticket {
            if error != nil { token.cancel() }
            retire(token)
        }
        ticket = nil
        frame = nil
        topology = nil
        display = nil
        overlay?.detach()
        overlay = nil
        let activePanel = picker
        picker = nil
        activePanel?.cancel(nil)
        statusMenu.setPhase(.idle)
        if hadInlineDocument {
            worker.enqueue({ bridge in try bridge.closeDocument() }, { _ in })
        }
        if let error {
            if (error as? ScreenError) == .permission {
                statusMenu.setPermissionIssue(true)
            } else {
                statusMenu.setTransientIssue(error.localizedDescription)
            }
            updateTooltip(error.localizedDescription)
        } else {
            updateTooltip(message.isEmpty ? nil : message)
        }
        #if DEVICE_TRIALS
        if probe != nil { return }
        #endif
        if let error, !quitting {
            let alert = NSAlert()
            alert.messageText = L10n.appName
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateLater }
        #if DEVICE_TRIALS
        let interactive = probe == nil
        #else
        let interactive = true
        #endif
        if interactive, let editor, !editor.windowShouldClose(editor) { return .terminateCancel }
        quitting = true
        cancel()
        pinManager.detachAllUI()
        hotkeyManager?.unregisterAll()
        preferencesWindow?.window.orderOut(nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        // terminate(_:) can spin a modal loop while already on the main queue.
        // A second main-queue block cannot run until that first block returns.
        worker.shutdown { [self] error in
            performSelector(onMainThread: #selector(replyToQuit(_:)),
                            with: NSNumber(value: error == nil), waitUntilDone: false,
                            modes: [RunLoop.Mode.modalPanel.rawValue, RunLoop.Mode.default.rawValue,
                                    RunLoop.Mode.common.rawValue])
        }
        return .terminateLater
    }

    @objc private func replyToQuit(_ drained: NSNumber) {
        #if DEVICE_TRIALS
        if probe != nil { print("drained \(drained.boolValue)"); fflush(stdout) }
        #endif
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}
