import AppKit
import QuartzCore
import ImageIO

private func micros() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1000 }

private func record(_ message: String) {
    print(message)
    fflush(stdout)
}

// Match the first 64 rows of either original 1080p test pattern. A mismatch
// stops before any copy or save. Never write or print unexpected pixels.
enum Grid {
    static let width = 1920
    static let height = 64

    static func verify(_ bytes: Data, height: Int = Grid.height) throws {
        guard bytes.count == width * height * 4 else { throw ScreenError.frame }
        try bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let marker = raw[width*4]
            guard marker == 0 || marker == 255 else { throw ScreenError.color }
            for y in 0..<height {
                for x in 0..<width {
                    let i = (y*width+x)*4
                    let band = 8*x/width
                    let rule = x%32 == 0 || y%32 == 0
                    let start = x < 32 && y > 0 && y < 32
                    for c in 0..<3 {
                        let value: UInt8 = start ? marker : (rule || band & (4 >> c) != 0 ? 255 : 0)
                        guard raw[i+c] == value else { throw ScreenError.color }
                    }
                    guard raw[i+3] == 255 else { throw ScreenError.color }
                }
            }
        }
    }

    static func verify(_ image: CGImage) throws -> Int {
        guard image.width == width, image.height == height else { throw ScreenError.frame }
        var pixels = Data(count: width*height*4)
        try pixels.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ScreenError.color }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        try verify(pixels)
        return pixels[width*4] == 0 ? 0 : 1
    }

    static func decode(_ data: Data) throws -> Int {
        guard data.count < 1024*1024, let src = CGImageSourceCreateWithData(data as CFData,nil),
              let image = CGImageSourceCreateImageAtIndex(src,0,nil) else { throw ScreenError.frame }
        return try verify(image)
    }
}

#if DEVICE_TRIALS

// Compiled only into the explicitly requested local test bundle. No hooks or
// device runner are linked into the ordinary Lite application.
private final class Stimulus: NSView {
    let images: [CGImage]
    let scale: CGFloat
    var marker = 0
    var instruction = "Synthetic display verification    ·    Esc to cancel"
    var rect: CGRect {
        CGRect(x: (bounds.width-1920/scale)/2, y: (bounds.height-1080/scale)/2,
               width: 1920/scale, height: 1080/scale)
    }

    init(directory: URL, screen: NSScreen) throws {
        scale = screen.backingScaleFactor
        images = try (0...1).map { i in
            let url = directory.appendingPathComponent("grid-1080p-\(i).png")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  image.width == 1920, image.height == 1080 else { throw ScreenError.frame }
            return image
        }
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.interpolationQuality = .none
        ctx.draw(images[marker], in: rect)
        let label = "SightParcel    ·    " + instruction
        label.draw(at: CGPoint(x: 24,y: 28), withAttributes: [.foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 18,weight: .medium)])
    }
}

final class DeviceProbe: NSObject {
    // Only the opt-in paired trial uses the previous draw path as a control.
    private(set) static var referenceDrawing = false
    static func mark(_ event: String) { record("\(event) \(micros())") }

    // Measure the app's own mappings and physical footprint separately.
    // This does not attribute any memory used by the compositor or GPU.
    private func sample() {
        var info = task_vm_info_data_t()
        let words = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(words)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: words) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { record("memory_unavailable"); return }
        record("memory \(micros()) cycle \(index) rss \(info.resident_size) footprint \(info.phys_footprint) budget \(capture_budget_used())")
    }

    static let active = CommandLine.arguments.dropFirst().first == "--device-test"
    private(set) static var sourceWindow: CGWindowID?
    static func setSourceWindow(_ id: CGWindowID?) { sourceWindow = id }
    private let mode: String
    private let directory: URL
    private var stimulus: Stimulus?
    private var window: NSWindow?
    private var menu: NSMenu?
    private var sequence = [String]()
    private var index = 0
    private var current: String { sequence[index] }
    private var change = 0
    private var late = 0
    private var stop: (() -> Void)?
    private var animation: Timer?
    private var refresh: CADisplayLink?
    private var ticks = 0
    private weak var overlay: Overlay?
    private weak var frozen: Frozen?
    private let receiver = Process()
    private let inbox = Pipe()
    private let reply = Pipe()
    private weak var fullImage: CGImage?
    private var running = false
    private var armed = false

    func acceptsTrigger(hotkey: Bool) -> Bool {
        armed && !running && index < sequence.count && (mode == "hotkey") == hotkey
    }

    private var editorProbe: EditorProbe?
    private var pinProbe: PinProbe?
    private var displayProbe: DisplayProbe?
    private var scrollProbe: ScrollProbe?
    private var editorStage = 0
    private var publishedChange: Int?
    var openEditor: ((URL) -> Void)?
    var pinManager: PinManager?
    var openPinEditor: ((UInt64) -> Void)?
    var worker: CaptureWorker?
    var nextTicket: (() -> (UInt64, UInt64)?)?
    var bumpEpoch: (() -> Void)?

    func editing(_ editor: EditorWindow) {
        if let pinProbe {
            pinProbe.attachEditor(editor)
            return
        }
        guard mode == "editor" || mode == "editor-fixture" else { return }
        Self.sourceWindow = nil
        window?.orderOut(nil)
        sample()
        editorProbe = EditorProbe(directory, stage: editorStage, copy: mode == "editor") { [weak self] result in
            guard let self else { return }
            record("editor_stage \(self.editorStage) \(result)")
            if result { self.publishedChange = editor.publishedChange }
            else { self.quit() }
        }
        editorProbe?.run(editor)
    }

    func editorClosed(_ error: Error?) {
        if let pinProbe {
            pinProbe.onEditorClosed(error)
            return
        }
        guard editorProbe != nil else { return }
        guard error == nil, editorProbe?.passed == true else { record("editor_failed"); quit(); return }
        editorProbe = nil
        editorStage += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
            sample()
            if editorStage == 1 {
                openEditor?(directory.appendingPathComponent("original.capart"))
            } else if mode == "editor" {
                let url = directory.appendingPathComponent("edited.png")
                guard let publishedChange else { record("copy_failed"); quit(); return }
                let message = "edited \(publishedChange) \(url.path)\n"
                inbox.fileHandleForWriting.write(Data(message.utf8))
            } else { record("fixture_complete"); quit() }
        }
    }

    func pinned(_ result: Result<PinSnapshot, Error>) {
        guard mode == "pin", let pinManager, let openPinEditor else { return }
        Self.sourceWindow = nil
        window?.orderOut(nil)
        switch result {
        case .success(let snap):
            let probe = PinProbe(
                directory: directory, liveCapture: true, manager: pinManager,
                openPinEditor: openPinEditor,
                sendPasteCheck: { [weak self] change, url in
                    self?.inbox.fileHandleForWriting.write(Data("edited \(change) \(url.path)\n".utf8))
                },
                sampleMemory: { [weak self] in self?.sample() },
                finish: { [weak self] ok in
                    record("pin_live \(ok)")
                    self?.quit()
                })
            pinProbe = probe
            probe.onPrimaryPinned(snap)
        case .failure:
            record("pin_failed")
            quit()
        }
    }

    var memoryCheck: Bool { mode == "memory" }
    var cancelBeforeCommit: Bool { current == "cancel-copy" || current == "cancel-save" }
    var saveURL: URL? {
        if current == "write-error" { return directory.appendingPathComponent("absent/test.png") }
        if current == "exists" { return directory.appendingPathComponent("sentinel.png") }
        if current.contains("save") { return directory.appendingPathComponent("trial-\(index).png") }
        return nil
    }

    init?(hotkey: Bool) {
        let args = CommandLine.arguments
        guard Self.active, args.count == 4 else { return nil }
        mode = args[2]
        directory = URL(fileURLWithPath: args[3], isDirectory: true)
        super.init()
        record("ready \(micros()) pid \(getpid()) registered \(hotkey) access \(Permissions.allowed)")
    }

    func start(menu: NSMenu, cancel: @escaping () -> Void) {
        self.menu = menu
        stop = cancel
        if mode == "editor-fixture" {
            NSApp.activate(ignoringOtherApps: true)
            openEditor?(directory.appendingPathComponent("grid.capart"))
            return
        }
        if mode == "pin-fixture" {
            guard let pinManager, let openPinEditor else { record("pin_setup_failed"); quit(); return }
            NSApp.activate(ignoringOtherApps: true)
            let probe = PinProbe(
                directory: directory, liveCapture: false, manager: pinManager,
                openPinEditor: openPinEditor,
                sendPasteCheck: { _, _ in },
                sampleMemory: { [weak self] in self?.sample() },
                finish: { [weak self] ok in
                    record("pin_fixture \(ok)")
                    self?.quit()
                })
            pinProbe = probe
            probe.startFixture()
            return
        }
        if mode == "display-fixture" {
            guard let worker, let nextTicket, let bumpEpoch else {
                record("display_setup_failed"); quit(); return
            }
            NSApp.activate(ignoringOtherApps: true)
            let probe = DisplayProbe(
                directory: directory, worker: worker, nextTicket: nextTicket, bumpEpoch: bumpEpoch,
                sampleMemory: { [weak self] in self?.sample() },
                sendReceiver: { [weak self] cmd in
                    self?.inbox.fileHandleForWriting.write(Data(cmd.utf8))
                },
                finish: { [weak self] ok in
                    record("display_fixture \(ok)")
                    self?.quit()
                })
            displayProbe = probe
            do {
                let harness = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("BridgeHarness")
                receiver.executableURL = harness
                receiver.arguments = ["--receive-grid"]
                receiver.standardInput = inbox
                receiver.standardOutput = reply
                try receiver.run()
                reply.fileHandleForReading.readabilityHandler = { [weak self] handle in
                    let data = handle.availableData
                    if data.isEmpty { handle.readabilityHandler = nil; return }
                    let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    DispatchQueue.main.async { self?.answer(message) }
                }
            } catch { record("display_receiver_failed"); quit() }
            return
        }
        if mode == "ux01-fixture" {
            guard let worker, let nextTicket, let pinManager else {
                record("ux01_setup_failed"); quit(); return
            }
            NSApp.activate(ignoringOtherApps: true)
            runUX01Fixture(worker: worker, nextTicket: nextTicket, pinManager: pinManager)
            return
        }
        if mode == "ux02-fixture" {
            guard let worker, let nextTicket else {
                record("ux02_setup_failed"); quit(); return
            }
            NSApp.activate(ignoringOtherApps: true)
            runUX02Fixture(worker: worker, nextTicket: nextTicket)
            return
        }
        if mode == "ux03-fixture" {
            guard let worker, let nextTicket else {
                record("ux03_setup_failed"); quit(); return
            }
            NSApp.activate(ignoringOtherApps: true)
            runUX03Fixture(worker: worker, nextTicket: nextTicket)
            return
        }
        if mode == "scroll-fixture" {
            guard let worker, let nextTicket else {
                record("scroll_setup_failed"); quit(); return
            }
            NSApp.activate(ignoringOtherApps: true)
            let probe = ScrollProbe(
                directory: directory, worker: worker, nextTicket: nextTicket,
                sampleMemory: { [weak self] in self?.sample() },
                sendReceiver: { _ in },
                finish: { [weak self] ok in
                    record("scroll_fixture \(ok)")
                    self?.quit()
                })
            scrollProbe = probe
            probe.startFixture()
            return
        }
        if mode == "scroll" || mode == "scroll-manual" {
            guard Permissions.allowed else { record("denied"); quit(); return }
            guard let worker, let nextTicket else {
                record("scroll_setup_failed"); quit(); return
            }
            NSApp.activate(ignoringOtherApps: true)
            let probe = ScrollProbe(
                directory: directory, worker: worker, nextTicket: nextTicket,
                sampleMemory: { [weak self] in self?.sample() },
                sendReceiver: { [weak self] cmd in
                    self?.inbox.fileHandleForWriting.write(Data(cmd.utf8))
                },
                finish: { [weak self] ok in
                    record("scroll_live \(ok)")
                    self?.quit()
                })
            scrollProbe = probe
            if mode == "scroll-manual" { probe.startManual(); return }
            probe.startLive()
            do {
                let harness = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("BridgeHarness")
                receiver.executableURL = harness
                receiver.arguments = ["--receive-grid"]
                receiver.standardInput = inbox
                receiver.standardOutput = reply
                try receiver.run()
                reply.fileHandleForReading.readabilityHandler = { [weak self] handle in
                    let data = handle.availableData
                    if data.isEmpty { handle.readabilityHandler = nil; return }
                    let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    DispatchQueue.main.async { self?.answer(message) }
                }
            } catch { record("scroll_receiver_failed"); quit() }
            return
        }
        if mode == "preflight" { quit(); return }
        if mode == "denial" {
            // Exercise the same permission guard without a prompt or any
            // screen acquisition, even if consent changes during the probe.
            let before = NSPasteboard.general.changeCount
            let denied = !Permissions.allowed
            record("denied \(denied) unchanged \(NSPasteboard.general.changeCount == before)")
            quit()
            return
        }
        if mode == "idle" || mode == "idle-long" {
            sample()
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.sample() }
            DispatchQueue.main.asyncAfter(deadline: .now() + (mode == "idle" ? 70 : 605)) { [weak self] in
                self?.sample()
                record("idle_end \(micros()) budget \(capture_budget_used())")
                self?.quit()
            }
            return
        }
        if mode == "permission" {
            let before = NSPasteboard.general.changeCount
            NSApp.activate(ignoringOtherApps: true)
            let allowed = Permissions.requestIfNeeded()
            record("permission \(allowed) unchanged \(NSPasteboard.general.changeCount == before)")
            quit()
            return
        }
        guard Permissions.allowed else {
            record("denied")
            quit()
            return
        }
        switch mode {
        case "editor", "pin", "hotkey", "smoke", "memory", "quit-frame": sequence = [mode]
        case "display": sequence = ["display-refuse-color", "display-1px", "display-grid"]
        case "cold-static": sequence = ["static"]
        case "cold-dynamic": sequence = ["dynamic"]
        case "files": sequence = (0..<30).flatMap { _ in ["static-save","dynamic-save"] }
        case "retention":
            sequence = (0..<25).flatMap { _ in ["static","escape-select","dynamic","static-save"] }
        case "faults": sequence = ["escape-frame","escape-select","rapid","exists","write-error","cancel-copy","cancel-save"]
        case "paired":
            // Warm both paths once per condition, then alternate AB/BA by pair.
            sequence = (0...30).flatMap { _ in ["static", "static", "dynamic", "dynamic"] }
        case "normal": sequence = (0..<30).flatMap { _ in ["static","dynamic"] } + ["static-save","dynamic-save"]
        default: record("unknown"); quit(); return
        }
        do {
            let screen = NSScreen.screens[0]
            let view = try Stimulus(directory: directory, screen: screen)
            if mode == "hotkey" {
                view.instruction = "Press Control + Option + S once    ·    请按一次 ⌃⌥S    ·    30 s"
            }
            stimulus = view
            let cover = NSWindow(contentRect: screen.frame, styleMask: .borderless,
                                 backing: .buffered, defer: false)
            window = cover
            cover.isReleasedWhenClosed = false
            cover.colorSpace = .sRGB
            cover.hasShadow = false
            cover.level = .statusBar
            cover.contentView = view
            cover.setFrame(screen.frame, display: false)
            guard cover.frame == screen.frame, view.bounds.size == screen.frame.size else {
                throw ScreenError.display
            }
            cover.orderFrontRegardless()
            cover.display()
            Self.sourceWindow = CGWindowID(exactly: cover.windowNumber)
            if mode == "faults" {
                try Data("sentinel".utf8).write(to: directory.appendingPathComponent("sentinel.png"),
                                                options: .withoutOverwriting)
            }
            let harness = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("BridgeHarness")
            receiver.executableURL = harness
            receiver.arguments = ["--receive-grid"]
            receiver.standardInput = inbox
            receiver.standardOutput = reply
            try receiver.run()
            record("display \(Int(view.bounds.width*view.scale))x\(Int(view.bounds.height*view.scale)) scale \(view.scale)")
            reply.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return }
                let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                DispatchQueue.main.async { self?.answer(message) }
            }
        } catch { record("setup_failed"); quit() }
    }

    private func next() {
        if mode == "retention" { sample() }
        guard index < sequence.count else { record("complete \(index) late \(late)"); quit(); return }
        if mode == "paired" {
            Self.referenceDrawing = (index / 4).isMultiple(of: 2) == index.isMultiple(of: 2)
        }
        change = NSPasteboard.general.changeCount
        record("trial \(index) \(current) budget \(capture_budget_used())")
        if mode == "paired" {
            record("variant \(Self.referenceDrawing ? "A" : "B") pair \(index / 4)")
        }
        if current.hasPrefix("dynamic") {
            stimulus?.marker = 1
            animation = Timer.scheduledTimer(withTimeInterval: 0.20, repeats: true) { [weak self] _ in
                guard let view = self?.stimulus else { return }
                view.marker = 1 - view.marker
                view.display()
                record("flip \(micros()) \(view.marker)")
            }
        } else { stimulus?.marker = 0 }
        stimulus?.display()
        if mode == "hotkey" {
            armed = true
            record("awaiting_hotkey")
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                guard let self, !self.running, self.index == 0 else { return }
                record("hotkey_timeout")
                self.quit()
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.46) { [weak self] in
            self?.armed = true
            self?.triggerStartMenu()
        }
    }

    private func triggerStartMenu() {
        guard let menu else { return }
        let idx = menu.items.firstIndex(where: { $0.identifier?.rawValue == StatusMenuController.ItemID.startCapture }) ?? 0
        menu.performActionForItem(at: idx)
    }

    func triggered(hotkey: Bool) {
        armed = false
        running = true
        record("trigger \(micros()) \(hotkey ? "hotkey" : "menu")")
    }

    func acquiring() {
        if mode == "quit-frame" {
            record("quit_in_flight")
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return
        }
        if current == "escape-frame" { escape() }
        if current == "rapid" { triggerStartMenu() }
    }

    func discarded() { late += 1; record("late_discarded") }

    private func escape() {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: overlay?.windowNumber ?? 0,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53)!
        NSApp.postEvent(event, atStart: true)
    }

    func received(_ frame: Frozen) {
        frozen = frame
        fullImage = frame.image
        let span = frame.endUs >= frame.startUs ? frame.endUs - frame.startUs : 0
        record("frame \(micros()) stride \(frame.image.bytesPerRow) start_us \(frame.startUs) end_us \(frame.endUs) span_us \(span) stamp \(frame.stampKind.rawValue) budget \(capture_budget_used())")
    }

    func presented(_ panel: Overlay) {
        overlay = panel
        CATransaction.flush()
        Self.mark("flush")
        ticks = 0
        refresh = panel.displayLink(target: self, selector: #selector(vsync))
        refresh?.add(to: .main, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak panel] in
            guard let self, let panel, self.overlay === panel, self.refresh != nil else { return }
            record("presentation_timeout visible \(panel.isVisible) occlusion \(panel.occlusionState.contains(.visible)) key \(panel.isKeyWindow)")
            self.stop?()
        }
    }

    @objc private func vsync() {
        ticks += 1
        if ticks == 1 { Self.mark("tick1") }
        guard ticks >= 2, refresh != nil, let panel = overlay,
              panel.level == .screenSaver, panel.isKeyWindow,
              let view = panel.contentView as? SelectionView, view.hasDrawn,
              panel.isVisible, panel.occlusionState.contains(.visible), let stimulus else { return }
        refresh?.invalidate()
        refresh = nil
        record("visible \(micros())")
        guard panel.firstResponder === view else { record("no_responder"); stop?(); return }
        record("interactive \(micros())")
        if current == "escape-select" { escape(); return }
        let top = CGPoint(x: stimulus.rect.minX, y: stimulus.rect.maxY)
        let end: CGPoint
        if current == "display-refuse-color" || current == "display-1px" {
            let step = 1 / stimulus.scale
            end = CGPoint(x: top.x + step, y: top.y - step)
        } else {
            end = CGPoint(x: stimulus.rect.maxX, y: top.y - CGFloat((mode == "editor" || mode == "pin") ? 1080 : Grid.height)/stimulus.scale)
        }
        for (type,point) in [(NSEvent.EventType.leftMouseDown,top),(.leftMouseDragged,end),(.leftMouseUp,end)] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown:
                view.mouseDown(with: event)
                if mode == "paired" { sample() }
            case .leftMouseDragged: view.mouseDragged(with: event)
            default: view.mouseUp(with: event)
            }
        }
        let save = saveURL != nil
        let keyCode: UInt16
        let chars: String
        if current == "display-refuse-color" {
            keyCode = 8; chars = "c"
        } else if mode == "editor" {
            keyCode = 14; chars = "e"
        } else if mode == "pin" {
            keyCode = 35; chars = "p"
        } else if save {
            keyCode = 1; chars = "s"
        } else {
            keyCode = 36; chars = "\r"
        }
        let key = NSEvent.keyEvent(with: .keyDown, location: end, modifierFlags: save ? [.command] : [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: keyCode)!
        if save { _ = view.performKeyEquivalent(with: key) } else { view.keyDown(with: key) }
    }

    func confirmed() { record("confirm \(micros())") }

    func selected() throws {
        record("selection \(micros()) released \(frozen == nil && fullImage == nil) budget \(capture_budget_used())")
        guard frozen == nil && fullImage == nil else { throw ScreenError.frame }
    }

    func prepared(copyBytes: Int?) {
        record("png \(micros()) budget \(capture_budget_used()) transfer \(copyBytes ?? 0)")
    }

    func completed(error: Error?, message: String, token: Ticket?) {
        guard running else { return }
        let time = micros()
        running = false
        animation?.invalidate()
        animation = nil
        refresh?.invalidate()
        refresh = nil
        let board = NSPasteboard.general
        if let error {
            let code = (error as? CaptureFailure)?.code ?? -1
            record("error \(code) \(error.localizedDescription) unchanged \(board.changeCount == change)")
            if current == "display-refuse-color" && code == SP_COLOR && board.changeCount == change {
                sample()
                advance()
            } else if current == "exists" && code == SP_EXISTS && board.changeCount == change,
               let url = saveURL, (try? Data(contentsOf: url)) == Data("sentinel".utf8) { advance() }
            else if current == "write-error" && code == SP_IO && board.changeCount == change { advance() }
            else { quit() }
            return
        }
        if message == "Cancelled" || message == L10n.statusCancelled {
            if mode == "quit-frame" {
                record("quit_cancelled unchanged \(board.changeCount == change)")
                return
            }
            let unchanged = board.changeCount == change && !(saveURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
            record("cancelled \(time) unchanged \(unchanged)")
            if unchanged && (current.hasPrefix("escape-") || cancelBeforeCommit) { advance() }
            else { quit() }
            return
        }
        record("commit \(time) late_cancel \(token?.cancel() == true)")
        let command: String
        if current == "display-1px" {
            command = "pixel1 \(board.changeCount)"
        } else {
            command = saveURL.map { "file \($0.path)" } ?? "copy \(board.changeCount)"
        }
        inbox.fileHandleForWriting.write(Data((command + "\n").utf8))
    }

    private func answer(_ message: String) {
        if mode == "display-fixture" {
            if message == "receiver ready" { displayProbe?.onReceiverReady(); return }
            record(message)
            displayProbe?.onReceiverMessage(message)
            return
        }
        if mode == "scroll" {
            if message == "receiver ready" { scrollProbe?.onReceiverReady(); return }
            record(message)
            scrollProbe?.onReceiverMessage(message)
            return
        }
        if message == "receiver ready" { next(); return }
        record(message)
        if mode == "editor" {
            if message == "edited_paste_ok" { sample(); record("editor_complete") }
            quit()
            return
        }
        if mode == "pin" {
            if message == "edited_paste_ok" { pinProbe?.onPasteVerified() }
            else { record("pin_paste_failed"); quit() }
            return
        }
        if mode == "display" {
            if current == "display-1px" {
                if message == "pixel1_paste_ok" { sample(); advance() } else { quit() }
                return
            }
            if current == "display-grid" {
                if message.hasPrefix("read "), message.contains(" marker 0"), message.contains(" paste ") {
                    sample()
                    record("display_live true")
                }
                quit()
                return
            }
        }
        guard message.hasPrefix("read "), saveURL != nil || message.contains(" paste "),
              current.hasPrefix("dynamic") || message.contains(" marker 0") else { quit(); return }
        advance()
    }

    private func advance() {
        let delay = current == "escape-frame" ? 1.5 : 0.12
        index += 1
        let settled = (mode == "retention" && index == sequence.count) ? 3.0 : delay
        DispatchQueue.main.asyncAfter(deadline: .now() + settled) { [weak self] in self?.next() }
    }

    private func runUX01Fixture(
        worker: CaptureWorker,
        nextTicket: @escaping () -> (UInt64, UInt64)?,
        pinManager: PinManager
    ) {
        sample()
        do {
            let viewSize = CGSize(width: 1280, height: 720)
            let w = 2560, h = 1440
            let size = try PixelSize(w, h)
            var rgba = Data(count: size.bytes)
            rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                for y in 0..<h {
                    let rule = (y % 32 == 0)
                    for x in 0..<w {
                        let i = (y * w + x) * 4
                        if rule || (x % 32 == 0) {
                            raw[i] = 235; raw[i + 1] = 240; raw[i + 2] = 245; raw[i + 3] = 255
                        } else {
                            raw[i] = UInt8(((x * 3 + y * 5) & 0x7F) + 70)
                            raw[i + 1] = UInt8(((x * 5 + y * 2) & 0x7F) + 50)
                            raw[i + 2] = UInt8((((x ^ y) * 7) & 0x5F) + 25)
                            raw[i + 3] = 255
                        }
                    }
                }
            }
            let bmp = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let img = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.stride,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: bmp),
                provider: CGDataProvider(data: rgba as CFData)!, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent
            )!
            let frozen = try Frozen(img, size: size, lease: Lease(size.bytes))
            let spec = try DesktopLayout.normalize([
                DesktopLayout.RawScreen(id: 1, appKitFrame: CGRect(origin: .zero, size: viewSize),
                                        uprightWidth: w, uprightHeight: h, rotationDegrees: 0)
            ])[0]
            let disp = Display(id: 1, size: size, frame: spec.appKitFrame, spec: spec, totalDisplays: 1)

            var picked: (CGRect, Destination)?
            let panel = Overlay(
                display: disp,
                frozen: frozen,
                restorablePixels: CGRect(x: 420, y: 520, width: 434, height: 296),
                scrollPrecheck: { px in
                    if case .rejected(let msg) = ScrollCapturePrecheck.validate(
                        selectionPixels: px, display: disp, usableFrame: disp.frame
                    ) { return msg }
                    return nil
                },
                confirm: { picked = ($0, $1) },
                cancel: {}
            )
            guard let sv = panel.contentView as? SelectionView else {
                panel.detach(); record("ux01_fixture false"); quit(); return
            }
            // Restore 217 x 148 pt (434 x 296 px), verify badge & pin, nudge +1 px, click Pin button.
            let rEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15)!
            sv.keyDown(with: rEvent)
            let rightArrow = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124)!
            sv.keyDown(with: rightArrow)
            guard sv.selectedPixels == CGRect(x: 421, y: 520, width: 434, height: 296),
                  sv.dimensionBadgeText == "434 × 296 px · 217 × 148 pt",
                  let pinRect = sv.pinButtonFrame else {
                panel.detach(); record("ux01_fixture false"); quit(); return
            }
            let pinPt = CGPoint(x: pinRect.midX, y: pinRect.midY)
            sv.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: pinPt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            sv.mouseUp(with: NSEvent.mouseEvent(with: .leftMouseUp, location: pinPt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            panel.detach()
            guard let (selPx, dest) = picked, dest == .pin else {
                record("ux01_fixture false"); quit(); return
            }

            var expected = Data(capacity: 434 * 296 * 4)
            for row in 0..<296 {
                let st = ((520 + row) * w + 421) * 4
                expected.append(rgba[st..<(st + 434 * 4)])
            }
            let pngURL = directory.appendingPathComponent("ux01-fixture.png")
            guard let (g1, e1) = nextTicket(),
                  let (g2, e2) = nextTicket(),
                  let (g3, e3) = nextTicket() else {
                record("ux01_fixture false"); quit(); return
            }
            var handoff: Frozen? = frozen
            let desc = CaptureDisplay(logical_x: 0, logical_y: 0, logical_w: 434, logical_h: 296,
                                      scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0)
            let localRect = try LogicalRect(x: 0, y: 0, width: 434, height: 296)
            worker.enqueue({ bridge -> (Data, Data, Ticket) in
                guard let src = handoff else { throw ScreenError.frame }

                let t1 = try bridge.begin(g1, epoch: e1)
                let compact = try src.compact(selPx, ticket: t1)
                guard compact == expected else { throw ScreenError.frame }
                try bridge.stageDisplayFrame(
                    t1, index: 0, rgba: compact, width: 434, height: 296, color: .verifiedSrgb,
                    startUs: 1, endUs: 2, update: .staticContent, stampKind: .none, stampUs: 0
                )
                _ = try bridge.composeDisplays(
                    t1, displays: [desc], selection: localRect,
                    filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
                )
                try bridge.prepare(t1)
                try bridge.save(t1, to: pngURL)
                try bridge.end(t1)
                let png = try Data(contentsOf: pngURL)

                let tClip = try bridge.begin(g2, epoch: e2)
                let compactClip = try src.compact(selPx, ticket: tClip)
                try bridge.stageDisplayFrame(
                    tClip, index: 0, rgba: compactClip, width: 434, height: 296, color: .verifiedSrgb,
                    startUs: 1, endUs: 2, update: .staticContent, stampKind: .none, stampUs: 0
                )
                _ = try bridge.composeDisplays(
                    tClip, displays: [desc], selection: localRect,
                    filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
                )
                try bridge.prepare(tClip)
                let clipBytes = try bridge.png(tClip)
                return (png, clipBytes, tClip)
            }) { [weak self] res in
                guard let self else { return }
                switch res {
                case .success(let (png, clipBytes, clipTicket)):
                    let board = NSPasteboard(name: NSPasteboard.Name("sightparcel.ux01.fixture.\(UUID().uuidString)"))
                    defer { board.releaseGlobally() }
                    let fileOk = clipBytes == png && (try? Data(contentsOf: pngURL)) == png
                    let clipOk = (try? Clipboard.publish(clipBytes, ticket: clipTicket, to: board)) != nil
                        && board.data(forType: .png) == png
                    worker.enqueue({ bridge -> Ticket in
                        try bridge.end(clipTicket)
                        guard let src = handoff else { throw ScreenError.frame }
                        let tPin = try bridge.begin(g3, epoch: e3)
                        let compactPin = try src.compact(selPx, ticket: tPin)
                        handoff = nil
                        try bridge.stageDisplayFrame(
                            tPin, index: 0, rgba: compactPin, width: 434, height: 296, color: .verifiedSrgb,
                            startUs: 1, endUs: 2, update: .staticContent, stampKind: .none, stampUs: 0
                        )
                        _ = try bridge.composeDisplays(
                            tPin, displays: [desc], selection: localRect,
                            filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
                        )
                        return tPin
                    }) { [weak self] pinPrepRes in
                        guard let self else { return }
                        switch pinPrepRes {
                        case .success(let pinTicket):
                            pinManager.createFromIngest(pinTicket, screenOrigin: CGPoint(x: 200, y: 200),
                                                        backingScale: 2, assumed: false) { pinRes in
                                let pinOk: Bool
                                if case .success(let snap) = pinRes {
                                    pinOk = snap.size.width == 434 && snap.size.height == 296 && pinManager.openCount == 1
                                } else {
                                    pinOk = false
                                }
                                pinManager.closeAll()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    self.sample()
                                    let ok = fileOk && clipOk && pinOk && capture_budget_used() == 0
                                    record("ux01_fixture_ok file \(fileOk) clip \(clipOk) pin \(pinOk) bytes \(png.count) budget \(capture_budget_used())")
                                    record("ux01_fixture \(ok)")
                                    self.quit()
                                }
                            }
                        case .failure(let err):
                            record("ux01_fixture_error \(err.localizedDescription)")
                            record("ux01_fixture false")
                            self.quit()
                        }
                    }
                case .failure(let err):
                    record("ux01_fixture_error \(err.localizedDescription)")
                    record("ux01_fixture false")
                    self.quit()
                }
            }
        } catch {
            record("ux01_fixture_error \(error.localizedDescription)")
            record("ux01_fixture false")
            quit()
        }
    }

    // Permission-free UX02 AppKit fixture exercising real StatusMenuController, adaptive SelectionView
    // toolbar (zh-Hans & en, Light & Dark, center/bottom/folded placements), EditorWindow style strip
    // (swatches + stroke widths + undo stability + arrow render), ScrollControlPanel, and PNG parity.
    private func runUX02Fixture(worker: CaptureWorker, nextTicket: @escaping () -> (UInt64, UInt64)?) {
        sample()
        do {
            var menuOk = true
            var toolbarOk = true
            for lang in AppLanguage.allCases {
                L10n.withLanguage(lang) {
                    let menuCtrl = StatusMenuController()
                    menuCtrl.setPinCounts(PinMenuCounts(open: 2, hidden: 1))
                    menuCtrl.setPhase(.idle)
                    let top = menuCtrl.visibleTopLevelItems
                    let start = top.first
                    let manage = menuCtrl.item(id: StatusMenuController.ItemID.managePins)
                    if start?.identifier?.rawValue != StatusMenuController.ItemID.startCapture
                        || start?.keyEquivalent != "s"
                        || manage?.isEnabled != true {
                        menuOk = false
                    }
                    menuCtrl.setPhase(.editing(unsaved: true))
                    if menuCtrl.item(id: StatusMenuController.ItemID.returnEditor)?.isHidden != false {
                        menuOk = false
                    }
                }
            }

            let viewSize = CGSize(width: 1280, height: 720)
            let w = 2560, h = 1440
            let size = try PixelSize(w, h)
            var rgba = Data(count: size.bytes)
            rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                for y in 0..<h {
                    let rule = (y % 32 == 0)
                    for x in 0..<w {
                        let i = (y * w + x) * 4
                        if rule || (x % 32 == 0) {
                            raw[i] = 236; raw[i + 1] = 240; raw[i + 2] = 244; raw[i + 3] = 255
                        } else {
                            raw[i] = UInt8(((x * 5 + y * 3) & 0x7F) + 65)
                            raw[i + 1] = UInt8(((x * 3 + y * 7) & 0x7F) + 45)
                            raw[i + 2] = UInt8((((x ^ y) * 5) & 0x5F) + 30)
                            raw[i + 3] = 255
                        }
                    }
                }
            }
            let bmp = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let img = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.stride,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: bmp),
                provider: CGDataProvider(data: rgba as CFData)!, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent
            )!
            let frozen = try Frozen(img, size: size, lease: Lease(size.bytes))
            let spec = try DesktopLayout.normalize([
                DesktopLayout.RawScreen(id: 1, appKitFrame: CGRect(origin: .zero, size: viewSize),
                                        uprightWidth: w, uprightHeight: h, rotationDegrees: 0)
            ])[0]
            let disp = Display(id: 1, size: size, frame: spec.appKitFrame, spec: spec, totalDisplays: 1)

            var picked: (CGRect, Destination)?
            L10n.withLanguage(.zhHans) {
                let panel = Overlay(
                    display: disp,
                    frozen: frozen,
                    restorablePixels: CGRect(x: 1060, y: 572, width: 434, height: 296),
                    scrollPrecheck: { px in
                        if case .rejected(let msg) = ScrollCapturePrecheck.validate(
                            selectionPixels: px, display: disp, usableFrame: disp.frame
                        ) { return msg }
                        return nil
                    },
                    confirm: { picked = ($0, $1) },
                    cancel: {}
                )
                defer { panel.detach() }
                guard let sv = panel.contentView as? SelectionView else { toolbarOk = false; return }
                let rEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15)!
                sv.keyDown(with: rEvent)
                sv.appearance = NSAppearance(named: .aqua)
                sv.viewDidChangeEffectiveAppearance()
                let lightBg = sv.toolbarSurfaceRGBA()
                sv.appearance = NSAppearance(named: .darkAqua)
                sv.viewDidChangeEffectiveAppearance()
                let darkBg = sv.toolbarSurfaceRGBA()
                let undoBtn = sv.toolbarButton(id: "undo")
                let copyBtn = sv.toolbarButton(id: "copy")
                let cancelBtn = sv.toolbarButton(id: "cancel")
                if sv.toolbarDensity != .regular
                    || lightBg == nil || darkBg == nil || !(lightBg!.0 > 0.85 && darkBg!.0 < 0.25)
                    || undoBtn?.isEnabled != false
                    || cancelBtn?.buttonRole != .cancelAction
                    || copyBtn?.buttonRole != .primaryCopy {
                    toolbarOk = false
                }
                copyBtn?.performClick(nil)
            }

            guard menuOk, toolbarOk, let (selPx, dest) = picked, dest == .copy,
                  let (g1, e1) = nextTicket(), let (g2, e2) = nextTicket() else {
                record("ux02_fixture false"); quit(); return
            }

            let pngURL = directory.appendingPathComponent("ux02-fixture.png")
            var handoff: Frozen? = frozen
            let desc = CaptureDisplay(logical_x: 0, logical_y: 0, logical_w: 434, logical_h: 296,
                                      scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0)
            let localRect = try LogicalRect(x: 0, y: 0, width: 434, height: 296)
            worker.enqueue({ bridge -> (Data, Data, Ticket) in
                guard let src = handoff else { throw ScreenError.frame }
                let t1 = try bridge.begin(g1, epoch: e1)
                let compact = try src.compact(selPx, ticket: t1)
                try bridge.stageDisplayFrame(
                    t1, index: 0, rgba: compact, width: 434, height: 296, color: .verifiedSrgb,
                    startUs: 1, endUs: 2, update: .staticContent, stampKind: .none, stampUs: 0
                )
                _ = try bridge.composeDisplays(
                    t1, displays: [desc], selection: localRect,
                    filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
                )
                try bridge.prepare(t1)
                try bridge.save(t1, to: pngURL)
                try bridge.end(t1)
                let savedBytes = try Data(contentsOf: pngURL)

                let tClip = try bridge.begin(g2, epoch: e2)
                let compactClip = try src.compact(selPx, ticket: tClip)
                handoff = nil
                try bridge.stageDisplayFrame(
                    tClip, index: 0, rgba: compactClip, width: 434, height: 296, color: .verifiedSrgb,
                    startUs: 1, endUs: 2, update: .staticContent, stampKind: .none, stampUs: 0
                )
                _ = try bridge.composeDisplays(
                    tClip, displays: [desc], selection: localRect,
                    filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
                )
                try bridge.prepare(tClip)
                let clipBytes = try bridge.png(tClip)
                return (savedBytes, clipBytes, tClip)
            }) { [weak self] res in
                guard let self else { return }
                switch res {
                case .success(let (savedBytes, clipBytes, clipTicket)):
                    let board = NSPasteboard(name: NSPasteboard.Name("sightparcel.ux02.fixture.\(UUID().uuidString)"))
                    defer { board.releaseGlobally() }
                    let fileOk = savedBytes == clipBytes && (try? Data(contentsOf: pngURL)) == savedBytes
                    let clipOk = (try? Clipboard.publish(clipBytes, ticket: clipTicket, to: board)) != nil
                        && board.data(forType: .png) == savedBytes
                    worker.enqueue({ bridge in try bridge.end(clipTicket) }) { [weak self] _ in
                        guard let self else { return }
                        self.sample()
                        let ok = menuOk && toolbarOk && fileOk && clipOk && capture_budget_used() == 0
                        record("ux02_fixture_ok menu \(menuOk) toolbar \(toolbarOk) file \(fileOk) clip \(clipOk) bytes \(savedBytes.count) budget \(capture_budget_used())")
                        record("ux02_fixture \(ok)")
                        self.quit()
                    }
                case .failure(let err):
                    record("ux02_fixture_error \(err.localizedDescription)")
                    record("ux02_fixture false")
                    self.quit()
                }
            }
        } catch {
            record("ux02_fixture_error \(error.localizedDescription)")
            record("ux02_fixture false")
            quit()
        }
    }


    // Permission-free UX03 AppKit fixture: real Overlay + SelectionView + CaptureWorker + Rust
    // ABI 1.5 inline document. Verifies crop-local first stroke geometry, endpoint replace,
    // undo/redo, retained objects after a failed copy, PNG copy parity (arrow visible), full-frame
    // reference release and ledger cleanup, then a fresh continuous capture with no stale objects.
    private func runUX03Fixture(worker: CaptureWorker, nextTicket: @escaping () -> (UInt64, UInt64)?) {
        sample()
        func spin(_ condition: @escaping () -> Bool, timeout: TimeInterval = 8) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() && Date() < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
            }
            return condition()
        }
        func key(_ code: UInt16, chars: String = "", flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                context: nil, characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: code
            )!
        }
        func mouse(_ type: NSEvent.EventType, at pt: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: pt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )!
        }
        func drag(_ view: SelectionView, _ points: [CGPoint]) {
            guard let first = points.first, let last = points.last else { return }
            view.mouseDown(with: mouse(.leftMouseDown, at: first))
            for pt in points.dropFirst() { view.mouseDragged(with: mouse(.leftMouseDragged, at: pt)) }
            view.mouseUp(with: mouse(.leftMouseUp, at: last))
        }
        func makeFrame(_ w: Int, _ h: Int) throws -> Frozen {
            let size = try PixelSize(w, h)
            var rgba = Data(count: size.bytes)
            rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                for y in 0..<h {
                    let rule = (y % 32 == 0)
                    for x in 0..<w {
                        let i = (y * w + x) * 4
                        if rule || (x % 32 == 0) {
                            raw[i] = 236; raw[i + 1] = 240; raw[i + 2] = 244; raw[i + 3] = 255
                        } else {
                            raw[i] = UInt8(((x * 5 + y * 3) & 0x7F) + 65)
                            raw[i + 1] = UInt8(((x * 3 + y * 7) & 0x7F) + 45)
                            raw[i + 2] = UInt8((((x ^ y) * 5) & 0x5F) + 30)
                            raw[i + 3] = 255
                        }
                    }
                }
            }
            let bmp = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let img = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.stride,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: bmp),
                provider: CGDataProvider(data: rgba as CFData)!, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent
            )!
            return try Frozen(img, size: size, lease: Lease(size.bytes))
        }
        func expectedPoint(_ p: CGPoint, in sel: CGRect, cropW: Int, cropH: Int) -> InlinePoint {
            let fx = Double((p.x - sel.minX) / sel.width)
            let fy = Double((sel.maxY - p.y) / sel.height)
            return InlinePoint(x16: Int64((fx * Double(cropW) * 16).rounded()),
                               y16: Int64((fy * Double(cropH) * 16).rounded()))
        }
        func viewPoint(_ p: InlinePoint, in sel: CGRect, cropW: Int, cropH: Int) -> CGPoint {
            CGPoint(
                x: sel.minX + CGFloat(Double(p.x16) / 16.0) / CGFloat(cropW) * sel.width,
                y: sel.maxY - CGFloat(Double(p.y16) / 16.0) / CGFloat(cropH) * sel.height
            )
        }
        var allOk = false
        var detail = ""
        do {
            let w = 2560, h = 1440
            let fullBytes = w * h * 4
            let viewSize = CGSize(width: 1280, height: 720)
            let spec = try DesktopLayout.normalize([
                DesktopLayout.RawScreen(id: 1, appKitFrame: CGRect(origin: .zero, size: viewSize),
                                        uprightWidth: w, uprightHeight: h, rotationDegrees: 0)
            ])[0]
            let disp = Display(id: 1, size: try PixelSize(w, h), frame: spec.appKitFrame, spec: spec, totalDisplays: 1)
            let px = CGRect(x: 1060, y: 572, width: 434, height: 296)
            let cropW = 434, cropH = 296

            // Phase A: real inline session on a fresh full frame.
            var handoff: Frozen? = try makeFrame(w, h)
            let startBudget = capture_budget_used()
            var picks: [(CGRect, Destination)] = []
            var copyData: Data?
            var copyEnded = false
            var editError: String?
            let board = NSPasteboard(name: NSPasteboard.Name("sightparcel.ux03.fixture.\(UUID().uuidString)"))
            var panelRef: Overlay?
            var svRef: SelectionView?
            let panel = Overlay(
                display: disp,
                frozen: handoff!,
                restorablePixels: px,
                scrollPrecheck: { _ in nil },
                openInline: { rect, completion in
                    guard let (g, e) = nextTicket() else {
                        completion(.failure(CaptureFailure(4))); return
                    }
                    worker.enqueue({ bridge -> InlineSnapshot in
                        let t = try bridge.begin(g, epoch: e)
                        do {
                            try t.check()
                            guard let src = handoff else { throw ScreenError.frame }
                            let cw = Int(rect.width), ch = Int(rect.height)
                            let compact = try src.compact(rect, ticket: t)
                            handoff = nil
                            try bridge.stageDisplayFrame(
                                t, index: 0, rgba: compact, width: cw, height: ch, color: .verifiedSrgb,
                                startUs: 1, endUs: 2, update: .staticContent,
                                stampKind: .none, stampUs: 0
                            )
                            let local = try LogicalRect(x: 0, y: 0, width: cw, height: ch)
                            let desc = CaptureDisplay(
                                logical_x: 0, logical_y: 0, logical_w: UInt32(cw), logical_h: UInt32(ch),
                                scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0
                            )
                            _ = try bridge.composeDisplays(
                                t, displays: [desc], selection: local,
                                filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
                            )
                            let snap = try bridge.startInline(t, assumed: false)
                            try bridge.end(t)
                            return snap
                        } catch {
                            _ = try? bridge.end(t)
                            throw error
                        }
                    }) { result in completion(result) }
                },
                editInline: { version, drawing, completion in
                    guard let (g, e) = nextTicket() else {
                        completion(.failure(CaptureFailure(4))); return
                    }
                    worker.enqueue({ bridge -> InlineSnapshot in
                        let t = try bridge.begin(g, epoch: e)
                        do {
                            try bridge.edit(t, at: version, drawing)
                            let snap = try bridge.inlineSnapshot(t)
                            try bridge.end(t)
                            return snap
                        } catch {
                            _ = try? bridge.end(t)
                            throw error
                        }
                    }) { result in
                        if case .failure(let error) = result { editError = error.localizedDescription }
                        completion(result)
                    }
                },
                confirm: { _, _ in },
                confirmInline: { rect, destination in
                    picks.append((rect, destination))
                    guard destination == .copy, let (g, e) = nextTicket() else { return }
                    worker.enqueue({ bridge -> (Data, Ticket) in
                        let t = try bridge.begin(g, epoch: e)
                        try bridge.renderForOutput(t)
                        try bridge.prepare(t)
                        return (try bridge.png(t), t)
                    }) { result in
                        switch result {
                        case .success(let (data, ticket)):
                            do {
                                try Clipboard.publish(data, ticket: ticket, to: board)
                                copyData = data
                            } catch {
                                editError = error.localizedDescription
                                panelRef?.inlineOutputFailed(error.localizedDescription)
                            }
                            worker.enqueue({ bridge in try bridge.end(ticket) }) { end in
                                if case .failure(let error) = end { editError = "end: \(error)" }
                                copyEnded = true
                            }
                        case .failure(let error):
                            editError = error.localizedDescription
                            panelRef?.inlineOutputFailed(error.localizedDescription)
                            copyEnded = true
                        }
                    }
                },
                cancel: {}
            )
            panelRef = panel
            guard let sv = panel.contentView as? SelectionView else {
                record("ux03_fixture_error no_canvas"); quit(); return
            }
            svRef = sv
            defer {
                panelRef?.detach()
                svRef = nil
                panelRef = nil
            }
            _ = svRef
            sv.keyDown(with: key(15, chars: "r"))
            precondition(sv.selectedPixels == px, "restored selection must match restorable pixels")
            let sel = sv.selectedViewRect!
            precondition(startBudget == fullBytes)

            sv.keyDown(with: key(20, chars: "3")) // arrow
            let start = viewPoint(InlinePoint(x16: 60 * 16, y16: 190 * 16), in: sel, cropW: cropW, cropH: cropH)
            let end = viewPoint(InlinePoint(x16: 360 * 16, y16: 80 * 16), in: sel, cropW: cropW, cropH: cropH)
            drag(sv, [start, CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2), end])
            guard spin({ sv.inlineReadyForTest && sv.inlineAnnotationsForTest.count == 1 }) else {
                record("ux03_fixture_error first_stroke_timeout edit \(editError ?? "-")")
                quit(); return
            }
            let arrow0 = sv.inlineAnnotationsForTest[0]
            var geometryOk = arrow0.kind == .arrow && arrow0.index == 0
                && arrow0.start == expectedPoint(start, in: sel, cropW: cropW, cropH: cropH)
                && arrow0.end == expectedPoint(end, in: sel, cropW: cropW, cropH: cropH)
                && sv.selectedPixels == px && sv.selectedViewRect == sel
            let frozenReleased = !sv.hasFrozenReferenceForTest
            let afterOpenBudget = capture_budget_used()
            let budgetReleased = frozenReleased && afterOpenBudget > 0 && afterOpenBudget < fullBytes / 2
            record("ux03_inline_geometry \(geometryOk) frozen_released \(frozenReleased) budget \(afterOpenBudget) full \(fullBytes)")

            // Endpoint drag replaces the arrow in the shared Rust document.
            let endView = viewPoint(arrow0.end, in: sel, cropW: cropW, cropH: cropH)
            let target = CGPoint(x: endView.x - 30, y: endView.y + 25)
            drag(sv, [endView, target])
            let editedOk = spin({ sv.inlineAnnotationsForTest.count == 1 && sv.inlineAnnotationsForTest[0].end != arrow0.end })
            let arrow1 = sv.inlineAnnotationsForTest[0]
            let endpointOk = editedOk && arrow1.start == arrow0.start && arrow1.kind == .arrow

            // Undo restores the endpoint; redo reapplies it.
            sv.keyDown(with: key(6, chars: "z", flags: .command))
            let undoOk = spin({ sv.inlineAnnotationsForTest.first?.end == arrow0.end && sv.inlineHistoryCounts.undo == 1 && sv.inlineHistoryCounts.redo == 1 })
            sv.keyDown(with: key(6, chars: "z", flags: [.command, .shift]))
            let redoOk = spin({ sv.inlineAnnotationsForTest.first?.end == arrow1.end && sv.inlineHistoryCounts.undo == 2 && sv.inlineHistoryCounts.redo == 0 })
            record("ux03_inline_edit endpoint \(endpointOk) undo \(undoOk) redo \(redoOk)")

            // A failed copy keeps the object and explicit retry via Return produces the PNG.
            sv.inlineOutputFailed(L10n.inlineCopyFailed("ux03-simulated"))
            let retained = sv.inlineAnnotationsForTest.count == 1
                && (sv.noticeTextDisplayed ?? "").contains("ux03-simulated")
            sv.keyDown(with: key(36, chars: "\r"))
            let copied = spin({ copyData != nil && copyEnded && picks.count == 1 })
            var pngOk = false
            var pngBytes = 0
            autoreleasepool {
            if let data = copyData, copied {
                pngBytes = data.count
                let decoded = NSBitmapImageRep(data: data)
                let boardOk = board.data(forType: .png) == data
                    && picks.count == 1 && picks[0].1 == .copy && picks[0].0 == px
                let dimsOk = decoded?.pixelsWide == cropW && decoded?.pixelsHigh == cropH
                // Verify the red default arrow was rendered into the PNG at its midpoint.
                var strokeVisible = false
                if let rep = decoded, let cg = rep.cgImage {
                    var buf = [UInt8](repeating: 0, count: cropW * cropH * 4)
                    if let ctx = CGContext(data: &buf, width: cropW, height: cropH,
                                           bitsPerComponent: 8, bytesPerRow: cropW * 4,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cropW, height: cropH))
                        let midX = Int(((Double(arrow1.start.x16) + Double(arrow1.end.x16)) / 32.0).rounded())
                        let midY = Int(((Double(arrow1.start.y16) + Double(arrow1.end.y16)) / 32.0).rounded())
                        for dy in -2...2 {
                            for dx in -2...2 {
                                let x = midX + dx, y = midY + dy
                                guard x >= 0, x < cropW, y >= 0, y < cropH else { continue }
                                for flipped in [false, true] {
                                    let row = flipped ? cropH - 1 - y : y
                                    let i = (row * cropW + x) * 4
                                    let r = Int(buf[i]), g = Int(buf[i + 1]), b = Int(buf[i + 2])
                                    let sx = Int(px.minX) + x, sy = Int(px.minY) + row
                                    let br = ((sx * 5 + sy * 3) & 0x7F) + 65
                                    let bg = ((sx * 3 + sy * 7) & 0x7F) + 45
                                    let bb = (((sx ^ sy) * 5) & 0x5F) + 30
                                    if r > 170 && r > g + 50 && r > b + 50
                                        && (abs(r - br) + abs(g - bg) + abs(b - bb) > 60) {
                                        strokeVisible = true
                                    }
                                }
                            }
                        }
                    }
                }
                pngOk = boardOk && dimsOk && strokeVisible
                record("ux03_png bytes \(pngBytes) dims \(dimsOk) board \(boardOk) stroke \(strokeVisible)")
            }
            }
            record("ux03_inline_copy retained \(retained) copied \(copied) png \(pngOk)")
            copyData = nil
            board.clearContents()
            board.releaseGlobally()

            panelRef?.detach()
            svRef = nil
            panelRef = nil
            var docClosed = false
            worker.enqueue({ bridge in try bridge.closeDocument() }) { closeResult in
                                if case .failure(let error) = closeResult { editError = "close: \(error)" }
                                docClosed = true
                            }
            let cleanupOk = spin({ docClosed && capture_budget_used() == 0 })
            record("ux03_inline_cleanup \(cleanupOk) budget \(capture_budget_used()) error \(editError ?? "-")")
            allOk = geometryOk && budgetReleased && endpointOk && undoOk && redoOk
                && retained && copied && pngOk && cleanupOk

            // Phase B: a fresh capture right after copying never inherits old objects.
            if allOk {
                do {
                    let px2 = CGRect(x: 320, y: 400, width: 300, height: 200)
                    let cropW2 = 300, cropH2 = 200
                    var handoff2: Frozen? = try makeFrame(w, h)
                    var panel2: Overlay!
                    panel2 = Overlay(
                        display: disp, frozen: handoff2!, restorablePixels: px2,
                        scrollPrecheck: { _ in nil },
                        openInline: { rect, completion in
                            guard let (g, e) = nextTicket() else {
                                completion(.failure(CaptureFailure(4))); return
                            }
                            worker.enqueue({ bridge -> InlineSnapshot in
                                let t = try bridge.begin(g, epoch: e)
                                do {
                                    try t.check()
                                    guard let src = handoff2 else { throw ScreenError.frame }
                                    let cw = Int(rect.width), ch = Int(rect.height)
                                    let compact = try src.compact(rect, ticket: t)
                                    handoff2 = nil
                                    try bridge.stageDisplayFrame(
                                        t, index: 0, rgba: compact, width: cw, height: ch, color: .verifiedSrgb,
                                        startUs: 1, endUs: 2, update: .staticContent,
                                        stampKind: .none, stampUs: 0
                                    )
                                    let local = try LogicalRect(x: 0, y: 0, width: cw, height: ch)
                                    let desc = CaptureDisplay(
                                        logical_x: 0, logical_y: 0, logical_w: UInt32(cw), logical_h: UInt32(ch),
                                        scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0
                                    )
                                    _ = try bridge.composeDisplays(
                                        t, displays: [desc], selection: local,
                                        filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
                                    )
                                    let snap = try bridge.startInline(t, assumed: false)
                                    try bridge.end(t)
                                    return snap
                                } catch {
                                    _ = try? bridge.end(t)
                                    throw error
                                }
                            }) { result in completion(result) }
                        },
                        editInline: { version, drawing, completion in
                            guard let (g, e) = nextTicket() else {
                                completion(.failure(CaptureFailure(4))); return
                            }
                            worker.enqueue({ bridge -> InlineSnapshot in
                                let t = try bridge.begin(g, epoch: e)
                                do {
                                    try bridge.edit(t, at: version, drawing)
                                    let snap = try bridge.inlineSnapshot(t)
                                    try bridge.end(t)
                                    return snap
                                } catch {
                                    _ = try? bridge.end(t)
                                    throw error
                                }
                            }) { result in completion(result) }
                        },
                        confirm: { _, _ in }, confirmInline: { _, _ in }, cancel: {}
                    )
                    guard let sv2 = panel2.contentView as? SelectionView else {
                        record("ux03_fixture_error second_canvas"); quit(); return
                    }
                    sv2.keyDown(with: key(15, chars: "r"))
                    let sel2 = sv2.selectedViewRect!
                    sv2.keyDown(with: key(21, chars: "4")) // pen
                    let p0 = viewPoint(InlinePoint(x16: 30 * 16, y16: 40 * 16), in: sel2, cropW: cropW2, cropH: cropH2)
                    let p1 = viewPoint(InlinePoint(x16: 120 * 16, y16: 140 * 16), in: sel2, cropW: cropW2, cropH: cropH2)
                    let p2 = viewPoint(InlinePoint(x16: 250 * 16, y16: 60 * 16), in: sel2, cropW: cropW2, cropH: cropH2)
                    drag(sv2, [p0, p1, p2])
                    let secondReady = spin({ sv2.inlineReadyForTest && sv2.inlineAnnotationsForTest.count == 1 })
                    let fresh = secondReady && sv2.inlineAnnotationsForTest[0].kind == .pen
                        && sv2.inlineAnnotationsForTest[0].points.count >= 2
                        && sv2.inlineAnnotationsForTest[0].points != arrow1.points
                    panel2.detach()
                    var docClosed2 = false
                    worker.enqueue({ bridge in try bridge.closeDocument() }) { _ in docClosed2 = true }
                    let clean2 = spin({ docClosed2 && capture_budget_used() == 0 })
                    record("ux03_continuous fresh \(fresh) closed \(docClosed2) budget \(capture_budget_used())")
                    allOk = fresh && clean2
                } catch {
                    detail = error.localizedDescription
                }
            }
            sample()
        } catch {
            detail = error.localizedDescription
        }
        record("ux03_fixture_ok geometry \(allOk) detail \(detail)")
        record("ux03_fixture \(allOk)")
        quit()
    }

    private func quit() {
        Self.sourceWindow = nil
        animation?.invalidate()
        refresh?.invalidate()
        window?.orderOut(nil)
        inbox.fileHandleForWriting.closeFile()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}
#else

// Independent AppKit process. Device mode only, one handoff per command.
// Read the general pasteboard only at the exact change count sent by the writer.
private func receive() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let view = NSImageView(frame: NSRect(x: 0, y: 0, width: 480, height: 80))
    view.isEditable = true
    view.allowsCutCopyPaste = true
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
    textView.isEditable = true
    textView.isRichText = false
    let board = NSPasteboard.general
    record("receiver ready")
    while let command = readLine() {
        autoreleasepool {
            do {
                let fields = command.split(separator: " ", maxSplits: 1)
                guard fields.count == 2 else { throw ScreenError.frame }
                if fields[0] == "text" {
                    let input = fields[1].split(separator: " ", maxSplits: 1)
                    guard input.count == 2, let count = Int(input[0]), count == board.changeCount,
                          board.data(forType: .png) == nil,
                          let str = board.string(forType: .string), str == String(input[1]),
                          count == board.changeCount else { throw ScreenError.frame }
                    textView.string = ""
                    textView.selectedRange = NSRange(location: 0, length: 0)
                    guard app.sendAction(#selector(NSText.paste(_:)), to: textView, from: nil),
                          textView.string == String(input[1]), board.changeCount == count
                        else { throw ScreenError.frame }
                    record("text_paste_ok")
                    return
                }
                if fields[0] == "pixel1" {
                    guard let count = Int(fields[1]), count == board.changeCount,
                          board.string(forType: .string) == nil,
                          let data = board.data(forType: .png), count == board.changeCount,
                          let src = CGImageSourceCreateWithData(data as CFData, nil),
                          let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil),
                          decoded.width == 1, decoded.height == 1 else { throw ScreenError.frame }
                    view.image = nil
                    guard app.sendAction(#selector(NSText.paste(_:)), to: view, from: nil),
                          let pasted = view.image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                          pasted.width == 1, pasted.height == 1, board.changeCount == count
                        else { throw ScreenError.frame }
                    view.image = nil
                    record("pixel1_paste_ok")
                    return
                }
                if fields[0] == "scrollpng" {
                    let parts = fields[1].split(separator: " ")
                    guard parts.count == 3,
                          let count = Int(parts[0]), let expW = Int(parts[1]), let expH = Int(parts[2]),
                          count == board.changeCount, board.string(forType: .string) == nil,
                          let data = board.data(forType: .png), count == board.changeCount,
                          let src = CGImageSourceCreateWithData(data as CFData, nil),
                          let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil),
                          decoded.width == expW, decoded.height == expH else { throw ScreenError.frame }
                    view.image = nil
                    guard app.sendAction(#selector(NSText.paste(_:)), to: view, from: nil),
                          let pasted = view.image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                          pasted.width == expW, pasted.height == expH, board.changeCount == count
                        else { throw ScreenError.frame }
                    view.image = nil
                    record("scrollpng_paste_ok")
                    return
                }
                if fields[0] == "edited" {
                    let input = fields[1].split(separator: " ", maxSplits: 1)
                    guard input.count == 2, let count = Int(input[0]), count == board.changeCount,
                          let data = board.data(forType: .png), count == board.changeCount,
                          data == (try Data(contentsOf: URL(fileURLWithPath: String(input[1])))),
                          count == board.changeCount, app.sendAction(#selector(NSText.paste(_:)), to: view, from: nil),
                          let image = view.image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                          image.width == 1920, image.height == 1080, board.changeCount == count
                        else { throw ScreenError.frame }
                    record("edited_paste_ok")
                    return
                }
                if fields[0] == "file" {
                    let file = URL(fileURLWithPath: String(fields[1]))
                    let marker = try Grid.decode(Data(contentsOf: file))
                    record("read \(micros()) marker \(marker)")
                    return
                }
                guard let count = Int(fields[1]), fields[0] == "copy",
                      count == board.changeCount, board.string(forType: .string) == nil,
                      let data = board.data(forType: .png),
                      count == board.changeCount else { throw ScreenError.frame }
                let marker = try Grid.decode(data)
                let read = micros()
                view.image = nil
                guard count == board.changeCount,
                      app.sendAction(#selector(NSText.paste(_:)), to: view, from: nil),
                      let image = view.image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      try Grid.verify(image) == marker, board.changeCount == count else {
                    record("read \(read) marker \(marker) paste_failed")
                    return
                }
                record("read \(read) marker \(marker) paste \(micros())")
                view.image = nil
            } catch { record("read_failed") }
        }
    }
}

// The default harness never requests screen access or touches a pasteboard.
@main
enum BridgeHarness {
    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "--receive-grid" { receive(); return }
        precondition(capture_api_version() == 65541)
        precondition(MemoryLayout<CaptureInput>.size == 48 && MemoryLayout<CaptureInput>.alignment == 8)
        precondition(MemoryLayout<CaptureInput>.offset(of: \.generation) == 24)
        precondition(MemoryLayout<CaptureInput>.offset(of: \.len) == 40)
        try coordinateTests()
        try overlayTests()
        try menuToolbarTests()
        try editorTests()
        try pinTests()
        try displayTests()
        try scrollCaptureTests()
        try drainInFlight()
        for _ in 0..<2 { try runWorker() }
        precondition(capture_budget_used() == 0)
        print("Swift bridge and shutdown checks passed")
    }

    // Stop admission while a job owns a live session. UI cancellation
    // must still reach that job, and shutdown must drain on the same thread.
    private static func drainInFlight() throws {
        let worker = CaptureWorker()
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        var ui: Ticket?
        weak var lifetime: Ticket?
        var owner: UInt32 = 0
        precondition(worker.submit { result in
            let bridge = try! result.get()
            owner = bridge.owner
            let ticket = try! bridge.begin(7, epoch: 8)
            ui = ticket
            lifetime = ticket
            precondition(ticket.epoch == 8)
            try! bridge.ingest(ticket, rgba: Data([1,2,3,255]), width: 1, height: 1)
            started.signal()
            precondition(resume.wait(timeout: .now() + 5) == .success)
            precondition(capture_prepare_png(bridge.session, ticket.raw, 7) == SP_CANCELLED)
            // Let session_close retire this operation on shutdown.
        })
        precondition(started.wait(timeout: .now() + 5) == .success)
        worker.shutdown { error in
            precondition(error == nil && owner == pthread_mach_thread_np(pthread_self()))
            finished.signal()
        }
        precondition(!worker.submit { _ in preconditionFailure() })
        precondition(ui!.cancel() && !ui!.cancel())
        ui = nil
        resume.signal()
        precondition(finished.wait(timeout: .now() + 5) == .success)
        precondition(lifetime == nil && capture_budget_used() == 0)
        print("In-flight shutdown released ticket and session exactly once")
    }

    private static func runWorker() throws {
        let worker = CaptureWorker()
        let done = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let mainID = pthread_mach_thread_np(pthread_self())
        var owner: UInt32 = 0
        var ui: Ticket?
        for id in 1...12 {
            precondition(worker.submit { result in
                let bridge = try! result.get()
                if owner == 0 { owner = bridge.owner }
                precondition(owner != mainID && owner == pthread_mach_thread_np(pthread_self()))
                let ticket = try! bridge.begin(UInt64(id), epoch: 1)
                if id == 1 {
                    try! lifetimeTests(ticket)
                    do {
                        try bridge.ingest(ticket, rgba: Data([0,1,2]), width: 1, height: 1)
                        preconditionFailure("Accepted a short row")
                    } catch { precondition((error as? CaptureFailure)?.code == Int32(SP_INVALID)) }
                    var count: UInt64 = 123
                    precondition(capture_result_size(bridge.session, ticket.raw, 1, &count) == SP_STALE)
                    precondition(count == 0)
                }
                let bytes = Data([255,0,0,255])
                try! bridge.ingest(ticket, rgba: bytes, width: 1, height: 1)
                if id == 2 {
                    ui = ticket
                    done.signal()
                    precondition(resume.wait(timeout: .now() + 5) == .success)
                    precondition(capture_prepare_png(bridge.session, ticket.raw, 2) == SP_CANCELLED)
                } else {
                    try! bridge.prepare(ticket)
                    var required: UInt64 = 0
                    precondition(capture_result_copy_png(bridge.session, ticket.raw,
                        ticket.generation, nil, 0, &required) == SP_CAPACITY)
                    let png = try! bridge.png(ticket)
                    precondition(required == png.count)
                    precondition(Array(png.prefix(4)) == [137,80,78,71])
                    precondition(capture_clipboard_begin_commit(ticket.raw, UInt64(id + 1)) == SP_STALE)
                    precondition(capture_clipboard_begin_commit(ticket.raw, UInt64(id)) == SP_OK)
                    precondition(!ticket.cancel())
                    precondition(capture_clipboard_finish(ticket.raw, UInt64(id), 1) == SP_OK)
                }
                try! bridge.end(ticket)
                precondition(capture_prepare_png(bridge.session, ticket.raw, UInt64(id)) == SP_STALE)
                done.signal()
            })
            precondition(done.wait(timeout: .now() + 10) == .success)
            if id == 2 {
                precondition(ui!.cancel())
                ui = nil
                resume.signal()
                precondition(done.wait(timeout: .now() + 10) == .success)
            }
        }
        worker.shutdown { error in
            precondition(error == nil && owner == pthread_mach_thread_np(pthread_self()))
            done.signal()
        }
        precondition(done.wait(timeout: .now() + 5) == .success)
        precondition(!worker.submit { _ in preconditionFailure() })
        print("Worker owner \(owner), 12 wakeups, independent cancellation and close passed")
    }
}

#endif
