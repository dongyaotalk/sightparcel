import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

enum ScrollOutputAction {
    case review, copy, savePng, saveCapart, edit, pin
}

enum ScrollPrecheckResult {
    case ok(ScreenCapture.RegionTarget)
    case rejected(String)
}

struct ScrollFailure: LocalizedError {
    let code: Int32
    let message: String
    var errorDescription: String? { message }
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
        let needV = Int(ceil(ScrollControlPanel.compactSize.height + 20))
        let needH = Int(ceil(ScrollControlPanel.compactSize.width + 20))
        guard ScrollControlPanel.layout(for: target.appKitScreenRect, within: screen) != nil else {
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

// Bounded vertical thumbnail strip with a current-viewport band and small
// segment ticks. Only a 64 x 48 thumbnail is retained; no full-size preview
// is allocated during capture.
final class ScrollPreviewStripView: NSView {
    let compact: Bool
    private(set) var thumbnailData: Data?
    private(set) var activeHeight = 0
    private(set) var viewportHeight = 0
    private(set) var completedSegments = 0
    private var thumbnail: CGImage?

    init(compact: Bool) {
        self.compact = compact
        super.init(frame: .zero)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L10n.scrollStripAccessibility)
    }

    required init?(coder: NSCoder) { nil }

    func update(thumbnail data: Data?, activeHeight: Int, viewportHeight: Int, completedSegments: Int) {
        self.activeHeight = max(0, activeHeight)
        self.viewportHeight = max(0, viewportHeight)
        self.completedSegments = max(0, completedSegments)
        if let data {
            // Copy out of the Rust-ledger Data so AppKit image providers never
            // keep a capture lease alive after the controller hands off.
            let copy = data.withUnsafeBytes { Data($0) }
            thumbnailData = copy
            if let image = Self.decodeThumbnail(copy) {
                thumbnail = image
            }
        }
        needsDisplay = true
    }

    func clear() {
        thumbnailData = nil
        thumbnail = nil
        activeHeight = 0
        viewportHeight = 0
        completedSegments = 0
        needsDisplay = true
    }

    static func decodeThumbnail(_ data: Data) -> CGImage? {
        guard data.count == 64 * 48 * 4,
              let provider = CGDataProvider(data: data as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(
            width: 64, height: 48, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 256, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    // Conservative viewport band anchored at the bottom of the active segment.
    // It is clamped to at least 3 points so it stays visible in thin strips.
    func viewportBand(for bounds: CGRect) -> CGRect {
        let inner = bounds.insetBy(dx: 1, dy: 1)
        guard inner.width > 0, inner.height > 0 else { return .zero }
        guard activeHeight > 0, viewportHeight > 0 else {
            return CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: min(3, inner.height))
        }
        let fraction = min(1.0, max(0.0, CGFloat(viewportHeight) / CGFloat(activeHeight)))
        let height = min(inner.height, max(3, inner.height * fraction))
        return CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        let outer = bounds.insetBy(dx: 0.5, dy: 0.5)
        let background = NSBezierPath(roundedRect: outer, xRadius: 4, yRadius: 4)
        NSColor(srgbRed: 0.09, green: 0.11, blue: 0.14, alpha: 1).setFill()
        background.fill()
        let inner = bounds.insetBy(dx: 1, dy: 1)
        if let thumbnail, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            ctx.clip(to: inner)
            ctx.interpolationQuality = .none
            ctx.draw(thumbnail, in: inner)
            ctx.restoreGState()
        }
        // Completed segment notches on the left edge.
        let total = completedSegments + 1
        if total > 1 {
            let step = inner.height / CGFloat(total)
            NSColor(srgbRed: 0.06, green: 0.73, blue: 0.51, alpha: 0.9).setFill()
            for i in 1..<total {
                let y = inner.minY + step * CGFloat(i)
                CGRect(x: inner.minX, y: y - 0.5, width: min(6, inner.width), height: 1).fill()
            }
        }
        let band = viewportBand(for: bounds)
        let accent = NSColor(srgbRed: 0.25, green: 0.88, blue: 0.67, alpha: 1)
        accent.withAlphaComponent(0.20).setFill()
        band.fill()
        accent.setStroke()
        let outline = NSBezierPath(rect: band.insetBy(dx: 0.5, dy: 0.5))
        outline.lineWidth = 1.25
        outline.stroke()
    }
}

// Always-visible external control bar positioned strictly outside the captured rectangle.
final class ScrollControlPanel: NSPanel {
    struct Layout: Equatable {
        let rect: CGRect
        let compact: Bool
    }

    override var canBecomeKey: Bool { true }
    private let previewStrip: ScrollPreviewStripView
    private let indicator = NSTextField(labelWithString: "")
    let reviewButton: ToolbarActionButton
    private let finishCopyButton: ToolbarActionButton
    private let savePngButton: ToolbarActionButton
    private let saveCapartButton: ToolbarActionButton
    private let editButton: ToolbarActionButton
    private let pinButton: ToolbarActionButton
    private let stopButton: ToolbarActionButton
    private let surface: AdaptiveSurfaceView
    private var onAction: ((ScrollOutputAction) -> Void)?
    private var onCancel: (() -> Void)?
    private var previewData: Data?
    private var lastFrames = 0
    private var lastWidth = 0
    private var lastTotalHeight = 0
    private var lastViewportHeight = 0
    private var lastCompletedSegments = 0
    private var lastAssumed = false
    private var lastMinOverlapRows = 0

    static let panelSize = CGSize(width: 860, height: 56)
    static let compactSize = CGSize(width: 660, height: 56)
    let isCompactLayout: Bool

    var cancelButtonTitle: String { stopButton.baseLabel }
    var statusText: String { indicator.stringValue }
    var stripView: ScrollPreviewStripView { previewStrip }
    var totalSegmentsDisplayed: Int { lastCompletedSegments + 1 }
    var cumulativeHeightDisplayed: Int { lastTotalHeight }
    var viewportHeightDisplayed: Int { lastViewportHeight }
    var minOverlapDisplayed: Int { lastMinOverlapRows }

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

    static func layout(for selectionScreenRect: CGRect, within screenFrame: CGRect) -> Layout? {
        if let rect = placement(for: selectionScreenRect, within: screenFrame, size: panelSize) {
            return Layout(rect: rect, compact: false)
        }
        if let rect = placement(for: selectionScreenRect, within: screenFrame, size: compactSize) {
            return Layout(rect: rect, compact: true)
        }
        return nil
    }

    init?(
        selectionScreenRect: CGRect,
        screenFrame: CGRect,
        onAction: @escaping (ScrollOutputAction) -> Void,
        onCancel: @escaping () -> Void
    ) {
        guard let layout = Self.layout(for: selectionScreenRect, within: screenFrame) else {
            return nil
        }
        let rect = layout.rect
        isCompactLayout = layout.compact
        self.onAction = onAction
        self.onCancel = onCancel
        previewStrip = ScrollPreviewStripView(compact: layout.compact)
        reviewButton = ToolbarActionButton(id: "scroll.review", icon: .reviewShare, title: L10n.scrollReviewButton, showTitle: true, target: nil, action: nil)
        finishCopyButton = ToolbarActionButton(id: "scroll.copy", icon: .copy, title: L10n.actionCopy, showTitle: true, role: .primaryCopy, target: nil, action: nil)
        savePngButton = ToolbarActionButton(id: "scroll.savePng", icon: .savePng, title: L10n.actionSavePng, showTitle: true, target: nil, action: nil)
        saveCapartButton = ToolbarActionButton(id: "scroll.saveCapart", icon: .editableCopy, title: L10n.scrollActionSaveCapart, showTitle: !layout.compact, target: nil, action: nil)
        editButton = ToolbarActionButton(id: "scroll.edit", icon: .annotate, title: L10n.actionAnnotate, showTitle: !layout.compact, target: nil, action: nil)
        pinButton = ToolbarActionButton(id: "scroll.pin", icon: .pin, title: L10n.actionPin, showTitle: !layout.compact, target: nil, action: nil)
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

        reviewButton.target = self
        reviewButton.action = #selector(reviewClicked)
        reviewButton.toolTip = L10n.tooltip(L10n.scrollReviewButton, reason: L10n.scrollReviewTooltip)
        reviewButton.setAccessibilityLabel(L10n.scrollReviewButton)
        reviewButton.setAccessibilityHelp(L10n.scrollReviewTooltip)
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
        for (button, title) in [
            (finishCopyButton, L10n.actionCopy), (savePngButton, L10n.actionSavePng),
            (saveCapartButton, L10n.scrollActionSaveCapart), (editButton, L10n.actionAnnotate),
            (pinButton, L10n.actionPin),
        ] {
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        for button in [reviewButton, stopButton] {
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        indicator.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        indicator.textColor = .labelColor
        indicator.lineBreakMode = .byTruncatingTail
        indicator.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        indicator.setContentHuggingPriority(.defaultLow, for: .horizontal)
        indicator.maximumNumberOfLines = 2
        indicator.stringValue = L10n.scrollStartingStatus

        previewStrip.setContentCompressionResistancePriority(.required, for: .horizontal)
        previewStrip.widthAnchor.constraint(equalToConstant: layout.compact ? 18 : 30).isActive = true
        previewStrip.heightAnchor.constraint(equalToConstant: layout.compact ? 38 : 40).isActive = true
        previewStrip.toolTip = L10n.scrollPreviewAccessibility
        let stack = NSStackView(views: [
            previewStrip, indicator,
            ToolbarDividerView(),
            reviewButton,
            ToolbarDividerView(),
            editButton, pinButton, saveCapartButton, savePngButton, finishCopyButton,
            ToolbarDividerView(),
            stopButton,
        ])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = layout.compact ? 4 : 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: layout.compact ? 7 : 10, bottom: 6, right: layout.compact ? 7 : 10)
        surface.cornerRadius = 11
        surface.borderAccent = NSColor(srgbRed: 0.06, green: 0.73, blue: 0.51, alpha: 0.85)
        stack.frame = CGRect(origin: .zero, size: rect.size)
        stack.autoresizingMask = [.width, .height]
        surface.addSubview(stack)
        contentView = surface
        applyStatus()
        setControlsEnabled(false)
    }

    func updatePreview(_ data: Data) {
        previewData = data.withUnsafeBytes { Data($0) }
        previewStrip.update(thumbnail: previewData, activeHeight: lastTotalHeight,
                            viewportHeight: lastViewportHeight,
                            completedSegments: lastCompletedSegments)
    }

    func update(
        frames: Int, width: Int, height: Int, segments: Int, assumed: Bool,
        totalHeight: Int = 0, viewportHeight: Int = 0, minOverlapRows: Int = 0
    ) {
        lastFrames = frames
        lastWidth = width
        lastTotalHeight = max(height, totalHeight > 0 ? totalHeight : height)
        lastViewportHeight = max(0, viewportHeight > 0 ? viewportHeight : height)
        lastCompletedSegments = max(0, segments)
        lastAssumed = assumed
        lastMinOverlapRows = max(0, minOverlapRows)
        previewStrip.update(thumbnail: previewData, activeHeight: lastTotalHeight,
                            viewportHeight: lastViewportHeight,
                            completedSegments: lastCompletedSegments)
        applyStatus()
    }

    private func applyStatus() {
        let text = L10n.scrollProgressStatus(
            frames: lastFrames, width: lastWidth, height: lastTotalHeight,
            segments: lastCompletedSegments, assumed: lastAssumed,
            totalHeight: lastTotalHeight, viewportHeight: lastViewportHeight,
            minOverlapRows: lastMinOverlapRows
        )
        indicator.stringValue = text
        indicator.toolTip = text
        indicator.setAccessibilityLabel(L10n.scrollPreviewAccessibility)
        indicator.setAccessibilityValue(text)
        let total = lastCompletedSegments + 1
        let accessibility = L10n.scrollStripAccessibilityValue(
            height: lastTotalHeight, segments: total,
            viewport: lastViewportHeight, overlap: lastMinOverlapRows
        )
        previewStrip.setAccessibilityValue(accessibility)
        previewStrip.toolTip = accessibility
    }

    func showSaving(part: Int? = nil, total: Int? = nil) {
        if let part, let total {
            indicator.stringValue = L10n.scrollSavingPart(current: part, total: total)
        } else {
            indicator.stringValue = L10n.statusFinishing
        }
    }

    func setControlsEnabled(_ enabled: Bool, single: Bool = true) {
        reviewButton.isEnabled = enabled
        for button in [finishCopyButton, savePngButton, saveCapartButton, editButton, pinButton] {
            let allowed = enabled && (single || button === savePngButton || button === saveCapartButton)
            button.isEnabled = allowed
            if !allowed && enabled && !single {
                button.applyContent(title: button.baseLabel, reason: L10n.scrollSplitUseSave)
            } else {
                button.applyContent(title: button.baseLabel)
            }
        }
    }

    func detach() {
        onAction = nil
        onCancel = nil
        previewData = nil
        previewStrip.clear()
        orderOut(nil)
        contentView = nil
        close()
    }

    @objc private func reviewClicked() { onAction?(.review) }
    @objc private func copyClicked() { onAction?(.copy) }
    @objc private func savePngClicked() { onAction?(.savePng) }
    @objc private func saveCapartClicked() { onAction?(.saveCapart) }
    @objc private func editClicked() { onAction?(.edit) }
    @objc private func pinClicked() { onAction?(.pin) }
    @objc private func stopClicked() { onCancel?() }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

final class ScrollPreviewImageView: NSView {
    var cgImage: CGImage? {
        didSet { needsDisplay = true }
    }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        guard let cgImage, let ctx = NSGraphicsContext.current?.cgContext,
              !bounds.isEmpty else { return }
        let scale = min(bounds.width / CGFloat(cgImage.width), bounds.height / CGFloat(cgImage.height))
        let w = CGFloat(cgImage.width) * scale
        let h = CGFloat(cgImage.height) * scale
        let box = CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        ctx.interpolationQuality = .none
        ctx.draw(cgImage, in: box)
    }
}

struct ScrollReviewInfo: Equatable {
    let totalSegments: Int
    let segmentIndex: Int
    let width: Int
    let height: Int
    let totalHeight: Int
    let viewportHeight: Int
    let minOverlapRows: Int
    let assumedSRGB: Bool
    let confidenceBp: Int
}

// Bounded review window shown only after a valid scroll result has finished.
// It never writes files or the pasteboard; an explicit button action is required.
final class ScrollReviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    let info: ScrollReviewInfo
    let previewView = ScrollPreviewImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let dimensionsLabel = NSTextField(labelWithString: "")
    let totalHeightLabel = NSTextField(labelWithString: "")
    let viewportLabel = NSTextField(labelWithString: "")
    let segmentsLabel = NSTextField(labelWithString: "")
    let overlapLabel = NSTextField(labelWithString: "")
    let noteLabel = NSTextField(wrappingLabelWithString: "")
    let copyButton: ToolbarActionButton
    let savePngButton: ToolbarActionButton
    let saveCapartButton: ToolbarActionButton
    let editButton: ToolbarActionButton
    let pinButton: ToolbarActionButton
    let cancelButton: ToolbarActionButton
    private let surface: AdaptiveSurfaceView
    private var previewData: Data?
    private var previewImage: CGImage?
    private var onAction: ((ScrollOutputAction) -> Void)?
    private var onCancel: (() -> Void)?

    static let preferredWidth: CGFloat = 580

    static func panelSize(info: ScrollReviewInfo, preview: ScrollReviewPreview, screenFrame: CGRect) -> CGSize {
        let availableHeight = max(240, screenFrame.insetBy(dx: 8, dy: 8).height)
        let height = min(availableHeight, max(320, min(500, CGFloat(preview.height) + 138)))
        let availableWidth = max(320, screenFrame.insetBy(dx: 8, dy: 8).width)
        return CGSize(width: min(availableWidth, preferredWidth), height: height)
    }

    static func placement(
        size: CGSize,
        selectionRect: CGRect,
        anchor: CGRect?,
        screenFrame: CGRect
    ) -> CGRect? {
        let safe = screenFrame.insetBy(dx: 8, dy: 8)
        guard safe.width >= size.width, safe.height >= size.height else { return nil }
        let clamp: (CGRect) -> CGRect = { rect in
            CGRect(
                x: min(max(rect.minX, safe.minX), safe.maxX - size.width),
                y: min(max(rect.minY, safe.minY), safe.maxY - size.height),
                width: size.width, height: size.height
            )
        }
        let base = anchor ?? selectionRect
        let centeredX = base.midX - size.width / 2
        let gap: CGFloat = 12
        let candidates = [
            CGRect(x: centeredX, y: base.minY - size.height - gap, width: size.width, height: size.height),
            CGRect(x: centeredX, y: base.maxY + gap, width: size.width, height: size.height),
            CGRect(x: base.maxX + gap, y: base.midY - size.height / 2, width: size.width, height: size.height),
            CGRect(x: base.minX - size.width - gap, y: base.midY - size.height / 2, width: size.width, height: size.height),
        ]
        for rect in candidates where safe.contains(rect) && !rect.intersects(selectionRect) {
            return rect
        }
        // Capture is stopped before review appears; fall back to a bounded,
        // screen-clamped panel if no adjacent outside space fits it.
        return clamp(CGRect(x: centeredX, y: selectionRect.midY - size.height / 2,
                            width: size.width, height: size.height))
    }

    init?(
        info: ScrollReviewInfo,
        preview: ScrollReviewPreview,
        selectionRect: CGRect,
        anchor: CGRect?,
        screenFrame: CGRect,
        onAction: @escaping (ScrollOutputAction) -> Void,
        onCancel: @escaping () -> Void
    ) {
        let size = Self.panelSize(info: info, preview: preview, screenFrame: screenFrame)
        guard let rect = Self.placement(size: size, selectionRect: selectionRect, anchor: anchor, screenFrame: screenFrame) else {
            return nil
        }
        self.info = info
        self.onAction = onAction
        self.onCancel = onCancel
        copyButton = ToolbarActionButton(id: "scroll.review.copy", icon: .copy, title: L10n.actionCopy, showTitle: true, role: .primaryCopy, target: nil, action: nil)
        savePngButton = ToolbarActionButton(id: "scroll.review.savePng", icon: .savePng, title: L10n.actionSavePng, showTitle: true, target: nil, action: nil)
        saveCapartButton = ToolbarActionButton(id: "scroll.review.saveCapart", icon: .editableCopy, title: L10n.scrollActionSaveCapart, showTitle: true, target: nil, action: nil)
        editButton = ToolbarActionButton(id: "scroll.review.edit", icon: .annotate, title: L10n.actionAnnotate, showTitle: true, target: nil, action: nil)
        pinButton = ToolbarActionButton(id: "scroll.review.pin", icon: .pin, title: L10n.actionPin, showTitle: true, target: nil, action: nil)
        cancelButton = ToolbarActionButton(id: "scroll.review.cancel", icon: .cancelScroll, title: L10n.scrollCancelButton, showTitle: true, shortcut: "Esc", role: .cancelAction, target: nil, action: nil)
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
        surface.cornerRadius = 12
        surface.borderAccent = NSColor(srgbRed: 0.06, green: 0.73, blue: 0.51, alpha: 0.9)

        copyButton.target = self; copyButton.action = #selector(copyClicked)
        savePngButton.target = self; savePngButton.action = #selector(savePngClicked)
        saveCapartButton.target = self; saveCapartButton.action = #selector(saveCapartClicked)
        editButton.target = self; editButton.action = #selector(editClicked)
        pinButton.target = self; pinButton.action = #selector(pinClicked)
        cancelButton.target = self; cancelButton.action = #selector(cancelClicked)
        cancelButton.toolTip = L10n.tooltip(L10n.scrollCancelButton, shortcut: "Esc", reason: L10n.scrollCancelTooltip)
        for button in [copyButton, savePngButton, saveCapartButton, editButton, pinButton] {
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        let copied = preview.rgba.withUnsafeBytes { Data($0) }
        let bounded = ScrollReviewPreview(
            sourceWidth: preview.sourceWidth, sourceHeight: preview.sourceHeight,
            width: preview.width, height: preview.height, rgba: copied
        )
        previewData = bounded.rgba
        previewPixelSize = try? PixelSize(bounded.width, bounded.height)
        previewImage = Self.makeImage(bounded)
        previewView.cgImage = previewImage
        previewView.setAccessibilityLabel(L10n.scrollPreviewAccessibility)
        let maxPreviewWidth = min(240, Int(size.width - 300))
        let maxPreviewHeight = max(80, Int(size.height - 150))
        if let image = previewImage {
            let imageW = CGFloat(image.width)
            let imageH = CGFloat(image.height)
            let w = min(imageW, CGFloat(max(80, maxPreviewWidth)))
            let h = min(imageH, CGFloat(max(80, maxPreviewHeight)))
            let ratio = min(w / max(1, imageW), h / max(1, imageH))
            previewView.widthAnchor.constraint(equalToConstant: max(1, imageW * ratio)).isActive = true
            previewView.heightAnchor.constraint(equalToConstant: max(1, imageH * ratio)).isActive = true
        }

        titleLabel.stringValue = L10n.scrollReviewTitle
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        dimensionsLabel.stringValue = L10n.scrollReviewDimensions(info.width, info.height)
        dimensionsLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        totalHeightLabel.stringValue = L10n.scrollReviewTotalHeight(info.totalHeight)
        totalHeightLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        viewportLabel.stringValue = L10n.scrollReviewViewport(width: info.width, height: info.viewportHeight)
        viewportLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        segmentsLabel.stringValue = L10n.scrollReviewSegments(current: info.segmentIndex, total: info.totalSegments)
        segmentsLabel.font = .systemFont(ofSize: 12, weight: .medium)
        if info.totalSegments > 1 {
            overlapLabel.stringValue = L10n.scrollReviewOverlap(info.minOverlapRows)
            overlapLabel.isHidden = false
        } else {
            overlapLabel.stringValue = ""
            overlapLabel.isHidden = true
        }
        overlapLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        noteLabel.stringValue = info.totalSegments > 1
            ? L10n.scrollReviewMultiOnlySave + "\n" + L10n.scrollReviewNoOutput
            : L10n.scrollReviewSinglePartTitle + "\n" + L10n.scrollReviewNoOutput
        noteLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        noteLabel.textColor = .secondaryLabelColor
        for label in [dimensionsLabel, totalHeightLabel, viewportLabel, segmentsLabel, overlapLabel] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 2
        }

        let infoStack = NSStackView(views: [
            dimensionsLabel, totalHeightLabel, viewportLabel, segmentsLabel, overlapLabel, noteLabel
        ])
        infoStack.orientation = .vertical
        infoStack.alignment = .leading
        infoStack.spacing = 6
        infoStack.translatesAutoresizingMaskIntoConstraints = false
        infoStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        previewView.translatesAutoresizingMaskIntoConstraints = false
        let previewBox = NSView()
        previewBox.translatesAutoresizingMaskIntoConstraints = false
        previewBox.wantsLayer = true
        previewBox.layer?.cornerRadius = 7
        previewBox.layer?.backgroundColor = NSColor(srgbRed: 0.09, green: 0.11, blue: 0.14, alpha: 1).cgColor
        previewBox.addSubview(previewView)
        NSLayoutConstraint.activate([
            previewView.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 6),
            previewView.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor, constant: -6),
            previewView.topAnchor.constraint(equalTo: previewBox.topAnchor, constant: 6),
            previewView.bottomAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: -6),
        ])

        let body = NSStackView(views: [previewBox, infoStack])
        body.orientation = .horizontal
        body.alignment = .top
        body.spacing = 14
        body.translatesAutoresizingMaskIntoConstraints = false
        let buttons = NSStackView(views: [copyButton, savePngButton, saveCapartButton, editButton, pinButton, cancelButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 6
        buttons.translatesAutoresizingMaskIntoConstraints = false
        for button in [copyButton, savePngButton, saveCapartButton, editButton, pinButton, cancelButton] {
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let root = NSStackView(views: [titleLabel, body, buttons])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            root.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14),
            root.topAnchor.constraint(equalTo: surface.topAnchor, constant: 12),
            root.bottomAnchor.constraint(lessThanOrEqualTo: surface.bottomAnchor, constant: -12),
            buttons.widthAnchor.constraint(lessThanOrEqualToConstant: size.width - 28),
        ])
        contentView = surface
        applyControlAvailability()
    }

    required init?(coder: NSCoder) { nil }

    private static func makeImage(_ preview: ScrollReviewPreview) -> CGImage? {
        guard preview.width > 0, preview.height > 0,
              preview.rgba.count == preview.width * preview.height * 4,
              let provider = CGDataProvider(data: preview.rgba as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                width: preview.width, height: preview.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: preview.width * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        return image
    }

    private func applyControlAvailability() {
        let single = info.totalSegments == 1
        copyButton.isEnabled = single
        editButton.isEnabled = single
        pinButton.isEnabled = single
        if !single {
            for button in [copyButton, editButton, pinButton] {
                button.applyContent(title: button.baseLabel, reason: L10n.scrollReviewMultiOnlySave)
                button.toolTip = L10n.tooltip(button.baseLabel, reason: L10n.scrollReviewMultiOnlySave)
            }
        }
        savePngButton.isEnabled = true
        saveCapartButton.isEnabled = true
        cancelButton.isEnabled = true
    }

    private(set) var previewPixelSize: PixelSize?
    var hasPreview: Bool { previewData != nil && previewImage != nil }
    var previewByteCount: Int { previewData?.count ?? 0 }

    func detach() {
        onAction = nil
        onCancel = nil
        previewView.cgImage = nil
        previewImage = nil
        previewData = nil
        orderOut(nil)
        contentView = nil
        close()
    }

    @objc private func copyClicked() { onAction?(.copy) }
    @objc private func savePngClicked() { onAction?(.savePng) }
    @objc private func saveCapartClicked() { onAction?(.saveCapart) }
    @objc private func editClicked() { onAction?(.edit) }
    @objc private func pinClicked() { onAction?(.pin) }
    @objc private func cancelClicked() { onCancel?() }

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
    private let pasteboard: NSPasteboard

    private(set) var borderPanel: ScrollBorderPanel?
    private(set) var controlPanel: ScrollControlPanel?
    private(set) var reviewPanel: ScrollReviewPanel?
    private(set) var reviewState: ScrollReviewInfo?
    private var stream: ScreenCapture.RegionStream?
    private var watchdog: Timer?
    private var spaceObserver: NSObjectProtocol?
    private var sampleColor: DisplayColor?
    private var hasMotion = false
    private var pendingFinish: (ScrollOutputAction, URL?)?
    private var segmentTicket: Ticket?
    private var reviewTicket: Ticket?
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
    private var reviewOpen = false
    private var startedStitch = false
    private var assumedSRGB = false
    private var consecutiveUnchanged = 0
    private var sampleTicks = 0
    private var lastMotionTime = ProcessInfo.processInfo.systemUptime
    private var currentInterval: TimeInterval = activeInterval
    private var maxSegmentRowsLimit: UInt32 = 0
    private var viewportHeight = 0
    private var minOverlapRows: UInt32 = 24
    private var observedCompletedSegments = 0
    private var cumulativeCompletedHeight = 0
    private var lastActiveHeight = 0
    private var cumulativeTotalHeight = 0

    #if DEVICE_TRIALS
    var onProgress: ((ScrollProgress, UInt64, UInt64) -> Void)?
    var onSampleAttempt: (() -> Void)?
    var onRawSample: ((Data, PixelSize) -> Void)?
    var cancelAfterFirstSavedSegment = false
    private var syntheticFrames: [Data]?
    private var syntheticWidth = 0
    private var syntheticHeight = 0
    private var syntheticColor: DisplayColor = .verifiedSrgb
    private var syntheticAssumedSRGB = false
    private var syntheticNextIndex = 0
    private var syntheticMaxSampleTicks: Int?
    #endif

    var isActiveForTest: Bool { active }
    var isReviewOpenForTest: Bool { reviewOpen }

    init?(
        target: ScreenCapture.RegionTarget,
        topology: DisplayTopology,
        worker: CaptureWorker,
        pasteboard: NSPasteboard = .general,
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
        self.pasteboard = pasteboard
        self.isPermissionAllowed = isPermissionAllowed
        self.nextTicket = nextTicket
        self.onStatus = onStatus
        self.onEdit = onEdit
        self.onPin = onPin
        self.onComplete = onComplete
        self.viewportHeight = target.pixelSize.height
        self.minOverlapRows = UInt32(max(24, target.pixelSize.height / 4))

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
        cancelled = false
        saving = false
        finishing = false
        reviewOpen = false
        samplingPaused = false
        maxSegmentRowsLimit = maxSegmentRows
        lastMotionTime = ProcessInfo.processInfo.systemUptime
        startedStitch = false
        hasMotion = false
        observedCompletedSegments = 0
        cumulativeCompletedHeight = 0
        lastActiveHeight = 0
        cumulativeTotalHeight = 0
        total = 0
        committed = 0
        borderPanel?.orderFrontRegardless()
        controlPanel?.setControlsEnabled(false)
        controlPanel?.orderFrontRegardless()
        onStatus(L10n.statusScrolling)

        #if DEVICE_TRIALS
        if syntheticFrames != nil {
            worker.enqueue({ try $0.begin(gen, epoch: ep) }) { [weak self] res in
                guard let self else { return }
                guard self.active else {
                    if case .success(let late) = res { self.retire(late) }
                    return
                }
                do {
                    let ticket = try res.get()
                    self.scrollTicket = ticket
                    self.scheduleNextSample(after: 0, maxSegmentRows: maxSegmentRows)
                } catch {
                    self.teardown(error: error, message: error.localizedDescription)
                }
            }
            return
        }
        #endif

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
    func startSynthetic(
        frames: [Data],
        width: Int,
        height: Int,
        maxSegmentRows: UInt32 = 0,
        maxSampleTicks: Int? = nil,
        color: DisplayColor = .verifiedSrgb,
        assumedSRGB: Bool = false
    ) {
        guard !active, !frames.isEmpty, width >= 32, height >= 32 else {
            teardown(error: CaptureFailure(Int32(SP_INVALID)), message: L10n.scrollUnavailable)
            return
        }
        syntheticFrames = frames
        syntheticWidth = width
        syntheticHeight = height
        syntheticColor = color
        syntheticAssumedSRGB = assumedSRGB
        syntheticNextIndex = 0
        syntheticMaxSampleTicks = maxSampleTicks
        viewportHeight = height
        minOverlapRows = UInt32(max(24, height / 4))
        start(maxSegmentRows: maxSegmentRows)
    }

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
        guard active, !finishing, !sampling, !samplingPaused, let ticket = scrollTicket, let _ = borderPanel else { return }
        #if DEVICE_TRIALS
        if syntheticFrames != nil {
            let limit = syntheticMaxSampleTicks ?? Self.maxSampleTicks
            if sampleTicks >= limit || ProcessInfo.processInfo.systemUptime - lastMotionTime >= Self.maxIdleSeconds {
                teardown(error: ScrollFailure(code: Int32(SP_LIMIT), message: L10n.scrollLimitReached),
                         message: L10n.scrollLimitReached)
                return
            }
            guard controlPanel?.isVisible == true, borderPanel?.isVisible == true else {
                cancel()
                return
            }
            sampling = true
            sampleTicks += 1
            onSampleAttempt?()
            let frames = syntheticFrames ?? []
            let index = min(syntheticNextIndex, max(0, frames.count - 1))
            syntheticNextIndex += 1
            guard !frames.isEmpty, let size = try? PixelSize(syntheticWidth, syntheticHeight) else {
                sampling = false
                teardown(error: CaptureFailure(Int32(SP_INVALID)), message: L10n.scrollUnavailable)
                return
            }
            handleRawSample(
                rgba: frames[index], width: size.width, height: size.height,
                color: syntheticColor, assumedSRGB: syntheticAssumedSRGB, ticket: ticket
            )
            return
        }
        #endif
        guard let stream else { return }
        if sampleTicks >= Self.maxSampleTicks || ProcessInfo.processInfo.systemUptime - lastMotionTime >= Self.maxIdleSeconds {
            teardown(error: ScrollFailure(code: Int32(SP_LIMIT), message: L10n.scrollLimitReached),
                     message: L10n.scrollLimitReached)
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
        let tStart = DispatchTime.now().uptimeNanoseconds / 1000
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
                    self.handleRawSample(
                        rgba: sample.rgba, width: sample.size.width, height: sample.size.height,
                        color: sample.color, assumedSRGB: sample.assumedSRGB, ticket: ticket, tStart: tStart
                    )
                } catch {
                    self.sampling = false
                    self.teardown(error: error, message: error.localizedDescription)
                }
            }
        }
    }

    private func handleRawSample(
        rgba: Data, width: Int, height: Int, color: DisplayColor,
        assumedSRGB sampleAssumed: Bool, ticket: Ticket,
        tStart: UInt64? = nil
    ) {
        let isFirst = !startedStitch
        if isFirst {
            self.assumedSRGB = sampleAssumed
            self.sampleColor = color
        }
        guard self.sampleColor == color else {
            self.sampling = false
            self.teardown(error: ScreenError.color, message: ScreenError.color.localizedDescription)
            return
        }
        #if DEVICE_TRIALS
        if let size = try? PixelSize(width, height) { self.onRawSample?(rgba, size) }
        let sampleStart = tStart ?? (DispatchTime.now().uptimeNanoseconds / 1000)
        #endif
        let overlap = minOverlapRows
        let maxRows = maxSegmentRowsLimit
        var handoff: Data? = rgba
        self.worker.enqueue({ bridge -> (ScrollProgress, Data?) in
            guard let rgba = handoff else { throw ScreenError.frame }
            defer { handoff = nil }
            if isFirst {
                try bridge.scrollStart(
                    ticket,
                    width: width,
                    height: height,
                    color: color,
                    minOverlapRows: overlap,
                    maxSegmentRows: maxRows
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
                self.recordProgress(progress)
                self.controlPanel?.update(
                    frames: progress.framesMerged,
                    width: progress.activeWidth,
                    height: progress.activeHeight,
                    segments: progress.completedSegments,
                    assumed: self.assumedSRGB,
                    totalHeight: self.cumulativeTotalHeight,
                    viewportHeight: self.viewportHeight,
                    minOverlapRows: Int(self.minOverlapRows)
                )
                if let preview { self.controlPanel?.updatePreview(preview) }
                self.startedStitch = true
                self.hasMotion = progress.framesMerged > 1 || progress.completedSegments > 0
                self.controlPanel?.setControlsEnabled(self.hasMotion && self.pendingFinish == nil, single: progress.completedSegments == 0)
                self.onStatus(L10n.scrollRunningSummary(
                    frames: progress.framesMerged,
                    width: progress.activeWidth,
                    height: progress.activeHeight
                ))
                if progress.step == .unchanged {
                    self.consecutiveUnchanged += 1
                    self.currentInterval = self.consecutiveUnchanged >= Self.idleThreshold
                        ? Self.idleInterval : Self.activeInterval
                } else {
                    self.consecutiveUnchanged = 0
                    self.lastMotionTime = ProcessInfo.processInfo.systemUptime
                    self.currentInterval = Self.activeInterval
                }
                #if DEVICE_TRIALS
                self.onProgress?(progress, sampleStart, tDone)
                if self.sampling || !self.active { return }
                #endif
                self.resumeOrFinish()
            } catch {
                self.teardown(error: error, message: error.localizedDescription)
            }
        }
    }

    private func recordProgress(_ progress: ScrollProgress) {
        if progress.completedSegments > observedCompletedSegments {
            let added = progress.completedSegments - observedCompletedSegments
            cumulativeCompletedHeight += lastActiveHeight * added
            observedCompletedSegments = progress.completedSegments
        }
        lastActiveHeight = progress.activeHeight
        cumulativeTotalHeight = cumulativeCompletedHeight + progress.activeHeight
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
        #if DEVICE_TRIALS
        let synthetic = syntheticFrames != nil
        #else
        let synthetic = false
        #endif
        if !synthetic {
            guard isPermissionAllowed(), (try? DisplayTopology.current()) == topology else {
                teardown(error: ScreenError.display, message: L10n.scrollDisplayChanged)
                return
            }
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
        guard active, !finishing, let ticket = scrollTicket else {
            cancel()
            return
        }
        #if DEVICE_TRIALS
        let synthetic = syntheticFrames != nil
        #else
        let synthetic = false
        #endif
        if !synthetic {
            guard isPermissionAllowed(), (try? DisplayTopology.current()) == topology else {
                cancel()
                return
            }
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
                if action == .review {
                    self.beginReview(totalSegments: totalSegments, firstSegmentInfo: finalInfo)
                    return
                }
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
                    case .review:
                        break
                    }
                }
            } catch {
                self.teardown(error: error, message: error.localizedDescription)
            }
        }
    }

    private func beginReview(totalSegments: Int, firstSegmentInfo: ScrollProgress) {
        guard active, !cancelled, let (gen, ep) = nextTicket() else {
            teardown(error: CaptureFailure(Int32(SP_STALE)), message: L10n.scrollNoSegment)
            return
        }
        worker.enqueue({ try $0.begin(gen, epoch: ep) }) { [weak self] res in
            guard let self else { return }
            guard self.active, !self.cancelled else {
                if case .success(let late) = res { self.retire(late) }
                return
            }
            do {
                let held = try res.get()
                self.reviewTicket = held
                self.worker.enqueue({ bridge -> (ScrollProgress, ScrollReviewPreview) in
                    try held.check()
                    let seg = try bridge.scrollPopSegment(held)
                    let preview = try bridge.scrollPreview(
                        held, width: seg.activeWidth, height: seg.activeHeight,
                        maxWidth: 240, maxHeight: 360
                    )
                    return (seg, preview)
                }) { [weak self] previewRes in
                    guard let self else { return }
                    guard self.active, !self.cancelled, self.reviewTicket === held else { return }
                    do {
                        let (seg, preview) = try previewRes.get()
                        let info = ScrollReviewInfo(
                            totalSegments: totalSegments,
                            segmentIndex: 1,
                            width: seg.activeWidth,
                            height: seg.activeHeight,
                            totalHeight: max(self.cumulativeTotalHeight, seg.activeHeight),
                            viewportHeight: self.viewportHeight,
                            minOverlapRows: Int(self.minOverlapRows),
                            assumedSRGB: self.assumedSRGB,
                            confidenceBp: max(seg.minConfidenceBp, firstSegmentInfo.minConfidenceBp)
                        )
                        let anchor = self.controlPanel?.frame
                        let screen = ScrollCapturePrecheck.usableScreenFrame(for: self.target.display)
                        guard let panel = ScrollReviewPanel(
                            info: info,
                            preview: preview,
                            selectionRect: self.target.appKitScreenRect,
                            anchor: anchor,
                            screenFrame: screen,
                            onAction: { [weak self] action in self?.chooseReview(action) },
                            onCancel: { [weak self] in self?.cancel() }
                        ) else { throw ScreenError.frame }
                        self.borderPanel?.detach()
                        self.borderPanel = nil
                        self.controlPanel?.detach()
                        self.controlPanel = nil
                        self.reviewState = info
                        self.reviewOpen = true
                        self.reviewPanel = panel
                        panel.orderFrontRegardless()
                        self.onStatus(L10n.scrollReviewStatus(
                            width: info.width, height: info.totalHeight, segments: totalSegments
                        ))
                    } catch {
                        self.teardown(error: error, message: error.localizedDescription)
                    }
                }
            } catch {
                self.teardown(error: error, message: error.localizedDescription)
            }
        }
    }

    func chooseReview(_ action: ScrollOutputAction, directURL: URL? = nil) {
        guard active, !cancelled, !saving, reviewOpen,
              let ticket = reviewTicket, let info = reviewState else { return }
        guard action == .copy || action == .savePng || action == .saveCapart
            || action == .edit || action == .pin else { return }
        guard info.totalSegments == 1 || action == .savePng || action == .saveCapart else { return }
        reviewPanel?.detach()
        reviewPanel = nil
        reviewOpen = false
        reviewState = nil
        controlPanel?.showSaving(part: 1, total: info.totalSegments)
        onStatus(info.totalSegments > 1
            ? L10n.scrollSavingPart(current: 1, total: info.totalSegments)
            : L10n.scrollFinalizing)
        switch action {
        case .savePng:
            promptSave(isCapart: false, totalSegments: info.totalSegments, heldTicket: ticket, directURL: directURL)
        case .saveCapart:
            promptSave(isCapart: true, totalSegments: info.totalSegments, heldTicket: ticket, directURL: directURL)
        case .copy, .edit, .pin:
            commitSegments(action: action, baseURL: nil, heldTicket: ticket)
        default:
            break
        }
    }

    private func promptSave(
        isCapart: Bool, totalSegments: Int, heldTicket: Ticket? = nil, directURL: URL? = nil
    ) {
        if let directURL {
            commitSegments(action: isCapart ? .saveCapart : .savePng, baseURL: directURL, heldTicket: heldTicket)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        if isCapart {
            panel.nameFieldStringValue = "ScrollCapture.capart"
            panel.message = L10n.scrollSaveMessage(
                isCapart: true, totalSegments: totalSegments, minOverlapRows: Int(minOverlapRows)
            )
        } else {
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "ScrollCapture.png"
            panel.message = L10n.scrollSaveMessage(
                isCapart: false, totalSegments: totalSegments, minOverlapRows: Int(minOverlapRows)
            )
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
                baseURL: url,
                heldTicket: heldTicket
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

    private func commitSegments(action: ScrollOutputAction, baseURL: URL?, heldTicket: Ticket? = nil) {
        guard active, !cancelled else {
            teardown(error: nil, message: L10n.statusCancelled)
            return
        }
        saving = true
        if let held = heldTicket {
            reviewTicket = nil
            segmentTicket = held
            publish(action, baseURL, held, alreadyPopped: true)
            return
        }
        guard let (gen, ep) = nextTicket() else {
            saving = false
            teardown(error: nil, message: L10n.statusCancelled)
            return
        }
        // Hand the token to the UI before starting preparation or publication.
        // Stop can race a file commit, so await its actual outcome before reporting.
        worker.enqueue({ try $0.begin(gen, epoch: ep) }) { res in
            do {
                let ticket = try res.get()
                self.segmentTicket = ticket
                if self.cancelled {
                    self.saving = false
                    self.teardown(error: nil, message: L10n.statusCancelled)
                    return
                }
                self.publish(action, baseURL, ticket, alreadyPopped: false)
            } catch {
                self.saving = false
                self.teardown(error: error, message: error.localizedDescription)
            }
        }
    }

    private func publish(
        _ action: ScrollOutputAction, _ baseURL: URL?, _ ticket: Ticket, alreadyPopped: Bool
    ) {
        let dest = baseURL.map {
            segmentURL(base: $0, index: committed, total: total, ext: action == .saveCapart ? "capart" : "png")
        }
        worker.enqueue({ bridge -> Data? in
            try ticket.check()
            if !alreadyPopped {
                _ = try bridge.scrollPopSegment(ticket)
            }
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
            case .edit, .pin, .review: break
            }
            return nil
        }) { result in
            self.saving = false
            do {
                var delivered: Data? = try result.get()
                switch action {
                case .savePng, .saveCapart:
                    self.committed += 1
                    self.retire(ticket)
                    self.segmentTicket = nil
                    #if DEVICE_TRIALS
                    if self.cancelAfterFirstSavedSegment && self.committed < self.total && !self.cancelled {
                        self.cancelled = true
                        self.teardown(error: nil, message: L10n.statusCancelled)
                        return
                    }
                    #endif
                    if self.committed < self.total && !self.cancelled {
                        self.controlPanel?.showSaving(part: self.committed + 1, total: self.total)
                        self.onStatus(L10n.scrollSavingPart(current: self.committed + 1, total: self.total))
                        self.commitSegments(action: action, baseURL: baseURL, heldTicket: nil)
                    } else {
                        self.teardown(error: nil, message: L10n.scrollSavedSegments(self.committed))
                    }
                case .copy:
                    guard !self.cancelled, var png = delivered else { self.cancel(); return }
                    delivered = nil
                    // NSPasteboard may retain its NSData argument. Copy out of the
                    // ledger-owned PNG before publishing so the capture budget is
                    // released even while the clipboard keeps the image.
                    let upload = png.withUnsafeBytes { Data($0) }
                    png = Data()
                    try Clipboard.publish(upload, ticket: ticket, to: self.pasteboard)
                    self.committed = 1
                    self.teardown(error: nil, message: L10n.scrollCopiedPng)
                case .edit, .pin:
                    guard !self.cancelled else { self.cancel(); return }
                    self.active = false
                    self.controlPanel?.detach()
                    self.controlPanel = nil
                    self.reviewPanel?.detach()
                    self.reviewPanel = nil
                    self.reviewState = nil
                    self.reviewOpen = false
                    self.segmentTicket = nil
                    if action == .edit {
                        self.onEdit(ticket, self.assumedSRGB)
                    } else {
                        let scale = CGFloat(self.target.display.size.width) / self.target.display.frame.width
                        self.onPin(ticket, self.target.appKitScreenRect.origin, scale, self.assumedSRGB)
                    }
                case .review:
                    break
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
        reviewPanel?.detach()
        reviewPanel = nil
        reviewOpen = false
        reviewState = nil
        if let token = scrollTicket ?? segmentTicket ?? reviewTicket {
            token.cancel()
            retire(token)
        }
        scrollTicket = nil
        segmentTicket = nil
        reviewTicket = nil
        #if DEVICE_TRIALS
        syntheticFrames = nil
        #endif
        worker.submit { _ = try? $0.get().scrollClose() }
        if total > 1 && committed < total && (committed > 0 || error != nil) {
            let reason = error?.localizedDescription ?? L10n.statusCancelled
            let summary = L10n.scrollPartialSaveSummary(
                committed: committed, total: total, reason: reason,
                minOverlapRows: Int(minOverlapRows)
            )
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
