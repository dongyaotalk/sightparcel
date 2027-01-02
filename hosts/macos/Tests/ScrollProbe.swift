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
    // MARK: - UX06 synthetic scroll-review fixture

    private func ux06Record(_ message: String) {
        print(message)
        fflush(stdout)
    }

    private func ux06Spin(_ condition: @escaping () -> Bool, timeout: TimeInterval = 20) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        return condition()
    }

    private func ux06Code(_ error: Error?) -> Int32? {
        if let failure = error as? CaptureFailure { return failure.code }
        if let failure = error as? ScrollFailure { return failure.code }
        return nil
    }

    private func ux06MakeTarget() -> (DisplayTopology, ScreenCapture.RegionTarget)? {
        guard let screen = NSScreen.screens.first,
              let topology = try? DisplayTopology.current() else { return nil }
        guard let display = try? topology.activeSingleDisplay(at: CGPoint(x: screen.frame.midX, y: screen.frame.midY)) else {
            return nil
        }
        let box = CGRect(
            x: floor(screen.frame.midX - 320),
            y: floor(screen.frame.midY - 240),
            width: 640, height: 480
        )
        let sx = CGFloat(display.size.width) / display.frame.width
        let sy = CGFloat(display.size.height) / display.frame.height
        let pixels = CGRect(
            x: (box.minX - display.frame.minX) * sx,
            y: (display.frame.maxY - box.maxY) * sy,
            width: box.width * sx,
            height: box.height * sy
        )
        guard let target = try? ScreenCapture.RegionTarget.make(display: display, selectionPixels: pixels) else {
            return nil
        }
        return (topology, target)
    }

    private func ux06Doc(width: Int, height: Int, headerRows: Int = 0) -> Data {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Void in
            let bytes = raw.bindMemory(to: UInt8.self)
            for y in 0..<height {
                let band: Int = y / 24
                for x in 0..<width {
                    let i: Int = (y * width + x) * 4
                    let r: Int
                    let g: Int
                    let b: Int
                    if y < headerRows {
                        let stripe: Bool = ((x / 16) % 2) == 0
                        r = stripe ? 22 : 32
                        g = stripe ? 26 : 38
                        b = stripe ? 34 : 46
                    } else if x % 32 == 0 || y % 24 == 0 {
                        r = 240; g = 240; b = 240
                    } else {
                        let sum1: Int = y * 17 + x * 3 + band * 53
                        let xor1: Int = (y * 7) ^ (x * 11)
                        let sum2: Int = band * 37 + (y % 24) * 9
                        r = sum1 & 0xFF
                        g = xor1 & 0xFF
                        b = sum2 & 0xFF
                    }
                    bytes[i] = UInt8(r)
                    bytes[i + 1] = UInt8(g)
                    bytes[i + 2] = UInt8(b)
                    bytes[i + 3] = 255
                }
            }
        }
        return data
    }

    private func ux06Slice(_ doc: Data, width: Int, offset: Int, viewHeight: Int) -> Data {
        let row = width * 4
        return Data(doc[(offset * row)..<((offset + viewHeight) * row)])
    }

    private func ux06T10Document() -> Data {
        let doc = ux06Doc(width: 1280, height: 1960, headerRows: 56)
        return doc
    }

    private func ux06T10Frames(_ doc: Data) -> [Data] {
        let width = 1280, viewHeight = 960, headerRows = 56
        let header = doc[0..<(headerRows * width * 4)]
        return [0, 200, 400, 600, 800, 1000].map { offset in
            var frame = ux06Slice(doc, width: width, offset: offset, viewHeight: viewHeight)
            frame.replaceSubrange(0..<(headerRows * width * 4), with: header)
            return frame
        }
    }

    private func ux06PeriodicDoc(width: Int, height: Int) -> Data {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Void in
            let bytes = raw.bindMemory(to: UInt8.self)
            for y in 0..<height {
                let v: Int = (y % 32) * 7
                for x in 0..<width {
                    let i: Int = (y * width + x) * 4
                    bytes[i] = UInt8(v & 0xFF)
                    bytes[i + 1] = UInt8((v + 40) & 0xFF)
                    bytes[i + 2] = 180
                    bytes[i + 3] = 255
                }
            }
        }
        return data
    }

    private func ux06Decode(_ data: Data) -> (width: Int, height: Int, rgba: Data)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = image.width, height = image.height
        var out = Data(count: width * height * 4)
        let ok = out.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? (width, height, out) : nil
    }

    private func ux06FindCLI() -> String? {
        if let env = ProcessInfo.processInfo.environment["SIGHTPARCEL_CLI"],
           FileManager.default.isExecutableFile(atPath: env) { return env }
        let cwd = FileManager.default.currentDirectoryPath
        for rel in ["target/release/sightparcel-cli", "target/x86_64-apple-darwin/release/sightparcel-cli"] {
            let path = URL(fileURLWithPath: cwd).appendingPathComponent(rel).path
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    private func ux06RunCLI(_ cli: String, _ args: [String]) -> (Int32, Data, Data)? {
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

    private func ux06FileList(_ url: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: url.path).sorted()) ?? []
    }

    // Permission-free UX06 fixture: real AppKit panels, synthetic 1280x960
    // frames, private pasteboard, isolated temporary directory, real worker/ABI.
    func startUX06Fixture() {
        sampleMemory()
        let previousLanguage = L10n.overrideLanguage
        L10n.overrideLanguage = .en
        defer { L10n.overrideLanguage = previousLanguage }

        var checks: [(String, Bool)] = []
        var failures = [String]()
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            checks.append((name, ok))
            if !ok { failures.append(name) }
            ux06Record("ux06_check \(name) \(ok)\(detail.isEmpty ? "" : " \(detail)")")
        }

        guard let (topology, target) = ux06MakeTarget() else {
            ux06Record("ux06_setup_failed")
            ux06Record("ux06_fixture false")
            finish(false)
            return
        }
        var board = NSPasteboard.withUniqueName()
        board.clearContents()
        let baseBoardCount = board.changeCount
        let root = directory.appendingPathComponent("ux06", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // Device fixture must use private clipboard and isolated output folders.
        let compactSelection = CGRect(x: 320, y: 180, width: 160, height: 240)
        let compactScreen = CGRect(x: 0, y: 0, width: 800, height: 600)
        let compactBorder = ScrollBorderPanel(selectionScreenRect: compactSelection)
        let compactPanel = ScrollControlPanel(
            selectionScreenRect: compactSelection, screenFrame: compactScreen,
            onAction: { _ in }, onCancel: {}
        )
        let compactPanelPresent = compactPanel != nil
        let compactInside = compactPanel.flatMap { panel -> Bool in
            compactScreen.insetBy(dx: 8, dy: 8).contains(panel.frame)
                && !panel.frame.intersects(compactSelection)
                && panel.isCompactLayout
                && panel.stripView.compact
        } ?? false
        let compactOK = compactBorder.ignoresMouseEvents && !compactBorder.canBecomeKey
            && compactPanelPresent && compactInside
        compactBorder.detach()
        compactPanel?.detach()
        check("control_compact", compactOK)

        let fullDoc = ux06T10Document()
        let fullFrames = ux06T10Frames(fullDoc)
        var feedLatencies = [UInt64]()
        var reviewLedgerBytes: UInt64 = 0
        var previewBytes = 0
        var secondSessionOK = false
        var nextSessionOK = false

        // A. Full T10 six-frame 1280x960 review -> explicit Copy only, no implicit output.
        do {
            let dir = root.appendingPathComponent("review", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var completed: (Error?, String)?
            var attempts = 0
            var pausedAtSix = false
            let ctrl = ScrollCaptureController(
                target: target, topology: topology, worker: worker, pasteboard: board,
                isPermissionAllowed: { true }, nextTicket: nextTicket,
                onStatus: { _ in }, onEdit: { _, _ in }, onPin: { _, _, _, _ in },
                onComplete: { error, message in completed = (error, message) }
            )!
            ctrl.onSampleAttempt = { attempts += 1 }
            ctrl.onProgress = { [weak ctrl] progress, tStart, tDone in
                if tDone >= tStart { feedLatencies.append(tDone - tStart) }
                if progress.framesMerged >= 6 && !pausedAtSix {
                    pausedAtSix = true
                    ctrl?.setSamplingPaused(true)
                }
            }
            ctrl.startSynthetic(frames: fullFrames, width: 1280, height: 960)
            let reachedSix = ux06Spin({ pausedAtSix || completed != nil }, timeout: 30)
            if reachedSix, let panel = ctrl.controlPanel, panel.reviewButton.isEnabled {
                panel.reviewButton.performClick(nil)
            }
            let reviewReady = ux06Spin({ ctrl.reviewPanel != nil || completed != nil }, timeout: 20)
            if reviewReady, let review = ctrl.reviewPanel, let info = ctrl.reviewState {
                reviewLedgerBytes = capture_budget_used()
                previewBytes = review.previewByteCount
                let attemptsAtReview = attempts
                let boardAtReview = board.changeCount
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.65))
                let bounded = info.totalSegments == 1 && info.width == 1280 && info.height == 1960
                    && info.totalHeight == 1960 && info.viewportHeight == 960 && info.minOverlapRows == 240
                    && review.previewPixelSize != nil
                    && review.previewPixelSize!.width <= 240 && review.previewPixelSize!.height <= 360
                    && review.hasPreview
                    && review.copyButton.isEnabled && review.overlapLabel.isHidden
                    && review.dimensionsLabel.stringValue.contains("1280 × 1960")
                    && review.viewportLabel.stringValue.contains("1280 × 960")
                    && review.segmentsLabel.stringValue.contains("1")
                let noSamplingAfterComplete = attempts == attemptsAtReview
                let noImplicitOutput = board.changeCount == boardAtReview && boardAtReview == baseBoardCount
                    && ux06FileList(dir).isEmpty && reviewLedgerBytes > 0 && previewBytes > 0
                    && previewBytes <= 240 * 360 * 4
                check("review_bounded_no_output", bounded && noSamplingAfterComplete && noImplicitOutput,
                      "attempts \(attempts) preview \(previewBytes) ledger \(reviewLedgerBytes)")
                review.copyButton.performClick(nil)
            } else {
                check("review_bounded_no_output", false, "review_not_ready")
            }
            _ = ux06Spin({ completed != nil }, timeout: 20)
            let done = completed
            let png = board.data(forType: .png)
            let boardAfterCopy = board.changeCount
            let decoded = png.flatMap { ux06Decode($0) }
            var headerOK = false
            var seamsOK = false
            if let decoded {
                let rowBytes = 1280 * 4
                let headerRow = fullDoc[0..<rowBytes]
                headerOK = true
                for y in 0..<56 where decoded.rgba[y * rowBytes..<(y * rowBytes + rowBytes)] != headerRow {
                    headerOK = false; break
                }
                seamsOK = true
                for y in [55, 56, 959, 960, 1159, 1160, 1559, 1560, 1959] {
                    if decoded.rgba[y * rowBytes..<(y * rowBytes + rowBytes)]
                        != fullDoc[y * rowBytes..<(y * rowBytes + rowBytes)] {
                        seamsOK = false; break
                    }
                }
            }
            let copyOK = done?.0 == nil && done?.1 == L10n.scrollCopiedPng
                && ctrl.isActiveForTest == false && ctrl.reviewPanel == nil
                && decoded?.width == 1280 && decoded?.height == 1960
                && decoded?.rgba == fullDoc && headerOK && seamsOK
                && ux06FileList(dir).isEmpty && boardAfterCopy > baseBoardCount
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.45))
            let noLate = board.changeCount == boardAfterCopy && ux06FileList(dir).isEmpty
            board.releaseGlobally()
            board = NSPasteboard.withUniqueName()
            board.clearContents()
            let budgetZero = ux06Spin({ capture_budget_used() == 0 }, timeout: 5)
            check("t10_review_copy_pixels", copyOK && noLate && budgetZero,
                  "error \(String(describing: done?.0)) msg \(done?.1 ?? "-") dims \(decoded.map { "\($0.width)x\($0.height)" } ?? "none") header \(headerOK) seams \(seamsOK) budget0 \(budgetZero)")
        }

        // B. Full T10 review -> explicit Save .capart and independent CLI readback.
        do {
            let capartURL = root.appendingPathComponent("full-scroll.capart", isDirectory: true)
            let boardBefore = board.changeCount
            var completed: (Error?, String)?
            var pausedAtSix = false
            let ctrl = ScrollCaptureController(
                target: target, topology: topology, worker: worker, pasteboard: board,
                isPermissionAllowed: { true }, nextTicket: nextTicket,
                onStatus: { _ in }, onEdit: { _, _ in }, onPin: { _, _, _, _ in },
                onComplete: { error, message in completed = (error, message) }
            )!
            ctrl.onProgress = { [weak ctrl] progress, _, _ in
                if progress.framesMerged >= 6 && !pausedAtSix {
                    pausedAtSix = true
                    ctrl?.setSamplingPaused(true)
                }
            }
            ctrl.startSynthetic(frames: fullFrames, width: 1280, height: 960)
            let reachedSix = ux06Spin({ pausedAtSix || completed != nil }, timeout: 30)
            if reachedSix, let panel = ctrl.controlPanel, panel.reviewButton.isEnabled {
                panel.reviewButton.performClick(nil)
            }
            let reviewReady = ux06Spin({ ctrl.reviewPanel != nil || completed != nil }, timeout: 20)
            nextSessionOK = reviewReady && ctrl.reviewPanel != nil
            if ctrl.reviewPanel != nil {
                ctrl.chooseReview(.saveCapart, directURL: capartURL)
            }
            _ = ux06Spin({ completed != nil }, timeout: 20)
            let done = completed
            let saved = FileManager.default.fileExists(atPath: capartURL.path)
            let manifestURL = capartURL.appendingPathComponent("manifest.json")
            var scrollFeature = false
            if let data = try? Data(contentsOf: manifestURL),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let features = json["required_features"] as? [String] {
                scrollFeature = features.contains("scroll-1")
            }
            var cliOK = false
            if let cli = ux06FindCLI() {
                let validate = ux06RunCLI(cli, ["validate", capartURL.path])
                let validateOK = validate?.0 == 0
                    && String(data: validate?.1 ?? Data(), encoding: .utf8)?.contains("\"command\":\"validate\"") == true
                let cliPNG = root.appendingPathComponent("cli-export.png")
                let exp = ux06RunCLI(cli, ["export-image", capartURL.path, cliPNG.path])
                var exportOK = false
                if exp?.0 == 0, let data = try? Data(contentsOf: cliPNG), let decoded = ux06Decode(data) {
                    exportOK = decoded.width == 1280 && decoded.height == 1960 && decoded.rgba == fullDoc
                }
                cliOK = validateOK && exportOK
                ux06Record("ux06_cli validate \(validateOK) export \(exportOK)")
            } else {
                ux06Record("ux06_cli missing")
            }
            let saveOK = done?.0 == nil && saved && scrollFeature && cliOK
                && board.changeCount == boardBefore && ctrl.isActiveForTest == false
            let budgetZero = ux06Spin({ capture_budget_used() == 0 }, timeout: 5)
            _ = budgetZero
            check("t10_review_save_cli", saveOK, "error \(String(describing: done?.0)) msg \(done?.1 ?? "-") saved \(saved) feature \(scrollFeature) cli \(cliOK)")
            secondSessionOK = saveOK
            nextSessionOK = nextSessionOK && secondSessionOK
            check("next_session_available", nextSessionOK)
        }

        // C. Review cancel releases held segment/preview and never touches pasteboard/files.
        let smallDoc = ux06Doc(width: 160, height: 240)
        let smallFrames = [0, 40, 80].map { ux06Slice(smallDoc, width: 160, offset: $0, viewHeight: 120) }
        let smallExpected = Data(smallDoc.prefix(160 * 200 * 4))
        do {
            let dir = root.appendingPathComponent("cancel", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let boardBefore = board.changeCount
            var completed: (Error?, String)?
            var attempts = 0
            var pausedAtThree = false
            let ctrl = ScrollCaptureController(
                target: target, topology: topology, worker: worker, pasteboard: board,
                isPermissionAllowed: { true }, nextTicket: nextTicket,
                onStatus: { _ in }, onEdit: { _, _ in }, onPin: { _, _, _, _ in },
                onComplete: { error, message in completed = (error, message) }
            )!
            ctrl.onSampleAttempt = { attempts += 1 }
            ctrl.onProgress = { [weak ctrl] progress, _, _ in
                if progress.framesMerged >= 3 && !pausedAtThree {
                    pausedAtThree = true
                    ctrl?.setSamplingPaused(true)
                }
            }
            ctrl.startSynthetic(frames: smallFrames, width: 160, height: 120)
            let reached = ux06Spin({ pausedAtThree || completed != nil }, timeout: 20)
            if reached, let panel = ctrl.controlPanel, panel.reviewButton.isEnabled {
                panel.reviewButton.performClick(nil)
            }
            let reviewReady = ux06Spin({ ctrl.reviewPanel != nil || completed != nil }, timeout: 15)
            if let panel = ctrl.reviewPanel {
                let attemptsAtReview = attempts
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
                let noSampling = attempts == attemptsAtReview
                let pending = ctrl.reviewState?.totalSegments == 1
                let heldAndPreview = capture_budget_used() > 0 && panel.hasPreview
                panel.cancelButton.performClick(nil)
                _ = ux06Spin({ completed != nil }, timeout: 15)
                let cancelledOK = completed?.0 == nil && completed?.1 == L10n.statusCancelled
                    && board.changeCount == boardBefore && ux06FileList(dir).isEmpty
                    && ctrl.isActiveForTest == false && ctrl.reviewPanel == nil
                let zero = ux06Spin({ capture_budget_used() == 0 }, timeout: 5)
                _ = zero
                check("review_cancel_release", reviewReady && noSampling && pending && heldAndPreview
                      && cancelledOK && zero,
                      "ready \(reviewReady) samples \(noSampling) pending \(pending) held \(heldAndPreview) cancelled \(cancelledOK) zero \(zero) err \(String(describing: completed?.0)) msg \(completed?.1 ?? "-")")
            } else {
                check("review_cancel_release", false, "review_not_ready")
            }
        }

        // D. Preserved direct Copy fast exit after review cancel and next session usability.
        do {
            let boardBefore = board.changeCount
            var completed: (Error?, String)?
            var pausedAtThree = false
            let ctrl = ScrollCaptureController(
                target: target, topology: topology, worker: worker, pasteboard: board,
                isPermissionAllowed: { true }, nextTicket: nextTicket,
                onStatus: { _ in }, onEdit: { _, _ in }, onPin: { _, _, _, _ in },
                onComplete: { error, message in completed = (error, message) }
            )!
            ctrl.onProgress = { [weak ctrl] progress, _, _ in
                if progress.framesMerged >= 3 && !pausedAtThree {
                    pausedAtThree = true
                    ctrl?.setSamplingPaused(true)
                }
            }
            ctrl.startSynthetic(frames: smallFrames, width: 160, height: 120)
            let reached = ux06Spin({ pausedAtThree || completed != nil }, timeout: 20)
            if reached { ctrl.requestFinish(.copy) }
            _ = ux06Spin({ completed != nil }, timeout: 15)
            let png = board.data(forType: .png)
            let decoded = png.flatMap { ux06Decode($0) }
            let copied = completed?.0 == nil && completed?.1 == L10n.scrollCopiedPng
                && board.changeCount > boardBefore && decoded?.width == 160 && decoded?.height == 200
                && decoded?.rgba == smallExpected && ctrl.isActiveForTest == false
            board.releaseGlobally()
            board = NSPasteboard.withUniqueName()
            board.clearContents()
            let budgetZero = ux06Spin({ capture_budget_used() == 0 }, timeout: 5)
            check("direct_copy_fast", copied && budgetZero,
                  "error \(String(describing: completed?.0)) msg \(completed?.1 ?? "-") dims \(decoded.map { "\($0.width)x\($0.height)" } ?? "none") budget0 \(budgetZero)")
        }

        // E. Multi-part review metadata, partial failure ranges and mid-save cancel.
        let multiDoc = ux06Doc(width: 160, height: 360)
        let multiFrames = [0, 60, 120, 180].map { ux06Slice(multiDoc, width: 160, offset: $0, viewHeight: 120) }
        let multiFirstExpected = Data(multiDoc.prefix(160 * 240 * 4))
        func startMultiReview(_ label: String, completed: @escaping (Error?, String) -> Void,
                              ready: @escaping (ScrollCaptureController, ScrollReviewPanel) -> Void) -> (ScrollCaptureController, Bool) {
            var doneFlag = false
            var pausedAtSplit = false
            let ctrl = ScrollCaptureController(
                target: target, topology: topology, worker: worker, pasteboard: board,
                isPermissionAllowed: { true }, nextTicket: nextTicket,
                onStatus: { _ in }, onEdit: { _, _ in }, onPin: { _, _, _, _ in },
                onComplete: { error, message in doneFlag = true; completed(error, message) }
            )!
            ctrl.onProgress = { [weak ctrl] progress, _, _ in
                if progress.completedSegments == 1 && progress.framesMerged == 1 && !pausedAtSplit {
                    pausedAtSplit = true
                    ctrl?.setSamplingPaused(true)
                }
            }
            ctrl.startSynthetic(frames: multiFrames, width: 160, height: 120, maxSegmentRows: 240)
            let reached = ux06Spin({ pausedAtSplit || doneFlag }, timeout: 20)
            if reached, let control = ctrl.controlPanel, control.reviewButton.isEnabled {
                control.reviewButton.performClick(nil)
            }
            let panelReady = ux06Spin({ ctrl.reviewPanel != nil || doneFlag }, timeout: 15)
            if panelReady, let panel = ctrl.reviewPanel { ready(ctrl, panel) }
            return (ctrl, panelReady)
        }

        do {
            let partialDir = root.appendingPathComponent("partial", isDirectory: true)
            try? FileManager.default.createDirectory(at: partialDir, withIntermediateDirectories: true)
            let sentinel = Data("UX06_SENTINEL_PART2".utf8)
            let sentinelURL = partialDir.appendingPathComponent("multi-part-2.png")
            try? sentinel.write(to: sentinelURL)
            let baseURL = partialDir.appendingPathComponent("multi.png")
            let boardBefore = board.changeCount
            var completed: (Error?, String)?
            var reviewed = false
            let (ctrl, ready) = startMultiReview("partial", completed: { error, message in
                completed = (error, message)
            }, ready: { controller, panel in
                let info = controller.reviewState
                let boardAtReview = board.changeCount
                let noImplicit = boardAtReview == boardBefore && self.ux06FileList(partialDir) == ["multi-part-2.png"]
                let uiOK = info?.totalSegments == 2 && info?.height == 240 && info?.totalHeight == 360
                    && info?.viewportHeight == 120 && info?.minOverlapRows == 30
                    && !panel.copyButton.isEnabled && !panel.editButton.isEnabled && !panel.pinButton.isEnabled
                    && panel.savePngButton.isEnabled && panel.saveCapartButton.isEnabled
                    && !panel.overlapLabel.isHidden && panel.overlapLabel.stringValue.contains("30")
                    && panel.segmentsLabel.stringValue == L10n.scrollReviewSegments(current: 1, total: 2)
                    && panel.noteLabel.stringValue.contains("Multi-part")
                reviewed = uiOK && noImplicit
                if !reviewed {
                    self.ux06Record("ux06_multi_review_failed ui \(uiOK) noImplicit \(noImplicit) info \(String(describing: info)) files \(self.ux06FileList(partialDir))")
                }
                if reviewed {
                    controller.chooseReview(.savePng, directURL: baseURL)
                } else {
                    controller.cancel()
                }
            })
            _ = ux06Spin({ completed != nil }, timeout: 20)
            _ = ready
            let part1 = partialDir.appendingPathComponent("multi-part-1.png")
            let part1Data = try? Data(contentsOf: part1)
            let decoded = part1Data.flatMap { ux06Decode($0) }
            let sentinelAfter = try? Data(contentsOf: sentinelURL)
            let message = completed?.1 ?? ""
            let rangesOK = message.contains("Saved parts 1–1") && message.contains("Parts 2–2 not saved")
                && message.contains("Adjacent parts overlap by at least 30 px")
            let budgetZero = ux06Spin({ capture_budget_used() == 0 }, timeout: 5)
            let ok = reviewed && completed?.0 != nil && decoded?.width == 160 && decoded?.height == 240
                && decoded?.rgba == multiFirstExpected && sentinelAfter == sentinel
                && rangesOK && board.changeCount == boardBefore && budgetZero
            _ = ctrl
            check("multi_partial_failure", ok, "reviewed \(reviewed) error \(String(describing: completed?.0)) msg \(message) dims \(decoded.map { "\($0.width)x\($0.height)" } ?? "none") ranges \(rangesOK) sentinel \(sentinelAfter == sentinel) board \(board.changeCount == boardBefore) budget0 \(budgetZero)")
        }

        do {
            let cancelDir = root.appendingPathComponent("midcancel", isDirectory: true)
            try? FileManager.default.createDirectory(at: cancelDir, withIntermediateDirectories: true)
            let baseURL = cancelDir.appendingPathComponent("mid.png")
            let boardBefore = board.changeCount
            var completed: (Error?, String)?
            var started = false
            let (ctrl, ready) = startMultiReview("midcancel", completed: { error, message in
                completed = (error, message)
            }, ready: { controller, _ in
                started = true
                controller.cancelAfterFirstSavedSegment = true
                controller.chooseReview(.savePng, directURL: baseURL)
            })
            _ = ux06Spin({ completed != nil }, timeout: 20)
            _ = ready
            let part1 = cancelDir.appendingPathComponent("mid-part-1.png")
            let part2 = cancelDir.appendingPathComponent("mid-part-2.png")
            let decoded = (try? Data(contentsOf: part1)).flatMap { ux06Decode($0) }
            let message = completed?.1 ?? ""
            let ok = started && completed?.0 != nil && FileManager.default.fileExists(atPath: part1.path)
                && !FileManager.default.fileExists(atPath: part2.path)
                && decoded?.width == 160 && decoded?.height == 240
                && decoded?.rgba == multiFirstExpected
                && message.contains("Saved parts 1–1") && message.contains("Parts 2–2 not saved")
                && board.changeCount == boardBefore && ux06Spin({ capture_budget_used() == 0 }, timeout: 5)
            _ = ctrl
            check("multi_mid_save_cancel", ok, "msg \(message)")
        }

        // F. Failure modes stay fail-closed with distinct reasons and no stale review/output.
        let failDoc = ux06Doc(width: 160, height: 300)
        let reverseFrames = [60, 20].map { ux06Slice(failDoc, width: 160, offset: $0, viewHeight: 120) }
        let jumpFrames = [0, 100].map { ux06Slice(failDoc, width: 160, offset: $0, viewHeight: 120) }
        let periodicDoc = ux06PeriodicDoc(width: 160, height: 240)
        let periodicFrames = [0, 24].map { ux06Slice(periodicDoc, width: 160, offset: $0, viewHeight: 120) }
        let contentFrameA = Data(ux06Slice(failDoc, width: 160, offset: 0, viewHeight: 120))
        var contentFrameB = Data(ux06Slice(failDoc, width: 160, offset: 40, viewHeight: 120))
        contentFrameB.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            for y in 10..<20 {
                for x in 40..<50 {
                    let i = (y * 160 + x) * 4
                    raw[i] = 255; raw[i + 1] = 0; raw[i + 2] = 255; raw[i + 3] = 255
                }
            }
        }
        let contentFrames = [contentFrameA, contentFrameB]
        let validThree = [0, 40, 80].map { ux06Slice(failDoc, width: 160, offset: $0, viewHeight: 120) }
        let lastInvalidFrames = [0, 40, 20].map { ux06Slice(failDoc, width: 160, offset: $0, viewHeight: 120) }

        func runFailure(
            _ name: String, frames: [Data], width: Int, height: Int,
            maxRows: UInt32 = 0, maxTicks: Int? = nil,
            expectedCodes: Set<Int32>, messageNeedles: [String],
            completeAfterFrames: Int? = nil
        ) {
            let dir = root.appendingPathComponent("fail-\(name)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let boardBefore = board.changeCount
            var completed: (Error?, String)?
            var readyToFinish = false
            var attempts = 0
            let ctrl = ScrollCaptureController(
                target: target, topology: topology, worker: worker, pasteboard: board,
                isPermissionAllowed: { true }, nextTicket: nextTicket,
                onStatus: { _ in }, onEdit: { _, _ in }, onPin: { _, _, _, _ in },
                onComplete: { error, message in completed = (error, message) }
            )!
            ctrl.onSampleAttempt = { attempts += 1 }
            if let threshold = completeAfterFrames {
                ctrl.onProgress = { [weak ctrl] progress, _, _ in
                    if progress.framesMerged >= threshold && !readyToFinish {
                        readyToFinish = true
                        ctrl?.setSamplingPaused(true)
                    }
                }
            }
            ctrl.startSynthetic(
                frames: frames, width: width, height: height,
                maxSegmentRows: maxRows, maxSampleTicks: maxTicks
            )
            if completeAfterFrames != nil {
                _ = ux06Spin({ readyToFinish || completed != nil }, timeout: 15)
                if completed == nil { ctrl.requestFinish(.review) }
            }
            _ = ux06Spin({ completed != nil }, timeout: 15)
            let code = ux06Code(completed?.0)
            let message = completed?.1 ?? ""
            let localized = completed?.0?.localizedDescription ?? ""
            let reasonsOK = code.map { expectedCodes.contains($0) } == true
                && messageNeedles.contains { message.contains($0) || localized.contains($0) }
            let noReview = ctrl.reviewPanel == nil && !ctrl.isReviewOpenForTest
            let noOutput = board.changeCount == boardBefore && ux06FileList(dir).isEmpty
            let zero = ux06Spin({ capture_budget_used() == 0 }, timeout: 5)
            let budgetNow = capture_budget_used()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            let stopped = attempts > 0 && ux06FileList(dir).isEmpty && board.changeCount == boardBefore
            _ = ctrl
            check(name, reasonsOK && noReview && noOutput && zero && stopped,
                  "code \(String(describing: code)) reasons \(reasonsOK) review \(noReview) output \(noOutput) budget \(budgetNow) msg \(message)")
        }

        runFailure("fail_reverse", frames: reverseFrames, width: 160, height: 120,
                   expectedCodes: [Int32(SP_STITCH_REVERSE)], messageNeedles: ["reverse"])
        runFailure("fail_too_fast", frames: jumpFrames, width: 160, height: 120,
                   expectedCodes: [Int32(SP_STITCH_NO_OVERLAP)], messageNeedles: ["too fast"])
        runFailure("fail_repeated", frames: periodicFrames, width: 160, height: 120,
                   expectedCodes: [Int32(SP_STITCH_AMBIGUOUS)], messageNeedles: ["repeated texture"])
        runFailure("fail_content_change", frames: contentFrames, width: 160, height: 120,
                   expectedCodes: [Int32(SP_STITCH_LOW_CONFIDENCE), Int32(SP_STITCH_NO_OVERLAP)],
                   messageNeedles: ["content changed", "too fast"])
        runFailure("fail_limit", frames: validThree, width: 160, height: 120, maxTicks: 2,
                   expectedCodes: [Int32(SP_LIMIT)], messageNeedles: ["limit reached"])
        runFailure("fail_last_frame", frames: lastInvalidFrames, width: 160, height: 120,
                   expectedCodes: [Int32(SP_STITCH_REVERSE)], messageNeedles: ["reverse"],
                   completeAfterFrames: 2)

        // G. Resource/performance ledger and aggregate verdict.
        let finalBudget = capture_budget_used()
        let budgetZero = finalBudget == 0
        check("budget_zero", budgetZero, "used \(finalBudget)")
        let sortedFeed = feedLatencies.sorted()
        let feedP50 = sortedFeed.isEmpty ? 0 : sortedFeed[(sortedFeed.count - 1) / 2]
        let feedP95 = sortedFeed.isEmpty ? 0 : sortedFeed[(sortedFeed.count * 95 - 1) / 100]
        ux06Record("ux06_perf feeds \(sortedFeed.count) p50_us \(feedP50) p95_us \(feedP95) review_ledger \(reviewLedgerBytes) preview_bytes \(previewBytes)")

        var aggregationOK = true
        for index in checks.indices {
            var flipped = checks
            flipped[index].1 = false
            if flipped.allSatisfy({ $0.1 }) { aggregationOK = false }
        }
        ux06Record("ux06_verdict_single_failure \(aggregationOK)")
        let allOK = !checks.isEmpty && checks.allSatisfy { $0.1 } && aggregationOK
        sampleMemory()
        ux06Record("ux06_fixture_ok \(allOK) checks \(checks.count) detail \(failures.joined(separator: ","))")
        ux06Record("drained \(budgetZero)")
        ux06Record("ux06_fixture \(allOK)")
        finish(allOK)
    }

}
#endif
