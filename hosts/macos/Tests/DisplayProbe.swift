#if DEVICE_TRIALS
import AppKit

private final class FixtureProviderCounter {
    var releases = 0
}

// Drives permission-free AppKit display-fixture verification with an external
// BridgeHarness --receive-grid process (real NSTextView & NSImageView paste).
final class DisplayProbe {
    private let directory: URL
    private let worker: CaptureWorker
    private let nextTicket: () -> (UInt64, UInt64)?
    private let bumpEpoch: () -> Void
    private let sampleMemory: () -> Void
    private let sendReceiver: (String) -> Void
    private let finish: (Bool) -> Void
    private var stage = 0
    private var activeTicket: Ticket?
    private var expectedHex = ""
    private var expectedP3Rgb = ""
    private let providerCounter = FixtureProviderCounter()

    init(directory: URL, worker: CaptureWorker,
         nextTicket: @escaping () -> (UInt64, UInt64)?,
         bumpEpoch: @escaping () -> Void,
         sampleMemory: @escaping () -> Void,
         sendReceiver: @escaping (String) -> Void,
         finish: @escaping (Bool) -> Void) {
        self.directory = directory
        self.worker = worker
        self.nextTicket = nextTicket
        self.bumpEpoch = bumpEpoch
        self.sampleMemory = sampleMemory
        self.sendReceiver = sendReceiver
        self.finish = finish
    }

    private func makeFrozen(width: Int, height: Int, space: CFString, rgba: [UInt8]) throws -> Frozen {
        let size = try PixelSize(width, height)
        let ptr = UnsafeMutableRawPointer.allocate(byteCount: rgba.count, alignment: 16)
        rgba.withUnsafeBytes { ptr.copyMemory(from: $0.baseAddress!, byteCount: rgba.count) }
        let counter = providerCounter
        let provider = CGDataProvider(
            dataInfo: Unmanaged.passRetained(counter).toOpaque(),
            data: ptr, size: rgba.count
        ) { ctx, pointer, _ in
            Unmanaged<FixtureProviderCounter>.fromOpaque(ctx!).takeRetainedValue().releases += 1
            pointer.deallocate()
        }!
        let img = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: size.stride, space: CGColorSpace(name: space)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        return try Frozen(img, size: size, lease: Lease(rgba.count), startUs: 100, endUs: 120, updateKind: .staticContent)
    }

    func onReceiverReady() {
        sampleMemory()
        runStage0Hex()
    }

    // Stage 0: tagged sRGB synthetic strip -> 1x1 selection -> canonical HEX -> external NSTextView paste.
    private func runStage0Hex() {
        stage = 0
        guard let (gen, ep) = nextTicket() else { finish(false); return }
        do {
            var handoff: Frozen? = try makeFrozen(
                width: 4, height: 2, space: CGColorSpace.sRGB,
                rgba: [18, 171, 239, 255] + Array(repeating: 255, count: 4 * 2 * 4 - 4)
            )
            worker.enqueue({ bridge -> (Ticket, String) in
                let t = try bridge.begin(gen, epoch: ep)
                do {
                    let color = handoff!.color
                    let bytes = try autoreleasepool {
                        guard let src = handoff else { throw ScreenError.frame }
                        defer { handoff = nil }
                        return try src.compact(CGRect(x: 0, y: 0, width: 1, height: 1), ticket: t)
                    }
                    try bridge.stageDisplayFrame(t, index: 0, rgba: bytes, width: 1, height: 1,
                                                 color: color, startUs: 100, endUs: 120, update: .staticContent)
                    let rect = try LogicalRect(x: 0, y: 0, width: 1, height: 1)
                    let d = CaptureDisplay(logical_x: 0, logical_y: 0, logical_w: 1, logical_h: 1,
                                           scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0)
                    _ = try bridge.composeDisplays(t, displays: [d], selection: rect)
                    let text = try bridge.sampleColor(t, x: 0, y: 0, format: .hex, armClipboard: true)
                    return (t, text)
                } catch {
                    _ = try? bridge.end(t)
                    throw error
                }
            }) { [weak self] res in
                guard let self else { return }
                do {
                    let (ticket, hex) = try res.get()
                    guard hex == "#12ABEF", self.providerCounter.releases == 1 else {
                        self.retire(ticket); self.finish(false); return
                    }
                    self.activeTicket = ticket
                    self.expectedHex = hex
                    try Clipboard.publishText(hex, ticket: ticket)
                    let count = NSPasteboard.general.changeCount
                    print("fixture_hex \(hex) releases \(self.providerCounter.releases) budget \(capture_budget_used())")
                    fflush(stdout)
                    self.sendReceiver("text \(count) \(hex)\n")
                } catch { self.finish(false) }
            }
        } catch { finish(false) }
    }

    // Stage 1: Display P3 (189, 92, 77) -> CGContext sRGB conversion -> canonical rgb(...) -> external NSTextView paste.
    private func runStage1P3Rgb() {
        stage = 1
        guard let (gen, ep) = nextTicket() else { finish(false); return }
        do {
            var handoff: Frozen? = try makeFrozen(
                width: 2, height: 2, space: CGColorSpace.displayP3,
                rgba: [189, 92, 77, 255] + Array(repeating: 255, count: 2 * 2 * 4 - 4)
            )
            worker.enqueue({ bridge -> (Ticket, String) in
                let t = try bridge.begin(gen, epoch: ep)
                do {
                    let color = handoff!.color
                    let bytes = try autoreleasepool {
                        guard let src = handoff else { throw ScreenError.frame }
                        defer { handoff = nil }
                        return try src.compact(CGRect(x: 0, y: 0, width: 1, height: 1), ticket: t)
                    }
                    try bridge.stageDisplayFrame(t, index: 0, rgba: bytes, width: 1, height: 1,
                                                 color: color, startUs: 200, endUs: 220, update: .staticContent)
                    let rect = try LogicalRect(x: 0, y: 0, width: 1, height: 1)
                    let d = CaptureDisplay(logical_x: 0, logical_y: 0, logical_w: 1, logical_h: 1,
                                           scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0)
                    _ = try bridge.composeDisplays(t, displays: [d], selection: rect)
                    let text = try bridge.sampleColor(t, x: 0, y: 0, format: .rgb, armClipboard: true)
                    return (t, text)
                } catch {
                    _ = try? bridge.end(t)
                    throw error
                }
            }) { [weak self] res in
                guard let self else { return }
                do {
                    let (ticket, rgb) = try res.get()
                    guard rgb.hasPrefix("rgb(20"), self.providerCounter.releases == 2 else {
                        self.retire(ticket); self.finish(false); return
                    }
                    self.activeTicket = ticket
                    self.expectedP3Rgb = rgb
                    try Clipboard.publishText(rgb, ticket: ticket)
                    let count = NSPasteboard.general.changeCount
                    print("fixture_p3_rgb \(rgb) releases \(self.providerCounter.releases) budget \(capture_budget_used())")
                    fflush(stdout)
                    self.sendReceiver("text \(count) \(rgb)\n")
                } catch { self.finish(false) }
            }
        } catch { finish(false) }
    }

    // Stage 2: PNG image copy of T01 1920x64 strip -> external NSImageView paste (verifies .string == nil isolation).
    private func runStage2PngIsolation() {
        stage = 2
        guard let (gen, ep) = nextTicket() else { finish(false); return }
        let url = directory.appendingPathComponent("grid-1080p-0.png")
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let rawImg = CGImageSourceCreateImageAtIndex(src, 0, nil),
              rawImg.width == 1920, rawImg.height == 1080,
              let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 1920 * 4,
                space: srgb, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { finish(false); return }
        ctx.interpolationQuality = .none
        ctx.setBlendMode(.copy)
        ctx.draw(rawImg, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        guard let img = ctx.makeImage() else { finish(false); return }
        do {
            let fullSize = try PixelSize(1920, 1080)
            var handoff: Frozen? = try Frozen(img, size: fullSize, lease: Lease(fullSize.bytes),
                                              startUs: 300, endUs: 320, updateKind: .staticContent)
            worker.enqueue({ bridge -> (Ticket, Data) in
                let t = try bridge.begin(gen, epoch: ep)
                do {
                    let color = handoff!.color
                    let bytes = try autoreleasepool {
                        guard let f = handoff else { throw ScreenError.frame }
                        defer { handoff = nil }
                        return try f.compact(CGRect(x: 0, y: 0, width: Grid.width, height: Grid.height), ticket: t)
                    }
                    try Grid.verify(bytes)
                    try bridge.stageDisplayFrame(t, index: 0, rgba: bytes, width: Grid.width, height: Grid.height,
                                                 color: color, startUs: 300, endUs: 320, update: .staticContent)
                    let rect = try LogicalRect(x: 0, y: 0, width: Grid.width, height: Grid.height)
                    let d = CaptureDisplay(logical_x: 0, logical_y: 0, logical_w: UInt32(Grid.width),
                                           logical_h: UInt32(Grid.height), scale_num: 1, scale_den: 1,
                                           rotation: UInt32(SP_ROTATE_0), reserved: 0)
                    _ = try bridge.composeDisplays(t, displays: [d], selection: rect)
                    try bridge.prepare(t)
                    return (t, try bridge.png(t))
                } catch {
                    _ = try? bridge.end(t)
                    throw error
                }
            }) { [weak self] res in
                guard let self else { return }
                do {
                    let (ticket, png) = try res.get()
                    self.activeTicket = ticket
                    try Clipboard.publish(png, ticket: ticket)
                    let count = NSPasteboard.general.changeCount
                    print("fixture_png_copied bytes \(png.count) budget \(capture_budget_used())")
                    fflush(stdout)
                    self.sendReceiver("copy \(count)\n")
                } catch { self.finish(false) }
            }
        } catch { finish(false) }
    }

    // Stage 3: Assumed sRGB refusal (SP_COLOR, pasteboard untouched) + topology epoch bump check.
    private func runStage3RefusalAndEpoch() {
        stage = 3
        let changeBefore = NSPasteboard.general.changeCount
        bumpEpoch()
        guard let (gen, ep) = nextTicket() else { finish(false); return }
        worker.enqueue({ bridge in
            let t = try bridge.begin(gen, epoch: ep)
            defer { _ = try? bridge.end(t) }
            let px = Data([10, 20, 30, 255])
            try bridge.stageDisplayFrame(t, index: 0, rgba: px, width: 1, height: 1,
                                         color: .assumedSrgb, startUs: 400, endUs: 410, update: .unknown)
            let rect = try LogicalRect(x: 0, y: 0, width: 1, height: 1)
            let d = CaptureDisplay(logical_x: 0, logical_y: 0, logical_w: 1, logical_h: 1,
                                   scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0)
            _ = try bridge.composeDisplays(t, displays: [d], selection: rect)
            do {
                _ = try bridge.sampleColor(t, x: 0, y: 0, format: .hex, armClipboard: true)
                throw ScreenError.color
            } catch {
                guard (error as? CaptureFailure)?.code == Int32(SP_COLOR) else { throw error }
            }
        }) { [weak self] res in
            guard let self else { return }
            do {
                try res.get()
                let unchanged = NSPasteboard.general.changeCount == changeBefore
                print("fixture_assumed_refused \(unchanged) epoch \(ep) budget \(capture_budget_used())")
                fflush(stdout)
                self.sampleMemory()
                self.finish(unchanged)
            } catch { self.finish(false) }
        }
    }

    func onReceiverMessage(_ message: String) {
        if let t = activeTicket {
            activeTicket = nil
            retire(t) { [weak self] in
                self?.continueAfterRetire(message)
            }
        } else {
            continueAfterRetire(message)
        }
    }

    private func continueAfterRetire(_ message: String) {
        switch stage {
        case 0:
            guard message == "text_paste_ok" else { finish(false); return }
            runStage1P3Rgb()
        case 1:
            guard message == "text_paste_ok" else { finish(false); return }
            runStage2PngIsolation()
        case 2:
            guard message.hasPrefix("read "), message.contains(" marker 0"), message.contains(" paste ") else {
                finish(false); return
            }
            runStage3RefusalAndEpoch()
        default:
            finish(false)
        }
    }

    private func retire(_ ticket: Ticket, completion: (() -> Void)? = nil) {
        worker.enqueue({ try $0.end(ticket) }) { _ in completion?() }
    }
}
#endif
