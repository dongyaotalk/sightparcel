import AppKit
import Carbon.HIToolbox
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


// MARK: - UX05 synthetic fixture support (device-test bundle only)

private struct DeviceUX05Failure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

final class DeviceUX05Registrar: HotkeyRegistering {
    final class Token {
        var onRelease: (() -> Void)?
        deinit { onRelease?() }
    }
    var failNext = false
    var blocked: HotkeySpec?
    private(set) var liveTokens = 0
    private(set) var callbacks: [UInt32: () -> Void] = [:]
    func register(_ spec: HotkeySpec, id: UInt32, action: @escaping () -> Void) -> AnyObject? {
        if failNext { failNext = false; return nil }
        guard blocked != spec, callbacks[id] == nil else { return nil }
        let token = Token()
        liveTokens += 1
        token.onRelease = { [weak self] in self?.liveTokens -= 1; self?.callbacks[id] = nil }
        callbacks[id] = action
        return token
    }
    func fire(_ spec: HotkeySpec) { callbacks[spec.registrationID]?() }
}

private final class DeviceUX05Login: LoginItemControlling {
    private var stored = false
    var failNext = false
    private(set) var setCalls: [Bool] = []
    private(set) var readCount = 0
    var isEnabled: Bool {
        get { readCount += 1; return stored }
        set { stored = newValue }
    }
    func setEnabled(_ enabled: Bool) throws {
        setCalls.append(enabled)
        if failNext {
            failNext = false
            throw NSError(domain: "sightparcel.device.ux05.login", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "isolated login failure"])
        }
        stored = enabled
    }
}

private final class DeviceUX05Metadata: PasteboardMetadataChecking {
    var hasImage = false
    var hasText = false
    func hasPinImageType() -> Bool { hasImage }
    func hasPinTextType() -> Bool { hasText }
}

private func deviceUX05Key(_ code: UInt16, _ chars: String = "", _ flags: NSEvent.ModifierFlags = [],
                           window: Int = 0) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window,
                     context: nil, characters: chars, charactersIgnoringModifiers: chars,
                     isARepeat: false, keyCode: code)!
}

private func deviceUX05Mouse(_ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                       context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
}

private func deviceUX05Drag(_ view: SelectionView, from a: CGPoint, to b: CGPoint) {
    view.mouseDown(with: deviceUX05Mouse(.leftMouseDown, at: a))
    view.mouseDragged(with: deviceUX05Mouse(.leftMouseDragged, at: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)))
    view.mouseDragged(with: deviceUX05Mouse(.leftMouseDragged, at: b))
    view.mouseUp(with: deviceUX05Mouse(.leftMouseUp, at: b))
}

private func deviceUX05Frame(width: Int, height: Int) throws -> Frozen {
    let size = try PixelSize(width, height)
    var rgba = Data(count: size.bytes)
    rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                raw[i] = UInt8(((x * 3 + y * 5) & 0x7f) + 60)
                raw[i + 1] = UInt8(((y * 7 + 13) & 0x7f) + 40)
                raw[i + 2] = UInt8((((x ^ y) * 2) & 0x5f) + 25)
                raw[i + 3] = 255
            }
        }
    }
    let bmp = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                        bytesPerRow: size.stride, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: bmp),
                        provider: CGDataProvider(data: rgba as CFData)!, decode: nil,
                        shouldInterpolate: false, intent: .defaultIntent)!
    return try Frozen(image, size: size, lease: Lease(size.bytes))
}

private func deviceUX05PNG(width: Int, height: Int, seed: UInt8) -> Data {
    var rgba = Data(count: width * height * 4)
    rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                raw[i] = UInt8((x + Int(seed)) & 255)
                raw[i + 1] = UInt8((y + Int(seed) * 3) & 255)
                raw[i + 2] = UInt8((Int(seed) & 0x7f) + 32)
                raw[i + 3] = 255
            }
        }
    }
    let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                        provider: CGDataProvider(data: rgba as CFData)!, decode: nil,
                        shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    precondition(CGImageDestinationFinalize(dest))
    return out as Data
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
        if mode == "ux04-fixture" {
            guard let worker, let nextTicket else {
                record("ux04_setup_failed"); quit(); return
            }
            NSApp.activate(ignoringOtherApps: true)
            runUX04Fixture(worker: worker, nextTicket: nextTicket, directory: directory)
            return
        }
        if mode == "ux05-fixture" {
            guard let worker, let nextTicket else {
                record("ux05_setup_failed"); quit(); return
            }
            NSApp.activate(ignoringOtherApps: true)
            runUX05Fixture(worker: worker, nextTicket: nextTicket, outputDirectory: directory)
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
        if mode == "ux06-fixture" {
            guard let worker, let nextTicket else {
                record("ux06_setup_failed"); quit(); return
            }
            NSApp.activate(ignoringOtherApps: true)
            let probe = ScrollProbe(
                directory: directory, worker: worker, nextTicket: nextTicket,
                sampleMemory: { [weak self] in self?.sample() },
                sendReceiver: { _ in },
                finish: { [weak self] _ in self?.quit() })
            scrollProbe = probe
            probe.startUX06Fixture()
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


    // Permission-free UX04 AppKit fixture: real Overlay + SelectionView + CaptureWorker + Rust
    // ABI 1.6. Phase A exercises ellipse/highlighter/text/step/mosaic, native text-field
    // initialization and protection, step hit-before-place renumbering and the visible
    // next-number preview. Phase D injects SP_LIMIT into a pending mosaic edit after Return
    // and verifies the deferred output is revoked, then retries and decodes the PNG to check
    // the obscured block pixels. Phase B verifies a fresh second capture; Phase C the full
    // editor (selection unification, step editing, shortcuts, undo/redo, unsaved marker).
    // Every required item feeds the final verdict.
    private func runUX04Fixture(worker: CaptureWorker, nextTicket: @escaping () -> (UInt64, UInt64)?, directory: URL) {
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
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
            )!
        }
        func mouse(_ type: NSEvent.EventType, at pt: CGPoint, clickCount: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: pt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1
            )!
        }
        func drag(_ view: SelectionView, _ points: [CGPoint], clickCount: Int = 1) {
            guard let first = points.first, let last = points.last else { return }
            view.mouseDown(with: mouse(.leftMouseDown, at: first, clickCount: clickCount))
            for pt in points.dropFirst() { view.mouseDragged(with: mouse(.leftMouseDragged, at: pt)) }
            view.mouseUp(with: mouse(.leftMouseUp, at: last, clickCount: clickCount))
        }
        func click(_ view: SelectionView, at pt: CGPoint, clickCount: Int = 1) {
            view.mouseDown(with: mouse(.leftMouseDown, at: pt, clickCount: clickCount))
            view.mouseUp(with: mouse(.leftMouseUp, at: pt, clickCount: clickCount))
        }
        func doubleClick(_ view: SelectionView, at pt: CGPoint) {
            click(view, at: pt, clickCount: 1)
            click(view, at: pt, clickCount: 2)
        }
        func framePixel(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
            if y % 32 == 0 || x % 32 == 0 { return (236, 240, 244) }
            return (UInt8(((x * 5 + y * 3) & 0x7F) + 65),
                    UInt8(((x * 3 + y * 7) & 0x7F) + 45),
                    UInt8((((x ^ y) * 5) & 0x5F) + 30))
        }
        func expectedMosaicBlock(frameX: Int, frameY: Int, block: Int) -> [UInt8] {
            var sums = [0, 0, 0]
            for yy in frameY..<(frameY + block) {
                for xx in frameX..<(frameX + block) {
                    let p = framePixel(xx, yy)
                    sums[0] += Int(p.0); sums[1] += Int(p.1); sums[2] += Int(p.2)
                }
            }
            let n = block * block
            return sums.map { UInt8(($0 + n / 2) / n) }
        }
        func decodeRGBA(_ data: Data, width: Int, height: Int) -> Data? {
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  img.width == width, img.height == height else { return nil }
            var out = Data(count: width * height * 4)
            let ok = out.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Bool in
                guard let ctx = CGContext(
                    data: raw.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            return ok ? out : nil
        }
        func canonicalMask(_ data: Data) -> Bool {
            var good = !data.isEmpty && data.count % 4 == 0
            data.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for i in stride(from: 0, to: bytes.count, by: 4) {
                    let a = bytes[i + 3]
                    if a == 0 {
                        if bytes[i] != 0 || bytes[i + 1] != 0 || bytes[i + 2] != 0 { good = false }
                    } else if bytes[i] != 255 || bytes[i + 1] != 255 || bytes[i + 2] != 255 {
                        good = false
                    }
                }
            }
            return good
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
        func viewPoint(_ p: InlinePoint, in sel: CGRect, cropW: Int, cropH: Int) -> CGPoint {
            CGPoint(
                x: sel.minX + CGFloat(Double(p.x16) / 16.0) / CGFloat(cropW) * sel.width,
                y: sel.maxY - CGFloat(Double(p.y16) / 16.0) / CGFloat(cropH) * sel.height
            )
        }
        final class InlineState {
            var picks: [(CGRect, Destination)] = []
            var copyData: Data?
            var copyEnded = false
            var editError: String?
            // Failure injection: hold the next mosaic edit and fail it explicitly.
            var holdNextMosaic = false
            var pendingEdit: ((Result<InlineSnapshot, Error>) -> Void)?
        }
        func makeInlinePanel(px: CGRect, takeHandoff: @escaping () -> Frozen?, clearHandoff: @escaping () -> Void,
                             state: InlineState, board: NSPasteboard,
                             disp: Display) -> (Overlay, SelectionView)? {
            var panelRef: Overlay?
            let panel = Overlay(
                display: disp,
                frozen: takeHandoff()!,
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
                            guard let src = takeHandoff() else { throw ScreenError.frame }
                            let cw = Int(rect.width), ch = Int(rect.height)
                            let compact = try src.compact(rect, ticket: t)
                            clearHandoff()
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
                    if state.holdNextMosaic, drawing.command == InlineTool.mosaic.command {
                        state.holdNextMosaic = false
                        state.pendingEdit = completion
                        return
                    }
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
                        if case .failure(let error) = result { state.editError = error.localizedDescription }
                        completion(result)
                    }
                },
                confirm: { _, _ in },
                confirmInline: { rect, destination in
                    state.picks.append((rect, destination))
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
                                state.copyData = data
                            } catch {
                                state.editError = error.localizedDescription
                                panelRef?.inlineOutputFailed(error.localizedDescription)
                            }
                            worker.enqueue({ bridge in try bridge.end(ticket) }) { end in
                                if case .failure(let error) = end { state.editError = "end: \(error)" }
                                state.copyEnded = true
                            }
                        case .failure(let error):
                            state.editError = error.localizedDescription
                            panelRef?.inlineOutputFailed(error.localizedDescription)
                            state.copyEnded = true
                        }
                    }
                },
                cancel: {}
            )
            panelRef = panel
            guard let sv = panel.contentView as? SelectionView else { return nil }
            return (panel, sv)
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

            // Phase A: inline overlay with all five UX04 tools, protected text re-edit,
            // step hit-before-place renumbering, visible next-number preview, mosaic warning and copy.
            let stateA = InlineState()
            let board = NSPasteboard(name: NSPasteboard.Name("sightparcel.ux04.fixture.\(UUID().uuidString)"))
            var handoffA: Frozen? = try makeFrame(w, h)
            let startBudget = capture_budget_used()
            guard let (panelA, sv) = makeInlinePanel(
                px: px, takeHandoff: { handoffA }, clearHandoff: { handoffA = nil },
                state: stateA, board: board, disp: disp
            ) else { record("ux04_fixture_error canvas"); quit(); return }
            defer {
                panelA.detach()
                stateA.copyData = nil
                board.clearContents()
                board.releaseGlobally()
            }
            sv.keyDown(with: key(15, chars: "r"))
            precondition(sv.selectedPixels == px, "restored UX04 selection must match restorable pixels")
            let sel = sv.selectedViewRect!
            precondition(startBudget == fullBytes)

            // Ellipse (5): drag; highlight (9): translucent fill preserves alpha.
            sv.keyDown(with: key(UInt16(kVK_ANSI_5), chars: "5"))
            precondition(sv.activeToolForTest == .ellipse)
            let ellA = viewPoint(InlinePoint(x16: 50 * 16, y16: 240 * 16), in: sel, cropW: cropW, cropH: cropH)
            let ellB = viewPoint(InlinePoint(x16: 150 * 16, y16: 140 * 16), in: sel, cropW: cropW, cropH: cropH)
            drag(sv, [ellA, CGPoint(x: (ellA.x + ellB.x) / 2, y: (ellA.y + ellB.y) / 2), ellB])
            let ellipseOk = spin { sv.inlineAnnotationsForTest.contains { $0.kind == .ellipse } }
            let frozenReleased = !sv.hasFrozenReferenceForTest
            let afterOpenBudget = capture_budget_used()
            record("ux04_inline_open frozen_released \(frozenReleased) budget \(afterOpenBudget) full \(fullBytes)")

            sv.keyDown(with: key(UInt16(kVK_ANSI_9), chars: "9"))
            precondition(sv.activeToolForTest == .highlight)
            let hlA = viewPoint(InlinePoint(x16: 190 * 16, y16: 80 * 16), in: sel, cropW: cropW, cropH: cropH)
            let hlB = viewPoint(InlinePoint(x16: 330 * 16, y16: 40 * 16), in: sel, cropW: cropW, cropH: cropH)
            drag(sv, [hlA, CGPoint(x: (hlA.x + hlB.x) / 2, y: (hlA.y + hlB.y) / 2), hlB])
            let highlightOk = spin { sv.inlineAnnotationsForTest.contains { $0.kind == .highlight } }
                && sv.inlineAnnotationsForTest.first { $0.kind == .highlight }.map {
                    $0.fillRGBA != nil && ($0.fillRGBA! & 0xff) == 0x66 && ($0.rgba & 0xff) == 0xb3
                } == true

            // Text (7): Chinese input, native field initialization, unchanged Return/Esc/blur,
            // one-character edit with undo/redo, mask persistence.
            sv.keyDown(with: key(UInt16(kVK_ANSI_7), chars: "7"))
            let textPt = viewPoint(InlinePoint(x16: 40 * 16, y16: 60 * 16), in: sel, cropW: cropW, cropH: cropH)
            click(sv, at: textPt)
            let textEditorOpened = spin { sv.inlineEditorActiveForTest }
            let newFieldOk = sv.inlineEditorValueForTest == ""
                && sv.inlineEditorAccessibilityLabelForTest == L10n.textEditorAccessibility
            sv.inlineCommitEditorForTest("你好 UX04")
            let textAdded = spin { sv.inlineAnnotationsForTest.contains { $0.kind == .text && $0.text == "你好 UX04" } }
            let text0 = sv.inlineAnnotationsForTest.first { $0.kind == .text }
            let textMaskOk = text0.map {
                $0.maskWidth > 0 && $0.maskData != nil && $0.start.x16 % 16 == 0
                    && canonicalMask($0.maskData!)
            } == true
            let mask0 = text0?.maskData
            sv.keyDown(with: key(6, chars: "z", flags: .command))
            let textUndoOk = spin { !sv.inlineAnnotationsForTest.contains { $0.kind == .text } }
            sv.keyDown(with: key(6, chars: "z", flags: [.command, .shift]))
            let textRedoOk = spin { sv.inlineAnnotationsForTest.contains { $0.kind == .text && $0.maskData == mask0 } }
            let textVersion0 = sv.inlineVersionForTest
            let textHistory0 = sv.inlineHistoryCounts
            var textProtectOk = false
            var textEditOk = false
            func currentText(_ view: SelectionView) -> InlineAnnotation? {
                view.inlineAnnotationsForTest.first { $0.kind == .text }
            }
            if let t = currentText(sv) {
                let c = viewPoint(InlinePoint(x16: (t.start.x16 + t.end.x16) / 2,
                                              y16: (t.start.y16 + t.end.y16) / 2), in: sel, cropW: cropW, cropH: cropH)
                // Switch to rectangle so click count 1 selects and click count 2 edits.
                sv.keyDown(with: key(UInt16(kVK_ANSI_1), chars: "1"))
                doubleClick(sv, at: c)
                let editOpen = spin { sv.inlineEditorActiveForTest }
                let fieldValue = sv.inlineEditorValueForTest ?? "nil"
                let fieldLabel = sv.inlineEditorAccessibilityLabelForTest ?? "nil"
                let initialOk = editOpen && fieldValue == "你好 UX04" && fieldValue != "320"
                    && fieldLabel == L10n.textEditorAccessibility
                // Unchanged Return (commit the field's current value).
                sv.inlineCommitEditorForTest(sv.inlineEditorValueForTest ?? "")
                let returnOk = !sv.inlineEditorActiveForTest
                    && currentText(sv)?.text == "你好 UX04"
                    && currentText(sv)?.maskData == mask0
                    && sv.inlineVersionForTest == textVersion0
                    && sv.inlineHistoryCounts.undo == textHistory0.undo
                // Esc cancels editing without touching text, mask, version or history.
                doubleClick(sv, at: c)
                let escOpen = spin { sv.inlineEditorActiveForTest }
                sv.inlineCancelEditorForTest()
                let escOk = escOpen && !sv.inlineEditorActiveForTest
                    && currentText(sv)?.text == "你好 UX04"
                    && currentText(sv)?.maskData == mask0
                    && sv.inlineVersionForTest == textVersion0
                    && sv.inlineHistoryCounts.undo == textHistory0.undo
                // Focus loss commits the unchanged value as a no-op.
                doubleClick(sv, at: c)
                let blurOpen = spin { sv.inlineEditorActiveForTest }
                if let field = sv.inlineEditorFieldForTest {
                    sv.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
                }
                let blurOk = blurOpen && !sv.inlineEditorActiveForTest
                    && currentText(sv)?.text == "你好 UX04"
                    && currentText(sv)?.maskData == mask0
                    && sv.inlineVersionForTest == textVersion0
                    && sv.inlineHistoryCounts.undo == textHistory0.undo
                textProtectOk = initialOk && returnOk && escOk && blurOk
                record("ux04_text_protect open \(initialOk) value \(fieldValue) label \(fieldLabel) return \(returnOk) esc \(escOk) blur \(blurOk)")
                // Change one character: one undo restores the original, redo restores the edit.
                doubleClick(sv, at: c)
                let edit2Open = spin { sv.inlineEditorActiveForTest }
                sv.inlineCommitEditorForTest("你好 UX05")
                let edited = spin { currentText(sv)?.text == "你好 UX05" }
                let undoOnce = sv.inlineHistoryCounts.undo == textHistory0.undo + 1
                sv.keyDown(with: key(6, chars: "z", flags: .command))
                let undone = spin {
                    currentText(sv)?.text == "你好 UX04" && currentText(sv)?.maskData == mask0
                }
                sv.keyDown(with: key(6, chars: "z", flags: [.command, .shift]))
                let redone = spin { currentText(sv)?.text == "你好 UX05" }
                textEditOk = edit2Open && edited && undoOnce && undone && redone
                record("ux04_text_edit open \(edit2Open) edited \(edited) undoOnce \(undoOnce) undo \(undone) redo \(redone)")
            }
            let textOk = textEditorOpened && newFieldOk && textAdded && textMaskOk && textUndoOk && textRedoOk
                && textProtectOk && textEditOk
            record("ux04_text editor_open \(textEditorOpened) new_field \(newFieldOk) added \(textAdded) mask \(textMaskOk) undo \(textUndoOk) redo \(textRedoOk) protect \(textProtectOk) edit \(textEditOk)")
            record("ux04_text_ok \(textOk)")
            if !textOk { detail += "text " }

            // Steps (8): 1,2,3; visible preview 1->2->3; undo/redo; hit-before-place renumber
            // with the step tool still active; 999 ceiling; move/delete; branch and delayed timing.
            sv.keyDown(with: key(UInt16(kVK_ANSI_8), chars: "8"))
            precondition(sv.activeToolForTest == .step)
            let stepPreview1 = (sv.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("1")
            let stepPts = [viewPoint(InlinePoint(x16: 260 * 16, y16: 250 * 16), in: sel, cropW: cropW, cropH: cropH),
                           viewPoint(InlinePoint(x16: 310 * 16, y16: 250 * 16), in: sel, cropW: cropW, cropH: cropH),
                           viewPoint(InlinePoint(x16: 360 * 16, y16: 250 * 16), in: sel, cropW: cropW, cropH: cropH)]
            click(sv, at: stepPts[0])
            let stepPreview2 = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.count == 1 }
                && (sv.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("2")
            click(sv, at: stepPts[1])
            let steps2 = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.count == 2 }
            let stepPreview3 = (sv.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("3")
            click(sv, at: stepPts[2])
            let steps3 = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.count == 3 }
            let stepSeq = sv.inlineAnnotationsForTest.filter { $0.kind == .step }.map(\.aux)
            let next4 = sv.inlineNextStepForTest() == 4
            sv.keyDown(with: key(6, chars: "z", flags: .command))
            let undoStepOk = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.map(\.aux) == [1, 2] && sv.inlineNextStepForTest() == 3 }
                && (sv.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("3")
            sv.keyDown(with: key(6, chars: "z", flags: .command))
            let undoTwoOk = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.map(\.aux) == [1] && sv.inlineNextStepForTest() == 2 }
                && (sv.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("2")
            sv.keyDown(with: key(6, chars: "z", flags: [.command, .shift]))
            let redoStepOk = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.map(\.aux) == [1, 2] && sv.inlineNextStepForTest() == 3 }
            // Keep the step tool active: click 1 selects, click 2 edits, no new layer.
            var renumber7Ok = false
            var renumber999Ok = false
            var stepMoveDeleteOk = false
            if let s1 = sv.inlineAnnotationsForTest.first(where: { $0.kind == .step && $0.aux == 1 }) {
                let c = viewPoint(InlinePoint(x16: (s1.start.x16 + s1.end.x16) / 2,
                                              y16: (s1.start.y16 + s1.end.y16) / 2), in: sel, cropW: cropW, cropH: cropH)
                click(sv, at: c, clickCount: 1)
                let selectedOnly = sv.inlineAnnotationsForTest.filter { $0.kind == .step }.count == 2
                    && sv.inlineSelectedIndexForTest == s1.index
                click(sv, at: c, clickCount: 2)
                let editOpen = spin { sv.inlineEditorActiveForTest }
                let stepField = sv.inlineEditorValueForTest == "1"
                    && sv.inlineEditorAccessibilityLabelForTest == L10n.stepEditorAccessibility
                sv.inlineCommitEditorForTest("7")
                let edited7 = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.map(\.aux) == [7, 2] }
                let noLayer = sv.inlineAnnotationsForTest.filter { $0.kind == .step }.count == 2
                let preview8 = (sv.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("8")
                let noPin = !stateA.picks.contains { $0.1 == .pin }
                sv.keyDown(with: key(6, chars: "z", flags: .command))
                let undo7 = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.map(\.aux) == [1, 2] }
                sv.keyDown(with: key(6, chars: "z", flags: [.command, .shift]))
                let redo7 = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.map(\.aux) == [7, 2] }
                renumber7Ok = selectedOnly && editOpen && stepField && edited7 && noLayer && preview8 && noPin && undo7 && redo7
                record("ux04_step_edit7 selected \(selectedOnly) open \(editOpen) field \(stepField) edited \(edited7) noLayer \(noLayer) preview \(preview8) undo \(undo7) redo \(redo7) nopin \(noPin)")
                // 999 is accepted; the preview shows the ceiling and new steps are rejected.
                if let s7 = sv.inlineAnnotationsForTest.first(where: { $0.kind == .step && $0.aux == 7 }) {
                    let c7 = viewPoint(InlinePoint(x16: (s7.start.x16 + s7.end.x16) / 2,
                                                   y16: (s7.start.y16 + s7.end.y16) / 2), in: sel, cropW: cropW, cropH: cropH)
                    click(sv, at: c7, clickCount: 1)
                    click(sv, at: c7, clickCount: 2)
                    let edit999Open = spin { sv.inlineEditorActiveForTest }
                    sv.inlineCommitEditorForTest("999")
                    let edited999 = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.map(\.aux) == [999, 2] }
                    let limitNext = sv.inlineNextStepForTest() == nil
                    let limitLabel = (sv.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("999")
                    let countBefore = sv.inlineAnnotationsForTest.count
                    click(sv, at: viewPoint(InlinePoint(x16: 220 * 16, y16: 200 * 16), in: sel, cropW: cropW, cropH: cropH))
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                    let limitBlocked = sv.inlineAnnotationsForTest.count == countBefore
                        && (sv.inlineNoticeForTest ?? "").contains(L10n.stepLimitReached)
                    renumber999Ok = edit999Open && edited999 && limitNext && limitLabel && limitBlocked
                    record("ux04_step_edit999 open \(edit999Open) edited \(edited999) limit \(limitNext) label \(limitLabel) blocked \(limitBlocked)")
                    sv.keyDown(with: key(6, chars: "z", flags: .command))
                    let undo999 = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.map(\.aux) == [7, 2] }
                    // Move and delete with the step tool still active.
                    if let s2 = sv.inlineAnnotationsForTest.first(where: { $0.kind == .step && $0.aux == 2 }) {
                        let c2 = viewPoint(InlinePoint(x16: (s2.start.x16 + s2.end.x16) / 2,
                                                       y16: (s2.start.y16 + s2.end.y16) / 2), in: sel, cropW: cropW, cropH: cropH)
                        drag(sv, [c2, CGPoint(x: c2.x + 18, y: c2.y - 10)])
                        let movedOk = spin {
                            let steps = sv.inlineAnnotationsForTest.filter { $0.kind == .step }
                            return steps.map(\.aux) == [7, 2] && steps.count == 2
                                && steps[1].start != s2.start
                        }
                        let moved = sv.inlineAnnotationsForTest.filter { $0.kind == .step }[1]
                        let cm = viewPoint(InlinePoint(x16: (moved.start.x16 + moved.end.x16) / 2,
                                                       y16: (moved.start.y16 + moved.end.y16) / 2), in: sel, cropW: cropW, cropH: cropH)
                        click(sv, at: cm, clickCount: 1)
                        sv.keyDown(with: key(51))
                        let deleted = spin { sv.inlineAnnotationsForTest.filter { $0.kind == .step }.map(\.aux) == [7] }
                        let previewAfterDelete = (sv.toolbarButton(id: "toolStep")?.accessibilityLabel() ?? "").contains("8")
                        stepMoveDeleteOk = undo999 && movedOk && deleted && previewAfterDelete
                        record("ux04_step_move_delete undo999 \(undo999) moved \(movedOk) deleted \(deleted) preview \(previewAfterDelete)")
                    }
                }
            }
            let stepOk = steps2 && steps3 && stepSeq == [1, 2, 3] && next4 && stepPreview1 && stepPreview2
                && stepPreview3 && undoStepOk && undoTwoOk && redoStepOk && renumber7Ok && renumber999Ok && stepMoveDeleteOk
            record("ux04_step seq \(stepSeq) next4 \(next4) previews \(stepPreview1)/\(stepPreview2)/\(stepPreview3) undo \(undoStepOk) undo2 \(undoTwoOk) redo \(redoStepOk) edit7 \(renumber7Ok) edit999 \(renumber999Ok) movedelete \(stepMoveDeleteOk)")
            record("ux04_step_ok \(stepOk)")
            if !stepOk { detail += "step " }

            // Mosaic (6): explicit warning remains visible through drawing.
            sv.keyDown(with: key(UInt16(kVK_ANSI_6), chars: "6"))
            let mosaicWarn = (sv.inlineNoticeForTest ?? "").contains(L10n.mosaicNotRedaction)
            let mosA = viewPoint(InlinePoint(x16: 200 * 16, y16: 200 * 16), in: sel, cropW: cropW, cropH: cropH)
            let mosB = viewPoint(InlinePoint(x16: 280 * 16, y16: 260 * 16), in: sel, cropW: cropW, cropH: cropH)
            drag(sv, [mosA, CGPoint(x: (mosA.x + mosB.x) / 2, y: (mosA.y + mosB.y) / 2), mosB])
            let mosaicOk = mosaicWarn
                && spin { sv.inlineAnnotationsForTest.contains { $0.kind == .mosaic && $0.aux == 12 } }
                && (sv.inlineNoticeForTest ?? "").contains(L10n.mosaicNotRedaction)
            record("ux04_mosaic warn \(mosaicWarn) ok \(mosaicOk)")

            // Copy immediately; all objects stay and PNG is produced through the shared renderer.
            sv.keyDown(with: key(36, chars: "\r"))
            let copied = spin { stateA.copyData != nil && stateA.copyEnded && stateA.picks.count == 1 }
            var pngOk = false
            autoreleasepool {
                if let data = stateA.copyData, copied {
                    let decoded = NSBitmapImageRep(data: data)
                    var blockOk = false
                    if let rgba = decodeRGBA(data, width: cropW, height: cropH) {
                        let expected = expectedMosaicBlock(frameX: Int(px.minX) + 200, frameY: Int(px.minY) + 200, block: 12)
                        blockOk = true
                        for yy in 200..<212 {
                            for xx in 200..<212 {
                                let i = (yy * cropW + xx) * 4
                                if rgba[i] != expected[0] || rgba[i + 1] != expected[1] || rgba[i + 2] != expected[2] {
                                    blockOk = false
                                }
                            }
                        }
                    }
                    pngOk = board.data(forType: .png) == data
                        && decoded?.pixelsWide == cropW && decoded?.pixelsHigh == cropH
                        && stateA.picks[0].0 == px && stateA.picks[0].1 == .copy
                        && sv.inlineAnnotationsForTest.count >= 5
                        && blockOk
                }
            }
            record("ux04_copy copied \(copied) png \(pngOk) objects \(sv.inlineAnnotationsForTest.count) bytes \(stateA.copyData?.count ?? 0)")
            stateA.copyData = nil
            board.clearContents()
            board.releaseGlobally()

            panelA.detach()
            var closedA = false
            worker.enqueue({ bridge in try bridge.closeDocument() }) { result in
                if case .failure(let error) = result { detail += " close:\(error)" }
                closedA = true
            }
            let cleanA = spin { closedA && capture_budget_used() == 0 }
            record("ux04_inline_cleanup \(cleanA) budget \(capture_budget_used()) error \(stateA.editError ?? "-")")

            // Phase D: mosaic edit failure revokes deferred Return output; retry outputs once
            // and the decoded PNG shows the block-averaged obscuring pixels.
            var failureOk = false
            do {
                let pxF = CGRect(x: 200, y: 300, width: 434, height: 296)
                let stateF = InlineState()
                let boardF = NSPasteboard(name: NSPasteboard.Name("sightparcel.ux04.fail.\(UUID().uuidString)"))
                let failDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("sightparcel-ux04-fail-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: failDir, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: failDir) }
                var handoffF: Frozen? = try makeFrame(w, h)
                guard let (panelF, svF) = makeInlinePanel(
                    px: pxF, takeHandoff: { handoffF }, clearHandoff: { handoffF = nil },
                    state: stateF, board: boardF, disp: disp
                ) else { detail += " failure_canvas"; quit(); return }
                svF.keyDown(with: key(15, chars: "r"))
                precondition(svF.selectedPixels == pxF)
                let selF = svF.selectedViewRect!
                let changeBefore = boardF.changeCount
                svF.keyDown(with: key(UInt16(kVK_ANSI_6), chars: "6"))
                stateF.holdNextMosaic = true
                let fa = viewPoint(InlinePoint(x16: 200 * 16, y16: 200 * 16), in: selF, cropW: cropW, cropH: cropH)
                let fb = viewPoint(InlinePoint(x16: 280 * 16, y16: 260 * 16), in: selF, cropW: cropW, cropH: cropH)
                drag(svF, [fa, CGPoint(x: (fa.x + fb.x) / 2, y: (fa.y + fb.y) / 2), fb])
                let pending = spin { stateF.pendingEdit != nil }
                svF.keyDown(with: key(36, chars: "\r"))
                let deferredEmpty = stateF.picks.isEmpty
                stateF.pendingEdit?(.failure(CaptureFailure(Int32(SP_LIMIT))))
                stateF.pendingEdit = nil
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                let revoked = stateF.picks.isEmpty
                    && boardF.changeCount == changeBefore && boardF.data(forType: .png) == nil
                    && (try? FileManager.default.contentsOfDirectory(atPath: failDir.path).isEmpty) == true
                let noticeOk = svF.inlineNoticeForTest
                    == L10n.inlineEditFailed(CaptureFailure(Int32(SP_LIMIT)).localizedDescription)
                let docOk = svF.inlineAnnotationsForTest.isEmpty && svF.inlineReadyForTest
                drag(svF, [fa, CGPoint(x: (fa.x + fb.x) / 2, y: (fa.y + fb.y) / 2), fb])
                let retryOk = spin { svF.inlineAnnotationsForTest.contains { $0.kind == .mosaic && $0.aux == 12 } }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                let noLate = stateF.picks.isEmpty
                svF.keyDown(with: key(36, chars: "\r"))
                let copiedF = spin { stateF.copyData != nil && stateF.copyEnded && stateF.picks.count == 1 }
                var pixelsOk = false
                autoreleasepool {
                    if let data = stateF.copyData, copiedF, let rgba = decodeRGBA(data, width: cropW, height: cropH) {
                        let expected = expectedMosaicBlock(frameX: Int(pxF.minX) + 200, frameY: Int(pxF.minY) + 200, block: 12)
                        var blockOk = true
                        for yy in 200..<212 {
                            for xx in 200..<212 {
                                let i = (yy * cropW + xx) * 4
                                if rgba[i] != expected[0] || rgba[i + 1] != expected[1]
                                    || rgba[i + 2] != expected[2] || rgba[i + 3] != 255 {
                                    blockOk = false
                                }
                            }
                        }
                        let outsideI = (10 * cropW + 10) * 4
                        let outside = framePixel(Int(pxF.minX) + 10, Int(pxF.minY) + 10)
                        let outsideOk = rgba[outsideI] == outside.0 && rgba[outsideI + 1] == outside.1
                            && rgba[outsideI + 2] == outside.2
                        let orig = framePixel(Int(pxF.minX) + 201, Int(pxF.minY) + 201)
                        let obscured = rgba[(201 * cropW + 201) * 4] != orig.0
                            || rgba[(201 * cropW + 201) * 4 + 1] != orig.1
                            || rgba[(201 * cropW + 201) * 4 + 2] != orig.2
                        pixelsOk = blockOk && outsideOk && obscured
                            && boardF.data(forType: .png) == data && stateF.picks.first?.1 == .copy
                    }
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                let once = stateF.picks.count == 1
                let copyBytes = stateF.copyData?.count ?? 0
                stateF.copyData = nil
                boardF.clearContents()
                boardF.releaseGlobally()
                panelF.detach()
                var closedF = false
                worker.enqueue({ bridge in try bridge.closeDocument() }) { _ in closedF = true }
                let cleanF = spin { closedF && capture_budget_used() == 0 }
                failureOk = pending && deferredEmpty && revoked && noticeOk && docOk && retryOk && noLate
                    && copiedF && pixelsOk && once && cleanF
                record("ux04_failure pending \(pending) deferred_empty \(deferredEmpty) revoked \(revoked) notice \(noticeOk) doc \(docOk) retry \(retryOk) nolate \(noLate) copied \(copiedF) pixels \(pixelsOk) once \(once) clean \(cleanF) bytes \(copyBytes) budget \(capture_budget_used())")
            }

            // Phase B: fresh capture right after copy with no leaked layers or masks.
            var freshOk = false
            do {
                let px2 = CGRect(x: 320, y: 400, width: 300, height: 200)
                let cropW2 = 300, cropH2 = 200
                let stateB = InlineState()
                let boardB = NSPasteboard(name: NSPasteboard.Name("sightparcel.ux04.fresh.\(UUID().uuidString)"))
                var handoffB: Frozen? = try makeFrame(w, h)
                guard let (panelB, svB) = makeInlinePanel(
                    px: px2, takeHandoff: { handoffB }, clearHandoff: { handoffB = nil },
                    state: stateB, board: boardB, disp: disp
                ) else { detail += " fresh_canvas"; quit(); return }
                svB.keyDown(with: key(15, chars: "r"))
                let selB = svB.selectedViewRect!
                svB.keyDown(with: key(UInt16(kVK_ANSI_7), chars: "7"))
                let fpt = viewPoint(InlinePoint(x16: 50 * 16, y16: 50 * 16), in: selB, cropW: cropW2, cropH: cropH2)
                click(svB, at: fpt)
                let openB = spin { svB.inlineEditorActiveForTest }
                svB.inlineCommitEditorForTest("新截图")
                let readyB = spin { svB.inlineAnnotationsForTest.count == 1 }
                let onlyNew = readyB && svB.inlineAnnotationsForTest[0].kind == .text
                    && svB.inlineAnnotationsForTest[0].text == "新截图"
                    && svB.inlineAnnotationsForTest[0].maskData != nil
                    && svB.inlineAnnotationsForTest[0].maskData != mask0
                freshOk = openB && onlyNew
                panelB.detach()
                var closedB = false
                worker.enqueue({ bridge in try bridge.closeDocument() }) { _ in closedB = true }
                let cleanB = spin { closedB && capture_budget_used() == 0 }
                boardB.clearContents(); boardB.releaseGlobally()
                record("ux04_continuous fresh \(freshOk) closed \(cleanB) budget \(capture_budget_used())")
                freshOk = freshOk && cleanB
            } catch {
                detail += " fresh:\(error.localizedDescription)"
            }

            // Phase C: full editor with ellipse, highlight, step, text, double-click edit,
            // unified selection, shortcuts, move, undo/redo and unsaved marker.
            var editorOk = false
            let docDir = FileManager.default.temporaryDirectory.appendingPathComponent("sightparcel-ux04-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: false)
            let docURL = docDir.appendingPathComponent("editor.capart")
            var docReady = false
            var docErr = ""
            worker.enqueue({ bridge -> Void in
                guard let (g, e) = nextTicket() else { throw CaptureFailure(4) }
                let t = try bridge.begin(g, epoch: e)
                do {
                    try t.check()
                    let side = 128
                    var rgba = Data(count: side * side * 4)
                    rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                        for y in 0..<side { for x in 0..<side {
                            let i = (y * side + x) * 4
                            raw[i] = UInt8((x * 2) & 0xff)
                            raw[i + 1] = UInt8((y * 2) & 0xff)
                            raw[i + 2] = 120
                            raw[i + 3] = 255
                        }}
                    }
                    try bridge.ingest(t, rgba: rgba, width: side, height: side)
                    try bridge.startEditing(t, assumed: true)
                    _ = try bridge.previewSnapshot(t)
                    try bridge.writeDocument(t, to: docURL, version: 0, share: false)
                    try bridge.end(t)
                } catch {
                    _ = try? bridge.end(t)
                    throw error
                }
            }) { result in
                if case .failure(let error) = result { docErr = error.localizedDescription }
                docReady = true
            }
            guard spin({ docReady }), docErr.isEmpty else {
                record("ux04_fixture_error doc \(docErr)"); quit(); return
            }
            var docClosed = false
            var docCloseErr = ""
            worker.enqueue({ bridge in try bridge.closeDocument() }) { result in
                if case .failure(let error) = result { docCloseErr = error.localizedDescription }
                docClosed = true
            }
            guard spin({ docClosed }), docCloseErr.isEmpty, capture_budget_used() == 0 else {
                record("ux04_fixture_error doc_close \(docCloseErr) budget \(capture_budget_used())")
                quit(); return
            }
            var editorFinished = false
            var editorError: String?
            let win = EditorWindow(worker: worker, next: nextTicket, finished: { error in
                if let error { editorError = error.localizedDescription }
                editorFinished = true
            })
            win.layoutIfNeeded()
            win.open(docURL)
            guard spin({ win.snapshot != nil && win.canvas.enabled && win.canvas.imageBox.width > 0 }, timeout: 10) else {
                record("ux04_fixture_error editor_open snapshot \(win.snapshot != nil) enabled \(win.canvas.enabled) box \(win.canvas.imageBox.width) err \(editorError ?? "-")")
                win.shutDown(); quit(); return
            }
            win.layoutIfNeeded()
            let canvas = win.canvas
            let box = canvas.imageBox
            func ep(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: box.minX + x / 128.0 * box.width, y: box.maxY - y / 128.0 * box.height)
            }
            func cevent(_ type: NSEvent.EventType, _ pt: CGPoint, clickCount: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(
                    with: type, location: canvas.convert(pt, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                    context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1
                )!
            }
            func cdrag(_ a: CGPoint, _ b: CGPoint) {
                canvas.mouseDown(with: cevent(.leftMouseDown, a))
                canvas.mouseDragged(with: cevent(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)))
                canvas.mouseDragged(with: cevent(.leftMouseDragged, b))
                canvas.mouseUp(with: cevent(.leftMouseUp, b))
            }
            func cclick(_ pt: CGPoint, clickCount: Int = 1) {
                canvas.mouseDown(with: cevent(.leftMouseDown, pt, clickCount: clickCount))
                canvas.mouseUp(with: cevent(.leftMouseUp, pt, clickCount: clickCount))
            }
            func keyEvent(_ code: Int, _ chars: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                    context: nil, characters: chars, charactersIgnoringModifiers: chars,
                    isARepeat: false, keyCode: UInt16(code)
                )!
            }
            // Editor tool shortcuts use the same ANSI key-code rule.
            var editorShortcutOk = true
            let digitCodes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                              kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
            for (idx, code) in digitCodes.enumerated() {
                let handled = win.performKeyEquivalent(with: keyEvent(code, "\(idx + 1)"))
                if !handled || win.selectedToolIndex != idx
                    || canvas.tool != InlineTool(rawValue: UInt32(idx + 1))?.command {
                    editorShortcutOk = false
                }
            }
            let equalBefore = win.selectedToolIndex
            _ = win.performKeyEquivalent(with: keyEvent(kVK_ANSI_Equal, "="))
            if win.selectedToolIndex != equalBefore { editorShortcutOk = false }
            // Ellipse
            win.selectTool(4)
            cdrag(ep(20, 90), ep(60, 50))
            let edEllipse = spin { canvas.annotationsForTest.contains { $0.kind == .ellipse } }
            // Highlight
            win.selectTool(8)
            cdrag(ep(70, 90), ep(110, 60))
            let edHighlight = spin { canvas.annotationsForTest.contains { $0.kind == .highlight && $0.fillRGBA != nil } }
            // Step 1, 2 then renumber with the step tool still active: field init,
            // 7 and 999 results, no new layer, undo/redo, visible preview and 999 limit.
            win.selectTool(7)
            cclick(ep(22, 22))
            let s1ok = spin { canvas.annotationsForTest.contains { $0.kind == .step && $0.aux == 1 } }
            cclick(ep(100, 100))
            let s2ok = spin { canvas.annotationsForTest.filter { $0.kind == .step }.count == 2 }
            var edStepOk = false
            func editorSteps(_ view: EditorCanvas) -> [Int] {
                view.annotationsForTest.compactMap { $0.kind == .step ? Int($0.aux) : nil }
            }
            func editorUndo() -> Bool {
                win.performKeyEquivalent(with: keyEvent(6, "z", .command))
            }
            func editorRedo() -> Bool {
                win.performKeyEquivalent(with: keyEvent(6, "z", [.command, .shift]))
            }
            if let st = canvas.annotationsForTest.first(where: { $0.kind == .step && $0.aux == 1 }) {
                let c = ep(CGFloat(st.start.x16 + st.end.x16) / 32.0, CGFloat(st.start.y16 + st.end.y16) / 32.0)
                cclick(c, clickCount: 1)
                let selectedOnly = canvas.annotationsForTest.count == 4 && canvas.selectedIndexForTest == st.index
                cclick(c, clickCount: 2)
                let opened = spin { canvas.editorActiveForTest }
                let fieldValue = canvas.editorValueForTest == "1"
                let fieldLabel = canvas.editorAccessibilityLabelForTest == L10n.stepEditorAccessibility
                canvas.commitEditorForTest("7")
                let edited7 = spin { editorSteps(canvas) == [7, 2] && canvas.annotationsForTest.count == 4 }
                let undo7 = editorUndo() && spin { editorSteps(canvas) == [1, 2] }
                let redo7 = editorRedo() && spin { editorSteps(canvas) == [7, 2] }
                // Renumber 7 -> 999, verify ceiling preview and explicit rejection notice.
                if let s7 = canvas.annotationsForTest.first(where: { $0.kind == .step && $0.aux == 7 }) {
                    let c7 = ep(CGFloat(s7.start.x16 + s7.end.x16) / 32.0, CGFloat(s7.start.y16 + s7.end.y16) / 32.0)
                    cclick(c7, clickCount: 1)
                    cclick(c7, clickCount: 2)
                    let open999 = spin { canvas.editorActiveForTest }
                    let field999 = canvas.editorValueForTest == "7"
                    canvas.commitEditorForTest("999")
                    let edited999 = spin { editorSteps(canvas) == [999, 2] && canvas.annotationsForTest.count == 4 }
                    let preview999 = win.toolButtonsForTest[7].accessibilityLabel()?.contains("999") == true
                    let count = canvas.annotationsForTest.count
                    win.selectTool(7)
                    cclick(ep(65, 25))
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                    let limitOk = canvas.annotationsForTest.count == count
                        && win.messageForTest == L10n.stepLimitReached
                    let undo999 = editorUndo() && spin { editorSteps(canvas) == [7, 2] }
                    let redo999 = editorRedo() && spin { editorSteps(canvas) == [999, 2] }
                    let undoAgain = editorUndo() && spin { editorSteps(canvas) == [7, 2] }
                    let fieldOk = fieldValue && fieldLabel && field999
                    edStepOk = selectedOnly && opened && fieldOk && edited7 && undo7 && redo7
                        && open999 && edited999 && preview999 && limitOk && undo999 && redo999 && undoAgain
                    record("ux04_editor_step selected \(selectedOnly) open \(opened) field \(fieldOk) edit7 \(edited7) undo7 \(undo7) redo7 \(redo7) edit999 \(edited999) preview999 \(preview999) limit \(limitOk) undo999 \(undo999) redo999 \(redo999) undoAgain \(undoAgain)")
                }
            }
            // Text create + double-click re-edit: field initialization, unchanged
            // Return/Esc/blur no-op, one-character edit with one undo and redo.
            win.selectTool(6)
            cclick(ep(12, 115))
            let textOpen = spin { canvas.editorActiveForTest }
            let newTextFieldOk = canvas.editorValueForTest == ""
                && canvas.editorAccessibilityLabelForTest == L10n.textEditorAccessibility
            canvas.commitEditorForTest("全编辑器")
            let edText1 = spin { canvas.annotationsForTest.contains { $0.kind == .text && $0.text == "全编辑器" } }
            var editorTextProtectOk = false
            var edText2 = false
            if let t = canvas.annotationsForTest.first(where: { $0.kind == .text }) {
                let c = ep(CGFloat(t.start.x16 + t.end.x16) / 32.0, CGFloat(t.start.y16 + t.end.y16) / 32.0)
                win.selectTool(2)
                let version0 = win.snapshot?.version ?? 0
                let undo0 = win.undoDepthForTest, redo0 = win.redoDepthForTest
                cclick(c, clickCount: 1)
                cclick(c, clickCount: 2)
                let reopen = spin { canvas.editorActiveForTest }
                let initialOk = reopen && canvas.editorValueForTest == "全编辑器"
                    && canvas.editorAccessibilityLabelForTest == L10n.textEditorAccessibility
                // Digits, Return and Esc must belong to the field/input method.
                let toolBefore = win.selectedToolIndex
                for code in [kVK_ANSI_1, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_Equal] {
                    _ = win.performKeyEquivalent(with: keyEvent(code, "\(code == kVK_ANSI_Equal ? "=" : "x")"))
                }
                let keysOk = win.selectedToolIndex == toolBefore && canvas.editorActiveForTest
                // Unchanged Return.
                canvas.commitEditorForTest(canvas.editorValueForTest ?? "")
                let unchangedReturn = !canvas.editorActiveForTest
                    && canvas.annotationsForTest.first { $0.kind == .text }?.text == "全编辑器"
                    && canvas.annotationsForTest.first { $0.kind == .text }?.maskData == t.maskData
                    && win.snapshot?.version == version0 && win.undoDepthForTest == undo0
                    && win.redoDepthForTest == redo0
                // Esc cancels without changing text, mask, version or history.
                cclick(c, clickCount: 1)
                cclick(c, clickCount: 2)
                let openEsc = spin { canvas.editorActiveForTest }
                win.escape()
                let escOk = openEsc && !canvas.editorActiveForTest
                    && canvas.annotationsForTest.first { $0.kind == .text }?.text == "全编辑器"
                    && canvas.annotationsForTest.first { $0.kind == .text }?.maskData == t.maskData
                    && win.snapshot?.version == version0 && win.undoDepthForTest == undo0
                    && win.redoDepthForTest == redo0
                // Focus loss commits the unchanged value as a no-op.
                cclick(c, clickCount: 1)
                cclick(c, clickCount: 2)
                let openBlur = spin { canvas.editorActiveForTest }
                if let field = canvas.editorFieldForTest {
                    canvas.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
                }
                let blurOk = openBlur && !canvas.editorActiveForTest
                    && canvas.annotationsForTest.first { $0.kind == .text }?.text == "全编辑器"
                    && canvas.annotationsForTest.first { $0.kind == .text }?.maskData == t.maskData
                    && win.snapshot?.version == version0 && win.undoDepthForTest == undo0
                    && win.redoDepthForTest == redo0
                editorTextProtectOk = initialOk && keysOk && unchangedReturn && escOk && blurOk
                // Edit one character, then undo once and redo once.
                cclick(c, clickCount: 1)
                cclick(c, clickCount: 2)
                let reopen2 = spin { canvas.editorActiveForTest }
                canvas.commitEditorForTest("全编辑X")
                let edited = spin { canvas.annotationsForTest.contains { $0.kind == .text && $0.text == "全编辑X" && $0.maskData != t.maskData } }
                let undoOnce = editorUndo()
                    && spin { canvas.annotationsForTest.first { $0.kind == .text }?.text == "全编辑器"
                        && canvas.annotationsForTest.first { $0.kind == .text }?.maskData == t.maskData }
                let redoOnce = editorRedo()
                    && spin { canvas.annotationsForTest.first { $0.kind == .text }?.text == "全编辑X" }
                edText2 = reopen2 && edited && undoOnce && redoOnce
                record("ux04_editor_text open \(reopen) init \(initialOk) keys \(keysOk) return \(unchangedReturn) esc \(escOk) blur \(blurOk) undo \(undoOnce) redo \(redoOnce)")
            }
            let editorTextOk = textOpen && newTextFieldOk && edText1 && editorTextProtectOk && edText2
            // Unified selection across canvas, menu, cross-switch and Delete: verify
            // exact remaining layer identities and restored order after undo.
            var selectionOk = false
            if let ellipse = canvas.annotationsForTest.first(where: { $0.kind == .ellipse }),
               let highlight = canvas.annotationsForTest.first(where: { $0.kind == .highlight }) {
                let ec = ep(CGFloat(ellipse.start.x16 + ellipse.end.x16) / 32.0,
                            CGFloat(ellipse.start.y16 + ellipse.end.y16) / 32.0)
                let original = canvas.annotationsForTest
                let originalKinds = original.map(\.kind)
                let originalSteps = original.compactMap { $0.kind == .step ? Int($0.aux) : nil }
                let originalText = original.first { $0.kind == .text }?.text
                win.selectTool(2)
                cclick(ec)
                let canvasToMenu = canvas.selectedIndexForTest == ellipse.index
                    && win.layers.indexOfSelectedItem == ellipse.index + 1
                win.layers.selectItem(at: highlight.index + 1)
                win.pickLayer()
                let menuToCanvas = canvas.selectedIndexForTest == highlight.index
                    && win.selectedToolIndex == 8
                cclick(ec)
                let crossMenu = win.layers.indexOfSelectedItem == ellipse.index + 1
                win.removeLayer()
                let deleted = spin {
                    canvas.annotationsForTest.map(\.kind) == [.highlight, .step, .step, .text]
                        && canvas.annotationsForTest.first { $0.kind == .highlight }?.start == highlight.start
                        && canvas.annotationsForTest.compactMap { $0.kind == .step ? Int($0.aux) : nil } == originalSteps
                        && canvas.annotationsForTest.first { $0.kind == .text }?.text == originalText
                }
                let undoHandled = editorUndo()
                let restored = spin {
                    canvas.annotationsForTest.map(\.kind) == originalKinds
                        && canvas.annotationsForTest.first { $0.kind == .ellipse }?.start == ellipse.start
                        && canvas.annotationsForTest.first { $0.kind == .highlight }?.start == highlight.start
                        && canvas.annotationsForTest.compactMap { $0.kind == .step ? Int($0.aux) : nil } == originalSteps
                        && canvas.annotationsForTest.first { $0.kind == .text }?.text == originalText
                }
                // Menu-selected highlight deletion target and undo order.
                win.layers.selectItem(at: highlight.index + 1)
                win.pickLayer()
                win.removeLayer()
                let menuDeleted = spin {
                    canvas.annotationsForTest.map(\.kind) == [.ellipse, .step, .step, .text]
                        && canvas.annotationsForTest.first { $0.kind == .ellipse }?.start == ellipse.start
                        && canvas.annotationsForTest.compactMap { $0.kind == .step ? Int($0.aux) : nil } == originalSteps
                        && canvas.annotationsForTest.first { $0.kind == .text }?.text == originalText
                }
                let menuUndo = editorUndo() && spin {
                    canvas.annotationsForTest.map(\.kind) == originalKinds
                        && canvas.annotationsForTest.first { $0.kind == .ellipse }?.start == ellipse.start
                        && canvas.annotationsForTest.first { $0.kind == .highlight }?.start == highlight.start
                }
                selectionOk = canvasToMenu && menuToCanvas && crossMenu && deleted && undoHandled && restored
                    && menuDeleted && menuUndo
                record("ux04_editor_select canvas_menu \(canvasToMenu) menu_canvas \(menuToCanvas) cross \(crossMenu) deleted \(deleted) restored \(restored) menu_del \(menuDeleted) menu_undo \(menuUndo)")
            }
            // Move ellipse then undo/redo through window key equivalents.
            win.selectTool(2)
            let beforeMove = canvas.annotationsForTest.first { $0.kind == .ellipse }
            var moveOk = false
            if let e = beforeMove {
                let c = ep(CGFloat(e.start.x16 + e.end.x16) / 32.0, CGFloat(e.start.y16 + e.end.y16) / 32.0)
                cdrag(c, CGPoint(x: c.x + 14, y: c.y - 10))
                let moved = spin {
                    canvas.annotationsForTest.first { $0.kind == .ellipse }?.start != e.start
                }
                let movedEll = canvas.annotationsForTest.first { $0.kind == .ellipse }
                let undoHandled = win.performKeyEquivalent(with: keyEvent(6, "z", .command))
                let undone = spin { canvas.annotationsForTest.first { $0.kind == .ellipse }?.start == e.start }
                let redoHandled = win.performKeyEquivalent(with: keyEvent(6, "z", [.command, .shift]))
                let redone = spin { canvas.annotationsForTest.first { $0.kind == .ellipse }?.start == movedEll?.start }
                moveOk = moved && undoHandled && undone && redoHandled && redone
                record("ux04_editor_move moved \(moved) undo \(undoHandled && undone) redo \(redoHandled && redone)")
            }
            // Rust commit success followed by repaint failure: protect unsaved state,
            // hide stale pixels, disable old-version output, Refresh without resubmit,
            // then continue editing/undo/save/clean close.
            let unsavedAfterEdits = win.isDocumentEdited
            var repaintOk = false
            win.selectTool(1) // line tool
            var failRepaint = true
            win.previewReader = { bridge, ticket in
                if failRepaint {
                    failRepaint = false
                    throw CaptureFailure(Int32(SP_CANCELLED))
                }
                return try bridge.previewSnapshot(ticket)
            }
            let repaintVersion = win.snapshot?.version ?? 0
            let repaintCount = canvas.annotationsForTest.count
            cdrag(ep(6, 122), ep(36, 118))
            let repaintHidden = spin { !win.working && win.snapshot == nil }
            let repaintDisabled = !canvas.enabled && !win.isUndoEnabled && !win.isRedoEnabled
                && win.retryVisibleForTest && win.isDocumentEdited
            let stalePNG = docDir.appendingPathComponent("stale.png")
            win.export(.png, to: stalePNG)
            let staleBlocked = !FileManager.default.fileExists(atPath: stalePNG.path)
            win.retry()
            let refreshed = spin { win.snapshot != nil }
            let refreshedVersion = win.snapshot?.version == repaintVersion + 1
            let once = canvas.annotationsForTest.count == repaintCount + 1
            let undoAfterRefresh = win.undoDepthForTest > 0 && win.isUndoEnabled
            // Continue editing after Refresh, undo/redo, save and clean close.
            win.selectTool(0)
            cdrag(ep(6, 60), ep(30, 44))
            let continued = spin { canvas.annotationsForTest.count == repaintCount + 2 }
            let undoContinued = editorUndo()
                && spin { canvas.annotationsForTest.count == repaintCount + 1 }
            let redoContinued = editorRedo()
                && spin { canvas.annotationsForTest.count == repaintCount + 2 }
            let savedURL = docDir.appendingPathComponent("refresh-saved.capart")
            win.export(.editable, to: savedURL)
            let saved = spin {
                FileManager.default.fileExists(atPath: savedURL.appendingPathComponent("COMMITTED").path)
                    && !win.isDocumentEdited
            }
            let cleanClose = win.windowShouldClose(win)
            repaintOk = unsavedAfterEdits && repaintHidden && repaintDisabled && staleBlocked && refreshed
                && refreshedVersion && once && undoAfterRefresh && continued
                && undoContinued && redoContinued && saved && cleanClose
            record("ux04_editor_repaint hidden \(repaintHidden) disabled \(repaintDisabled) stale_blocked \(staleBlocked) refreshed \(refreshed) version \(refreshedVersion) once \(once) continue \(continued) undo \(undoContinued) redo \(redoContinued) saved \(saved) close \(cleanClose)")
            win.previewReader = nil
            editorOk = edEllipse && edHighlight && s1ok && s2ok && editorShortcutOk && edStepOk
                && editorTextOk && selectionOk && moveOk && repaintOk
            win.shutDown()
            let editorClean = spin({ editorFinished && capture_budget_used() == 0 }, timeout: 10)
            record("ux04_editor_clean \(editorClean) error \(editorError ?? "-")")
            editorOk = editorOk && editorClean
            win.orderOut(nil)
            try? FileManager.default.removeItem(at: docDir)

            // Phase E (UX04.2): all five tools overlap in one synthetic editable document.
            // Compare host preview, copied PNG, editable reopen, host/CLI export and
            // flattened share pixel-for-pixel; verify canonical text masks and privacy.
            var maskPixelOk = false
            var parityHostOk = false
            var parityCliOk = false
            do {
                let parityDir = directory.appendingPathComponent("ux042", isDirectory: true)
                try FileManager.default.createDirectory(at: parityDir, withIntermediateDirectories: true)
                let editableURL = parityDir.appendingPathComponent("parity.capart")
                let copyURL = parityDir.appendingPathComponent("parity-copy.png")
                let shareURL = parityDir.appendingPathComponent("parity-share.capart")
                let side = 192
                var bytes = [UInt8]()
                bytes.reserveCapacity(side * side * 4)
                for y in 0..<side {
                    for x in 0..<side {
                        let r = (x * 3 + y * 2) & 0xff
                        let g = (y * 5 + 40) & 0xff
                        let b = ((x ^ y) * 3 + 30) & 0xff
                        bytes.append(UInt8(r))
                        bytes.append(UInt8(g))
                        bytes.append(UInt8(b))
                        bytes.append(255)
                    }
                }
                let rgba = Data(bytes)
                var phaseDone = false
                var phaseError: String?
                var previewPixels: Data?
                var previewVersion: UInt64 = 0
                let sharedMask = try TextMask.make(text: "共享 UX04.2", fontSize: 20)
                let maskCanonicalOut = canonicalMask(sharedMask.data)
                var reopenEqual = false
                var geometryMaskSame = false
                worker.enqueue({ bridge -> Void in
                    guard let (g1, e1) = nextTicket() else { throw CaptureFailure(4) }
                    let t1 = try bridge.begin(g1, epoch: e1)
                    do {
                        try bridge.ingest(t1, rgba: rgba, width: side, height: side)
                        try bridge.startEditing(t1, assumed: true)
                        var version: UInt64 = 0
                        func apply(_ drawing: Drawing) throws {
                            try bridge.edit(t1, at: version, drawing)
                            version += 1
                        }
                        func pt(_ x: Int, _ y: Int) -> CapturePoint {
                            CapturePoint(x16: Int64(x) * 16, y16: Int64(y) * 16)
                        }
                        var ellipse = Drawing(command: UInt32(SP_ELLIPSE))
                        ellipse.rgba = 0x00b4ffff
                        ellipse.fillRGBA = 0x0078ff80
                        ellipse.width16 = 32
                        ellipse.points = [pt(12, 12), pt(140, 140)]
                        try apply(ellipse)
                        var highlight = Drawing(command: UInt32(SP_HIGHLIGHT))
                        highlight.rgba = 0xffdc00a0
                        highlight.fillRGBA = 0xffdc0050
                        highlight.width16 = 32
                        highlight.points = [pt(24, 24), pt(150, 150)]
                        try apply(highlight)
                        var mosaic = Drawing(command: UInt32(SP_MOSAIC))
                        mosaic.rgba = 0xc8c8c880
                        mosaic.width16 = 32
                        mosaic.aux = 8
                        mosaic.points = [pt(36, 36), pt(120, 120)]
                        try apply(mosaic)
                        var step = Drawing(command: UInt32(SP_STEP))
                        step.rgba = 0xffffffff
                        step.width16 = 32
                        step.aux = 3
                        step.points = [pt(48, 48), pt(84, 84)]
                        try apply(step)
                        var text = Drawing(command: UInt32(SP_TEXT))
                        text.rgba = 0xff1e1eff
                        text.width16 = 32
                        text.aux = 320
                        text.points = [pt(30, 30), pt(30 + sharedMask.width, 30 + sharedMask.height)]
                        text.text = "共享 UX04.2"
                        text.mask = sharedMask.data
                        text.maskWidth = UInt32(sharedMask.width)
                        text.maskHeight = UInt32(sharedMask.height)
                        try apply(text)
                        let frame = try bridge.preview(t1)
                        previewPixels = frame.pixels
                        previewVersion = frame.version
                        try bridge.writeDocument(t1, to: editableURL, version: frame.version, share: false)
                        try bridge.end(t1)
                    } catch {
                        _ = try? bridge.end(t1)
                        throw error
                    }
                    // Preview leaves action pixels on t1; output rendering uses
                    // a fresh ticket on the same surviving document.
                    guard let (g1b, e1b) = nextTicket() else { throw CaptureFailure(4) }
                    let t1b = try bridge.begin(g1b, epoch: e1b)
                    do {
                        try bridge.renderForOutput(t1b)
                        try bridge.prepare(t1b)
                        let copyPng = try bridge.png(t1b)
                        try copyPng.write(to: copyURL)
                        try bridge.end(t1b)
                    } catch {
                        _ = try? bridge.end(t1b)
                        throw error
                    }
                    try bridge.closeDocument()
                    guard let (g2, e2) = nextTicket() else { throw CaptureFailure(4) }
                    let t2 = try bridge.begin(g2, epoch: e2)
                    do {
                        try bridge.openDocument(t2, editableURL)
                        let snap = try bridge.previewSnapshot(t2)
                        reopenEqual = snap.frame.pixels == previewPixels
                            && snap.frame.size.width == side && snap.frame.size.height == side
                        let texts = snap.annotations.filter { $0.kind == .text }
                        geometryMaskSame = texts.count == 1
                            && texts[0].maskData == sharedMask.data
                            && canonicalMask(texts[0].maskData ?? Data())
                        try bridge.writeDocument(t2, to: shareURL, version: snap.frame.version, share: true)
                        try bridge.end(t2)
                    } catch {
                        _ = try? bridge.end(t2)
                        throw error
                    }
                    try bridge.closeDocument()
                }) { result in
                    if case .failure(let error) = result { phaseError = error.localizedDescription }
                    phaseDone = true
                }
                guard spin({ phaseDone }, timeout: 20), phaseError == nil, previewPixels != nil else {
                    record("ux042_fixture_error parity \(phaseError ?? "missing preview")")
                    throw CaptureFailure(Int32(SP_CODEC))
                }
                var preview: Data? = previewPixels
                previewPixels = nil
                maskPixelOk = maskCanonicalOut && geometryMaskSame
                var copyDecodedOk = false
                if let copyData = try? Data(contentsOf: copyURL),
                   let decoded = decodeRGBA(copyData, width: side, height: side) {
                    copyDecodedOk = decoded == preview!
                }
                var shareHostOk = false
                if let shareManifestData = try? Data(contentsOf: shareURL.appendingPathComponent("manifest.json")),
                   let shareJSON = try? JSONSerialization.jsonObject(with: shareManifestData) as? [String: Any],
                   let shareResources = shareJSON["resources"] as? [[String: Any]],
                   shareResources.count == 1,
                   let res = shareResources.first,
                   let role = res["role"] as? String, role == "rendered",
                   let resPath = res["path"] as? String,
                   let resourceFiles = try? FileManager.default.contentsOfDirectory(
                       atPath: shareURL.appendingPathComponent("resources").path),
                   resourceFiles == [URL(fileURLWithPath: resPath).lastPathComponent],
                   shareJSON["source"] is NSNull,
                   (shareJSON["annotations"] as? [Any])?.isEmpty == true,
                   (shareJSON["required_features"] as? [Any])?.isEmpty == true,
                   let manifestText = String(data: shareManifestData, encoding: .utf8),
                   !manifestText.contains("共享 UX04.2") && !manifestText.contains("mask-")
                        && !manifestText.contains("ellipse") && !manifestText.contains("mosaic"),
                   let sharePng = try? Data(contentsOf: shareURL.appendingPathComponent(resPath)),
                   let sharePixels = decodeRGBA(sharePng, width: side, height: side) {
                    shareHostOk = sharePixels == preview!
                }

                // CLI export-image, share PNG/.capart and validate must match the host preview.
                func findCLI() -> String? {
                    if let env = ProcessInfo.processInfo.environment["SIGHTPARCEL_CLI"],
                       FileManager.default.isExecutableFile(atPath: env) { return env }
                    let cwd = FileManager.default.currentDirectoryPath
                    for rel in ["target/release/sightparcel-cli", "target/x86_64-apple-darwin/release/sightparcel-cli"] {
                        let path = URL(fileURLWithPath: cwd).appendingPathComponent(rel).path
                        if FileManager.default.isExecutableFile(atPath: path) { return path }
                    }
                    return nil
                }
                func runCLI(_ cli: String, _ args: [String]) -> (Int32, Data, Data)? {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: cli)
                    proc.arguments = args
                    let outPipe = Pipe(), errPipe = Pipe()
                    proc.standardOutput = outPipe
                    proc.standardError = errPipe
                    do {
                        try proc.run()
                        proc.waitUntilExit()
                        return (proc.terminationStatus,
                                outPipe.fileHandleForReading.readDataToEndOfFile(),
                                errPipe.fileHandleForReading.readDataToEndOfFile())
                    } catch { return nil }
                }
                var cliOk = false
                if let cli = findCLI() {
                    let cliExport = parityDir.appendingPathComponent("cli-export.png")
                    let cliSharePng = parityDir.appendingPathComponent("cli-share.png")
                    let cliShareDir = parityDir.appendingPathComponent("cli-share.capart")
                    let validate = runCLI(cli, ["validate", editableURL.path])
                    let validateOk = validate?.0 == 0
                        && String(data: validate?.1 ?? Data(), encoding: .utf8)?.contains("\"command\":\"validate\"") == true
                    var exportOk = false
                    if let res = runCLI(cli, ["export-image", editableURL.path, cliExport.path]), res.0 == 0,
                       let data = try? Data(contentsOf: cliExport),
                       let decoded = decodeRGBA(data, width: side, height: side) {
                        exportOk = decoded == preview!
                    }
                    var sharePngOk = false
                    if let res = runCLI(cli, ["share", editableURL.path, cliSharePng.path]), res.0 == 0,
                       let data = try? Data(contentsOf: cliSharePng),
                       let decoded = decodeRGBA(data, width: side, height: side) {
                        sharePngOk = decoded == preview!
                    }
                    var shareDirOk = false
                    if let res = runCLI(cli, ["share", editableURL.path, cliShareDir.path]), res.0 == 0,
                       let manifestData = try? Data(contentsOf: cliShareDir.appendingPathComponent("manifest.json")),
                       let json = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
                       let resources = json["resources"] as? [[String: Any]], resources.count == 1,
                       let role = resources[0]["role"] as? String, role == "rendered",
                       let path = resources[0]["path"] as? String,
                       let files = try? FileManager.default.contentsOfDirectory(atPath: cliShareDir.appendingPathComponent("resources").path),
                       files == [URL(fileURLWithPath: path).lastPathComponent],
                       json["source"] is NSNull,
                       (json["annotations"] as? [Any])?.isEmpty == true,
                       (json["required_features"] as? [Any])?.isEmpty == true,
                       let sharePng = try? Data(contentsOf: cliShareDir.appendingPathComponent(path)),
                       let decoded = decodeRGBA(sharePng, width: side, height: side) {
                        shareDirOk = decoded == preview!
                    }
                    cliOk = validateOk && exportOk && sharePngOk && shareDirOk
                    record("ux042_cli validate \(validateOk) export \(exportOk) share_png \(sharePngOk) share_dir \(shareDirOk)")
                } else {
                    record("ux042_cli missing")
                }
                // Release the main-thread preview allocation before checking
                // that UX04.2 left the shared capture budget at zero.
                preview = nil
                let parityClean = capture_budget_used() == 0
                parityHostOk = phaseError == nil && copyDecodedOk && reopenEqual && shareHostOk && parityClean
                parityCliOk = cliOk && parityClean
                record("ux042_host mask_pixels \(maskPixelOk) copy \(copyDecodedOk) reopen \(reopenEqual) share \(shareHostOk) budget_zero \(parityClean) version \(previewVersion)")
            } catch {
                detail += " ux042:\(error.localizedDescription)"
            }
            let parityOk = parityHostOk && parityCliOk && maskPixelOk
            record("ux042_verdict mask_pixels \(maskPixelOk) host \(parityHostOk) cli \(parityCliOk) ok \(parityOk)")
            if !parityOk { detail += " ux042" }

            let verdict: [(String, Bool)] = [
                ("ellipse", ellipseOk), ("highlight", highlightOk), ("frozen", frozenReleased),
                ("budget", afterOpenBudget > 0 && afterOpenBudget < fullBytes / 2),
                ("text", textOk), ("step", stepOk), ("mosaic", mosaicOk), ("copy", pngOk && copied),
                ("cleanup", cleanA), ("failure", failureOk), ("fresh", freshOk), ("editor", editorOk),
                ("maskpixels", maskPixelOk), ("parity", parityHostOk && parityCliOk)
            ]
            for (name, value) in verdict { record("ux04_check \(name) \(value)") }
            // Prove a single failing item fails the aggregate verdict.
            var aggregationOk = true
            for index in verdict.indices {
                var items = verdict
                items[index] = (items[index].0, false)
                if items.allSatisfy({ $0.1 }) { aggregationOk = false }
            }
            record("ux04_verdict_single_failure \(aggregationOk)")
            allOk = verdict.allSatisfy { $0.1 } && aggregationOk && detail.isEmpty
            sample()
        } catch {
            detail += " \(error.localizedDescription)"
        }
        record("ux04_fixture_ok \(allOk) detail \(detail)")
        record("ux04_fixture \(allOk)")
        quit()
    }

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
            let geometryOk = arrow0.kind == .arrow && arrow0.index == 0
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

    private func runUX05Fixture(worker: CaptureWorker,
                                nextTicket: @escaping () -> (UInt64, UInt64)?,
                                outputDirectory: URL) {
        sample()
        var checks: [(String, Bool)] = []
        var failures: [String] = []
        func spin(_ condition: @escaping () -> Bool, timeout: TimeInterval = 10) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() && Date() < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
            }
            return condition()
        }
        func must(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw DeviceUX05Failure(message: message) }
        }
        func check(_ name: String, _ body: () throws -> Void) {
            do {
                try body()
                checks.append((name, true))
                record("ux05_check \(name) true")
            } catch {
                checks.append((name, false))
                failures.append("\(name):\(error)")
                record("ux05_check \(name) false \(error)")
            }
        }
        let workRoot = outputDirectory.appendingPathComponent("ux05-work-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workRoot) }
        let screen = NSScreen.main ?? NSScreen.screens.first

        // 1. Actual app menu -> single preferences window without any permission request.
        check("permissions_preferences_menu") {
            let beforeRequests = Permissions.requestAttempts
            guard let menu = self.menu else { throw DeviceUX05Failure(message: "device menu missing") }
            guard let idx = menu.items.firstIndex(where: { $0.identifier?.rawValue == StatusMenuController.ItemID.preferences }) else {
                throw DeviceUX05Failure(message: "preferences item missing from app menu")
            }
            let item = menu.items[idx]
            try must(item.isEnabled && item.keyEquivalent == "," && item.keyEquivalentModifierMask == [.command],
                     "preferences menu item shortcut/enabled")
            menu.performActionForItem(at: idx)
            try must(spin({ NSApp.windows.contains { $0.isVisible && $0.title == L10n.preferencesWindowTitle } }),
                     "preferences window did not appear from app menu")
            guard let first = NSApp.windows.first(where: { $0.isVisible && $0.title == L10n.preferencesWindowTitle }) else {
                throw DeviceUX05Failure(message: "preferences window missing")
            }
            let number = first.windowNumber
            menu.performActionForItem(at: idx)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            guard let second = NSApp.windows.first(where: { $0.isVisible && $0.title == L10n.preferencesWindowTitle }) else {
                throw DeviceUX05Failure(message: "preferences window missing on reopen")
            }
            try must(second.windowNumber == number, "preferences window must be a single reused instance")
            try must(Permissions.requestAttempts == beforeRequests,
                     "opening preferences must not request screen access")
            second.orderOut(nil)
        }

        // 2. Isolated preferences store: defaults, readback, single reset, language, appearance, feedback flags.
        check("preferences_store") {
            let defaults = InMemoryPreferencesDefaults()
            defer {
                NSApp.appearance = nil
                L10n.overrideLanguage = nil
            }
            let store = PreferencesStore(defaults: defaults)
            try must(store.language == .system && store.appearance == .system, "default language/appearance")
            try must(!store.completionSound && !store.completionHaptic, "default feedback off")
            try must(store.showMagnifier && store.restoreLastSelection && store.toolMemory, "default capture toggles")
            try must(store.saveDirectoryPath == nil && store.fileNameRule == .timestamp, "default save prefs")
            try must(store.pinDoubleClickAction == .close && store.pinWheelZoom && store.pinAutoFitClipboard,
                     "default pin prefs")
            try must(store.resolvedHotkey(for: .capture) == .defaultCapture
                     && HotkeySpec.defaultCapture.display == "⌃⌥S", "default capture hotkey")
            try must(store.resolvedHotkey(for: .pinClipboard) == .defaultPinClipboard
                     && store.resolvedHotkey(for: .toggleAllPins) == .defaultToggleAllPins, "default pin hotkeys")
            store.language = .en; store.applyLanguage()
            try must(L10n.language == .en && L10n.preferencesTabGeneral == "General", "English applies")
            store.language = .zhHans; store.applyLanguage()
            try must(L10n.language == .zhHans && L10n.preferencesTabGeneral == "通用", "zh-Hans applies")
            store.language = .system; store.applyLanguage()
            try must(L10n.overrideLanguage == nil, "follow system clears language override")
            store.appearance = .dark; store.applyAppearance()
            try must(NSApp.appearance?.name == .darkAqua, "dark appearance")
            store.appearance = .light; store.applyAppearance()
            try must(NSApp.appearance?.name == .aqua, "light appearance")
            store.appearance = .system; store.applyAppearance()
            try must(NSApp.appearance == nil, "follow system appearance")
            store.completionSound = true; store.completionHaptic = true
            store.showMagnifier = false; store.restoreLastSelection = false; store.toolMemory = false
            store.saveDirectoryPath = "/tmp/ux05-device-isolated"
            store.fileNameRule = .sequence
            store.pinDoubleClickAction = .reEdit; store.pinWheelZoom = false; store.pinAutoFitClipboard = false
            let arrowCmd = Int(InlineTool.arrow.command)
            let rectCmd = Int(InlineTool.rectangle.command)
            store.setToolStyle(ToolStyle(colorIndex: 4, widthIndex: 2), for: arrowCmd)
            store.setToolStyle(ToolStyle(colorIndex: 1, widthIndex: 0), for: rectCmd)
            let custom = HotkeySpec(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(cmdKey | shiftKey))
            store.setHotkey(custom, for: .capture)
            store.setHotkey(nil, for: .pinClipboard)
            store.resetHotkey(for: .toggleAllPins)
            let reopened = PreferencesStore(defaults: defaults)
            try must(reopened.completionSound && reopened.completionHaptic
                     && !reopened.showMagnifier && !reopened.restoreLastSelection && !reopened.toolMemory,
                     "readback capture/feedback")
            try must(reopened.saveDirectoryPath == "/tmp/ux05-device-isolated" && reopened.fileNameRule == .sequence,
                     "readback save")
            try must(reopened.pinDoubleClickAction == .reEdit && !reopened.pinWheelZoom && !reopened.pinAutoFitClipboard,
                     "readback pins")
            try must(reopened.toolStyle(for: arrowCmd) == ToolStyle(colorIndex: 4, widthIndex: 2), "readback tool style")
            try must(reopened.hotkeySetting(for: .capture) == .custom(custom)
                     && reopened.resolvedHotkey(for: .pinClipboard) == nil
                     && reopened.resolvedHotkey(for: .toggleAllPins) == .defaultToggleAllPins,
                     "readback hotkeys")
            reopened.resetToolStyle(for: arrowCmd)
            try must(!reopened.hasToolStyle(for: arrowCmd)
                     && reopened.toolStyle(for: rectCmd) == ToolStyle(colorIndex: 1, widthIndex: 0),
                     "single tool reset preserves other tool")
            reopened.setToolStyle(ToolStyle(colorIndex: 2, widthIndex: 1), for: Int(InlineTool.pen.command))
            reopened.resetAllToolStyles()
            try must(!reopened.hasToolStyle(for: Int(InlineTool.pen.command)), "all tool defaults reset")
            reopened.resetFeedback(); reopened.resetSave(); reopened.resetPins(); reopened.resetCapture()
            try must(!reopened.completionSound && !reopened.completionHaptic && reopened.saveDirectoryPath == nil
                     && reopened.pinDoubleClickAction == .close && reopened.showMagnifier && reopened.restoreLastSelection
                     && reopened.toolMemory, "group resets")
            reopened.resetHotkey(for: .capture)
            try must(reopened.resolvedHotkey(for: .capture) == .defaultCapture, "hotkey reset")
            reopened.resetAll()
            try must(reopened.language == .system && reopened.appearance == .system
                     && reopened.resolvedHotkey(for: .capture) == .defaultCapture
                     && reopened.saveDirectoryPath == nil && reopened.pinDoubleClickAction == .close,
                     "reset all")
        }

        // 3. Hotkey registration/conflict/clear/restore, menu synchronization and recorder key protection.
        check("hotkeys_menu_recorder") {
            let bare = HotkeySpec(keyCode: UInt32(kVK_ANSI_A), modifiers: 0)
            let shifted = HotkeySpec(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey))
            let controlA = HotkeySpec(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey))
            let f13 = HotkeySpec(keyCode: UInt32(kVK_F13), modifiers: 0)
            try must(!bare.isUsable && !shifted.isUsable && controlA.isUsable && f13.isUsable,
                     "bare/shift only keys rejected")
            let event = deviceUX05Key(UInt16(kVK_ANSI_S), "s", [.control, .option])
            try must(HotkeySpec.from(event: event) == .defaultCapture, "modifier chord parsing")
            let menuSpec = HotkeySpec.defaultCapture.menuKeyEquivalent
            try must(menuSpec?.key == "s" && menuSpec?.modifiers == [.control, .option], "menu key equivalent")
            let registrar = DeviceUX05Registrar()
            var fired: [HotkeyAction] = []
            let manager = HotkeyManager(registrar: registrar, handlers: [
                .capture: { fired.append(.capture) },
                .pinClipboard: { fired.append(.pinClipboard) },
                .toggleAllPins: { fired.append(.toggleAllPins) }
            ])
            try must(manager.configure(.capture, spec: .defaultCapture)
                     && manager.configure(.pinClipboard, spec: .defaultPinClipboard), "initial hotkey register")
            try must(registrar.liveTokens == 2, "two live registrations")
            registrar.fire(.defaultCapture); registrar.fire(.defaultPinClipboard)
            try must(fired == [.capture, .pinClipboard], "hotkey callbacks fire")
            let custom = HotkeySpec(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(cmdKey | shiftKey))
            registrar.failNext = true
            try must(!manager.configure(.capture, spec: custom), "conflict registration fails")
            try must(manager.activeSpec(for: .capture) == .defaultCapture
                     && manager.hasFailure(for: .capture) && registrar.liveTokens == 2,
                     "conflict retains old key and token")
            registrar.fire(.defaultCapture)
            try must(fired.count == 3 && fired.last == .capture, "old callback remains active after conflict")
            try must(manager.configure(.capture, spec: custom) && manager.activeSpec(for: .capture) == custom
                     && !manager.hasFailure(for: .capture) && registrar.liveTokens == 2,
                     "replace key releases old token")
            registrar.fire(custom)
            try must(fired.count == 4, "new callback active after replacement")
            registrar.failNext = true
            try must(!manager.restoreDefault(.capture) && manager.activeSpec(for: .capture) == custom,
                     "failed restore keeps custom key")
            try must(manager.configure(.capture, spec: nil) && manager.activeSpec(for: .capture) == nil
                     && registrar.liveTokens == 1, "clear releases token")
            try must(manager.restoreDefault(.capture) && manager.activeSpec(for: .capture) == .defaultCapture,
                     "restore default succeeds")

            let spy = DeviceUX05Metadata()
            spy.hasImage = true
            let status = StatusMenuController(pasteboardChecker: spy)
            status.menuWillOpen(status.menu)
            status.setHotkeySpecs(capture: .defaultCapture, pinClipboard: .defaultPinClipboard,
                                  toggleAllPins: .defaultToggleAllPins)
            let start = status.item(id: StatusMenuController.ItemID.startCapture)!
            let pinItem = status.item(id: StatusMenuController.ItemID.pinClipboard)!
            let toggleItem = status.item(id: StatusMenuController.ItemID.toggleAllPins)!
            let issue = status.item(id: StatusMenuController.ItemID.issueHint)!
            try must(start.keyEquivalent == "s" && start.keyEquivalentModifierMask == [.control, .option]
                     && pinItem.keyEquivalent == "p" && toggleItem.keyEquivalent == "h" && issue.isHidden,
                     "menu sync default keys")
            status.setHotkeySpecs(capture: custom, pinClipboard: nil, toggleAllPins: nil, conflict: false)
            try must(start.keyEquivalent == "g" && start.keyEquivalentModifierMask == [.command, .shift]
                     && pinItem.keyEquivalent == "" && toggleItem.keyEquivalent == "" && issue.isHidden
                     && start.isEnabled, "cleared shortcut keeps menu entry without conflict issue")
            status.setHotkeySpecs(capture: nil, pinClipboard: nil, toggleAllPins: nil, conflict: true)
            try must(!issue.isHidden && start.isEnabled
                     && issue.title == L10n.issueHotkeyUnavailable(shortcut: HotkeySpec.defaultCapture.display),
                     "conflict shows hint and keeps menu entry")
            status.setHotkeyActive(true)
            try must(start.keyEquivalent == "s" && issue.isHidden, "menu recovers default key")
            manager.unregisterAll()
            try must(registrar.liveTokens == 0, "unregister releases all tokens")

            let recorder = ShortcutRecorderButton(spec: .defaultCapture)
            var recorded: HotkeySpec?
            var cancelled = 0
            recorder.onRecorded = { recorded = $0 }
            recorder.onCancelled = { cancelled += 1 }
            recorder.keyDown(with: deviceUX05Key(UInt16(kVK_ANSI_A), "a"))
            try must(recorded == nil && recorder.spec == .defaultCapture && !recorder.isRecording,
                     "inactive recorder does not consume typing keys")
            try must(!recorder.performKeyEquivalent(with: deviceUX05Key(UInt16(kVK_ANSI_A), "a", [.command])),
                     "recorder does not intercept command keys while inactive")
            recorder.beginRecording()
            try must(recorder.isRecording && recorder.title == L10n.preferencesRecordingShortcut, "recording state")
            recorder.keyDown(with: deviceUX05Key(UInt16(kVK_ANSI_A), "a"))
            try must(recorder.isRecording && recorded == nil, "bare typing key rejected while recording")
            recorder.keyDown(with: deviceUX05Key(53, "\u{1b}"))
            try must(!recorder.isRecording && cancelled == 1 && recorded == nil, "Esc cancels recording")
            recorder.beginRecording()
            recorder.keyDown(with: deviceUX05Key(UInt16(kVK_ANSI_S), "s", [.control, .option]))
            try must(!recorder.isRecording && recorded == .defaultCapture, "valid chord recorded")
        }

        // 4. Single preferences window content, isolated login toggle, feedback, tool defaults, save example, shortcuts.
        check("preferences_window_login_feedback") {
            let defaults = InMemoryPreferencesDefaults()
            defer {
                NSApp.appearance = nil
                L10n.overrideLanguage = nil
                NSApp.windows.filter { $0.title == L10n.preferencesWindowTitle }.forEach { $0.orderOut(nil) }
            }
            let store = PreferencesStore(defaults: defaults)
            let login = DeviceUX05Login()
            let registrar = DeviceUX05Registrar()
            var resetFired: [HotkeyAction] = []
            let manager = HotkeyManager(registrar: registrar, handlers: [
                .capture: { resetFired.append(.capture) }, .pinClipboard: { resetFired.append(.pinClipboard) },
                .toggleAllPins: { resetFired.append(.toggleAllPins) }
            ])
            try must(manager.configure(.capture, spec: .defaultCapture)
                     && manager.configure(.pinClipboard, spec: .defaultPinClipboard)
                     && manager.configure(.toggleAllPins, spec: .defaultToggleAllPins), "prefs hotkeys")
            let controller = PreferencesWindowController(store: store, loginItem: login, hotkeyManager: manager)
            var permissionReads = 0
            var privacyOpened = 0
            var languageChanged = 0
            var appearanceChanged = 0
            var hotkeysChanged = 0
            controller.permissionStatus = { permissionReads += 1; return false }
            controller.onOpenPrivacySettings = { privacyOpened += 1 }
            controller.onLanguageChanged = { languageChanged += 1 }
            controller.onAppearanceChanged = { appearanceChanged += 1 }
            controller.onHotkeysChanged = { hotkeysChanged += 1 }
            controller.refresh()
            try must(permissionReads > 0 && privacyOpened == 0 && controller.tabView.numberOfTabViewItems == 6,
                     "preferences tabs and passive permission read")
            try must(controller.toolColorPopUps.count == 9 && controller.toolWidthPopUps.count == 9
                     && controller.window.isReleasedWhenClosed == false, "preferences tool controls")
            let window = controller.window
            controller.show(); controller.show()
            try must(controller.window === window && controller.openCountForTest == 2 && privacyOpened == 0,
                     "single preferences window instance without privacy action")
            let loginCalls = login.setCalls.count
            controller.refresh()
            try must(login.setCalls.count == loginCalls && login.readCount > 0,
                     "refresh reads login state without changing it")
            controller.launchCheck.state = .on
            _ = controller.launchCheck.sendAction(controller.launchCheck.action, to: controller.launchCheck.target)
            try must(login.setCalls == [true] && login.isEnabled && controller.launchCheck.state == .on,
                     "login toggle uses injected controller")
            let callsAfterEnable = login.setCalls.count
            login.failNext = true
            controller.launchCheck.state = .off
            _ = controller.launchCheck.sendAction(controller.launchCheck.action, to: controller.launchCheck.target)
            try must(login.setCalls.count == callsAfterEnable + 1 && login.isEnabled
                     && controller.launchCheck.state == .on
                     && controller.conflictLabel.stringValue.contains("isolated login failure"),
                     "login failure reverts checkbox")
            controller.soundCheck.state = .on
            _ = controller.soundCheck.sendAction(controller.soundCheck.action, to: controller.soundCheck.target)
            controller.hapticCheck.state = .on
            _ = controller.hapticCheck.sendAction(controller.hapticCheck.action, to: controller.hapticCheck.target)
            var sounds = 0
            var haptics = 0
            let feedback = CompletionFeedback(store: store, playSound: { sounds += 1 }, performHaptic: { haptics += 1 })
            feedback.outputCompleted(success: false)
            try must(sounds == 0 && haptics == 0, "failed completion gives no feedback")
            feedback.outputCompleted(success: true)
            try must(sounds == 1 && haptics == 1, "successful completion feedback")
            store.completionSound = false
            feedback.outputCompleted(success: true)
            try must(sounds == 1 && haptics == 2, "feedback respects individual toggles")
            controller.resetFeedbackButton?.sendAction(controller.resetFeedbackButton?.action,
                                                        to: controller.resetFeedbackButton?.target)
            try must(!store.completionSound && !store.completionHaptic, "reset feedback")
            controller.languagePopUp.selectItem(at: PreferenceLanguage.allCases.firstIndex(of: .en)!)
            _ = controller.languagePopUp.sendAction(controller.languagePopUp.action, to: controller.languagePopUp.target)
            try must(store.language == .en && L10n.language == .en && languageChanged > 0, "preferences language en")
            controller.languagePopUp.selectItem(at: PreferenceLanguage.allCases.firstIndex(of: .zhHans)!)
            _ = controller.languagePopUp.sendAction(controller.languagePopUp.action, to: controller.languagePopUp.target)
            try must(store.language == .zhHans && L10n.language == .zhHans, "preferences language zh-Hans")
            controller.languagePopUp.selectItem(at: PreferenceLanguage.allCases.firstIndex(of: .system)!)
            _ = controller.languagePopUp.sendAction(controller.languagePopUp.action, to: controller.languagePopUp.target)
            controller.appearancePopUp.selectItem(at: PreferenceAppearance.allCases.firstIndex(of: .dark)!)
            _ = controller.appearancePopUp.sendAction(controller.appearancePopUp.action, to: controller.appearancePopUp.target)
            try must(store.appearance == .dark && NSApp.appearance?.name == .darkAqua && appearanceChanged > 0,
                     "preferences appearance dark")
            controller.appearancePopUp.selectItem(at: PreferenceAppearance.allCases.firstIndex(of: .system)!)
            _ = controller.appearancePopUp.sendAction(controller.appearancePopUp.action, to: controller.appearancePopUp.target)
            try must(NSApp.appearance == nil, "preferences appearance follow system")
            let rect = InlineTool.rectangle.command
            let line = InlineTool.line.command
            controller.toolColorPopUps[rect]!.selectItem(at: 4)
            _ = controller.toolColorPopUps[rect]!.sendAction(controller.toolColorPopUps[rect]!.action,
                                                              to: controller.toolColorPopUps[rect]!.target)
            controller.toolWidthPopUps[rect]!.selectItem(at: 2)
            _ = controller.toolWidthPopUps[rect]!.sendAction(controller.toolWidthPopUps[rect]!.action,
                                                              to: controller.toolWidthPopUps[rect]!.target)
            controller.toolColorPopUps[line]!.selectItem(at: 1)
            _ = controller.toolColorPopUps[line]!.sendAction(controller.toolColorPopUps[line]!.action,
                                                              to: controller.toolColorPopUps[line]!.target)
            controller.toolResetButtons[rect]!.sendAction(controller.toolResetButtons[rect]!.action,
                                                           to: controller.toolResetButtons[rect]!.target)
            try must(!store.hasToolStyle(for: Int(rect)) && store.toolStyle(for: Int(line)).colorIndex == 1,
                     "preferences tool single reset")
            let dir = workRoot.appendingPathComponent("save-dir", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let sentinel = dir.appendingPathComponent("SightParcel-001.png")
            try Data("keep".utf8).write(to: sentinel)
            store.saveDirectoryPath = dir.path; store.fileNameRule = .sequence
            controller.refresh()
            try must(controller.saveDirectoryLabel.stringValue == dir.path
                     && controller.fileNameExampleLabel.stringValue.contains("SightParcel-001.png"),
                     "save directory label/example")
            controller.resetSaveButton?.sendAction(controller.resetSaveButton?.action,
                                                    to: controller.resetSaveButton?.target)
            let kept = try Data(contentsOf: sentinel)
            try must(store.saveDirectoryPath == nil && kept == Data("keep".utf8), "clear directory keeps files")
            var items = ["Text: one", "Image: 32 × 24"]
            var switched = -1
            var cleared = 0
            controller.pinHistoryProvider = { items }
            controller.onPinHistorySwitch = { switched = $0 }
            controller.onPinHistoryClear = { cleared += 1; items = [] }
            controller.refresh()
            controller.pinHistoryPopUp.selectItem(at: 1)
            controller.pinHistorySwitchButton?.sendAction(controller.pinHistorySwitchButton?.action,
                                                           to: controller.pinHistorySwitchButton?.target)
            controller.pinHistoryClearButton?.sendAction(controller.pinHistoryClearButton?.action,
                                                          to: controller.pinHistoryClearButton?.target)
            try must(switched == 1 && cleared == 1 && !controller.pinHistoryPopUp.isEnabled,
                     "pin history list actions")
            let capture = controller.shortcutButtons[.capture]!
            let newSpec = HotkeySpec(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(cmdKey | shiftKey))
            capture.onRecorded?(newSpec)
            try must(manager.activeSpec(for: .capture) == newSpec && store.hotkeySetting(for: .capture) == .custom(newSpec)
                     && capture.spec == newSpec && controller.conflictLabel.stringValue.isEmpty,
                     "record shortcut persists and updates menu")
            let changesBefore = hotkeysChanged
            registrar.failNext = true
            capture.onRecorded?(HotkeySpec(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey)))
            try must(manager.activeSpec(for: .capture) == newSpec && capture.spec == newSpec
                     && store.hotkeySetting(for: .capture) == .custom(newSpec)
                     && controller.conflictLabel.stringValue.contains(HotkeySpec(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey)).display)
                     && hotkeysChanged == changesBefore,
                     "shortcut conflict retains old key")
            controller.clearShortcutButtons[.capture]!.sendAction(controller.clearShortcutButtons[.capture]!.action,
                                                                   to: controller.clearShortcutButtons[.capture]!.target)
            try must(manager.activeSpec(for: .capture) == nil && store.resolvedHotkey(for: .capture) == nil
                     && capture.spec == nil && controller.conflictLabel.stringValue.isEmpty,
                     "clear shortcut keeps menu entry")
            controller.resetShortcutButtons[.capture]!.sendAction(controller.resetShortcutButtons[.capture]!.action,
                                                                   to: controller.resetShortcutButtons[.capture]!.target)
            try must(manager.activeSpec(for: .capture) == .defaultCapture && capture.spec == .defaultCapture,
                     "restore default shortcut")
            let menu = StatusMenuController(pasteboardChecker: DeviceUX05Metadata())
            controller.onHotkeysChanged = {
                menu.setHotkeySpecs(capture: manager.activeSpec(for: .capture),
                                    pinClipboard: manager.activeSpec(for: .pinClipboard),
                                    toggleAllPins: manager.activeSpec(for: .toggleAllPins),
                                    conflict: manager.hasFailure(for: .capture))
            }
            let loginCallsBeforeReset = login.setCalls
            controller.shortcutButtons[.capture]!.onRecorded?(newSpec)
            let clearPin = controller.clearShortcutButtons[.pinClipboard]!
            _ = clearPin.sendAction(clearPin.action, to: clearPin.target)
            controller.shortcutButtons[.capture]!.onRecorded?(.defaultToggleAllPins)
            try must(manager.hasFailure(for: .capture), "duplicate application chord is refused")
            controller.shortcutButtons[.capture]!.onRecorded?(newSpec)
            try must(!manager.hasFailure(for: .capture), "re-selecting the retained chord clears stale failure")

            // Fail the second acquisition: first staged S must release, G and H must stay live.
            registrar.blocked = .defaultPinClipboard
            controller.resetAllForTest()
            let reopened = PreferencesStore(defaults: defaults)
            try must(manager.activeSpec(for: .capture) == newSpec && reopened.resolvedHotkey(for: .capture) == newSpec
                     && manager.activeSpec(for: .pinClipboard) == nil && reopened.resolvedHotkey(for: .pinClipboard) == nil
                     && manager.activeSpec(for: .toggleAllPins) == .defaultToggleAllPins
                     && registrar.liveTokens == 2 && registrar.callbacks[HotkeySpec.defaultCapture.registrationID] == nil
                     && controller.resetConflictLabel.stringValue.contains(HotkeySpec.defaultPinClipboard.display)
                     && menu.item(id: StatusMenuController.ItemID.startCapture)?.keyEquivalent == "g"
                     && menu.item(id: StatusMenuController.ItemID.pinClipboard)?.keyEquivalent == "",
                     "failed global reset retains all active, displayed and persisted shortcuts")
            registrar.blocked = nil
            controller.resetAllForTest()
            try must(HotkeyAction.allCases.allSatisfy { action in
                        manager.activeSpec(for: action) == action.defaultSpec
                        && controller.shortcutButtons[action]?.spec == action.defaultSpec
                        && reopened.hotkeySetting(for: action) == .notSet
                     } && manager.failedActions.isEmpty && registrar.liveTokens == 3
                     && controller.resetConflictLabel.stringValue.isEmpty && login.setCalls == loginCallsBeforeReset
                     && menu.item(id: StatusMenuController.ItemID.startCapture)?.keyEquivalent == "s"
                     && menu.item(id: StatusMenuController.ItemID.pinClipboard)?.keyEquivalent == "p"
                     && menu.item(id: StatusMenuController.ItemID.toggleAllPins)?.keyEquivalent == "h",
                     "reset custom and disabled chords updates live menu and isolated restart readback")

            // Swap two in-app chords, then restore without releasing either or dispatching to its old action.
            let clearCapture = controller.clearShortcutButtons[.capture]!
            _ = clearCapture.sendAction(clearCapture.action, to: clearCapture.target)
            controller.shortcutButtons[.pinClipboard]!.onRecorded?(.defaultCapture)
            controller.shortcutButtons[.capture]!.onRecorded?(.defaultPinClipboard)
            registrar.fire(.defaultCapture); registrar.fire(.defaultPinClipboard)
            controller.resetAllForTest()
            registrar.fire(.defaultCapture); registrar.fire(.defaultPinClipboard); registrar.fire(.defaultToggleAllPins)
            try must(resetFired == [.pinClipboard, .capture, .capture, .pinClipboard, .toggleAllPins]
                     && registrar.liveTokens == 3 && registrar.callbacks.count == 3, "swapped callback ownership")
            try must(store.language == .system && store.appearance == .system
                     && store.saveDirectoryPath == nil && store.resolvedHotkey(for: .capture) == .defaultCapture,
                     "preferences reset all")
            window.orderOut(nil)
        }

        // 5. Save path resolver: fallback, no silent overwrite, sequence/timestamp, untouched files.
        check("save_path_resolver") {
            let dir = workRoot.appendingPathComponent("resolver-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
            try must(SavePathResolver.example(rule: .sequence) == "SightParcel-001.png"
                     && SavePathResolver.sequenceBase(4) == "SightParcel-004", "filename examples")
            try must(SavePathResolver.usableDirectory(nil) == nil
                     && SavePathResolver.usableDirectory("/no/such/dir/\(UUID().uuidString)") == nil
                     && SavePathResolver.usableDirectory(dir.path)?.path == dir.path,
                     "invalid directory returns nil for save-panel fallback")
            let base = SavePathResolver.timestamp(for: baseDate) + ".png"
            let first = dir.appendingPathComponent(base)
            try Data("first".utf8).write(to: first)
            let second = SavePathResolver.uniqueURL(in: dir, rule: .timestamp, date: baseDate)!
            try must(second.lastPathComponent == base.replacingOccurrences(of: ".png", with: "-2.png"),
                     "timestamp collision suffix")
            try Data("second".utf8).write(to: second)
            let third = SavePathResolver.uniqueURL(in: dir, rule: .timestamp, date: baseDate)!
            try must(third.lastPathComponent == base.replacingOccurrences(of: ".png", with: "-3.png"),
                     "timestamp second collision")
            let seq1 = dir.appendingPathComponent("SightParcel-001.png")
            let seq4 = dir.appendingPathComponent("SightParcel-004.png")
            try Data("one".utf8).write(to: seq1); try Data("four".utf8).write(to: seq4)
            let nextSeq = SavePathResolver.uniqueURL(in: dir, rule: .sequence)!
            try must(nextSeq.lastPathComponent == "SightParcel-005.png", "sequence next name")
            for n in [999, 1_000, Int(Int32.max), Int(Int32.max) + 1, Int.max] {
                try must(SavePathResolver.sequenceBase(n) == "SightParcel-\(n)", "wide sequence \(n)")
            }
            for name in ["SightParcel-+999999.png", "SightParcel--5.png", "SightParcel-999x.png",
                         "SightParcel-2147483647.txt"] {
                try Data().write(to: dir.appendingPathComponent(name), options: .withoutOverwriting)
            }
            try must(SavePathResolver.uniqueURL(in: dir, rule: .sequence) == nextSeq, "malformed names ignored")
            for (existing, expected) in [(999, 1000), (Int(Int32.max), Int(Int32.max) + 1),
                                         (Int(Int32.max) + 1, Int(Int32.max) + 2), (Int.max - 1, Int.max)] {
                try Data().write(to: dir.appendingPathComponent("SightParcel-\(existing).png"), options: .withoutOverwriting)
                try must(SavePathResolver.uniqueURL(in: dir, rule: .sequence)?.lastPathComponent ==
                         "SightParcel-\(expected).png", "safe successor \(existing)")
            }
            let last = dir.appendingPathComponent("SightParcel-\(Int.max).png")
            try Data("last".utf8).write(to: last, options: .withoutOverwriting)
            try must(SavePathResolver.uniqueURL(in: dir, rule: .sequence) == nil, "exhausted: save-panel fallback")
            let lastData = try Data(contentsOf: last)
            try must(lastData == Data("last".utf8), "exhausted last file untouched")
            try FileManager.default.removeItem(at: last)
            try Data().write(to: dir.appendingPathComponent("SightParcel-\(Int.max)0.png"), options: .withoutOverwriting)
            try must(SavePathResolver.uniqueURL(in: dir, rule: .sequence) == nil, "out-of-range numeric name: fallback")
            let firstData = try Data(contentsOf: first)
            let seqData = try Data(contentsOf: seq1)
            try must(firstData == Data("first".utf8) && seqData == Data("one".utf8),
                     "existing files untouched")
        }

        // 6. Credible window candidates and synthetic-window boundary mapping.
        check("window_candidates") {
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
            let found = WindowCandidateFilter.credible(descriptors, displayFrame: displayFrame,
                                                       displayPixels: pixels, ownPID: 42, excludedIDs: [10])
            try must(found.map(\.id) == [26, 3, 5], "credible order/filter \(found.map(\.id))")
            try must(found.first { $0.id == 5 }?.boundaryPixels == CGRect(x: 400, y: 640, width: 400, height: 400),
                     "pixel boundary y-flip")
            try must(WindowCandidateFilter.credible(descriptors, displayFrame: displayFrame,
                                                    displayPixels: pixels, ownPID: 42,
                                                    maxCount: 1).map(\.id) == [26], "candidate count bound")
            try must(WindowCandidateFilter.credible([], displayFrame: displayFrame,
                                                    displayPixels: pixels, ownPID: 42).isEmpty,
                     "no credible candidate falls back to manual")
            // Synthetic window only: validates metadata mapping without enumerating any personal desktop window.
            guard let screen = screen else { throw DeviceUX05Failure(message: "screen unavailable") }
            let ww = min(320, max(80, screen.frame.width * 0.4))
            let hh = min(200, max(80, screen.frame.height * 0.4))
            let window = NSWindow(contentRect: NSRect(x: screen.frame.midX - ww / 2, y: screen.frame.midY - hh / 2,
                                                      width: ww, height: hh),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.orderFront(nil)
            defer { window.orderOut(nil); window.close() }
            let id = window.windowNumber
            let frame = window.frame
            let displayPixels = try PixelSize(Int((screen.frame.width * screen.backingScaleFactor).rounded()),
                                              Int((screen.frame.height * screen.backingScaleFactor).rounded()))
            let own = WindowBoundaryDescriptor(id: id, processID: Int(getpid()), layer: 0,
                                               frame: frame, onScreen: true)
            let single = WindowCandidateFilter.credible([own], displayFrame: screen.frame,
                                                        displayPixels: displayPixels, ownPID: Int(getpid()),
                                                        includeOwnID: id)
            try must(single.count == 1 && single[0].id == id, "synthetic window candidate accepted")
            let sx = CGFloat(displayPixels.width) / screen.frame.width
            let sy = CGFloat(displayPixels.height) / screen.frame.height
            let expected = CGRect(x: ((frame.minX - screen.frame.minX) * sx).rounded(),
                                  y: ((screen.frame.maxY - frame.maxY) * sy).rounded(),
                                  width: (frame.width * sx).rounded(),
                                  height: (frame.height * sy).rounded())
            try must(single[0].boundaryPixels == expected, "synthetic candidate pixel boundary")
        }

        // 7. Overlay: magnifier toggle, tool defaults vs session memory, set-default callback, W candidate cycle & manual fallback.
        check("overlay_ux05") {
            try autoreleasepool {
                let v = SelectionView(frame: CGRect(x: 0, y: 0, width: 1280, height: 720))
                defer { v.reset() }
                let frozen = try deviceUX05Frame(width: 2560, height: 1440)
                v.install(frozen, scale: 2, showsMagnifier: false)
                v.mouseMoved(with: deviceUX05Mouse(.mouseMoved, at: CGPoint(x: 24, y: 24)))
                try must(v.loupeFrame == nil, "magnifier off hides loupe")
            }
            try autoreleasepool {
                let v = SelectionView(frame: CGRect(x: 0, y: 0, width: 1280, height: 720))
                defer { v.reset() }
                let frozen = try deviceUX05Frame(width: 2560, height: 1440)
                var defaults: [Int: ToolStyle] = [
                    Int(InlineTool.arrow.command): ToolStyle(colorIndex: 4, widthIndex: 0),
                    Int(InlineTool.rectangle.command): ToolStyle(colorIndex: 2, widthIndex: 3)
                ]
                var defaultCalls: [(Int, ToolStyle)] = []
                v.install(frozen, scale: 2, showsMagnifier: true,
                          toolDefaults: { defaults[$0] ?? .defaultStyle }, rememberToolStyles: true,
                          onSetDefaultStyle: { cmd, style in
                              defaultCalls.append((cmd, style)); defaults[cmd] = style
                          })
                v.mouseMoved(with: deviceUX05Mouse(.mouseMoved, at: CGPoint(x: 24, y: 24)))
                try must(v.loupeFrame != nil, "magnifier on shows loupe")
                deviceUX05Drag(v, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
                v.keyDown(with: deviceUX05Key(UInt16(kVK_ANSI_3)))
                try must(v.activeToolForTest == .arrow, "arrow selected")
                let colorBar = v.toolbarColorBar!
                let widthBar = v.toolbarWidthBar!
                try must(colorBar.selectedIndex == 4 && widthBar.selectedIndex == 0, "arrow starts at injected default")
                colorBar.swatchButtons[1].performClick(nil)
                widthBar.widthButtons[2].performClick(nil)
                v.keyDown(with: deviceUX05Key(UInt16(kVK_ANSI_1)))
                try must(v.toolbarColorBar!.selectedIndex == 2 && v.toolbarWidthBar!.selectedIndex == 3,
                         "rectangle uses its own default")
                v.keyDown(with: deviceUX05Key(UInt16(kVK_ANSI_3)))
                try must(v.toolbarColorBar!.selectedIndex == 1 && v.toolbarWidthBar!.selectedIndex == 2,
                         "arrow session memory restored")
                let defaultItem = v.overflowMenu().items.first { $0.title == L10n.editorSetDefaultStyle }!
                _ = defaultItem.target?.perform(defaultItem.action, with: defaultItem)
                try must(defaultCalls.count == 1 && defaultCalls[0].0 == Int(InlineTool.arrow.command)
                         && defaultCalls[0].1 == ToolStyle(colorIndex: 1, widthIndex: 2),
                         "set default callback from overlay")
            }
            try autoreleasepool {
                let v = SelectionView(frame: CGRect(x: 0, y: 0, width: 1280, height: 720))
                defer { v.reset() }
                let frozen = try deviceUX05Frame(width: 2560, height: 1440)
                let arrowDefault = ToolStyle(colorIndex: 4, widthIndex: 0)
                v.install(frozen, scale: 2, toolDefaults: { cmd in
                    cmd == Int(InlineTool.arrow.command) ? arrowDefault : .defaultStyle
                }, rememberToolStyles: false)
                deviceUX05Drag(v, from: CGPoint(x: 420, y: 260), to: CGPoint(x: 637, y: 408))
                v.keyDown(with: deviceUX05Key(UInt16(kVK_ANSI_3)))
                v.toolbarColorBar!.swatchButtons[1].performClick(nil)
                v.keyDown(with: deviceUX05Key(UInt16(kVK_ANSI_1)))
                v.keyDown(with: deviceUX05Key(UInt16(kVK_ANSI_3)))
                try must(v.toolbarColorBar!.selectedIndex == 4 && v.toolbarWidthBar!.selectedIndex == 0,
                         "tool memory disabled restores default")
            }
            try autoreleasepool {
                let v = SelectionView(frame: CGRect(x: 0, y: 0, width: 1280, height: 720))
                defer { v.reset() }
                let frozen = try deviceUX05Frame(width: 2560, height: 1440)
                let candidates = [
                    WindowCandidate(id: 101, boundaryPixels: CGRect(x: 100, y: 120, width: 600, height: 400)),
                    WindowCandidate(id: 202, boundaryPixels: CGRect(x: 800, y: 200, width: 500, height: 300))
                ]
                v.install(frozen, scale: 2, windowCandidates: candidates)
                try must(v.windowCandidateIndexForTest == 0 && v.selectedPixels == candidates[0].boundaryPixels,
                         "first credible candidate preselected")
                v.keyDown(with: deviceUX05Key(13, "w"))
                try must(v.windowCandidateIndexForTest == 1 && v.selectedPixels == candidates[1].boundaryPixels,
                         "W advances candidate")
                v.keyDown(with: deviceUX05Key(13, "w"))
                try must(v.windowCandidateIndexForTest == 0 && v.selectedPixels == candidates[0].boundaryPixels,
                         "W cycles candidate")
                deviceUX05Drag(v, from: CGPoint(x: 30, y: 30), to: CGPoint(x: 300, y: 200))
                let manual = v.selectedPixels
                try must(v.windowCandidateIndexForTest == nil && manual != nil
                         && manual != candidates[0].boundaryPixels && manual != candidates[1].boundaryPixels,
                         "manual drag falls back to manual frame")
                v.keyDown(with: deviceUX05Key(13, "w"))
                try must(v.windowCandidateIndexForTest == 0 && v.selectedPixels == candidates[0].boundaryPixels,
                         "W resumes candidates after manual fallback")
                v.keyDown(with: deviceUX05Key(123))
                try must(v.windowCandidateIndexForTest == nil && v.selectedPixels != candidates[0].boundaryPixels,
                         "arrow nudge abandons candidate state")
                let manualBefore = v.selectedPixels
                v.setWindowCandidates([])
                v.keyDown(with: deviceUX05Key(13, "w"))
                try must(v.windowCandidatesForTest.isEmpty && v.windowCandidateIndexForTest == nil
                         && v.selectedPixels == manualBefore, "empty candidates keep manual frame")
            }
        }

        // 8. Explicit clipboard pins: text editing/keys, bounded candidate history, image pins, double-click actions, budgets.
        check("pins_ux05") {
            guard let screen = screen else { throw DeviceUX05Failure(message: "screen unavailable") }
            var errors: [Error] = []
            var reeditCalls: [UInt64] = []
            let pm = PinManager(worker: worker, nextTicket: nextTicket,
                                onStatus: { _ in },
                                onError: { errors.append($0) },
                                onReedit: { id, _ in reeditCalls.append(id) },
                                onCountChanged: {})
            defer {
                var done = false
                pm.closeAll { _ in done = true }
                _ = spin({ done }, timeout: 10)
                pm.detachAllUI()
            }
            func closeWait(_ id: UInt64) throws {
                var done = false
                pm.closePin(id) { _ in done = true }
                try must(spin({ done }), "pin close timed out")
            }
            let board = NSPasteboard(name: NSPasteboard.Name("sightparcel.device.ux05.\(UUID().uuidString)"))
            board.clearContents()
            func pinText(_ text: String) -> Result<PinSnapshot, Error>? {
                board.clearContents()
                guard board.setString(text, forType: .string) else { return nil }
                var result: Result<PinSnapshot, Error>?
                pm.pinFromClipboard(on: screen, board: board) { result = $0 }
                return result
            }
            // Empty clipboard.
            errors.removeAll()
            if case .success? = pinText("") { throw DeviceUX05Failure(message: "empty text accepted") }
            try must(errors.count == 1 && pm.openCount == 0 && pm.historyCount == 0 && capture_budget_used() == 0,
                     "empty clipboard clean rejection")
            errors.removeAll()
            // Small text budget still counted with dedicated payload holder.
            guard case .success(let first)? = pinText("hi") else {
                throw DeviceUX05Failure(message: "small text pin failed")
            }
            try must(first.textState?.text == "hi" && pm.openCount == 1 && pm.historyCount == 1
                     && capture_budget_used() == 2, "small text pin budget")
            guard case .success(let second)? = pinText("hi") else {
                throw DeviceUX05Failure(message: "duplicate text pin failed")
            }
            try must(second.pinId != first.pinId && pm.openCount == 2 && pm.historyCount == 1
                     && capture_budget_used() == 4, "duplicate text dedup")
            try closeWait(second.pinId)
            try must(capture_budget_used() == 2, "closing duplicate releases its payload")
            let panel = pm.textPanel(first.pinId)!
            pm.doubleClickAction = .reEdit
            pm.handleDoubleClick(first.pinId)
            try must(panel.isEditingForTest && panel.fieldTextForTest == "hi", "double-click re-edit opens original")
            panel.cancelEditing()
            try must(!panel.isEditingForTest && panel.state.text == "hi", "cancel edit preserves original")
            let space = deviceUX05Key(49, " ", window: panel.windowNumber)
            try must(panel.performKeyEquivalent(with: space) && panel.isEditingForTest, "Space re-edits text pin")
            panel.cancelEditing()
            let eKey = deviceUX05Key(14, "e", window: panel.windowNumber)
            try must(panel.performKeyEquivalent(with: eKey) && panel.isEditingForTest, "E re-edits text pin")
            panel.cancelEditing()
            panel.beginEditing()
            panel.setEditingTextForTest("hello")
            panel.commitEditing()
            try must(panel.state.text == "hello" && panel.fieldTextForTest == "hello"
                     && panel.payloadForTest == Data("hello".utf8)
                     && capture_budget_used() == 7, "text edit updates payload and budget")
            panel.beginEditing(); panel.setEditingTextForTest("discard"); panel.cancelEditing()
            try must(panel.state.text == "hello" && capture_budget_used() == 7, "cancel edit keeps budget/text")
            errors.removeAll()
            panel.beginEditing(); panel.setEditingTextForTest(""); panel.commitEditing()
            try must(panel.state.text == "hello" && panel.fieldTextForTest == "hello" && errors.count == 1,
                     "empty edit rejected without mutation")
            panel.beginEditing()
            panel.setEditingTextForTest(String(repeating: "x", count: PinManager.maxTextCharacters + 1))
            panel.commitEditing()
            try must(panel.state.text == "hello" && panel.fieldTextForTest == "hello" && errors.count == 2
                     && capture_budget_used() == 7, "too long edit rejected without mutation")
            errors.removeAll()
            var applied = false
            pm.applyView(first.pinId, command: Int(SP_PIN_SET_ZOOM), u0: 15000) { _ in applied = true }
            try must(applied && panel.state.zoomBp == 15000, "text pin zoom")
            pm.doubleClickAction = .resetZoom
            pm.handleDoubleClick(first.pinId)
            try must(panel.state.zoomBp == 10000, "double-click reset zoom")
            pm.applyView(first.pinId, command: Int(SP_PIN_VISIBLE), u0: 0)
            try must(!panel.state.visible && pm.hiddenCount == 1 && !panel.isVisible, "text pin hide")
            pm.toggleAllVisibility()
            try must(panel.state.visible && pm.hiddenCount == 0 && panel.isVisible, "toggle all shows hidden text pin")
            pm.hideAll(); try must(pm.hiddenCount == 1, "hide all")
            pm.showAll(); try must(pm.hiddenCount == 0 && panel.state.visible, "show all")
            let copyBoard = NSPasteboard(name: NSPasteboard.Name("sightparcel.device.ux05copy.\(UUID().uuidString)"))
            copyBoard.clearContents()
            pm.copyTextPin(first.pinId, board: copyBoard)
            try must(copyBoard.string(forType: .string) == "hello", "copy text pin")
            pm.doubleClickAction = .close
            pm.handleDoubleClick(first.pinId)
            try must(pm.openCount == 0 && pm.textPanel(first.pinId) == nil && pm.historyCount == 1
                     && capture_budget_used() == 2, "double-click close keeps history budget")
            pm.clearHistory()
            try must(pm.historyCount == 0 && capture_budget_used() == 0, "clear history releases budget")
            // Rejections.
            let rejections: [(String, String)] = [
                ("", L10n.pinClipboardEmpty),
                (" \n\t ", L10n.pinClipboardEmpty),
                (String(repeating: "a", count: PinManager.maxTextCharacters + 1), L10n.pinTextTooLong),
                ("a" + String(repeating: "\u{0301}", count: 4100), L10n.pinTextTooLong),
                ("bad\u{0000}text", L10n.pinTextInvalid)
            ]
            for (raw, expectedMessage) in rejections {
                let before = errors.count
                if case .success? = pinText(raw) { throw DeviceUX05Failure(message: "invalid text accepted") }
                try must(errors.count == before + 1 && errors.last?.localizedDescription == expectedMessage
                         && pm.openCount == 0 && pm.historyCount == 0 && capture_budget_used() == 0,
                         "text rejection boundary")
            }
            errors.removeAll()
            // Candidate count bound (8) and raw budget.
            for i in 0..<10 {
                guard case .success(let snap)? = pinText("candidate-\(i)") else {
                    throw DeviceUX05Failure(message: "candidate pin failed")
                }
                try closeWait(snap.pinId)
            }
            try must(pm.historyCount == 8 && pm.historyInfos().first?.summary.contains("candidate-9") == true
                     && pm.historyInfos().map(\.summary).contains { $0.contains("candidate-2") }
                     && !pm.historyInfos().map(\.summary).contains { $0.contains("candidate-1") }
                     && pm.historyBytes == 88 && capture_budget_used() == 88,
                     "history count bound/dedup/budget")
            board.clearContents()
            var switched: Result<PinSnapshot, Error>?
            pm.switchToHistory(at: 0, on: screen) { switched = $0 }
            guard case .success(let switchedSnap)? = switched, let switchedText = switchedSnap.textState else {
                throw DeviceUX05Failure(message: "switch text history failed")
            }
            try must(switchedText.text == "candidate-9" && pm.openCount == 1 && pm.historyCount == 8,
                     "history switch without clipboard")
            try closeWait(switchedSnap.pinId)
            pm.clearHistory()
            try must(pm.historyCount == 0 && capture_budget_used() == 0, "history switch close releases budget")
            errors.removeAll()
            // Image clipboard pin, resolver PNG save, double-click actions, and 8 MiB byte bound.
            let png = deviceUX05PNG(width: 32, height: 24, seed: 7)
            board.clearContents()
            try must(board.setData(png, forType: .png), "private pasteboard png")
            var imageResult: Result<PinSnapshot, Error>?
            pm.pinFromClipboard(on: screen, board: board) { imageResult = $0 }
            try must(spin({ imageResult != nil }), "image clipboard pin timeout")
            guard case .success(let imageSnap)? = imageResult else {
                throw DeviceUX05Failure(message: "image clipboard pin failed")
            }
            try must(pm.openCount == 1 && pm.historyCount == 1 && pm.historyInfos()[0].kind == .image
                     && pm.historyBytes == 32 * 24 * 4, "image pin history metadata")
            let autoURL = workRoot.appendingPathComponent("device-pin.png")
            pm.resolvePNGURL = { autoURL }
            var saved = false
            pm.savePinPng(imageSnap.pinId, to: nil) { result in
                if case .success = result { saved = true }
            }
            try must(spin({ saved && FileManager.default.fileExists(atPath: autoURL.path) }), "pin preferred PNG save")
            let decoded = CGImageSourceCreateWithURL(autoURL as CFURL, nil).flatMap {
                CGImageSourceCreateImageAtIndex($0, 0, nil)
            }
            try must(decoded?.width == 32 && decoded?.height == 24, "saved pin PNG pixels/size")
            pm.resolvePNGURL = nil
            var zoomDone = false
            pm.applyView(imageSnap.pinId, command: Int(SP_PIN_SET_ZOOM), u0: 15000) { _ in zoomDone = true }
            try must(spin({ zoomDone }), "image zoom apply")
            pm.doubleClickAction = .resetZoom
            pm.handleDoubleClick(imageSnap.pinId)
            try must(spin({ pm.panel(imageSnap.pinId)?.snapshot.zoomBp == 10000 }), "image double-click reset zoom")
            pm.doubleClickAction = .reEdit
            pm.handleDoubleClick(imageSnap.pinId)
            try must(reeditCalls == [imageSnap.pinId], "image double-click re-edit callback")
            try closeWait(imageSnap.pinId)
            try must(pm.openCount == 0 && pm.historyCount == 1 && capture_budget_used() == 32 * 24 * 4,
                     "image close keeps candidate budget")
            pm.clearHistory()
            try must(capture_budget_used() == 0, "image history clear releases budget")
            let bigA = deviceUX05PNG(width: 1024, height: 1024, seed: 1)
            let bigB = deviceUX05PNG(width: 1024, height: 1024, seed: 9)
            for data in [bigA, bigB] {
                board.clearContents()
                try must(board.setData(data, forType: .png), "big png board")
                var r: Result<PinSnapshot, Error>?
                pm.pinFromClipboard(on: screen, board: board) { r = $0 }
                try must(spin({ r != nil }, timeout: 20), "big image pin timeout")
                guard case .success(let snap)? = r else { throw DeviceUX05Failure(message: "big image pin failed") }
                try closeWait(snap.pinId)
                try must(pm.historyBytes <= pm.historyByteLimit, "history stays under byte limit")
            }
            try must(pm.historyCount == 2 && pm.historyBytes == 8 * 1024 * 1024
                     && capture_budget_used() == UInt64(8 * 1024 * 1024), "two 4 MiB candidates budget")
            guard case .success(let tiny)? = pinText("tiny") else {
                throw DeviceUX05Failure(message: "tiny text after images failed")
            }
            try closeWait(tiny.pinId)
            try must(pm.historyCount == 2 && pm.historyBytes == 4 * 1024 * 1024 + 4
                     && capture_budget_used() == UInt64(pm.historyBytes), "byte-limit eviction releases oldest")
            pm.clearHistory()
            pm.wheelZoomEnabled = { false }
            try must(!pm.wheelZoomAllowed, "wheel zoom preference off")
            pm.wheelZoomEnabled = { true }
            pm.autoFitClipboard = { false }
            try must(pm.wheelZoomAllowed && !pm.autoFitClipboard(), "auto-fit preference callback")
            pm.autoFitClipboard = { true }
            try must(errors.isEmpty, "unexpected pin errors \(errors.map(\.localizedDescription))")
            try must(pm.openCount == 0 && pm.historyCount == 0 && capture_budget_used() == 0,
                     "pins final cleanup and zero budget")
        }

        // 9. Full editor: defaults for new objects, current-object style edit/undo, set default, preferred PNG path.
        check("editor_ux05") {
            let folder = workRoot.appendingPathComponent("editor-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let docURL = folder.appendingPathComponent("ux05.capart")
            var docReady = false
            var docError: String?
            worker.enqueue({ bridge -> Void in
                guard let (g, e) = nextTicket() else { throw CaptureFailure(4) }
                let t = try bridge.begin(g, epoch: e)
                defer { _ = try? bridge.end(t) }
                let side = 128
                var rgba = Data(count: side * side * 4)
                rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                    for y in 0..<side {
                        for x in 0..<side {
                            let i = (y * side + x) * 4
                            raw[i] = UInt8((x * 2) & 0xff)
                            raw[i + 1] = UInt8((y * 2) & 0xff)
                            raw[i + 2] = 90
                            raw[i + 3] = 255
                        }
                    }
                }
                try bridge.ingest(t, rgba: rgba, width: side, height: side)
                try bridge.startEditing(t, assumed: true)
                _ = try bridge.previewSnapshot(t)
                try bridge.writeDocument(t, to: docURL, version: 0, share: false)
            }, { result in
                if case .failure(let error) = result { docError = error.localizedDescription }
                docReady = true
            })
            try must(spin({ docReady }), "editor document fixture timeout")
            try must(docError == nil, "editor document fixture: \(docError ?? "-")")
            var docClosed = false
            worker.enqueue({ bridge in try bridge.closeDocument() }) { _ in docClosed = true }
            try must(spin({ docClosed }) && capture_budget_used() == 0, "editor document fixture close")
            let arrowStyle = ToolStyle(colorIndex: 2, widthIndex: 3)
            let rectStyle = ToolStyle(colorIndex: 4, widthIndex: 0)
            var defaults: [Int: ToolStyle] = [
                Int(InlineTool.arrow.command): arrowStyle,
                Int(InlineTool.rectangle.command): rectStyle
            ]
            var defaultCalls: [(Int, ToolStyle)] = []
            var preferredPNG: URL?
            var finished = false
            let win = EditorWindow(worker: worker, next: nextTicket, finished: { _ in finished = true },
                                   toolDefaults: { defaults[$0] ?? .defaultStyle }, rememberToolStyles: true,
                                   onSetDefaultStyle: { cmd, style in
                                       defaultCalls.append((cmd, style)); defaults[cmd] = style
                                   }, resolvePNGDestination: { preferredPNG })
            defer { win.orderOut(nil) }
            win.layoutIfNeeded()
            try must(win.currentStyleForTest == arrowStyle, "editor initial arrow default style")
            win.open(docURL)
            try must(spin({ win.snapshot != nil && win.canvas.enabled && win.canvas.imageBox.width > 0 }),
                     "editor open timeout")
            win.layoutIfNeeded()
            let canvas = win.canvas
            let box = canvas.imageBox
            func ep(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: box.minX + x / 128.0 * box.width, y: box.maxY - y / 128.0 * box.height)
            }
            func cevent(_ type: NSEvent.EventType, _ pt: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: canvas.convert(pt, to: nil), modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                   context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            func cdrag(_ a: CGPoint, _ b: CGPoint) {
                canvas.mouseDown(with: cevent(.leftMouseDown, a))
                canvas.mouseDragged(with: cevent(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)))
                canvas.mouseDragged(with: cevent(.leftMouseDragged, b))
                canvas.mouseUp(with: cevent(.leftMouseUp, b))
            }
            win.selectTool(0)
            try must(win.currentStyleForTest == rectStyle, "editor new object rectangle default")
            cdrag(ep(20, 90), ep(70, 40))
            try must(spin({ canvas.annotationsForTest.contains { $0.kind == .rectangle } }), "editor rectangle draw")
            guard let original = canvas.annotationsForTest.first(where: { $0.kind == .rectangle }) else {
                throw DeviceUX05Failure(message: "editor rectangle missing")
            }
            try must(original.rgba == 0xffffffff && original.width16 == StrokeWidthBar.defaultOptions[0].width16,
                     "editor rectangle default pixels/style")
            let depthAfterDraw = win.undoDepthForTest
            win.layers.selectItem(at: original.index + 1)
            win.pickLayer()
            try must(win.currentStyleForTest == rectStyle, "editor selection syncs style")
            win.applyUserStyleForTest(color: 1, width: 2)
            try must(spin({ canvas.annotationsForTest.first { $0.index == original.index }?.rgba == 0x007affff }),
                     "editor current object color edit")
            try must(win.undoDepthForTest == depthAfterDraw + 1, "editor style edit single undo")
            _ = win.performKeyEquivalent(with: deviceUX05Key(UInt16(kVK_ANSI_Z), "z", [.command], window: win.windowNumber))
            try must(spin({ canvas.annotationsForTest.first { $0.index == original.index }?.rgba == 0xffffffff }),
                     "editor style undo")
            _ = win.performKeyEquivalent(with: deviceUX05Key(UInt16(kVK_ANSI_Z), "z", [.command, .shift], window: win.windowNumber))
            try must(spin({ canvas.annotationsForTest.first { $0.index == original.index }?.rgba == 0x007affff }),
                     "editor style redo")
            let depthBeforeDefault = win.undoDepthForTest
            try must(!win.defaultStyleButtonForTest.isHidden, "editor set default button visible")
            win.setAsDefaultStyleForTest()
            try must(defaultCalls.count == 1 && defaultCalls[0].0 == Int(InlineTool.rectangle.command)
                     && defaultCalls[0].1 == ToolStyle(colorIndex: 1, widthIndex: 2)
                     && win.undoDepthForTest == depthBeforeDefault,
                     "editor set as default does not edit document")
            let pngOut = folder.appendingPathComponent("SightParcel-001.png")
            preferredPNG = pngOut
            try must(win.performKeyEquivalent(with: deviceUX05Key(UInt16(kVK_ANSI_S), "s", [.command, .shift], window: win.windowNumber)),
                     "editor PNG export shortcut handled")
            try must(spin({ FileManager.default.fileExists(atPath: pngOut.path) && !win.working }),
                     "editor preferred PNG destination")
            let decoded = CGImageSourceCreateWithURL(pngOut as CFURL, nil).flatMap {
                CGImageSourceCreateImageAtIndex($0, 0, nil)
            }
            try must(decoded?.width == 128 && decoded?.height == 128 && win.isDocumentEdited,
                     "editor PNG output pixels and unsaved state")
            let editableOut = folder.appendingPathComponent("saved.capart")
            win.export(.editable, to: editableOut)
            try must(spin({ FileManager.default.fileExists(atPath: editableOut.appendingPathComponent("COMMITTED").path)
                            && !win.isDocumentEdited }), "editor editable save")
            win.shutDown()
            try must(spin({ finished && capture_budget_used() == 0 }), "editor close/budget")
            win.orderOut(nil)
            var secondFinished = false
            let win2 = EditorWindow(worker: worker, next: nextTicket, finished: { _ in secondFinished = true },
                                    toolDefaults: { defaults[$0] ?? .defaultStyle }, rememberToolStyles: true,
                                    onSetDefaultStyle: { _, _ in }, resolvePNGDestination: { nil })
            try must(win2.currentStyleForTest == arrowStyle, "fresh editor arrow default")
            win2.selectTool(0)
            try must(win2.currentStyleForTest == ToolStyle(colorIndex: 1, widthIndex: 2),
                     "fresh editor uses updated default for new object")
            win2.shutDown()
            try must(spin({ secondFinished }), "fresh editor close")
            win2.orderOut(nil)
        }

        let finalBudget = capture_budget_used()
        let budgetZero = finalBudget == 0
        checks.append(("budget_zero", budgetZero))
        record("ux05_check budget_zero \(budgetZero) used \(finalBudget)")
        var aggregationOk = true
        for idx in checks.indices {
            var flipped = checks
            flipped[idx].1 = false
            if flipped.allSatisfy({ $0.1 }) { aggregationOk = false }
        }
        record("ux05_verdict_single_failure \(aggregationOk)")
        let allOk = !checks.isEmpty && checks.allSatisfy { $0.1 } && aggregationOk
        sample()
        record("ux05_fixture_ok \(allOk) checks \(checks.count) detail \(failures.joined(separator: ","))")
        record("ux05_fixture \(allOk)")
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
        precondition(capture_api_version() == 65542)
        precondition(MemoryLayout<CaptureInput>.size == 48 && MemoryLayout<CaptureInput>.alignment == 8)
        precondition(MemoryLayout<CaptureInput>.offset(of: \.generation) == 24)
        precondition(MemoryLayout<CaptureInput>.offset(of: \.len) == 40)
        precondition(MemoryLayout<CaptureEditV2>.size == 104 && MemoryLayout<CaptureEditV2>.offset(of: \.generation) == 48 && MemoryLayout<CaptureEditV2>.offset(of: \.mask_len) == 80)
        precondition(MemoryLayout<CaptureGeometryInfoV2>.size == 48 && MemoryLayout<CaptureGeometryInfoV2>.offset(of: \.width) == 32)
        precondition(MemoryLayout<CaptureAnnotationV2>.size == 112 && MemoryLayout<CaptureAnnotationV2>.offset(of: \.point_offset) == 64)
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
