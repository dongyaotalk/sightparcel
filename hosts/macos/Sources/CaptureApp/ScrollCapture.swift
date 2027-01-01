import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

enum ScrollOutputAction {
    case copy, savePng, saveCapart, edit, pin
}

enum ScrollPrecheckResult {
    case ok(ScreenCapture.RegionTarget)
    case rejected(String)
}

enum ScrollCapturePrecheck {
    static func usableScreenFrame(for display: Display) -> CGRect {
        NSScreen.screens.first(where: { $0.frame == display.frame })?.visibleFrame ?? display.frame
    }

    static func validate(
        selectionPixels: CGRect,
        display: Display,
        usableFrame: CGRect? = nil
    ) -> ScrollPrecheckResult {
        guard display.spec.rotation == .r0 else {
            return .rejected(L10n.scrollRejectRotated)
        }
        guard let target = try? ScreenCapture.RegionTarget.make(
            display: display,
            selectionPixels: selectionPixels
        ) else {
            return .rejected(L10n.scrollRejectMinSize)
        }
        let screen = usableFrame ?? usableScreenFrame(for: display)
        let panel = ScrollControlPanel.panelSize
        let needV = Int(ceil(panel.height + 20))
        let needH = Int(ceil(panel.width + 20))
        guard ScrollControlPanel.placement(for: target.appKitScreenRect, within: screen) != nil else {
            return .rejected(L10n.scrollRejectMargin(verticalPt: needV, horizontalPt: needH))
        }
        return .ok(target)
    }
}

// High-contrast selection guide strictly outside the captured rectangle.
// Mouse and scroll-wheel events pass straight through to the underlying window.
final class ScrollBorderPanel: NSPanel {
    static let outset: CGFloat = 6
    static let strokeWidth: CGFloat = 2
    let selectionScreenRect: CGRect

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(selectionScreenRect: CGRect) {
        self.selectionScreenRect = selectionScreenRect
        let outer = selectionScreenRect.insetBy(dx: -Self.outset, dy: -Self.outset)
        super.init(contentRect: outer, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .statusBar
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = ScrollBorderView(frame: CGRect(origin: .zero, size: outer.size))
    }

    func detach() {
        orderOut(nil)
        contentView = nil
        close()
    }
}

private final class ScrollBorderView: NSView {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        // Drawn strictly inside the outer 2pt ring (4pt outside the captured rect).
        let inset = ScrollBorderPanel.strokeWidth / 2 + 1
        let strokeRect = bounds.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(rect: strokeRect)
        path.lineWidth = ScrollBorderPanel.strokeWidth
        NSColor(srgbRed: 0.06, green: 0.73, blue: 0.51, alpha: 0.95).setStroke()
        path.stroke()
    }
}

// Always-visible external control bar positioned strictly outside the captured rectangle.
final class ScrollControlPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    private let preview = NSImageView()
    private let indicator = NSTextField(labelWithString: "")
    private let finishCopyButton: ToolbarActionButton
    private let savePngButton: ToolbarActionButton
    private let saveCapartButton: ToolbarActionButton
    private let editButton: ToolbarActionButton
    private let pinButton: ToolbarActionButton
    private let stopButton: ToolbarActionButton
    private let surface: AdaptiveSurfaceView
    private var onAction: ((ScrollOutputAction) -> Void)?
    private var onCancel: (() -> Void)?

    static let panelSize = CGSize(width: 748, height: 56)

    var cancelButtonTitle: String { stopButton.baseLabel }
    var statusText: String { indicator.stringValue }

    // Choose a placement strictly disjoint from selectionScreenRect inside screenFrame.
    static func placement(
        for selectionScreenRect: CGRect,
        within screenFrame: CGRect,
        size: CGSize = panelSize
    ) -> CGRect? {
        let gap: CGFloat = 12
        let margin: CGFloat = 8
        let safe = screenFrame.insetBy(dx: margin, dy: margin)
        guard safe.width >= size.width, safe.height >= size.height else { return nil }
        let clampX: (CGFloat) -> CGFloat = { x in
            min(max(x, safe.minX), safe.maxX - size.width)
        }
        let clampY: (CGFloat) -> CGFloat = { y in
            min(max(y, safe.minY), safe.maxY - size.height)
        }
        let centeredX = clampX(selectionScreenRect.midX - size.width / 2)
        let centeredY = clampY(selectionScreenRect.midY - size.height / 2)
        let candidates = [
            CGRect(x: centeredX, y: selectionScreenRect.minY - size.height - gap, width: size.width, height: size.height),
            CGRect(x: centeredX, y: selectionScreenRect.maxY + gap, width: size.width, height: size.height),
            CGRect(x: selectionScreenRect.maxX + gap, y: centeredY, width: size.width, height: size.height),
            CGRect(x: selectionScreenRect.minX - size.width - gap, y: centeredY, width: size.width, height: size.height),
        ]
        for rect in candidates {
            if safe.contains(rect) && !rect.intersects(selectionScreenRect) {
                return rect
            }
        }
        return nil
    }

    init?(
        selectionScreenRect: CGRect,
        screenFrame: CGRect,
        onAction: @escaping (ScrollOutputAction) -> Void,
        onCancel: @escaping () -> Void
    ) {
        guard let rect = Self.placement(for: selectionScreenRect, within: screenFrame) else {
            return nil
        }
        self.onAction = onAction
        self.onCancel = onCancel
        finishCopyButton = ToolbarActionButton(id: "scroll.copy", icon: .copy, title: L10n.actionCopy, showTitle: true, role: .primaryCopy, target: nil, action: nil)
        savePngButton = ToolbarActionButton(id: "scroll.savePng", icon: .savePng, title: L10n.actionSavePng, showTitle: true, target: nil, action: nil)
        saveCapartButton = ToolbarActionButton(id: "scroll.saveCapart", icon: .editableCopy, title: L10n.scrollActionSaveCapart, showTitle: true, target: nil, action: nil)
        editButton = ToolbarActionButton(id: "scroll.edit", icon: .annotate, title: L10n.actionAnnotate, showTitle: true, target: nil, action: nil)
        pinButton = ToolbarActionButton(id: "scroll.pin", icon: .pin, title: L10n.actionPin, showTitle: true, target: nil, action: nil)
        stopButton = ToolbarActionButton(id: "scroll.cancel", icon: .cancelScroll, title: L10n.scrollCancelButton, showTitle: true, shortcut: "Esc", role: .cancelAction, target: nil, action: nil)
        surface = AdaptiveSurfaceView(frame: CGRect(origin: .zero, size: rect.size))
        super.init(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .statusBar
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        finishCopyButton.target = self
        finishCopyButton.action = #selector(copyClicked)
        savePngButton.target = self
        savePngButton.action = #selector(savePngClicked)
        saveCapartButton.target = self
        saveCapartButton.action = #selector(saveCapartClicked)
        editButton.target = self
        editButton.action = #selector(editClicked)
        pinButton.target = self
        pinButton.action = #selector(pinClicked)
        stopButton.target = self
        stopButton.action = #selector(stopClicked)
        stopButton.toolTip = L10n.tooltip(L10n.scrollCancelButton, shortcut: "Esc", reason: L10n.scrollCancelTooltip)
        stopButton.setAccessibilityLabel(L10n.scrollCancelAccessibility)
        stopButton.setAccessibilityHelp(L10n.scrollCancelTooltip)

        indicator.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        indicator.textColor = .labelColor
        indicator.lineBreakMode = .byTruncatingTail
        indicator.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        indicator.setContentHuggingPriority(.defaultLow, for: .horizontal)
        indicator.maximumNumberOfLines = 2
        indicator.stringValue = L10n.scrollStartingStatus

        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.widthAnchor.constraint(equalToConstant: 52).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 39).isActive = true
        preview.setAccessibilityLabel(L10n.scrollPreviewAccessibility)
        stopButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stack = NSStackView(views: [
            preview, indicator,
            ToolbarDividerView(),
            editButton, pinButton,
            ToolbarDividerView(),
            saveCapartButton, savePngButton, finishCopyButton,
            ToolbarDividerView(),
            stopButton,
        ])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        surface.cornerRadius = 11
        surface.borderAccent = NSColor(srgbRed: 0.06, green: 0.73, blue: 0.51, alpha: 0.85)
        stack.frame = CGRect(origin: .zero, size: rect.size)
        stack.autoresizingMask = [.width, .height]
        surface.addSubview(stack)
        contentView = surface
    }

    func updatePreview(_ data: Data) {
        guard let provider = CGDataProvider(data: data as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: 64, height: 48, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: 256, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        preview.image = NSImage(cgImage: image, size: CGSize(width: 64, height: 48))
    }

    func update(frames: Int, width: Int, height: Int, segments: Int, assumed: Bool) {
        indicator.stringValue = L10n.scrollProgressStatus(
            frames: frames, width: width, height: height, segments: segments, assumed: assumed
        )
    }

    func showSaving() {
        indicator.stringValue = L10n.statusFinishing
    }

    func setControlsEnabled(_ enabled: Bool, single: Bool = true) {
        for btn in [finishCopyButton, savePngButton, saveCapartButton, editButton, pinButton] {
            let allowed = enabled && (single || btn === savePngButton || btn === saveCapartButton)
            btn.isEnabled = allowed
            if !allowed && enabled && !single {
                btn.applyContent(title: btn.baseLabel, reason: L10n.scrollSplitUseSave)
            } else {
                btn.applyContent(title: btn.baseLabel)
            }
        }
    }

    func detach() {
        onAction = nil
        onCancel = nil
        orderOut(nil)
        contentView = nil
        close()
    }

    @objc private func copyClicked() { onAction?(.copy) }
    @objc private func savePngClicked() { onAction?(.savePng) }
    @objc private func saveCapartClicked() { onAction?(.saveCapart) }
    @objc private func editClicked() { onAction?(.edit) }
    @objc private func pinClicked() { onAction?(.pin) }
    @objc private func stopClicked() { onCancel?() }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

final class ScrollCaptureController {
    private static let activeInterval: TimeInterval = 0.085
    private static let idleInterval: TimeInterval = 0.280
    private static let idleThreshold = 6
    private static let maxSampleTicks = 600
    private static let maxIdleSeconds: TimeInterval = 60

    let target: ScreenCapture.RegionTarget
    private let topology: DisplayTopology
    private let worker: CaptureWorker
    private let isPermissionAllowed: () -> Bool
    private let nextTicket: () -> (UInt64, UInt64)?
    private let onStatus: (String) -> Void
    private let onEdit: (Ticket, Bool) -> Void
    private let onPin: (Ticket, CGPoint, CGFloat, Bool) -> Void
    private let onComplete: (Error?, String) -> Void

    private(set) var borderPanel: ScrollBorderPanel?
    private(set) var controlPanel: ScrollControlPanel?
    private var stream: ScreenCapture.RegionStream?
    private var watchdog: Timer?
    private var spaceObserver: NSObjectProtocol?
    private var sampleColor: DisplayColor?
    private var hasMotion = false
    private var pendingFinish: (ScrollOutputAction, URL?)?
    private var segmentTicket: Ticket?
    private var saving = false
    private var cancelled = false
    private var total = 0
    private var committed = 0
    private var scrollTicket: Ticket?
    private var timer: Timer?
    private var picker: NSSavePanel?
    private var active = false
    private var sampling = false
    private var samplingPaused = false
    private var finishing = false
    private var startedStitch = false
    private var assumedSRGB = false
    private var consecutiveUnchanged = 0
    private var sampleTicks = 0
    private var lastMotionTime = ProcessInfo.processInfo.systemUptime
    private var currentInterval: TimeInterval = activeInterval
    private var maxSegmentRowsLimit: UInt32 = 0

    #if DEVICE_TRIALS
    var onProgress: ((ScrollProgress, UInt64, UInt64) -> Void)?
    var onSampleAttempt: (() -> Void)?
    var onRawSample: ((Data, PixelSize) -> Void)?
    #endif

    init?(
        target: ScreenCapture.RegionTarget,
        topology: DisplayTopology,
        worker: CaptureWorker,
        isPermissionAllowed: @escaping () -> Bool = { true },
        nextTicket: @escaping () -> (UInt64, UInt64)?,
        onStatus: @escaping (String) -> Void,
        onEdit: @escaping (Ticket, Bool) -> Void,
        onPin: @escaping (Ticket, CGPoint, CGFloat, Bool) -> Void,
        onComplete: @escaping (Error?, String) -> Void
    ) {
        self.target = target
        self.topology = topology
        self.worker = worker
        self.isPermissionAllowed = isPermissionAllowed
        self.nextTicket = nextTicket
        self.onStatus = onStatus
        self.onEdit = onEdit
        self.onPin = onPin
        self.onComplete = onComplete

        let border = ScrollBorderPanel(selectionScreenRect: target.appKitScreenRect)
        guard let control = ScrollControlPanel(
            selectionScreenRect: target.appKitScreenRect,
            screenFrame: ScrollCapturePrecheck.usableScreenFrame(for: target.display),
            onAction: { [weak self] action in self?.requestFinish(action) },
            onCancel: { [weak self] in self?.cancel() }
        ) else {
            border.detach()
            return nil
        }
        self.borderPanel = border
        self.controlPanel = control
    }

    func start(maxSegmentRows: UInt32 = 0) {
        guard !active, let (gen, ep) = nextTicket() else {
            teardown(error: CaptureFailure(Int32(SP_BUSY)), message: L10n.scrollUnavailable)
            return
        }
        active = true
        samplingPaused = false
        maxSegmentRowsLimit = maxSegmentRows
        lastMotionTime = ProcessInfo.processInfo.systemUptime
        borderPanel?.orderFrontRegardless()
        controlPanel?.setControlsEnabled(false)
        controlPanel?.orderFrontRegardless()
        onStatus(L10n.statusScrolling)

        let excluded: Set<Int> = Set([
            borderPanel?.windowNumber,
            controlPanel?.windowNumber,
        ].compactMap { $0 })

        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.cancel() }
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.active, !self.finishing else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - self.lastMotionTime
            if elapsed >= (self.startedStitch ? Self.maxIdleSeconds : 8) ||
                self.controlPanel?.isVisible != true || self.borderPanel?.isVisible != true {
                self.teardown(error: ScreenError.frame, message: L10n.scrollStoppedNoOutput)
            }
        }
        worker.enqueue({ try $0.begin(gen, epoch: ep) }) { res in
            guard self.active else {
                if case .success(let late) = res { self.retire(late) }
                return
            }
            do {
                let ticket = try res.get()
                self.scrollTicket = ticket
                ScreenCapture.prepareRegionFilter(
                    self.target.display,
                    excludingWindowNumbers: excluded,
                    ticket: ticket
                ) { filterRes in
                    DispatchQueue.main.async {
                        guard self.active, self.scrollTicket === ticket else { return }
                        do {
                            self.stream = try ScreenCapture.RegionStream(filter: filterRes.get(), target: self.target)
                            self.scheduleNextSample(after: 0, maxSegmentRows: maxSegmentRows)
                        } catch {
                            self.teardown(error: error, message: error.localizedDescription)
                        }
                    }
                }
            } catch {
                self.teardown(error: error, message: error.localizedDescription)
            }
        }
    }

    #if DEVICE_TRIALS
    func setSamplingPaused(_ paused: Bool) {
        samplingPaused = paused
        if paused {
            timer?.invalidate()
            timer = nil
        } else if active && !finishing && !sampling {
            scheduleNextSample(after: 0, maxSegmentRows: maxSegmentRowsLimit)
        }
    }

    #endif

    private func scheduleNextSample(after delay: TimeInterval, maxSegmentRows: UInt32 = 0) {
        timer?.invalidate()
        timer = nil
        guard active, !finishing, !samplingPaused else { return }
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.tickSample(maxSegmentRows: maxSegmentRows)
        }
    }

    private func tickSample(maxSegmentRows: UInt32) {
        guard active, !finishing, !sampling, !samplingPaused, let ticket = scrollTicket, let stream else { return }
        if sampleTicks >= Self.maxSampleTicks || ProcessInfo.processInfo.systemUptime - lastMotionTime >= Self.maxIdleSeconds {
            teardown(error: CaptureFailure(Int32(SP_LIMIT)), message: L10n.scrollLimitReached)
            return
        }
        guard controlPanel?.isVisible == true, borderPanel?.isVisible == true else {
            cancel()
            return
        }
        guard isPermissionAllowed() else {
            teardown(error: ScreenError.permission, message: ScreenError.permission.localizedDescription)
            return
        }
        do {
            let current = try DisplayTopology.current()
            guard current == topology else { throw ScreenError.display }
        } catch {
            teardown(error: error, message: error.localizedDescription)
            return
        }

        sampling = true
        sampleTicks += 1
        #if DEVICE_TRIALS
        onSampleAttempt?()
        #endif
        #if DEVICE_TRIALS
        let tStart = DispatchTime.now().uptimeNanoseconds / 1000
        #endif
        stream.take(ticket) { [weak self] res in
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.active, !self.finishing, self.scrollTicket === ticket else {
                    self.sampling = false
                    return
                }
                do {
                    guard let sample = try res.get() else {
                        self.sampling = false
                        self.consecutiveUnchanged += 1
                        self.currentInterval = self.consecutiveUnchanged >= Self.idleThreshold
                            ? Self.idleInterval : Self.activeInterval
                        self.resumeOrFinish()
                        return
                    }
                    let isFirst = !self.startedStitch
                    let color = sample.color
                    if isFirst {
                        self.assumedSRGB = sample.assumedSRGB
                        self.sampleColor = color
                    }
                    guard self.sampleColor == color else { throw ScreenError.color }
                    #if DEVICE_TRIALS
                    self.onRawSample?(sample.rgba, sample.size)
                    #endif
                    let width = sample.size.width
                    let height = sample.size.height
                    var handoff: Data? = sample.rgba
                    self.worker.enqueue({ bridge -> (ScrollProgress, Data?) in
                        guard let rgba = handoff else { throw ScreenError.frame }
                        defer { handoff = nil }
                        if isFirst {
                            try bridge.scrollStart(
                                ticket,
                                width: width,
                                height: height,
                                color: color,
                                minOverlapRows: UInt32(max(24, height / 4)),
                                maxSegmentRows: maxSegmentRows
                            )
                        }
                        let progress = try bridge.scrollFeed(ticket, rgba: rgba, width: width, height: height)
                        let preview = progress.step == .unchanged ? nil : try bridge.scrollThumbnail(ticket)
                        return (progress, preview)
                    }) { feedRes in
                        self.sampling = false
                        guard self.active, !self.finishing, self.scrollTicket === ticket else { return }
                        #if DEVICE_TRIALS
                        let tDone = DispatchTime.now().uptimeNanoseconds / 1000
                        #endif
                        do {
                            let (progress, preview) = try feedRes.get()
                            if let preview { self.controlPanel?.updatePreview(preview) }
                            self.startedStitch = true
                            self.hasMotion = progress.framesMerged > 1 || progress.completedSegments > 0
                            self.controlPanel?.setControlsEnabled(self.hasMotion && self.pendingFinish == nil, single: progress.completedSegments == 0)
                            self.controlPanel?.update(
                                frames: progress.framesMerged,
                                width: progress.activeWidth,
                                height: progress.activeHeight,
                                segments: progress.completedSegments, assumed: self.assumedSRGB
                            )
                            self.onStatus(L10n.scrollRunningSummary(
                                frames: progress.framesMerged,
                                width: progress.activeWidth,
                                height: progress.activeHeight
                            ))
                            if progress.step == .unchanged {
                                self.consecutiveUnchanged += 1
                                self.currentInterval = self.consecutiveUnchanged >= Self.idleThreshold
                                    ? Self.idleInterval
                                    : Self.activeInterval
                            } else {
                                self.consecutiveUnchanged = 0
                                self.lastMotionTime = ProcessInfo.processInfo.systemUptime
                                self.currentInterval = Self.activeInterval
                            }
                            #if DEVICE_TRIALS
                            self.onProgress?(progress, tStart, tDone)
                            if self.sampling || !self.active { return }
                            #endif
                            self.resumeOrFinish()
                        } catch {
                            self.teardown(error: error, message: error.localizedDescription)
                        }
                    }
                } catch {
                    self.sampling = false
                    self.teardown(error: error, message: error.localizedDescription)
                }
            }
        }
    }

    private func resumeOrFinish() {
        if let pending = pendingFinish {
            pendingFinish = nil
            finalize(pending.0, directURL: pending.1)
        } else {
            scheduleNextSample(after: currentInterval, maxSegmentRows: maxSegmentRowsLimit)
        }
    }

    private func stopSampling() {
        timer?.invalidate()
        timer = nil
        watchdog?.invalidate()
        watchdog = nil
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
        stream?.stop()
        stream = nil
    }

    func requestFinish(_ action: ScrollOutputAction, directURL: URL? = nil) {
        guard active, !finishing, startedStitch, hasMotion, scrollTicket != nil else {
            if active && !startedStitch { cancel() }
            return
        }
        guard isPermissionAllowed(), (try? DisplayTopology.current()) == topology else {
            teardown(error: ScreenError.display, message: L10n.scrollDisplayChanged)
            return
        }
        controlPanel?.setControlsEnabled(false)
        // Drain the newest region sample once. Do not silently publish the
        // preceding viewport while a changed or invalid overlap is waiting.
        guard pendingFinish == nil else { return }
        pendingFinish = (action, directURL)
        timer?.invalidate()
        timer = nil
        if !sampling {
            samplingPaused = false
            tickSample(maxSegmentRows: maxSegmentRowsLimit)
        }
    }

    private func finalize(_ action: ScrollOutputAction, directURL: URL?) {
        guard active, !finishing, let ticket = scrollTicket,
              isPermissionAllowed(), (try? DisplayTopology.current()) == topology else {
            cancel()
            return
        }
        finishing = true
        stopSampling()
        borderPanel?.detach()
        borderPanel = nil
        controlPanel?.showSaving()
        onStatus(L10n.scrollFinalizing)

        worker.enqueue({ bridge -> ScrollProgress in
            defer { _ = try? bridge.end(ticket) }
            return try bridge.scrollFinish(ticket)
        }) { [weak self] res in
            guard let self, self.active else { return }
            self.scrollTicket = nil
            do {
                let finalInfo = try res.get()
                let totalSegments = finalInfo.completedSegments
                guard totalSegments >= 1 else {
                    self.teardown(error: CaptureFailure(Int32(SP_STALE)), message: L10n.scrollNoSegment)
                    return
                }
                self.total = totalSegments
                guard totalSegments == 1 || action == .savePng || action == .saveCapart else {
                    self.teardown(error: CaptureFailure(Int32(SP_LIMIT)), message: L10n.scrollSplitUseSave)
                    return
                }
                if let directURL {
                    self.commitSegments(action: action, baseURL: directURL)
                } else {
                    switch action {
                    case .copy, .edit, .pin:
                        self.commitSegments(action: action, baseURL: nil)
                    case .savePng:
                        self.promptSave(isCapart: false, totalSegments: totalSegments)
                    case .saveCapart:
                        self.promptSave(isCapart: true, totalSegments: totalSegments)
                    }
                }
            } catch {
                self.teardown(error: error, message: error.localizedDescription)
            }
        }
    }

    private func promptSave(isCapart: Bool, totalSegments: Int) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        if isCapart {
            panel.nameFieldStringValue = "ScrollCapture.capart"
            panel.message = L10n.scrollSaveMessage(isCapart: true, totalSegments: totalSegments)
        } else {
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "ScrollCapture.png"
            panel.message = L10n.scrollSaveMessage(isCapart: false, totalSegments: totalSegments)
        }
        panel.canCreateDirectories = false
        picker = panel
        panel.begin { [weak self, weak panel] response in
            guard let self, let panel, self.picker === panel else { return }
            self.picker = nil
            guard response == .OK, let url = panel.url else {
                self.cancel()
                return
            }
            self.commitSegments(
                action: isCapart ? .saveCapart : .savePng,
                baseURL: url
            )
        }
    }

    private func segmentURL(base: URL, index: Int, total: Int, ext: String) -> URL {
        let cleaned = base.pathExtension.lowercased() == ext ? base.deletingPathExtension() : base
        if total <= 1 {
            return cleaned.appendingPathExtension(ext)
        }
        let stem = cleaned.lastPathComponent + "-part-\(index + 1)"
        return cleaned.deletingLastPathComponent().appendingPathComponent(stem).appendingPathExtension(ext)
    }

    private func commitSegments(action: ScrollOutputAction, baseURL: URL?) {
        guard active, !cancelled, let (gen, ep) = nextTicket() else {
            teardown(error: nil, message: L10n.statusCancelled)
            return
        }
        // Hand the token to the UI before starting preparation or publication.
        // Stop can race a file commit, so await its actual outcome before reporting.
        saving = true
        worker.enqueue({ try $0.begin(gen, epoch: ep) }) { res in
            do {
                let ticket = try res.get()
                self.segmentTicket = ticket
                if self.cancelled {
                    self.teardown(error: nil, message: L10n.statusCancelled)
                    return
                }
                self.publish(action, baseURL, ticket)
            } catch {
                self.teardown(error: error, message: error.localizedDescription)
            }
        }
    }

    private func publish(_ action: ScrollOutputAction, _ baseURL: URL?, _ ticket: Ticket) {
        let dest = baseURL.map {
            segmentURL(base: $0, index: committed, total: total, ext: action == .saveCapart ? "capart" : "png")
        }
        worker.enqueue({ bridge -> Data? in
            try ticket.check()
            _ = try bridge.scrollPopSegment(ticket)
            switch action {
            case .copy:
                try bridge.prepare(ticket)
                return try bridge.png(ticket)
            case .savePng, .saveCapart:
                guard let dest else { throw CaptureFailure(Int32(SP_INVALID)) }
                if action == .savePng {
                    try bridge.prepare(ticket)
                    try bridge.save(ticket, to: dest)
                } else {
                    try bridge.saveScroll(ticket, to: dest)
                }
            case .edit, .pin: break
            }
            return nil
        }) { result in
            self.saving = false
            do {
                let png = try result.get()
                switch action {
                case .savePng, .saveCapart:
                    self.committed += 1
                    self.retire(ticket)
                    self.segmentTicket = nil
                    if self.committed < self.total && !self.cancelled {
                        self.commitSegments(action: action, baseURL: baseURL)
                    } else {
                        self.teardown(error: nil, message: L10n.scrollSavedSegments(self.committed))
                    }
                case .copy:
                    guard !self.cancelled, let png else { self.cancel(); return }
                    try Clipboard.publish(png, ticket: ticket)
                    self.committed = 1
                    self.teardown(error: nil, message: L10n.scrollCopiedPng)
                case .edit, .pin:
                    guard !self.cancelled else { self.cancel(); return }
                    self.active = false
                    self.controlPanel?.detach()
                    self.controlPanel = nil
                    self.segmentTicket = nil
                    if action == .edit {
                        self.onEdit(ticket, self.assumedSRGB)
                    } else {
                        let scale = CGFloat(self.target.display.size.width) / self.target.display.frame.width
                        self.onPin(ticket, self.target.appKitScreenRect.origin, scale, self.assumedSRGB)
                    }
                }
            } catch {
                let aborted = self.cancelled && (error as? CaptureFailure)?.code == Int32(SP_CANCELLED)
                self.teardown(error: aborted ? nil : error, message: aborted ? L10n.statusCancelled : error.localizedDescription)
            }
        }
    }

    func cancel() {
        guard active else { return }
        cancelled = true
        if saving {
            segmentTicket?.cancel()
            return
        }
        teardown(error: nil, message: L10n.statusCancelled)
    }

    private func teardown(error: Error?, message: String) {
        active = false
        stopSampling()
        let activePanel = picker
        picker = nil
        activePanel?.cancel(nil)
        borderPanel?.detach()
        borderPanel = nil
        controlPanel?.detach()
        controlPanel = nil
        if let token = scrollTicket ?? segmentTicket {
            token.cancel()
            retire(token)
        }
        scrollTicket = nil
        segmentTicket = nil
        worker.submit { _ = try? $0.get().scrollClose() }
        if total > 1 && committed < total {
            let reason = error?.localizedDescription ?? L10n.statusCancelled
            let summary = L10n.scrollPartialSaveSummary(committed: committed, total: total, reason: reason)
            onComplete(NSError(domain: "SightParcel.Scroll", code: 1,
                               userInfo: [NSLocalizedDescriptionKey: summary]), summary)
        } else {
            onComplete(error, message)
        }
    }

    private func retire(_ token: Ticket) {
        worker.submit { _ = try? $0.get().end(token) }
    }
}
