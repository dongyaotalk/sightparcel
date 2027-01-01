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
    private let menu = NSMenu()
    private let status = NSMenuItem(title: "Ready", action: nil, keyEquivalent: "")
    private let pinsSummary = NSMenuItem(title: "Pins: 0 open", action: nil, keyEquivalent: "")
    private let showPinsItem = NSMenuItem(title: "Show Hidden Pins", action: nil, keyEquivalent: "")
    private let hidePinsItem = NSMenuItem(title: "Hide All Pins", action: nil, keyEquivalent: "")
    private let closePinsItem = NSMenuItem(title: "Close All Pins", action: nil, keyEquivalent: "")
    private var doubleClickItems: [PinDoubleClickAction: NSMenuItem] = [:]
    private var pinManager: PinManager!
    private var hotkey: Hotkey?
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
    #if DEVICE_TRIALS
    private var probe: DeviceProbe?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        pinManager = PinManager(
            worker: worker,
            nextTicket: { [weak self] in self?.nextGeneration() },
            onStatus: { [weak self] text in
                self?.status.title = text
                self?.item.button?.toolTip = "SightParcel · \(text)"
            },
            onError: { [weak self] error in
                guard let self else { return }
                self.status.title = error.localizedDescription
                self.item.button?.toolTip = "SightParcel · \(self.status.title)"
                #if DEVICE_TRIALS
                if self.probe != nil { return }
                #endif
                if !self.quitting {
                    let alert = NSAlert()
                    alert.messageText = "SightParcel"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            },
            onReedit: { [weak self] pinId, closePin in
                self?.reeditPin(pinId, closePin: closePin)
            },
            onCountChanged: { [weak self] in self?.refreshPinMenu() })
        if let url = Bundle.main.url(forResource: "SightParcelTemplate", withExtension: "svg"),
           let icon = NSImage(contentsOf: url), icon.isValid {
            icon.isTemplate = true
            icon.accessibilityDescription = "SightParcel"
            item.button?.image = icon
        } else {
            item.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "SightParcel")
        }
        item.button?.toolTip = "SightParcel"
        menu.addItem(status)
        menu.addItem(.separator())
        let capture = menu.addItem(withTitle: "Capture Selection", action: #selector(fromMenu), keyEquivalent: "")
        capture.target = self
        menu.addItem(withTitle: "Open Editable Copy…", action: #selector(openCopy), keyEquivalent: "o").target = self
        menu.addItem(withTitle: "Pin from Clipboard", action: #selector(pinClipboard), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Cancel Capture", action: #selector(cancel), keyEquivalent: "").target = self
        menu.addItem(.separator())
        pinsSummary.isEnabled = false
        menu.addItem(pinsSummary)
        showPinsItem.target = self
        showPinsItem.action = #selector(showHiddenPins)
        hidePinsItem.target = self
        hidePinsItem.action = #selector(hideAllPins)
        closePinsItem.target = self
        closePinsItem.action = #selector(closeAllPins)
        menu.addItem(showPinsItem)
        menu.addItem(hidePinsItem)
        menu.addItem(closePinsItem)
        let dcParent = NSMenuItem(title: "Double-Click Pin", action: nil, keyEquivalent: "")
        let dcMenu = NSMenu()
        for (action, title) in [(PinDoubleClickAction.close, "Close Pin"),
                                (.reEdit, "Re-edit…"),
                                (.resetZoom, "Reset 1:1")] {
            let entry = NSMenuItem(title: title, action: #selector(selectDoubleClick(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = action.rawValue
            dcMenu.addItem(entry)
            doubleClickItems[action] = entry
        }
        dcParent.submenu = dcMenu
        menu.addItem(dcParent)
        refreshPinMenu()
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit SightParcel", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        hotkey = Hotkey { [weak self] in self?.trigger(hotkey: true) }
        if hotkey == nil { status.title = "Shortcut unavailable · use the menu" }
        else { capture.title += "     ⌃⌥S" }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, busy, editor == nil, overlay == nil, event.keyCode == 53 else { return event }
            cancel()
            return nil
        }
        NotificationCenter.default.addObserver(self, selector: #selector(topologyChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #if DEVICE_TRIALS
        probe = DeviceProbe(hotkey: hotkey != nil)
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
        probe?.start(menu: menu, cancel: { [weak self] in self?.cancel() })
        #endif
    }

    private func nextGeneration() -> (UInt64, UInt64)? {
        guard !quitting, generation < .max else { return nil }
        generation += 1
        return (generation, epoch)
    }

    private func refreshPinMenu() {
        let open = pinManager.openCount
        let hidden = pinManager.hiddenCount
        pinsSummary.title = hidden > 0 ? "Pins: \(open) open (\(hidden) hidden)" : "Pins: \(open) open"
        showPinsItem.isEnabled = hidden > 0
        hidePinsItem.isEnabled = open > hidden
        closePinsItem.isEnabled = open > 0
        for (action, item) in doubleClickItems {
            item.state = pinManager.doubleClickAction == action ? .on : .off
        }
    }

    @objc private func pinClipboard() {
        guard !quitting, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        pinManager.pinFromClipboard(on: screen)
    }

    @objc private func showHiddenPins() { pinManager.showAll() }
    @objc private func hideAllPins() { pinManager.hideAll() }
    @objc private func closeAllPins() { pinManager.closeAll() }

    @objc private func selectDoubleClick(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let action = PinDoubleClickAction(rawValue: raw) else { return }
        pinManager.doubleClickAction = action
        refreshPinMenu()
    }

    private func reeditPin(_ pinId: UInt64, closePin: Bool) {
        if let editor { editor.makeKeyAndOrderFront(nil); return }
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

    @objc private func fromMenu() {
        // Let the menu close before starting the snapshot.
        DispatchQueue.main.async { self.trigger() }
    }

    private func trigger(hotkey: Bool = false) {
        guard !busy, !starting, !quitting, generation < .max, epoch < .max else { return }
        #if DEVICE_TRIALS
        guard let probe, probe.acceptsTrigger(hotkey: hotkey) else { return }
        #endif
        generation += 1
        let id = generation
        busy = true
        #if DEVICE_TRIALS
        probe.triggered(hotkey: hotkey)
        #endif
        status.title = "Waiting for capture…"
        NSApp.activate(ignoringOtherApps: true)
        // A modal permission request can run a nested event loop. An Esc,
        // topology change or quit must also invalidate this pending attempt.
        starting = true
        let granted = Permissions.requestIfNeeded { self.busy && !self.quitting && self.generation == id }
        starting = false
        guard busy, !quitting, generation == id else { return }
        guard granted else { finish(ScreenError.permission); return }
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
        guard Permissions.allowed else { throw ScreenError.permission }
        let currentTopology = try DisplayTopology.current()
        guard currentTopology == topology,
              let display,
              currentTopology.displays.contains(display.spec) else { throw ScreenError.display }
    }

    private func show(_ result: Result<Frozen,Error>, _ source: Display, _ token: Ticket) {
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
            status.title = "Select a region"
            let restorable: CGRect?
            if let saved = lastSelection, saved.topology == topology, saved.displaySpec == source.spec {
                restorable = saved.pixels
            } else {
                restorable = nil
            }
            overlay = Overlay(
                display: source,
                frozen: frozen,
                restorablePixels: restorable,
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
                confirm: { [weak self] rect, destination in
                    self?.select(rect, destination, token)
                },
                cancel: { [weak self] in self?.cancel() }
            )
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
                status.title = message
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
                    self?.status.title = text
                    self?.item.button?.toolTip = "SightParcel · \(text)"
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
                finish(CaptureFailure(Int32(SP_INVALID)),
                       message: "Leave margin outside the selection for scroll controls")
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
        status.title = "Preparing selection…"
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
                    try Clipboard.publishText(sampledText, ticket: token)
                    self.finish(nil, message: "Copied \(sampledText)")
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
                    self.pinManager.createFromIngest(token, screenOrigin: origin,
                                                     backingScale: scale, assumed: assumed) { pinResult in
                        #if DEVICE_TRIALS
                        self.probe?.pinned(pinResult)
                        #endif
                    }
                } else if destination == .save { self.choosePath(token) }
                else { self.prepare(token, path: nil) }
            } catch { self.finish(error) }
        }
    }

    @objc private func openCopy() {
        if let editor { editor.makeKeyAndOrderFront(nil); return }
        guard !busy, !starting, !quitting else { return }
        busy = true
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        panel.message = "Select a local, editable .capart folder."
        picker = panel
        panel.begin { [weak self, weak panel] response in
            guard let self, let panel, self.picker === panel else { return }
            self.picker = nil
            guard response == .OK, let url = panel.url else { self.finish(nil); return }
            self.presentEditor().open(url)
        }
    }

    private func presentEditor() -> EditorWindow {
        status.title = "Editing selection"
        let window = EditorWindow(worker: worker, next: { [weak self] in
            self?.nextGeneration()
        }, finished: { [weak self] error in
            guard let self else { return }
            self.editor = nil
            self.busy = false
            self.status.title = error?.localizedDescription ?? "Ready"
            #if DEVICE_TRIALS
            self.probe?.editorClosed(error)
            #endif
        })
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
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Selection.png"
        panel.canCreateDirectories = false
        panel.message = "Choose a new name in a local folder. Existing files will not be replaced."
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
                    self.worker.enqueue({ try $0.save(token, to: path) }) { saved in
                        guard self.ticket === token else { return }
                        do { try saved.get(); self.finish(nil, message: "Saved PNG") }
                        catch { self.finish(error) }
                    }
                } else if let data {
                    try Clipboard.publish(data, ticket: token)
                    self.finish(nil, message: "Copied PNG")
                }
            } catch { self.finish(error) }
        }
    }

    @objc private func cancel() {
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
        if let ticket, !ticket.cancel() { status.title = "Finishing…"; return }
        finish(nil, message: "Cancelled")
    }

    private func retire(_ token: Ticket) {
        worker.submit { result in
            do { try result.get().end(token) }
            catch { DispatchQueue.main.async { self.status.title = "Worker unavailable · reopen SightParcel" } }
        }
    }

    private func finish(_ error: Error?, message: String = "Ready") {
        busy = false
        waitingForFrame = false
        #if DEVICE_TRIALS
        probe?.completed(error: error, message: message, token: ticket)
        #endif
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
        status.title = error?.localizedDescription ?? message
        item.button?.toolTip = "SightParcel · \(status.title)"
        #if DEVICE_TRIALS
        if probe != nil { return }
        #endif
        if let error, !quitting {
            let alert = NSAlert()
            alert.messageText = "SightParcel"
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
        hotkey = nil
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
        if probe != nil { print("drained \(drained.boolValue)") ; fflush(stdout) }
        #endif
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}
