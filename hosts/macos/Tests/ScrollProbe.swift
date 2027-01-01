#if DEVICE_TRIALS
import AppKit
import ImageIO
import QuartzCore

private final class SyntheticDocView: NSView {
    override var isFlipped: Bool { true }
    var periodicMode = false { didSet { raster = nil } }
    private var raster: CGImage?
    private(set) var clicks = 0
    private(set) var wheels = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        clicks += 1
    }
    override func scrollWheel(with event: NSEvent) {
        if event.scrollingDeltaY != 0 { wheels += 1 }
        super.scrollWheel(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Render the original page once at backing resolution. AppKit can
        // rasterize glyph edges differently when redrawing a newly exposed tile.
        let current = NSGraphicsContext.current!.cgContext
        if raster == nil {
            let scale = window?.backingScaleFactor ?? 2
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let page = CGContext(data: nil, width: Int(bounds.width * scale),
                    height: Int(bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            page.translateBy(x: 0, y: bounds.height * scale)
            page.scaleBy(x: scale, y: -scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: page, flipped: true)
            paint(page, bounds)
            NSGraphicsContext.restoreGraphicsState()
            raster = page.makeImage()
        }
        guard let raster else { return }
        current.saveGState()
        current.translateBy(x: 0, y: bounds.height)
        current.scaleBy(x: 1, y: -1)
        current.interpolationQuality = .none
        current.draw(raster, in: bounds)
        current.restoreGState()
    }

    private func paint(_ ctx: CGContext, _ dirtyRect: CGRect) {
        if periodicMode {
            // Pure periodic 32pt (64px at 2x) pattern with zero break rows to trigger SP_STITCH_AMBIGUOUS.
            let period: CGFloat = 32
            let startBand = max(0, Int(floor(dirtyRect.minY / period)))
            let endBand = Int(ceil(dirtyRect.maxY / period))
            for b in startBand...endBand {
                let baseY = CGFloat(b) * period
                for sub in 0..<8 {
                    let y = baseY + CGFloat(sub) * 4
                    let shade = CGFloat(sub * 28 + 20) / 255.0
                    ctx.setFillColor(CGColor(srgbRed: shade, green: 0.35 + shade * 0.4, blue: 0.72, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: y, width: bounds.width, height: 4))
                }
            }
            return
        }

        // Non-repeating synthetic document: distinct colored sections + crisp rulings + numbered bands.
        let bandH: CGFloat = 40
        let startBand = max(0, Int(floor(dirtyRect.minY / bandH)))
        let endBand = Int(ceil(dirtyRect.maxY / bandH))
        for b in startBand...endBand {
            let y = CGFloat(b) * bandH
            let r = CGFloat(((b * 53 + 29) % 190) + 35) / 255.0
            let g = CGFloat(((b * 97 + 61) % 190) + 35) / 255.0
            let bl = CGFloat(((b * 131 + 17) % 190) + 35) / 255.0
            ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: bl, alpha: 1))
            ctx.fill(CGRect(x: 0, y: y, width: bounds.width, height: bandH))

            // High-contrast top rule and asymmetric unique bar per band.
            ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1))
            ctx.fill(CGRect(x: 0, y: y, width: bounds.width, height: 1))
            let barX = CGFloat((b * 23) % max(64, Int(bounds.width) - 96)) + 16
            ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.14, blue: 0.18, alpha: 1))
            ctx.fill(CGRect(x: barX, y: y + 10, width: 72, height: 20))

            let label = String(format: "SYNTHETIC SCROLL BAND %03d  ·  Y=%04d pt", b, b * Int(bandH))
            label.draw(
                at: CGPoint(x: 20, y: y + 12),
                withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .bold),
                    .foregroundColor: NSColor.white,
                ]
            )
        }
    }
}

private final class SyntheticStickyHeader: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.11, green: 0.13, blue: 0.18, alpha: 1).setFill()
        bounds.fill()
        let title = "SightParcel Synthetic Scroll Header (Sticky 28 pt)"
        title.draw(
            at: CGPoint(x: 16, y: 6),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
        )
    }
}

// Drives opt-in `--device-test scroll-fixture` (no TCC needed) and `--device-test scroll`
// (strictly locked to SightParcel's own SyntheticScrollWindow, never capturing the live desktop).
final class ScrollProbe {
    private let directory: URL
    private let worker: CaptureWorker
    private let nextTicket: () -> (UInt64, UInt64)?
    private let sampleMemory: () -> Void
    private let sendReceiver: (String) -> Void
    private let finish: (Bool) -> Void

    private var window: NSWindow?
    private var scrollView: NSScrollView?
    private var docView: SyntheticDocView?
    private var controller: ScrollCaptureController?
    private var targetRectScreen: CGRect = .zero
    private var stage = 0
    private var scrollStep = 0
    private var sampleLatenciesUs = [UInt64]()
    private var liveWidth = 0
    private var liveHeight = 0
    private var liveFrames = 0
    private var idleSamplesAfterStop = 0
    private var trackingIdle = false
    private var pasteboardBeforeStop = 0
    private var transferredBytes: UInt64 = 0
    private var hitTestVerified = false
    private var lastSampleSummaries = [String]()
    private var watchdog: DispatchWorkItem?

    private func recordSampleSummary(_ rgba: Data, size: PixelSize) {
        let w = size.width
        let h = size.height
        let probePoints: [(String, Int, Int)] = [
            ("hdr", w / 2, 10),
            ("top", w / 2, 80),
            ("mid", w / 2, h / 2),
            ("bot", w / 2, h - 40),
        ]
        var parts = [String]()
        rgba.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for (name, x, y) in probePoints {
                let idx = (y * w + x) * 4
                if idx + 3 < raw.count {
                    parts.append("\(name)=(\(raw[idx]),\(raw[idx + 1]),\(raw[idx + 2]))")
                }
            }
        }
        lastSampleSummaries.append(parts.joined(separator: " "))
        if lastSampleSummaries.count > 2 {
            lastSampleSummaries.removeFirst()
        }
    }

    private func armWatchdog(_ label: String, seconds: TimeInterval = 20) {
        watchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            print("scroll_live_timeout \(label)")
            fflush(stdout)
            self.controller?.cancel()
            self.controller = nil
            DeviceProbe.setSourceWindow(nil)
            self.window?.orderOut(nil)
            self.window = nil
            self.finish(false)
        }
        watchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func disarmWatchdog() {
        watchdog?.cancel()
        watchdog = nil
    }

    init(
        directory: URL,
        worker: CaptureWorker,
        nextTicket: @escaping () -> (UInt64, UInt64)?,
        sampleMemory: @escaping () -> Void,
        sendReceiver: @escaping (String) -> Void,
        finish: @escaping (Bool) -> Void
    ) {
        self.directory = directory
        self.worker = worker
        self.nextTicket = nextTicket
        self.sampleMemory = sampleMemory
        self.sendReceiver = sendReceiver
        self.finish = finish
    }

    // Permission-free AppKit + ABI 1.4 fixture run (real panels, worker, .capart save, reopen, segmentation, refusals).
    func startFixture() {
        sampleMemory()
        guard let screen = NSScreen.screens.first else { finish(false); return }
        let selection = CGRect(
            x: floor(screen.frame.midX - 240),
            y: floor(screen.frame.midY - 180),
            width: 480,
            height: 360
        )
        let border = ScrollBorderPanel(selectionScreenRect: selection)
        guard let control = ScrollControlPanel(
            selectionScreenRect: selection,
            screenFrame: screen.frame,
            onAction: { _ in },
            onCancel: {}
        ) else {
            border.detach()
            finish(false)
            return
        }
        border.orderFrontRegardless()
        control.orderFrontRegardless()
        let borderPassThrough = border.ignoresMouseEvents && !border.canBecomeKey
        let controlDisjoint = !control.frame.intersects(selection) && control.isVisible
        border.detach()
        control.detach()
        guard borderPassThrough, controlDisjoint else {
            print("scroll_fixture_panels_failed \(borderPassThrough) \(controlDisjoint)")
            fflush(stdout)
            finish(false)
            return
        }

        let width = 160
        let viewH = 120
        let docH = 300
        var doc = Data(count: width * docH * 4)
        doc.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            for y in 0..<docH {
                let band = y / 20
                for x in 0..<width {
                    let i = (y * width + x) * 4
                    let r = (y * 13 + x * 5) & 0xFF
                    let g = ((y * 7) ^ (x * 11)) & 0xFF
                    let b = (band * 31) & 0xFF
                    raw[i] = UInt8(r)
                    raw[i + 1] = UInt8(g)
                    raw[i + 2] = UInt8(b)
                    raw[i + 3] = 255
                }
            }
        }
        let capartURL = directory.appendingPathComponent("scroll-fixture.capart")
        let pngURL = directory.appendingPathComponent("scroll-fixture.png")
        guard let (g1, e1) = nextTicket(),
              let (g2, e2) = nextTicket(),
              let (g3, e3) = nextTicket() else { finish(false); return }

        worker.enqueue({ bridge -> (Int, Int, Int) in
            do {
                let t1 = try bridge.begin(g1, epoch: e1)
                do {
                    try bridge.scrollStart(t1, width: width, height: viewH, color: .verifiedSrgb, minOverlapRows: 20)
                    let row = width * 4
                    for off in [0, 45, 45, 90, 135, 180] {
                        let frame = Data(doc[(off * row)..<((off + viewH) * row)])
                        _ = try bridge.scrollFeed(t1, rgba: frame, width: width, height: viewH)
                    }
                    let fin = try bridge.scrollFinish(t1)
                    guard fin.completedSegments == 1, fin.activeHeight == docH else {
                        throw ScreenError.frame
                    }
                    try bridge.end(t1)
                } catch {
                    _ = try? bridge.end(t1)
                    _ = try? bridge.scrollClose()
                    throw error
                }
            }

            let seg: ScrollProgress
            do {
                let t2 = try bridge.begin(g2, epoch: e2)
                do {
                    seg = try bridge.scrollPopSegment(t2)
                    try bridge.saveScroll(t2, to: capartURL)
                    try bridge.end(t2)
                    try bridge.scrollClose()
                } catch {
                    _ = try? bridge.end(t2)
                    _ = try? bridge.scrollClose()
                    throw error
                }
            }

            // Reopen scroll-1 .capart in editor and export PNG to confirm interoperability.
            do {
                let t3 = try bridge.begin(g3, epoch: e3)
                do {
                    try bridge.openDocument(t3, capartURL)
                    let edFrame = try bridge.preview(t3)
                    guard edFrame.size.width == width, edFrame.size.height == docH else {
                        throw ScreenError.frame
                    }
                    try bridge.prepare(t3)
                    try bridge.save(t3, to: pngURL)
                    try bridge.end(t3)
                    try bridge.closeDocument()
                } catch {
                    _ = try? bridge.end(t3)
                    _ = try? bridge.closeDocument()
                    throw error
                }
            }
            return (seg.activeWidth, seg.activeHeight, seg.framesMerged)
        }) { [weak self] res in
            guard let self else { return }
            self.sampleMemory()
            switch res {
            case .success(let (w, h, frames)):
                print("scroll_fixture_ok \(w)x\(h) frames \(frames) budget \(capture_budget_used())")
                fflush(stdout)
                self.finish(capture_budget_used() == 0)
            case .failure(let err):
                print("scroll_fixture_error \(err.localizedDescription)")
                fflush(stdout)
                self.finish(false)
            }
        }
    }

    // Live synthetic-window-only scrolling verification (NEVER captures the user's live desktop).
    func startLive() {
        sampleMemory()
        guard let screen = NSScreen.screens.first else { finish(false); return }
        let cover = NSWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        cover.isReleasedWhenClosed = false
        cover.colorSpace = .sRGB
        cover.hasShadow = false
        cover.level = .floating
        cover.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)

        let root = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        let boxW: CGFloat = 640
        let boxH: CGFloat = 480
        let boxX = floor((screen.frame.width - boxW) / 2)
        let boxY = floor((screen.frame.height - boxH) / 2) + 32
        let boxFrame = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)

        let container = NSView(frame: boxFrame)
        let headerH: CGFloat = 28
        let sticky = SyntheticStickyHeader(frame: CGRect(x: 0, y: boxH - headerH, width: boxW, height: headerH))
        let sv = NSScrollView(frame: CGRect(x: 0, y: 0, width: boxW, height: boxH - headerH))
        sv.hasVerticalScroller = true
        sv.scrollerStyle = .overlay
        sv.drawsBackground = true
        sv.backgroundColor = .black

        let doc = SyntheticDocView(frame: CGRect(x: 0, y: 0, width: boxW, height: 1600))
        sv.documentView = doc
        sv.contentView.scroll(to: .zero)
        sv.reflectScrolledClipView(sv.contentView)

        container.addSubview(sv)
        container.addSubview(sticky)
        root.addSubview(container)
        cover.contentView = root
        cover.setFrame(screen.frame, display: true)
        cover.makeKeyAndOrderFront(nil)
        cover.display()

        self.window = cover
        self.scrollView = sv
        self.docView = doc
        self.targetRectScreen = CGRect(
            x: screen.frame.minX + boxX,
            y: screen.frame.minY + boxY,
            width: boxW,
            height: boxH
        )
        DeviceProbe.setSourceWindow(CGWindowID(exactly: cover.windowNumber))
        print("scroll_live_window \(cover.windowNumber) region \(Int(boxW))x\(Int(boxH))pt scale \(screen.backingScaleFactor)")
        fflush(stdout)
    }

    // No event monitor or injection. Count only events received in the document
    // beneath the pass-through border and observe actual clip-view displacement.
    func startManual() {
        startLive()
        guard let window, let root = window.contentView, let doc = docView,
              let sv = scrollView else { return }
        let label = NSTextField(labelWithString: "正在准备合成页面…")
        label.textColor = .white
        label.font = .systemFont(ofSize: 20, weight: .semibold)
        label.alignment = .center
        label.frame = CGRect(x: 0, y: root.bounds.midY + 312, width: root.bounds.width, height: 38)
        root.addSubview(label)
        armWatchdog("manual", seconds: 65)
        pasteboardBeforeStop = NSPasteboard.general.changeCount
        do {
            let (topo, target) = try makeTarget()
            guard let ctrl = ScrollCaptureController(
                target: target, topology: topo, worker: worker,
                isPermissionAllowed: { Permissions.allowed }, nextTicket: nextTicket,
                onStatus: { _ in }, onEdit: { _, _ in }, onPin: { _, _, _, _ in },
                onComplete: { [weak self] err, msg in
                    guard let self else { return }
                    self.disarmWatchdog()
                    let displacement = sv.contentView.bounds.minY
                    let unchanged = NSPasteboard.general.changeCount == self.pasteboardBeforeStop
                    let ok = err == nil && msg == "Cancelled" && doc.clicks > 0 && doc.wheels > 0
                        && displacement > 0 && self.liveFrames >= 2 && unchanged
                    print("manual click \(doc.clicks) wheel \(doc.wheels) y \(displacement) frames \(self.liveFrames) height \(self.liveHeight) unchanged \(unchanged) result \(msg)")
                    fflush(stdout)
                    self.controller = nil
                    DeviceProbe.setSourceWindow(nil)
                    window.orderOut(nil)
                    self.finish(ok)
                }
            ) else { throw ScreenError.frame }
            ctrl.onProgress = { [weak self] progress, _, _ in
                guard let self else { return }
                self.liveFrames = progress.framesMerged
                self.liveHeight = progress.activeHeight
                label.stringValue = self.liveFrames >= 2 && doc.clicks > 0 && doc.wheels > 0
                    ? "已收到点击和滚动，拼接成功。请点下方 Stop 结束测试。"
                    : "请在彩色区域单击一次，再向下慢滚一两格，等待提示变化。"
            }
            controller = ctrl
            ctrl.start()
        } catch {
            disarmWatchdog()
            finish(false)
        }
    }

    func onReceiverReady() {
        // Give WindowServer time to present the synthetic window on the 4K backing surface.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) { [weak self] in
            self?.runTrial1LiveStitch()
        }
    }

    private func makeTarget() throws -> (DisplayTopology, ScreenCapture.RegionTarget) {
        let topo = try DisplayTopology.current()
        let display = try topo.activeSingleDisplay(at: CGPoint(x: targetRectScreen.midX, y: targetRectScreen.midY))
        let sx = CGFloat(display.size.width) / display.frame.width
        let sy = CGFloat(display.size.height) / display.frame.height
        let leftPx = (targetRectScreen.minX - display.frame.minX) * sx
        let topPx = (display.frame.maxY - targetRectScreen.maxY) * sy
        let pixelRect = CGRect(
            x: leftPx,
            y: topPx,
            width: targetRectScreen.width * sx,
            height: targetRectScreen.height * sy
        )
        return (topo, try ScreenCapture.RegionTarget.make(display: display, selectionPixels: pixelRect))
    }

    // Trial 1: live region-only capture + wheel pass-through hit-test + border exclusion + external paste.
    private func runTrial1LiveStitch() {
        armWatchdog("trial1")
        stage = 1
        scrollStep = 0
        sampleLatenciesUs.removeAll()
        docView?.periodicMode = false
        docView?.needsDisplay = true
        scrollView?.contentView.scroll(to: .zero)
        scrollView?.reflectScrolledClipView(scrollView!.contentView)
        window?.displayIfNeeded()
        CATransaction.flush()

        do {
            let (topo, target) = try makeTarget()
            guard let ctrl = ScrollCaptureController(
                target: target,
                topology: topo,
                worker: worker,
                isPermissionAllowed: { Permissions.allowed },
                nextTicket: nextTicket,
                onStatus: { _ in },
                onEdit: { _, _ in },
                onPin: { _, _, _, _ in },
                onComplete: { [weak self] err, msg in
                    self?.handleTrial1Complete(error: err, message: msg)
                }
            ) else {
                disarmWatchdog()
                finish(false)
                return
            }
            ctrl.onSampleAttempt = { [weak self] in
                if self?.trackingIdle == true { self?.idleSamplesAfterStop += 1 }
            }
            ctrl.onRawSample = { [weak self] rgba, size in
                self?.recordSampleSummary(rgba, size: size)
            }
            ctrl.onProgress = { [weak self, weak ctrl] progress, tStart, tDone in
                guard let self, let ctrl, self.stage == 1 else { return }
                self.sampleLatenciesUs.append(tDone >= tStart ? (tDone - tStart) : 0)
                self.liveWidth = progress.activeWidth
                self.liveHeight = progress.activeHeight
                self.liveFrames = progress.framesMerged

                if self.scrollStep == 0, let border = ctrl.borderPanel, let control = ctrl.controlPanel,
                   let win = self.window {
                    // Verify real WindowServer hit-testing ignores ScrollBorderPanel and hits SyntheticScrollWindow.
                    let center = CGPoint(x: self.targetRectScreen.midX, y: self.targetRectScreen.midY)
                    let hitWin = NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0)
                    self.hitTestVerified = (hitWin == win.windowNumber)
                        && border.ignoresMouseEvents
                        && !control.frame.intersects(self.targetRectScreen)
                        && control.isVisible
                    print("scroll_live_hittest \(self.hitTestVerified) hit \(hitWin) expected \(win.windowNumber) border \(border.windowNumber) control_disjoint \(!control.frame.intersects(self.targetRectScreen))")
                    fflush(stdout)
                }

                guard progress.step == .started || progress.step == .appended || progress.step == .segmentSplit else {
                    return
                }
                if self.scrollStep < 5 {
                    self.scrollStep += 1
                    let nextY = CGFloat(self.scrollStep * 100)
                    ctrl.setSamplingPaused(true)
                    self.scrollView?.contentView.scroll(to: CGPoint(x: 0, y: nextY))
                    self.scrollView?.reflectScrolledClipView(self.scrollView!.contentView)
                    self.docView?.needsDisplay = true
                    self.scrollView?.needsDisplay = true
                    self.window?.display()
                    CATransaction.flush()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak ctrl] in
                        ctrl?.setSamplingPaused(false)
                    }
                } else {
                    self.stage = 10
                    self.sampleMemory()
                    let capartPath = self.directory.appendingPathComponent("live-scroll.capart")
                    ctrl.requestFinish(.saveCapart, directURL: capartPath)
                }
            }
            controller = ctrl
            ctrl.start()
        } catch {
            print("scroll_live_trial1_setup_error \(error)")
            fflush(stdout)
            disarmWatchdog()
            finish(false)
        }
    }

    private func handleTrial1Complete(error: Error?, message: String) {
        controller = nil
        guard error == nil else {
            print("scroll_live_trial1_error \(error!) step \(scrollStep) frames \(liveFrames) h \(liveHeight) samples=\(lastSampleSummaries.joined(separator: " | "))")
            fflush(stdout)
            disarmWatchdog()
            finish(false)
            return
        }
        print("scroll_feed_us \(sampleLatenciesUs)")
        let sorted = sampleLatenciesUs.sorted()
        let p50 = sorted.isEmpty ? 0 : sorted[(sorted.count - 1) / 2]
        let p95 = sorted.isEmpty ? 0 : sorted[(sorted.count * 95 - 1) / 100]
        print("scroll_live_trial1_capart_ok \(liveWidth)x\(liveHeight) frames \(liveFrames) samples \(sorted.count) p50_us \(p50) p95_us \(p95) msg \(message)")
        fflush(stdout)

        // Verify saved live-scroll.capart contains zero emerald border pixels and copy PNG to external receiver.
        let capartURL = directory.appendingPathComponent("live-scroll.capart")
        guard let (g, e) = nextTicket() else { disarmWatchdog(); finish(false); return }
        worker.enqueue({ bridge -> (Ticket, Data, Int, Int) in
            let t = try bridge.begin(g, epoch: e)
            do {
                try bridge.openDocument(t, capartURL)
                let edFrame = try bridge.preview(t)
                let w = edFrame.size.width
                let h = edFrame.size.height
                // Verify zero border emerald color (15, 186, 130) leaked into the captured pixels.
                var borderLeaks = 0
                edFrame.pixels.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    var i = 0
                    while i + 3 < raw.count {
                        let r = Int(raw[i])
                        let g = Int(raw[i + 1])
                        let b = Int(raw[i + 2])
                        if abs(r - 15) <= 3 && abs(g - 186) <= 3 && abs(b - 130) <= 3 {
                            borderLeaks += 1
                        }
                        i += 4
                    }
                }
                guard borderLeaks == 0 else { throw ScreenError.color }
                try bridge.prepare(t)
                let png = try bridge.png(t)
                return (t, png, w, h)
            } catch {
                _ = try? bridge.end(t)
                _ = try? bridge.closeDocument()
                throw error
            }
        }) { [weak self] res in
            guard let self else { return }
            do {
                let (ticket, png, w, h) = try res.get()
                try Clipboard.publish(png, ticket: ticket)
                self.transferredBytes = UInt64(png.count)
                self.worker.submit { result in
                    if let bridge = try? result.get() {
                        _ = try? bridge.end(ticket)
                        _ = try? bridge.closeDocument()
                    }
                }
                let count = NSPasteboard.general.changeCount
                print("scroll_live_copied \(w)x\(h) bytes \(png.count) border_leaks 0")
                fflush(stdout)
                self.sendReceiver("scrollpng \(count) \(w) \(h)\n")
            } catch {
                print("scroll_live_verify_error \(error)")
                fflush(stdout)
                self.disarmWatchdog()
                self.finish(false)
            }
        }
    }

    func onReceiverMessage(_ message: String) {
        if message == "scrollpng_paste_ok" {
            print("scroll_live_paste_ok true")
            fflush(stdout)
            runTrial2VisibleStop()
        } else {
            print("scroll_live_paste_failed \(message)")
            fflush(stdout)
            finish(false)
        }
    }

    // Trial 2: visible Stop / Cancel before commit leaves pasteboard untouched and stops sampling.
    private func runTrial2VisibleStop() {
        armWatchdog("trial2")
        stage = 2
        scrollStep = 0
        pasteboardBeforeStop = NSPasteboard.general.changeCount
        scrollView?.contentView.scroll(to: .zero)
        scrollView?.reflectScrolledClipView(scrollView!.contentView)
        window?.displayIfNeeded()
        CATransaction.flush()

        do {
            let (topo, target) = try makeTarget()
            guard let ctrl = ScrollCaptureController(
                target: target,
                topology: topo,
                worker: worker,
                isPermissionAllowed: { Permissions.allowed },
                nextTicket: nextTicket,
                onStatus: { _ in },
                onEdit: { _, _ in },
                onPin: { _, _, _, _ in },
                onComplete: { [weak self] err, msg in
                    guard let self else { return }
                    self.controller = nil
                    let unchanged = NSPasteboard.general.changeCount == self.pasteboardBeforeStop
                    print("scroll_live_trial2_stop_ok \(err == nil && unchanged) unchanged \(unchanged) msg \(msg)")
                    fflush(stdout)
                    guard err == nil, unchanged else { self.disarmWatchdog(); self.finish(false); return }
                    self.runTrial3AmbiguousRefusal()
                }
            ) else { disarmWatchdog(); finish(false); return }

            ctrl.onProgress = { [weak self, weak ctrl] progress, _, _ in
                guard let self, let ctrl, self.stage == 2 else { return }
                guard progress.step == .started || progress.step == .appended || progress.step == .segmentSplit else {
                    return
                }
                if self.scrollStep == 0 {
                    self.scrollStep = 1
                    ctrl.setSamplingPaused(true)
                    self.scrollView?.contentView.scroll(to: CGPoint(x: 0, y: 80))
                    self.scrollView?.reflectScrolledClipView(self.scrollView!.contentView)
                    self.docView?.needsDisplay = true
                    self.scrollView?.needsDisplay = true
                    self.window?.display()
                    CATransaction.flush()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak ctrl] in
                        ctrl?.setSamplingPaused(false)
                    }
                } else {
                    self.stage = 20
                    ctrl.cancel()
                }
            }
            controller = ctrl
            ctrl.start()
        } catch {
            disarmWatchdog()
            finish(false)
        }
    }

    // Trial 3: pure periodic stripes fail closed with SP_STITCH_AMBIGUOUS and leave pasteboard untouched.
    private func runTrial3AmbiguousRefusal() {
        armWatchdog("trial3")
        stage = 3
        scrollStep = 0
        pasteboardBeforeStop = NSPasteboard.general.changeCount
        docView?.periodicMode = true
        docView?.needsDisplay = true
        scrollView?.contentView.scroll(to: .zero)
        scrollView?.reflectScrolledClipView(scrollView!.contentView)
        window?.displayIfNeeded()
        CATransaction.flush()

        do {
            let (topo, target) = try makeTarget()
            guard let ctrl = ScrollCaptureController(
                target: target,
                topology: topo,
                worker: worker,
                isPermissionAllowed: { Permissions.allowed },
                nextTicket: nextTicket,
                onStatus: { _ in },
                onEdit: { _, _ in },
                onPin: { _, _, _, _ in },
                onComplete: { [weak self] err, _ in
                    guard let self else { return }
                    self.controller = nil
                    let code = (err as? CaptureFailure)?.code ?? -1
                    let unchanged = NSPasteboard.general.changeCount == self.pasteboardBeforeStop
                    let rejected = (code == Int32(SP_STITCH_AMBIGUOUS)) && unchanged
                    print("scroll_live_trial3_ambiguous_refused \(rejected) code \(code) unchanged \(unchanged)")
                    fflush(stdout)
                    guard rejected else { self.disarmWatchdog(); self.finish(false); return }
                    self.checkPostStopIdle()
                }
            ) else { disarmWatchdog(); finish(false); return }

            ctrl.onSampleAttempt = { [weak self] in
                if self?.trackingIdle == true { self?.idleSamplesAfterStop += 1 }
            }
            ctrl.onProgress = { [weak self, weak ctrl] progress, _, _ in
                guard let self, let ctrl, self.stage == 3 else { return }
                guard progress.step == .started || progress.step == .appended || progress.step == .segmentSplit else {
                    return
                }
                if self.scrollStep == 0 {
                    self.scrollStep = 1
                    ctrl.setSamplingPaused(true)
                    // Scroll 48pt (96px at 2x) over 32pt (64px) period -> ambiguous overlap!
                    self.scrollView?.contentView.scroll(to: CGPoint(x: 0, y: 48))
                    self.scrollView?.reflectScrolledClipView(self.scrollView!.contentView)
                    self.docView?.needsDisplay = true
                    self.scrollView?.needsDisplay = true
                    self.window?.display()
                    CATransaction.flush()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak ctrl] in
                        ctrl?.setSamplingPaused(false)
                    }
                }
            }
            controller = ctrl
            ctrl.start()
        } catch {
            disarmWatchdog()
            finish(false)
        }
    }

    private func checkPostStopIdle() {
        disarmWatchdog()
        trackingIdle = true
        idleSamplesAfterStop = 0
        DeviceProbe.setSourceWindow(nil)
        window?.orderOut(nil)
        window = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            self.sampleMemory()
            // As in the selection benchmark, NSPasteboard may retain the
            // last transferred PNG. All other capture storage must be gone.
            let ledger = capture_budget_used()
            let ok = (ledger == 0 || ledger == self.transferredBytes) && self.hitTestVerified && self.liveHeight * 640 == self.liveWidth * 980
                && self.liveFrames == 6 && self.idleSamplesAfterStop == 0
            print("scroll_live_idle_samples \(self.idleSamplesAfterStop) hittest \(self.hitTestVerified) final_h \(self.liveHeight)")
            fflush(stdout)
            self.finish(ok)
        }
    }
}
#endif
