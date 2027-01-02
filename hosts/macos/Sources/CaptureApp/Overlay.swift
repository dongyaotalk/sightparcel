import AppKit
import QuartzCore

enum Destination {
    case copy, save, edit, pin, scroll, copyHex, copyRgb
}

enum SelectionCursorRole: Equatable {
    case crosshair
    case move
    case moveActive
    case pointing
    case resizeEW
    case resizeNS
    case resizeNWSE
    case resizeNESW
}

enum SelectionToolbarDensity: Equatable {
    case regular
    case folded
    case compactDraggable
}

enum InlineHandle: Equatable {
    case start
    case end
    case corner(Int) // 0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left
}

enum InlineDragMode: Equatable {
    case move
    case handle(InlineHandle)
}

private struct PendingInlineDraft {
    let id: Int
    let annotation: InlineAnnotation
    let replacesIndex: Int?
}

private struct InlinePayload {
    let rgba: UInt32
    let width16: UInt32
    let start: InlinePoint
    let end: InlinePoint
    let points: [InlinePoint]
    let fillRGBA: UInt32?
    let aux: UInt32
    let text: String
    let maskData: Data?
    let maskWidth: Int
    let maskHeight: Int
    let uploadMask: Bool

    init(annotation: InlineAnnotation, uploadMask: Bool = false) {
        self.rgba = annotation.rgba
        self.width16 = annotation.width16
        self.start = annotation.start
        self.end = annotation.end
        self.points = annotation.points
        self.fillRGBA = annotation.fillRGBA
        self.aux = annotation.aux
        self.text = annotation.text
        self.maskData = annotation.maskData
        self.maskWidth = annotation.maskWidth
        self.maskHeight = annotation.maskHeight
        self.uploadMask = uploadMask
    }
}

private enum PendingInlineOp {
    case append(kind: InlineTool, payload: InlinePayload, draftID: Int)
    case replace(index: Int, kind: InlineTool, payload: InlinePayload, draftID: Int)
    case remove(index: Int)
    case undo
    case redo

    var draftID: Int? {
        switch self {
        case .append(_, _, let id), .replace(_, _, _, let id): return id
        case .remove, .undo, .redo: return nil
        }
    }
}

// Toolbar wrapper that lets buttons handle clicks normally while forwarding
// background/grip drags directly to SelectionView's non-modal drag state machine.
private final class SelectionToolbarContainer: AdaptiveSurfaceView {
    private(set) var actionButtons: [ToolbarActionButton] = []
    private(set) var colorBar: ColorSwatchBar?
    private(set) var widthBar: StrokeWidthBar?

    func registerButtons(_ buttons: [ToolbarActionButton]) {
        actionButtons = buttons
    }

    func registerProperties(color: ColorSwatchBar?, width: StrokeWidthBar?) {
        colorBar = color
        widthBar = width
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        for sub in subviews.reversed() {
            if let hit = sub.hitTest(local) {
                if hit is NSButton { return hit }
                var cur: NSView? = hit
                while let node = cur, node !== self {
                    if node is NSButton { return node }
                    cur = node.superview
                }
            }
        }
        return superview
    }
}

final class Overlay: NSPanel {
    override var canBecomeKey: Bool { true }
    private let canvas: SelectionView

    init(
        display: Display,
        frozen: Frozen,
        restorablePixels: CGRect? = nil,
        showsMagnifier: Bool = true,
        toolDefaults: ((Int) -> ToolStyle)? = nil,
        rememberToolStyles: Bool = true,
        onSetDefaultStyle: ((Int, ToolStyle) -> Void)? = nil,
        windowCandidates: [WindowCandidate] = [],
        scrollPrecheck: ((CGRect) -> String?)? = nil,
        openInline: ((CGRect, @escaping (Result<InlineSnapshot, Error>) -> Void) -> Void)? = nil,
        editInline: ((UInt64, Drawing, @escaping (Result<InlineSnapshot, Error>) -> Void) -> Void)? = nil,
        confirm: @escaping (CGRect, Destination) -> Void,
        confirmInline: ((CGRect, Destination) -> Void)? = nil,
        cancel: @escaping () -> Void
    ) {
        canvas = SelectionView(frame: CGRect(origin: .zero, size: display.frame.size))
        super.init(contentRect: display.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        // AppKit assigns the floating level when this flag changes.
        // Set the capture level afterwards so the frozen view stays on top.
        isFloatingPanel = true
        level = .screenSaver
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hasShadow = false
        animationBehavior = .none
        colorSpace = .sRGB
        canvas.install(
            frozen,
            scale: CGFloat(display.size.width) / display.frame.width,
            multiDisplayNote: display.totalDisplays > 1,
            restorablePixels: restorablePixels,
            showsMagnifier: showsMagnifier,
            toolDefaults: toolDefaults,
            rememberToolStyles: rememberToolStyles,
            onSetDefaultStyle: onSetDefaultStyle,
            windowCandidates: windowCandidates,
            scrollPrecheck: scrollPrecheck
        )
        canvas.confirm = confirm
        canvas.confirmInline = confirmInline
        canvas.inlineOpen = openInline
        canvas.inlineEdit = editInline
        canvas.cancel = cancel
        contentView = canvas
        #if DEVICE_TRIALS
        DeviceProbe.mark("panel")
        #endif
        makeKeyAndOrderFront(nil)
        makeFirstResponder(canvas)
        canvas.displayIfNeeded()
        displayIfNeeded()
        #if DEVICE_TRIALS
        DeviceProbe.mark("ordered")
        #endif
    }

    func showScrollNotice(_ message: String) {
        canvas.showScrollNotice(message)
    }

    func setWindowCandidates(_ candidates: [WindowCandidate]) {
        canvas.setWindowCandidates(candidates)
    }

    func inlineOutputFailed(_ message: String) {
        canvas.inlineOutputFailed(message)
    }

    func inlineOutputCancelled() {
        canvas.inlineOutputCancelled()
    }

    func detach() {
        orderOut(nil)
        canvas.reset()
        contentView = nil
        close()
    }
}

final class SelectionView: NSView {
    private enum Interaction {
        case creating(start: CGPoint, rollback: CGRect?)
        case resizing(handle: SelectionHandle, down: CGPoint, anchor: CGRect)
        case moving(down: CGPoint, anchor: CGRect, moved: Bool)
        case pressingPin(inside: Bool)
        case draggingToolbar(down: CGPoint, origin: CGPoint, previousManual: CGPoint?)
        case drawing(tool: InlineTool, start: InlinePoint, current: InlinePoint, points: [InlinePoint], opened: Bool)
        case draggingObject(index: Int, mode: InlineDragMode, original: InlineAnnotation, start: InlinePoint, current: InlinePoint)
    }

    private static let accentBlue = CGColor(srgbRed: 0.07, green: 0.48, blue: 0.95, alpha: 1.0)
    private static let badgeBlue = CGColor(srgbRed: 0.07, green: 0.45, blue: 0.93, alpha: 0.96)
    private static let handleHover = CGColor(srgbRed: 0.35, green: 0.72, blue: 1.0, alpha: 1.0)
    private static let pinButtonDiameter: CGFloat = 28
    private static let pinGap: CGFloat = 10
    private static let toolbarGap: CGFloat = 10
    private static let badgeGap: CGFloat = 8
    private static let edgeMargin: CGFloat = 8
    private static let loupePatchSide = 15
    private static let loupeCellSize: CGFloat = 8
    private static let loupeFooterHeight: CGFloat = 22
    private static let inlinePalette: [UInt32] = [
        0xff453aff, 0x007affff, 0x20b86bff, 0xffcc00ff, 0xffffffff, 0x16161aff
    ]
    private static let inlineBackground = CGColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 1.0)

    private static let nwseCursor: NSCursor = makeDiagonalCursor(nwse: true)
    private static let neswCursor: NSCursor = makeDiagonalCursor(nwse: false)

    private var frozen: Frozen?
    private var framePixelSize: PixelSize?
    private var frameAssumedSRGB = false
    private var viewScale: CGFloat = 1
    private var multiDisplayNote = false
    private var directPreview = false
    private var restorablePixels: CGRect?
    private var scrollPrecheck: ((CGRect) -> String?)?
    private var magnifierEnabled = true
    private var toolDefaultsProvider: ((Int) -> ToolStyle)?
    private var rememberToolStyles = true
    private var sessionToolStyles: [Int: ToolStyle] = [:]
    private var onSetDefaultStyle: ((Int, ToolStyle) -> Void)?
    private var windowCandidates: [WindowCandidate] = []
    private var windowCandidateIndex: Int?
    private var windowNoticeText: String?
    private var hasConfirmed = false
    private var inlineOutputInFlight = false
    private var deferredInlineOutput: Destination?
    #if DEVICE_TRIALS
    private(set) var hasDrawn = false
    #endif

    // Visual layers (all sublayers of view.layer; cleared cleanly on reset()).
    private let shade = CAShapeLayer()
    private let border = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    private let hoverHandleLayer = CAShapeLayer()
    private let badgeBgLayer = CALayer()
    private let badgeTextLayer = CATextLayer()
    private let pinControlLayer = CALayer()
    private let pinIconLayer = CAShapeLayer()
    private let loupeContainer = CALayer()
    private let loupeImageLayer = CALayer()
    private let loupeGridLayer = CAShapeLayer()
    private let loupeCrosshairLayer = CAShapeLayer()
    private let loupeFooterLayer = CATextLayer()
    private let noticeBgLayer = CALayer()
    private let noticeTextLayer = CATextLayer()
    private let inlinePreviewLayer = CALayer()
    private let inlineVectorLayer = CALayer()
    private let inlineHandlesLayer = CAShapeLayer()

    var confirm: ((CGRect, Destination) -> Void)?
    var confirmInline: ((CGRect, Destination) -> Void)?
    var inlineOpen: ((CGRect, @escaping (Result<InlineSnapshot, Error>) -> Void) -> Void)?
    var inlineEdit: ((UInt64, Drawing, @escaping (Result<InlineSnapshot, Error>) -> Void) -> Void)?
    var cancel: (() -> Void)?

    private var activeTool: InlineTool?
    private var colorIndex = 0
    private var widthIndex = 1
    private var inlineActive = false
    private var inlineOpening = false
    private var inlineReady = false
    private var inlineVersion: UInt64 = 0
    private var inlineAnnotations: [InlineAnnotation] = []
    private var inlineBaseImage: CGImage?
    private var inlinePreviewImage: CGImage?
    private var inlineCropWidth = 0
    private var inlineCropHeight = 0
    private var inlineUndoCount = 0
    private var inlineRedoCount = 0
    private var inlineBusy = false
    private var inlinePreviewStale = false
    private var inlineLastSnapshot: InlineSnapshot?
    private var pendingStepEditDraftID: Int?
    private var inlinePendingOps: [PendingInlineOp] = []
    private var pendingDrafts: [PendingInlineDraft] = []
    private var nextDraftID = 0
    private var liveDraft: InlineAnnotation?
    private var liveDraftReplacesIndex: Int?
    private var selectedAnnotationIndex: Int?
    private var inlineNoticeText: String?
    private var inlineTextField: NSTextField?
    private var inlineEditingTextIndex: Int?
    private var inlineEditingStepIndex: Int?
    private var inlineTextOrigin: InlinePoint = InlinePoint(x16: 0, y16: 0)
    private var pendingInlineClick: (tool: InlineTool, local: InlinePoint, clickCount: Int)?
    private static let inlineStepSidePx: Int64 = 44
    private static let inlineMosaicBlockPx: UInt32 = 12

    private var interaction: Interaction?
    private var hoverPoint: CGPoint?
    private var hoveredHandle: SelectionHandle?
    private var hoveringPin = false
    private var manualToolbarOrigin: CGPoint?
    private var toolbarContainer: SelectionToolbarContainer?
    private(set) var toolbarDensity: SelectionToolbarDensity = .regular
    private var toolbarIncludesPin = false

    private(set) var selectedPixels: CGRect?
    private(set) var dimensionBadgeFrame: CGRect = .zero
    private(set) var dimensionBadgeText: String = ""
    private(set) var pinButtonFrame: CGRect?
    private(set) var loupeFrame: CGRect?
    private(set) var noticeFrame: CGRect = .zero
    private(set) var noticeTextDisplayed: String?
    private(set) var scrollNoticeText: String?

    var selectedViewRect: CGRect? {
        guard let framePixelSize, let selectedPixels else { return nil }
        return framePixelSize.viewRect(forPixels: selectedPixels, in: bounds.size)
    }

    var toolbarFrame: CGRect? { toolbarContainer?.frame }
    var toolbarContainsPinButton: Bool { toolbarIncludesPin }
    var toolbarIsDraggable: Bool { toolbarDensity == .compactDraggable }
    var toolbarIsFolded: Bool { toolbarDensity == .folded }
    var toolbarActionIdentifiers: [String] { toolbarContainer?.actionButtons.map(\.actionIdentifier) ?? [] }
    var toolbarColorBar: ColorSwatchBar? { toolbarContainer?.colorBar }
    var toolbarWidthBar: StrokeWidthBar? { toolbarContainer?.widthBar }
    var inlineActiveForTest: Bool { inlineActive }
    var inlineReadyForTest: Bool { inlineReady }
    var inlineAnnotationsForTest: [InlineAnnotation] { inlineAnnotations }
    var inlineSelectedIndexForTest: Int? { selectedAnnotationIndex }
    var inlineNoticeForTest: String? { inlineNoticeText }
    var inlineHistoryCounts: (undo: Int, redo: Int) { (inlineUndoCount, inlineRedoCount) }
    var inlinePreviewImageForTest: CGImage? { inlinePreviewImage }
    var inlineBaseImageForTest: CGImage? { inlineBaseImage }
    var inlineEditorActiveForTest: Bool { inlineTextField != nil }
    var inlineVersionForTest: UInt64 { inlineVersion }
    var inlineEditorFieldForTest: NSTextField? { inlineTextField }
    var inlineEditorValueForTest: String? { inlineTextField?.stringValue }
    var inlineEditorAccessibilityLabelForTest: String? { inlineTextField?.accessibilityLabel() }
    var inlinePreviewStaleForTest: Bool { inlinePreviewStale }
    var inlinePreviewLayerHiddenForTest: Bool { inlinePreviewLayer.isHidden }
    var inlinePreviewLayerHasContentsForTest: Bool { inlinePreviewLayer.contents != nil }
    // Test seam: lets harnesses inject a preview installation failure after an accepted edit.
    var inlinePreviewBuilder: ((InlineSnapshot) throws -> CGImage)?

    func setWindowCandidates(_ candidates: [WindowCandidate]) {
        windowCandidates = candidates
        windowCandidateIndex = nil
        windowNoticeText = nil
        guard !inlineActive, !hasConfirmed, let frameSize = framePixelSize else { rebuildHUD(); return }
        // Never overwrite an in-progress gesture or a manual selection when metadata arrives late.
        if interaction == nil, selectedPixels == nil, let first = candidates.first {
            selectedPixels = frameSize.clampPixels(first.boundaryPixels)
            windowCandidateIndex = 0
            manualToolbarOrigin = nil
            windowNoticeText = L10n.windowCandidateProgress(1, candidates.count)
            rebuildHUD()
        } else {
            rebuildHUD()
        }
    }

    var windowCandidatesForTest: [WindowCandidate] { windowCandidates }
    var windowCandidateIndexForTest: Int? { windowCandidateIndex }

    func inlineCommitEditorForTest(_ value: String) {
        inlineTextField?.stringValue = value
        commitInlineTextEditor()
    }

    func inlineCancelEditorForTest() { cancelInlineTextEditor() }
    func inlineNextStepForTest() -> UInt32? { Self.nextStepNumber(in: effectiveAnnotations()) }
    var activeToolForTest: InlineTool? { activeTool }
    var hasFrozenReferenceForTest: Bool { frozen != nil }

    func toolbarButton(id: String) -> ToolbarActionButton? {
        toolbarContainer?.actionButtons.first(where: { $0.actionIdentifier == id })
    }

    func toolbarSurfaceRGBA() -> (CGFloat, CGFloat, CGFloat, CGFloat)? {
        toolbarContainer?.resolvedSurfaceRGBA()
    }

    func focusOrderControls() -> [NSView] {
        var list: [NSView] = [self]
        if let buttons = toolbarContainer?.actionButtons {
            list.append(contentsOf: buttons.filter(\.isEnabled))
        }
        if let bar = toolbarContainer?.colorBar, bar.isControlEnabled {
            list.append(contentsOf: bar.swatchButtons.filter(\.isEnabled))
        }
        if let bar = toolbarContainer?.widthBar, bar.isControlEnabled {
            list.append(contentsOf: bar.widthButtons.filter(\.isEnabled))
        }
        return list
    }

    func overflowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let editable = !hasConfirmed && !inlineOutputInFlight
        for tool in InlineTool.allCases {
            let title = toolTitle(tool)
            let item = NSMenuItem(title: title, action: #selector(menuSelectTool(_:)), keyEquivalent: tool.shortcut)
            item.keyEquivalentModifierMask = []
            item.target = self
            item.tag = Int(tool.rawValue)
            item.state = activeTool == tool ? .on : .off
            item.image = toolImage(tool, pointSize: 12.5)
                ?? tool.icon.image(pointSize: 12.5, description: title)
            item.toolTip = L10n.tooltip(title, shortcut: tool.shortcut)
            item.isEnabled = editable
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if annotationToolbarMode {
            let colorHeading = NSMenuItem(title: L10n.editorColorGroupLabel, action: nil, keyEquivalent: "")
            colorHeading.isEnabled = false
            menu.addItem(colorHeading)
            for (i, name) in L10n.colorNames.enumerated() where i < Self.inlinePalette.count {
                let item = NSMenuItem(title: name, action: #selector(menuSelectColor(_:)), keyEquivalent: "")
                item.target = self
                item.tag = i
                item.state = colorIndex == i ? .on : .off
                item.isEnabled = editable
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let widthHeading = NSMenuItem(title: L10n.editorWidthGroupLabel, action: nil, keyEquivalent: "")
            widthHeading.isEnabled = false
            menu.addItem(widthHeading)
            for (i, option) in StrokeWidthBar.defaultOptions.enumerated() {
                let item = NSMenuItem(title: option.label, action: #selector(menuSelectWidth(_:)), keyEquivalent: "")
                item.target = self
                item.tag = i
                item.state = widthIndex == i ? .on : .off
                item.isEnabled = editable
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let deleteItem = NSMenuItem(title: L10n.actionDeleteAnnotation, action: #selector(menuDeleteAnnotation), keyEquivalent: "")
            deleteItem.target = self
            deleteItem.image = ActionIcon.delete.image(pointSize: 12.5, description: L10n.actionDeleteAnnotation)
            let canDelete = inlineReady && selectedAnnotationIndex != nil && editable
            deleteItem.isEnabled = canDelete
            deleteItem.toolTip = L10n.tooltip(L10n.actionDeleteAnnotation, reason: canDelete ? nil : L10n.reasonNoSelectedObject)
            menu.addItem(deleteItem)
            let defaultItem = NSMenuItem(title: L10n.editorSetDefaultStyle,
                                         action: #selector(menuSetDefaultStyle), keyEquivalent: "")
            defaultItem.target = self
            defaultItem.isEnabled = editable && (activeTool != nil || selectedAnnotationIndex != nil)
            defaultItem.toolTip = L10n.preferencesToolDefaultsNote
            menu.addItem(defaultItem)
            let editorItem = NSMenuItem(title: L10n.actionAnnotate, action: #selector(editSelection), keyEquivalent: "e")
            editorItem.target = self
            editorItem.image = ActionIcon.annotate.image(pointSize: 12.5, description: L10n.actionAnnotate)
            editorItem.toolTip = L10n.tooltip(L10n.actionAnnotate, shortcut: "E")
            editorItem.isEnabled = editable
            menu.addItem(editorItem)
        } else {
            let scrollProblem = currentScrollProblem()
            let scrollItem = NSMenuItem(title: L10n.actionScroll, action: #selector(scrollSelection), keyEquivalent: "s")
            scrollItem.target = self
            scrollItem.image = ActionIcon.scroll.image(pointSize: 12.5, description: L10n.actionScroll)
            scrollItem.isEnabled = scrollProblem == nil && editable
            scrollItem.toolTip = L10n.tooltip(L10n.actionScroll, shortcut: "S", reason: scrollProblem)
            menu.addItem(scrollItem)
            let editorItem = NSMenuItem(title: L10n.actionAnnotate, action: #selector(editSelection), keyEquivalent: "e")
            editorItem.target = self
            editorItem.image = ActionIcon.annotate.image(pointSize: 12.5, description: L10n.actionAnnotate)
            editorItem.toolTip = L10n.tooltip(L10n.actionAnnotate, shortcut: "E")
            editorItem.isEnabled = editable
            menu.addItem(editorItem)
            let assumed = frameAssumedSRGB
            if assumed {
                let reason = NSMenuItem(title: L10n.reasonAssumedSrgbColorDisabled, action: nil, keyEquivalent: "")
                reason.isEnabled = false
                menu.addItem(reason)
            }
            let hex = NSMenuItem(title: L10n.actionCopyHex, action: #selector(copyHexColor), keyEquivalent: "c")
            hex.target = self
            hex.image = ActionIcon.colorHex.image(pointSize: 12.5, description: L10n.actionCopyHex)
            hex.isEnabled = !assumed && editable
            hex.toolTip = L10n.tooltip(L10n.actionCopyHex, shortcut: "C", reason: assumed ? L10n.reasonAssumedSrgbColorDisabled : nil)
            menu.addItem(hex)
            let rgb = NSMenuItem(title: L10n.actionCopyRgb, action: #selector(copyRgbColor), keyEquivalent: "C")
            rgb.keyEquivalentModifierMask = [.shift]
            rgb.target = self
            rgb.image = ActionIcon.colorRgb.image(pointSize: 12.5, description: L10n.actionCopyRgb)
            rgb.isEnabled = !assumed && editable
            rgb.toolTip = L10n.tooltip(L10n.actionCopyRgb, shortcut: "⇧C", reason: assumed ? L10n.reasonAssumedSrgbColorDisabled : nil)
            menu.addItem(rgb)
        }
        return menu
    }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // Target 1x1 backing pixel for explicit color sampling: top-left of selection
    // when selected, otherwise the pixel under the current pointer position.
    var samplePixelRect: CGRect? {
        if let selectedPixels {
            return CGRect(x: selectedPixels.minX, y: selectedPixels.minY, width: 1, height: 1)
        }
        guard let frozen else { return nil }
        let pt = hoverPoint ?? convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        guard let (px, py) = frozen.size.pixel(at: pt, in: bounds.size) else { return nil }
        return CGRect(x: CGFloat(px), y: CGFloat(py), width: 1, height: 1)
    }

    // Present the existing sRGB image on the view's backing layer at 1:1.
    // Other profiles still go through the original Core Graphics conversion.
    // Feedback layers never own a frame. Each panel serves a single ticket.
    func install(
        _ frame: Frozen,
        scale: CGFloat,
        multiDisplayNote: Bool = false,
        restorablePixels: CGRect? = nil,
        showsMagnifier: Bool = true,
        toolDefaults: ((Int) -> ToolStyle)? = nil,
        rememberToolStyles: Bool = true,
        onSetDefaultStyle: ((Int, ToolStyle) -> Void)? = nil,
        windowCandidates: [WindowCandidate] = [],
        scrollPrecheck: ((CGRect) -> String?)? = nil
    ) {
        frozen = frame
        framePixelSize = frame.size
        frameAssumedSRGB = frame.assumedSRGB
        viewScale = max(1, scale)
        self.multiDisplayNote = multiDisplayNote
        self.restorablePixels = restorablePixels.flatMap { frame.size.clampPixels($0) }
        self.scrollPrecheck = scrollPrecheck
        self.magnifierEnabled = showsMagnifier
        self.toolDefaultsProvider = toolDefaults
        self.rememberToolStyles = rememberToolStyles
        self.sessionToolStyles = [:]
        self.onSetDefaultStyle = onSetDefaultStyle
        self.windowCandidates = windowCandidates
        self.windowCandidateIndex = nil
        self.windowNoticeText = nil
        hasConfirmed = false
        inlineOutputInFlight = false
        deferredInlineOutput = nil
        selectedPixels = nil
        if let first = windowCandidates.first, let frameSize = framePixelSize {
            selectedPixels = frameSize.clampPixels(first.boundaryPixels)
            windowCandidateIndex = 0
            windowNoticeText = L10n.windowCandidateProgress(1, windowCandidates.count)
        }
        interaction = nil
        hoverPoint = nil
        hoveredHandle = nil
        hoveringPin = false
        manualToolbarOrigin = nil
        scrollNoticeText = nil
        inlineNoticeText = nil
        inlineTextField?.removeFromSuperview()
        inlineTextField = nil
        inlineEditingTextIndex = nil
        inlineEditingStepIndex = nil
        pendingInlineClick = nil
        activeTool = nil
        colorIndex = 0
        widthIndex = 1
        inlineActive = false
        inlineOpening = false
        inlineReady = false
        inlineVersion = 0
        inlineAnnotations = []
        inlineBaseImage = nil
        inlinePreviewImage = nil
        inlineUndoCount = 0
        inlineRedoCount = 0
        inlineBusy = false
        inlinePreviewStale = false
        inlineLastSnapshot = nil
        pendingStepEditDraftID = nil
        inlinePendingOps = []
        pendingDrafts = []
        liveDraft = nil
        liveDraftReplacesIndex = nil
        selectedAnnotationIndex = nil

        directPreview = frame.image.colorSpace?.name == CGColorSpace.sRGB
            && (frame.color == .verifiedSrgb || frame.color == .assumedSrgb)
            && bounds.width * scale == CGFloat(frame.size.width)
            && bounds.height * scale == CGFloat(frame.size.height)
        #if DEVICE_TRIALS
        if DeviceProbe.referenceDrawing { directPreview = false }
        #endif
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        if directPreview {
            layer?.contentsScale = scale
            layer?.magnificationFilter = .nearest
            layer?.minificationFilter = .nearest
        }

        shade.fillRule = .evenOdd
        shade.fillColor = CGColor(gray: 0, alpha: 0.38)

        border.fillColor = nil
        border.strokeColor = Self.accentBlue
        border.lineWidth = 1.5

        handlesLayer.fillColor = nil
        handlesLayer.strokeColor = Self.accentBlue
        handlesLayer.lineWidth = 3.0
        handlesLayer.lineCap = .square
        handlesLayer.lineJoin = .miter

        hoverHandleLayer.fillColor = nil
        hoverHandleLayer.strokeColor = Self.handleHover
        hoverHandleLayer.lineWidth = 3.5
        hoverHandleLayer.lineCap = .round

        badgeBgLayer.backgroundColor = Self.badgeBlue
        badgeBgLayer.cornerRadius = 6
        badgeTextLayer.alignmentMode = .center
        badgeTextLayer.contentsScale = scale
        if badgeTextLayer.superlayer !== badgeBgLayer {
            badgeBgLayer.addSublayer(badgeTextLayer)
        }

        pinControlLayer.backgroundColor = CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.96)
        pinControlLayer.cornerRadius = Self.pinButtonDiameter / 2
        pinControlLayer.borderWidth = 1
        pinControlLayer.borderColor = CGColor(gray: 0.25, alpha: 0.25)
        pinControlLayer.shadowColor = CGColor(gray: 0, alpha: 0.35)
        pinControlLayer.shadowOpacity = 1
        pinControlLayer.shadowRadius = 4
        pinControlLayer.shadowOffset = CGSize(width: 0, height: -1)
        pinIconLayer.fillColor = CGColor(srgbRed: 0.28, green: 0.33, blue: 0.42, alpha: 1.0)
        pinIconLayer.strokeColor = nil
        pinIconLayer.contentsScale = scale
        if pinIconLayer.superlayer !== pinControlLayer {
            pinControlLayer.addSublayer(pinIconLayer)
        }

        loupeContainer.backgroundColor = CGColor(srgbRed: 0.09, green: 0.11, blue: 0.15, alpha: 0.96)
        loupeContainer.cornerRadius = 8
        loupeContainer.borderWidth = 1.5
        loupeContainer.borderColor = CGColor(gray: 1, alpha: 0.85)
        loupeContainer.masksToBounds = true
        loupeImageLayer.magnificationFilter = .nearest
        loupeImageLayer.minificationFilter = .nearest
        loupeImageLayer.contentsScale = scale
        loupeGridLayer.fillColor = nil
        loupeGridLayer.strokeColor = CGColor(gray: 1, alpha: 0.18)
        loupeGridLayer.lineWidth = 0.5
        loupeGridLayer.contentsScale = scale
        loupeCrosshairLayer.fillColor = nil
        loupeCrosshairLayer.strokeColor = Self.accentBlue
        loupeCrosshairLayer.lineWidth = 1.5
        loupeCrosshairLayer.contentsScale = scale
        loupeFooterLayer.alignmentMode = .center
        loupeFooterLayer.contentsScale = scale
        for child in [loupeImageLayer, loupeGridLayer, loupeCrosshairLayer, loupeFooterLayer] {
            if child.superlayer !== loupeContainer {
                loupeContainer.addSublayer(child)
            }
        }

        noticeBgLayer.backgroundColor = CGColor(srgbRed: 0.10, green: 0.12, blue: 0.17, alpha: 0.90)
        noticeBgLayer.cornerRadius = 8
        noticeTextLayer.alignmentMode = .center
        noticeTextLayer.isWrapped = true
        noticeTextLayer.contentsScale = scale
        if noticeTextLayer.superlayer !== noticeBgLayer {
            noticeBgLayer.addSublayer(noticeTextLayer)
        }

        inlinePreviewLayer.contentsScale = scale
        inlinePreviewLayer.magnificationFilter = .nearest
        inlinePreviewLayer.minificationFilter = .nearest
        inlinePreviewLayer.isHidden = true
        inlinePreviewLayer.backgroundColor = nil
        inlineVectorLayer.contentsScale = scale
        inlineVectorLayer.masksToBounds = true
        inlineVectorLayer.isHidden = true
        inlineVectorLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        inlineHandlesLayer.contentsScale = scale
        inlineHandlesLayer.fillColor = CGColor(gray: 1, alpha: 1)
        inlineHandlesLayer.strokeColor = Self.accentBlue
        inlineHandlesLayer.lineWidth = 1.5
        inlineHandlesLayer.lineCap = .round
        inlineHandlesLayer.lineJoin = .round
        inlineHandlesLayer.isHidden = true
        inlineHandlesLayer.path = nil

        layer?.addSublayer(inlinePreviewLayer)
        layer?.addSublayer(inlineVectorLayer)
        for part in [shade, border, handlesLayer, hoverHandleLayer, inlineHandlesLayer, badgeBgLayer, pinControlLayer, loupeContainer, noticeBgLayer] {
            part.contentsScale = scale
            layer?.addSublayer(part)
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.accessibilityOverlayCanvas)
        rebuildHUD()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePinButtonColors()
        toolbarContainer?.updateSurfaceColors()
        toolbarContainer?.actionButtons.forEach { $0.updateAppearanceColors() }
    }

    func reset() {
        // A hidden layer must not retain the snapshot through a fade or reuse.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if directPreview { layer?.contents = nil }
        layer?.backgroundColor = nil
        loupeImageLayer.contents = nil
        inlinePreviewLayer.contents = nil
        inlineVectorLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        inlineHandlesLayer.path = nil
        frozen = nil
        framePixelSize = nil
        frameAssumedSRGB = false
        restorablePixels = nil
        scrollPrecheck = nil
        confirm = nil
        confirmInline = nil
        inlineOpen = nil
        inlineEdit = nil
        cancel = nil
        interaction = nil
        hoverPoint = nil
        hoveredHandle = nil
        hoveringPin = false
        selectedPixels = nil
        pinButtonFrame = nil
        loupeFrame = nil
        dimensionBadgeFrame = .zero
        dimensionBadgeText = ""
        noticeFrame = .zero
        noticeTextDisplayed = nil
        scrollNoticeText = nil
        inlineNoticeText = nil
        manualToolbarOrigin = nil
        activeTool = nil
        inlineActive = false
        inlineOpening = false
        inlineReady = false
        inlineVersion = 0
        inlineAnnotations = []
        inlineBaseImage = nil
        inlinePreviewImage = nil
        windowCandidates = []
        windowCandidateIndex = nil
        windowNoticeText = nil
        toolDefaultsProvider = nil
        onSetDefaultStyle = nil
        sessionToolStyles = [:]
        magnifierEnabled = true
        inlineCropWidth = 0
        inlineCropHeight = 0
        inlineUndoCount = 0
        inlineRedoCount = 0
        inlineBusy = false
        inlinePreviewStale = false
        inlineLastSnapshot = nil
        pendingStepEditDraftID = nil
        inlinePendingOps = []
        pendingDrafts = []
        liveDraft = nil
        liveDraftReplacesIndex = nil
        selectedAnnotationIndex = nil
        deferredInlineOutput = nil
        inlineOutputInFlight = false
        removeToolbar()
        for part in [inlinePreviewLayer, inlineVectorLayer, shade, border, handlesLayer, hoverHandleLayer, inlineHandlesLayer, badgeBgLayer, pinControlLayer, loupeContainer, noticeBgLayer] {
            part.removeFromSuperlayer()
        }
        CATransaction.commit()
    }

    func showScrollNotice(_ message: String) {
        hasConfirmed = false
        scrollNoticeText = message
        rebuildHUD()
    }

    override var wantsUpdateLayer: Bool { directPreview }

    override func updateLayer() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = frozen?.image
        CATransaction.commit()
        #if DEVICE_TRIALS
        if let frozen {
            hasDrawn = (layer.contents as AnyObject?) === frozen.image
            DeviceProbe.mark("attached")
        }
        #endif
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if let frozen {
            ctx.interpolationQuality = .none
            ctx.setBlendMode(.copy)
            ctx.draw(frozen.image, in: bounds)
        } else if inlineActive {
            ctx.setFillColor(Self.inlineBackground)
            ctx.fill(bounds)
        } else { return }
        #if DEVICE_TRIALS
        hasDrawn = true
        DeviceProbe.mark("drawn")
        #endif
    }

    // MARK: - Hit-Testing & Cursors

    private func handle(at point: CGPoint) -> SelectionHandle? {
        guard let sel = selectedViewRect else { return nil }
        let outer: CGFloat = 8
        let innerX: CGFloat = sel.width >= 18 ? min(7, max(2, (sel.width - 14) / 2)) : 0
        let innerY: CGFloat = sel.height >= 18 ? min(7, max(2, (sel.height - 14) / 2)) : 0
        let cornerX = max(outer, innerX + outer)
        let cornerY = max(outer, innerY + outer)

        // Check 4 corners first (AppKit bottom-left origin: maxY is top/north, minY is bottom/south).
        let nw = CGRect(x: sel.minX - outer, y: sel.maxY - innerY, width: outer + innerX, height: outer + innerY)
        if nw.contains(point) { return .topLeft }
        let ne = CGRect(x: sel.maxX - innerX, y: sel.maxY - innerY, width: outer + innerX, height: outer + innerY)
        if ne.contains(point) { return .topRight }
        let se = CGRect(x: sel.maxX - innerX, y: sel.minY - outer, width: outer + innerX, height: outer + innerY)
        if se.contains(point) { return .bottomRight }
        let sw = CGRect(x: sel.minX - outer, y: sel.minY - outer, width: outer + innerX, height: outer + innerY)
        if sw.contains(point) { return .bottomLeft }

        // Check 4 edges (using full edge span minus corner boxes when large enough).
        let horizInset = sel.width > cornerX ? innerX : 0
        let vertInset = sel.height > cornerY ? innerY : 0
        let north = CGRect(x: sel.minX + horizInset, y: sel.maxY - innerY,
                           width: max(0, sel.width - 2 * horizInset), height: outer + innerY)
        if north.contains(point) { return .top }
        let south = CGRect(x: sel.minX + horizInset, y: sel.minY - outer,
                           width: max(0, sel.width - 2 * horizInset), height: outer + innerY)
        if south.contains(point) { return .bottom }
        let east = CGRect(x: sel.maxX - innerX, y: sel.minY + vertInset,
                          width: outer + innerX, height: max(0, sel.height - 2 * vertInset))
        if east.contains(point) { return .right }
        let west = CGRect(x: sel.minX - outer, y: sel.minY + vertInset,
                          width: outer + innerX, height: max(0, sel.height - 2 * vertInset))
        if west.contains(point) { return .left }
        return nil
    }

    func cursorRole(at point: CGPoint) -> SelectionCursorRole {
        if let active = interaction {
            switch active {
            case .creating: return .crosshair
            case .moving: return .moveActive
            case .pressingPin: return .pointing
            case .draggingToolbar: return .moveActive
            case .resizing(let h, _, _): return cursorRole(for: h)
            case .drawing: return .crosshair
            case .draggingObject(_, let mode, _, _, _):
                if case .move = mode { return .moveActive }
                return .pointing
            }
        }
        if let bar = toolbarContainer, !bar.isHidden, bar.frame.contains(point) {
            return toolbarIsDraggable ? .move : .pointing
        }
        if inlineActive {
            if let sel = selectedViewRect, sel.insetBy(dx: -10, dy: -10).contains(point) {
                if let idx = selectedAnnotationIndex,
                   let a = inlineAnnotations.first(where: { $0.index == idx }),
                   annotationHandle(at: point, of: a) != nil {
                    return .pointing
                }
                if hitAnnotation(at: point) != nil { return .move }
                if activeTool != nil { return .crosshair }
            }
            return .crosshair
        }
        if let pinRect = pinButtonFrame, pinRect.contains(point) {
            return .pointing
        }
        if let h = handle(at: point) {
            return cursorRole(for: h)
        }
        if let sel = selectedViewRect, sel.contains(point) {
            return activeTool != nil ? .crosshair : .move
        }
        return .crosshair
    }

    private func cursorRole(for handle: SelectionHandle) -> SelectionCursorRole {
        switch handle {
        case .left, .right: return .resizeEW
        case .top, .bottom: return .resizeNS
        case .topLeft, .bottomRight: return .resizeNWSE
        case .topRight, .bottomLeft: return .resizeNESW
        }
    }

    private func applyCursor(at point: CGPoint) {
        switch cursorRole(at: point) {
        case .crosshair: NSCursor.crosshair.set()
        case .move: NSCursor.openHand.set()
        case .moveActive: NSCursor.closedHand.set()
        case .pointing: NSCursor.pointingHand.set()
        case .resizeEW: NSCursor.resizeLeftRight.set()
        case .resizeNS: NSCursor.resizeUpDown.set()
        case .resizeNWSE: Self.nwseCursor.set()
        case .resizeNESW: Self.neswCursor.set()
        }
    }

    private static func makeDiagonalCursor(nwse: Bool) -> NSCursor {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.translateBy(x: 9, y: 9)
            // Rotate a horizontal double-headed arrow to NW-SE (-45°) or NE-SW (+45°).
            ctx.rotate(by: nwse ? -CGFloat.pi / 4 : CGFloat.pi / 4)
            let shape = CGMutablePath()
            shape.move(to: CGPoint(x: -7.5, y: 0))
            shape.addLine(to: CGPoint(x: -3.2, y: 3.6))
            shape.addLine(to: CGPoint(x: -3.2, y: 1.3))
            shape.addLine(to: CGPoint(x: 3.2, y: 1.3))
            shape.addLine(to: CGPoint(x: 3.2, y: 3.6))
            shape.addLine(to: CGPoint(x: 7.5, y: 0))
            shape.addLine(to: CGPoint(x: 3.2, y: -3.6))
            shape.addLine(to: CGPoint(x: 3.2, y: -1.3))
            shape.addLine(to: CGPoint(x: -3.2, y: -1.3))
            shape.addLine(to: CGPoint(x: -3.2, y: -3.6))
            shape.closeSubpath()
            ctx.addPath(shape)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
            ctx.setLineWidth(2.2)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            ctx.addPath(shape)
            ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
            ctx.fillPath()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 9, y: 9))
    }

    // MARK: - HUD & Outside-First Layout

    private var isDraggingSelection: Bool {
        switch interaction {
        case .creating, .resizing: return true
        case .moving(_, _, let moved): return moved
        case .drawing, .draggingObject, .pressingPin, .draggingToolbar, nil: return false
        }
    }

    private func removeToolbar() {
        toolbarContainer?.removeFromSuperview()
        toolbarContainer = nil
        toolbarDensity = .regular
        toolbarIncludesPin = false
    }

    private func installToolbar(
        _ bar: SelectionToolbarContainer,
        frame: CGRect,
        density: SelectionToolbarDensity,
        includePin: Bool
    ) {
        removeToolbar()
        bar.frame = frame
        addSubview(bar)
        bar.layoutSubtreeIfNeeded()
        toolbarContainer = bar
        toolbarDensity = density
        toolbarIncludesPin = includePin
        wireFocusChain()
    }

    private func wireFocusChain() {
        let controls = focusOrderControls()
        guard controls.count > 1 else {
            nextKeyView = nil
            return
        }
        for i in 0..<controls.count {
            controls[i].nextKeyView = controls[(i + 1) % controls.count]
        }
    }

    private func currentScrollProblem() -> String? {
        guard let px = selectedPixels else { return nil }
        if px.width < 64 || px.height < 64 {
            return L10n.scrollRejectMinSize
        }
        return scrollPrecheck?(px)
    }

    private var annotationToolbarMode: Bool { activeTool != nil || inlineActive }

    private var inlineEditingEnabled: Bool {
        !hasConfirmed && !inlineOutputInFlight && deferredInlineOutput == nil
    }

    private func toolIdentifier(_ tool: InlineTool) -> String {
        switch tool {
        case .rectangle: return "toolRect"
        case .line: return "toolLine"
        case .arrow: return "toolArrow"
        case .pen: return "toolPen"
        case .ellipse: return "toolEllipse"
        case .mosaic: return "toolMosaic"
        case .text: return "toolText"
        case .step: return "toolStep"
        case .highlight: return "toolHighlight"
        }
    }

    private func pendingStepDraft(at point: CGPoint) -> PendingInlineDraft? {
        guard let sel = selectedViewRect else { return nil }
        let cropW = cropPixelWidth, cropH = cropPixelHeight
        for draft in pendingDrafts.reversed() where draft.replacesIndex == nil && draft.annotation.kind == .step {
            let b = draft.annotation.bounds
            let p0 = inlineViewPoint(InlinePoint(x16: b.minX, y16: b.minY), sel: sel, cropW: cropW, cropH: cropH)
            let p1 = inlineViewPoint(InlinePoint(x16: b.maxX, y16: b.maxY), sel: sel, cropW: cropW, cropH: cropH)
            let rect = CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y),
                              width: abs(p1.x - p0.x), height: abs(p1.y - p0.y))
            if rect.insetBy(dx: -3, dy: -3).contains(point) { return draft }
        }
        return nil
    }

    private func toolTitle(_ tool: InlineTool) -> String {
        guard tool == .step else { return tool.title }
        if let next = Self.nextStepNumber(in: effectiveAnnotations()) {
            return L10n.stepToolNext(Int(next))
        }
        return L10n.stepToolAtLimit
    }

    private func toolImage(_ tool: InlineTool, pointSize: CGFloat) -> NSImage? {
        guard tool == .step else { return nil }
        return StepToolIcon.image(next: Self.nextStepNumber(in: effectiveAnnotations()),
                                  description: toolTitle(tool), pointSize: pointSize)
    }

    private func makeToolButtons(iconWidth: CGFloat) -> [ToolbarActionButton] {
        InlineTool.allCases.map { tool in
            let title = toolTitle(tool)
            let button = ToolbarActionButton(
                id: toolIdentifier(tool), icon: tool.icon, title: title,
                shortcut: tool.shortcut, role: .toolToggle(selected: activeTool == tool),
                iconWidth: iconWidth, target: self, action: #selector(toolButtonPressed(_:))
            )
            button.tag = Int(tool.rawValue)
            if let image = toolImage(tool, pointSize: iconWidth >= 30 ? 15 : 13) {
                button.setCustomImage(image)
            }
            return button
        }
    }

    private func makeUndoRedoButtons(iconWidth: CGFloat) -> [ToolbarActionButton] {
        let editing = annotationToolbarMode && inlineEditingEnabled
        let canUndo = editing && inlineUndoCount > 0
        let undo = ToolbarActionButton(
            id: "undo", icon: .undo, title: L10n.actionUndo, shortcut: "⌘Z",
            role: .standard, iconWidth: iconWidth, target: self, action: #selector(undoInlineAction)
        )
        undo.isEnabled = canUndo
        undo.applyContent(title: L10n.actionUndo, shortcut: "⌘Z",
                          reason: canUndo ? nil : L10n.reasonNoInlineUndo)
        let canRedo = editing && inlineRedoCount > 0
        let redo = ToolbarActionButton(
            id: "redo", icon: .redo, title: L10n.actionRedo, shortcut: "⇧⌘Z",
            role: .standard, iconWidth: iconWidth, target: self, action: #selector(redoInlineAction)
        )
        redo.isEnabled = canRedo
        redo.applyContent(title: L10n.actionRedo, shortcut: "⇧⌘Z",
                          reason: canRedo ? nil : L10n.reasonNoInlineRedo)
        return [undo, redo]
    }

    private func makeCancelButton(iconWidth: CGFloat = 30) -> ToolbarActionButton {
        ToolbarActionButton(
            id: "cancel", icon: .cancel, title: L10n.actionCancelCapture,
            shortcut: "Esc", role: .cancelAction, iconWidth: iconWidth,
            target: self, action: #selector(dismiss)
        )
    }

    private func makeSaveButton(iconWidth: CGFloat = 30) -> ToolbarActionButton {
        ToolbarActionButton(
            id: "save", icon: .savePng, title: L10n.actionSavePng,
            shortcut: "⌘S", role: .standard, iconWidth: iconWidth,
            target: self, action: #selector(saveSelection)
        )
    }

    private func makeCopyButton(showTitle: Bool, iconWidth: CGFloat = 30) -> ToolbarActionButton {
        ToolbarActionButton(
            id: "copy", icon: .copy, title: L10n.actionCopy,
            showTitle: showTitle, shortcut: "Return", role: .primaryCopy,
            iconWidth: iconWidth, target: self, action: #selector(copySelection)
        )
    }

    private func makeAnnotateButton(iconWidth: CGFloat = 30, enabled: Bool = true) -> ToolbarActionButton {
        let button = ToolbarActionButton(
            id: "annotate", icon: .annotate, title: L10n.actionAnnotate,
            shortcut: "E", role: .standard, iconWidth: iconWidth,
            target: self, action: #selector(editSelection)
        )
        button.isEnabled = enabled
        if !enabled {
            button.applyContent(title: L10n.actionAnnotate, shortcut: "E", reason: L10n.reasonBusyCapture)
        }
        return button
    }

    private func finishContainer(_ views: [NSView], _ buttons: [ToolbarActionButton],
                                 spacing: CGFloat, insets: NSEdgeInsets,
                                 color: ColorSwatchBar? = nil, width: StrokeWidthBar? = nil) -> SelectionToolbarContainer {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.edgeInsets = insets
        let size = stack.fittingSize
        let container = SelectionToolbarContainer(frame: CGRect(origin: .zero, size: size))
        container.cornerRadius = 11
        container.setAccessibilityRole(.toolbar)
        container.setAccessibilityLabel(L10n.accessibilitySelectionToolbar)
        container.registerButtons(buttons)
        container.registerProperties(color: color, width: width)
        stack.frame = CGRect(origin: .zero, size: size)
        container.addSubview(stack)
        return container
    }

    private func buildCompactEssenceToolbar(density: SelectionToolbarDensity, includePin: Bool) -> SelectionToolbarContainer {
        var views = [NSView]()
        var buttons = [ToolbarActionButton]()
        func add(_ button: ToolbarActionButton) {
            views.append(button)
            buttons.append(button)
        }
        if density == .compactDraggable {
            let grip = NSImageView(image: ActionIcon.dragGrip.image(pointSize: 12, description: L10n.actionDragToolbar))
            grip.contentTintColor = .secondaryLabelColor
            grip.toolTip = L10n.actionDragToolbar
            grip.setAccessibilityRole(.handle)
            grip.setAccessibilityLabel(L10n.actionDragToolbar)
            grip.widthAnchor.constraint(equalToConstant: 14).isActive = true
            views.append(grip)
        }
        // Folded/compact widths show the original four direct tools; the remaining
        // UX04 tools stay available from the More menu with the same shortcuts.
        makeToolButtons(iconWidth: 25).prefix(4).forEach(add)
        views.append(ToolbarDividerView())
        makeUndoRedoButtons(iconWidth: 25).forEach(add)
        views.append(ToolbarDividerView())
        add(makeCancelButton(iconWidth: 25))
        let more = ToolbarActionButton(
            id: "more", icon: .more, title: L10n.actionMore, shortcut: nil,
            role: .standard, iconWidth: 25, target: self, action: #selector(openMoreMenu(_:))
        )
        add(more)
        add(makeSaveButton(iconWidth: 25))
        add(makeCopyButton(showTitle: false, iconWidth: 25))
        if includePin {
            add(ToolbarActionButton(
                id: "pin", icon: .pin, title: L10n.actionPin, shortcut: "P",
                role: .standard, iconWidth: 25, target: self, action: #selector(pinSelection)
            ))
        }
        return finishContainer(views, buttons, spacing: 2,
                               insets: NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6))
    }

    private func buildToolbarView(density: SelectionToolbarDensity, includePin: Bool) -> SelectionToolbarContainer {
        if annotationToolbarMode { return buildAnnotationToolbarView(density: density) }
        return buildSelectionToolbarView(density: density, includePin: includePin)
    }

    private func buildSelectionToolbarView(density: SelectionToolbarDensity, includePin: Bool) -> SelectionToolbarContainer {
        if density != .regular { return buildCompactEssenceToolbar(density: density, includePin: includePin) }
        var views = [NSView]()
        var buttons = [ToolbarActionButton]()
        func add(_ button: ToolbarActionButton) {
            views.append(button)
            buttons.append(button)
        }
        let assumed = frameAssumedSRGB
        makeToolButtons(iconWidth: 30).forEach(add)
        add(makeAnnotateButton())
        views.append(ToolbarDividerView())
        makeUndoRedoButtons(iconWidth: 30).forEach(add)
        views.append(ToolbarDividerView())
        add(makeCancelButton())
        views.append(ToolbarDividerView())
        let scrollProblem = currentScrollProblem()
        let scrollBtn = ToolbarActionButton(
            id: "scroll", icon: .scroll, title: L10n.actionScroll,
            shortcut: "S", role: scrollProblem == nil ? .standard : .cautionAction,
            target: self, action: #selector(scrollSelection)
        )
        if let scrollProblem {
            scrollBtn.applyContent(title: L10n.actionScroll, shortcut: "S", reason: scrollProblem)
        }
        add(scrollBtn)
        if includePin {
            add(ToolbarActionButton(
                id: "pin", icon: .pin, title: L10n.actionPin,
                shortcut: "P", role: .standard, target: self, action: #selector(pinSelection)
            ))
        }
        if assumed {
            let colorDisabled = ToolbarActionButton(
                id: "colorDisabled", icon: .colorRgb, title: L10n.actionColorSampling,
                shortcut: "C / ⇧C", role: .standard, target: nil, action: nil
            )
            colorDisabled.isEnabled = false
            colorDisabled.applyContent(title: L10n.actionColorSampling, shortcut: "C / ⇧C",
                                       reason: L10n.reasonAssumedSrgbColorDisabled)
            add(colorDisabled)
        } else {
            add(ToolbarActionButton(
                id: "copyHex", icon: .colorHex, title: L10n.actionCopyHex,
                shortcut: "C", role: .standard, target: self, action: #selector(copyHexColor)
            ))
            add(ToolbarActionButton(
                id: "copyRgb", icon: .colorRgb, title: L10n.actionCopyRgb,
                shortcut: "⇧C", role: .standard, target: self, action: #selector(copyRgbColor)
            ))
        }
        views.append(ToolbarDividerView())
        add(makeSaveButton())
        add(makeCopyButton(showTitle: true))
        return finishContainer(views, buttons, spacing: 5,
                               insets: NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8))
    }

    private func buildAnnotationToolbarView(density: SelectionToolbarDensity) -> SelectionToolbarContainer {
        if density != .regular { return buildCompactEssenceToolbar(density: density, includePin: false) }
        var views = [NSView]()
        var buttons = [ToolbarActionButton]()
        func add(_ button: ToolbarActionButton) {
            views.append(button)
            buttons.append(button)
        }
        let editable = inlineEditingEnabled
        makeToolButtons(iconWidth: 30).forEach(add)
        views.append(ToolbarDividerView())
        let entries = zip(L10n.colorNames, Self.inlinePalette).map {
            ColorSwatchBar.Entry(name: $0.0, rgba: $0.1)
        }
        let colorBar = ColorSwatchBar(entries: entries, selected: colorIndex)
        colorBar.onSelect = { [weak self] index in
            guard let self else { return }
            self.colorIndex = index
            self.rememberCurrentStyle()
        }
        colorBar.isControlEnabled = editable
        views.append(colorBar)
        let widthBar = StrokeWidthBar(selected: widthIndex)
        widthBar.onSelect = { [weak self] index in
            guard let self else { return }
            self.widthIndex = index
            self.rememberCurrentStyle()
        }
        widthBar.isControlEnabled = editable
        views.append(widthBar)
        views.append(ToolbarDividerView())
        let canDelete = inlineReady && selectedAnnotationIndex != nil && editable
        let deleteButton = ToolbarActionButton(
            id: "delete", icon: .delete, title: L10n.actionDeleteAnnotation,
            shortcut: "⌫", role: .standard, target: self, action: #selector(deleteAnnotationAction)
        )
        deleteButton.isEnabled = canDelete
        deleteButton.applyContent(title: L10n.actionDeleteAnnotation, shortcut: "⌫",
                                  reason: canDelete ? nil : L10n.reasonNoSelectedObject)
        add(deleteButton)
        makeUndoRedoButtons(iconWidth: 30).forEach(add)
        views.append(ToolbarDividerView())
        add(makeCancelButton())
        let spacer = NSView(frame: NSRect(x: 0, y: 0, width: 4, height: 1))
        spacer.widthAnchor.constraint(equalToConstant: 4).isActive = true
        views.append(spacer)
        views.append(ToolbarDividerView())
        add(makeAnnotateButton(enabled: editable))
        views.append(ToolbarDividerView())
        let save = makeSaveButton()
        save.isEnabled = editable
        save.applyContent(title: L10n.actionSavePng, shortcut: "⌘S",
                          reason: editable ? nil : L10n.reasonBusyCapture)
        add(save)
        let copy = makeCopyButton(showTitle: true)
        copy.isEnabled = editable
        copy.applyContent(title: L10n.actionCopy, shortcut: "Return",
                          reason: editable ? nil : L10n.reasonBusyCapture)
        add(copy)
        return finishContainer(views, buttons, spacing: 5,
                               insets: NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8),
                               color: colorBar, width: widthBar)
    }

    @objc private func openMoreMenu(_ sender: NSButton) {
        let menu = overflowMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func clampOrigin(_ origin: CGPoint, size: CGSize, within safe: CGRect) -> CGPoint {
        let maxX = max(safe.minX, safe.maxX - size.width)
        let maxY = max(safe.minY, safe.maxY - size.height)
        return CGPoint(
            x: floor(min(max(origin.x, safe.minX), maxX)),
            y: floor(min(max(origin.y, safe.minY), maxY))
        )
    }

    private func verticalOutsideToolbarRect(for sel: CGRect, size: CGSize, within safe: CGRect) -> CGRect? {
        guard size.width <= safe.width, size.height <= safe.height else { return nil }
        let centeredX = clampOrigin(CGPoint(x: sel.midX - size.width / 2, y: 0), size: size, within: safe).x
        let candidates = [
            // 1. Below selection centered (matches Fig 2.4-1 default; clamps horizontally near left/right edges).
            CGRect(x: centeredX, y: floor(sel.minY - size.height - Self.toolbarGap), width: size.width, height: size.height),
            // 2. Above selection centered (flips cleanly when near bottom edge).
            CGRect(x: centeredX, y: ceil(sel.maxY + Self.toolbarGap), width: size.width, height: size.height),
        ]
        for rect in candidates where safe.contains(rect) && !rect.intersects(sel) {
            return rect
        }
        return nil
    }

    private func sideOutsideToolbarRect(for sel: CGRect, size: CGSize, within safe: CGRect) -> CGRect? {
        guard size.width <= safe.width, size.height <= safe.height else { return nil }
        let centeredY = clampOrigin(CGPoint(x: 0, y: sel.midY - size.height / 2), size: size, within: safe).y
        let candidates = [
            CGRect(x: ceil(sel.maxX + Self.toolbarGap), y: centeredY, width: size.width, height: size.height),
            CGRect(x: floor(sel.minX - size.width - Self.toolbarGap), y: centeredY, width: size.width, height: size.height),
        ]
        for rect in candidates where safe.contains(rect) && !rect.intersects(sel) {
            return rect
        }
        return nil
    }

    private func outsideToolbarRect(for sel: CGRect, size: CGSize, within safe: CGRect) -> CGRect? {
        verticalOutsideToolbarRect(for: sel, size: size, within: safe)
            ?? sideOutsideToolbarRect(for: sel, size: size, within: safe)
    }

    private func updatePinButtonColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let pressed: Bool
            if case .pressingPin(let inside) = interaction { pressed = inside } else { pressed = false }
            if pressed {
                pinControlLayer.backgroundColor = dark
                    ? CGColor(srgbRed: 0.22, green: 0.42, blue: 0.72, alpha: 0.98)
                    : CGColor(srgbRed: 0.85, green: 0.92, blue: 1.0, alpha: 0.98)
            } else if hoveringPin {
                pinControlLayer.backgroundColor = dark
                    ? CGColor(srgbRed: 0.22, green: 0.25, blue: 0.30, alpha: 0.98)
                    : CGColor(srgbRed: 0.93, green: 0.96, blue: 1.0, alpha: 0.98)
            } else {
                pinControlLayer.backgroundColor = dark
                    ? CGColor(srgbRed: 0.16, green: 0.18, blue: 0.22, alpha: 0.96)
                    : CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.97)
            }
            pinControlLayer.borderColor = dark
                ? CGColor(gray: 1.0, alpha: 0.22)
                : CGColor(gray: 0.25, alpha: 0.24)
            pinIconLayer.fillColor = dark
                ? CGColor(srgbRed: 0.92, green: 0.94, blue: 0.98, alpha: 1.0)
                : CGColor(srgbRed: 0.24, green: 0.29, blue: 0.38, alpha: 1.0)
        }
    }

    private func outsidePinRect(for sel: CGRect, within safe: CGRect, avoiding blocked: [CGRect]) -> CGRect? {
        guard sel.width >= 48, sel.height >= 36 else { return nil }
        let d = Self.pinButtonDiameter
        let topY = min(safe.maxY - d, max(safe.minY, floor(sel.maxY - d)))
        let neHandle = CGRect(x: sel.maxX - 8, y: sel.maxY - 8, width: 16, height: 16)
        let nwHandle = CGRect(x: sel.minX - 8, y: sel.maxY - 8, width: 16, height: 16)
        let candidates = [
            CGRect(x: ceil(sel.maxX + Self.pinGap), y: topY, width: d, height: d),
            CGRect(x: floor(sel.minX - Self.pinGap - d), y: topY, width: d, height: d),
        ]
        for rect in candidates {
            guard safe.contains(rect), !rect.intersects(sel),
                  !rect.intersects(neHandle), !rect.intersects(nwHandle) else { continue }
            if blocked.allSatisfy({ !$0.intersects(rect) }) {
                return rect
            }
        }
        return nil
    }

    private func placeDimensionBadge(for sel: CGRect, size: CGSize, within safe: CGRect, avoiding blocked: [CGRect]) -> CGRect {
        let leftX = clampOrigin(CGPoint(x: sel.minX, y: 0), size: size, within: safe).x
        var candidates = [
            // Default: above selection, left-aligned (matches Fig 2.4-1).
            CGRect(x: leftX, y: ceil(sel.maxY + Self.badgeGap), width: size.width, height: size.height),
        ]
        if let bar = blocked.first {
            // If toolbar flipped above selection, stack badge neatly above toolbar.
            candidates.append(CGRect(x: leftX, y: ceil(bar.maxY + 6), width: size.width, height: size.height))
            // Or place left/right beside toolbar above selection.
            candidates.append(CGRect(x: floor(bar.minX - size.width - 8), y: bar.minY + floor((bar.height - size.height) / 2),
                                     width: size.width, height: size.height))
            candidates.append(CGRect(x: ceil(bar.maxX + 8), y: bar.minY + floor((bar.height - size.height) / 2),
                                     width: size.width, height: size.height))
        }
        // Below selection, left-aligned.
        candidates.append(CGRect(x: leftX, y: floor(sel.minY - size.height - Self.badgeGap), width: size.width, height: size.height))
        // Right or left outside top edge.
        let topY = min(safe.maxY - size.height, max(safe.minY, floor(sel.maxY - size.height)))
        candidates.append(CGRect(x: ceil(sel.maxX + Self.badgeGap), y: topY, width: size.width, height: size.height))
        candidates.append(CGRect(x: floor(sel.minX - size.width - Self.badgeGap), y: topY, width: size.width, height: size.height))

        for rect in candidates {
            guard safe.contains(rect), !rect.intersects(sel) else { continue }
            if blocked.contains(where: { $0.intersects(rect) }) { continue }
            return rect
        }
        // Full-screen fallback: top-left inset inside selection, avoiding toolbar if overlapping.
        var fallback = CGRect(
            x: min(max(sel.minX + 8, safe.minX), max(safe.minX, safe.maxX - size.width)),
            y: max(safe.minY, min(sel.maxY - size.height - 8, safe.maxY - size.height)),
            width: size.width,
            height: size.height
        )
        if let bar = blocked.first, bar.intersects(fallback) {
            fallback.origin.y = max(safe.minY, bar.minY - size.height - 6)
        }
        return fallback
    }

    private func updateHandlesPath(for sel: CGRect) {
        let arm = max(4, min(12, min(sel.width, sel.height) / 2.2))
        let path = CGMutablePath()
        // Four prominent L-shaped corner brackets (matching Fig 2.4-1 hierarchy).
        // Top-Left (NW: minX, maxY)
        path.move(to: CGPoint(x: sel.minX, y: sel.maxY - arm))
        path.addLine(to: CGPoint(x: sel.minX, y: sel.maxY))
        path.addLine(to: CGPoint(x: sel.minX + arm, y: sel.maxY))
        // Top-Right (NE: maxX, maxY)
        path.move(to: CGPoint(x: sel.maxX - arm, y: sel.maxY))
        path.addLine(to: CGPoint(x: sel.maxX, y: sel.maxY))
        path.addLine(to: CGPoint(x: sel.maxX, y: sel.maxY - arm))
        // Bottom-Right (SE: maxX, minY)
        path.move(to: CGPoint(x: sel.maxX, y: sel.minY + arm))
        path.addLine(to: CGPoint(x: sel.maxX, y: sel.minY))
        path.addLine(to: CGPoint(x: sel.maxX - arm, y: sel.minY))
        // Bottom-Left (SW: minX, minY)
        path.move(to: CGPoint(x: sel.minX + arm, y: sel.minY))
        path.addLine(to: CGPoint(x: sel.minX, y: sel.minY))
        path.addLine(to: CGPoint(x: sel.minX, y: sel.minY + arm))

        // Mid-edge subtle ticks when edges are wide enough.
        if sel.width >= 36 {
            let tick = min(8, sel.width / 8)
            path.move(to: CGPoint(x: sel.midX - tick, y: sel.maxY))
            path.addLine(to: CGPoint(x: sel.midX + tick, y: sel.maxY))
            path.move(to: CGPoint(x: sel.midX - tick, y: sel.minY))
            path.addLine(to: CGPoint(x: sel.midX + tick, y: sel.minY))
        }
        if sel.height >= 36 {
            let tick = min(8, sel.height / 8)
            path.move(to: CGPoint(x: sel.minX, y: sel.midY - tick))
            path.addLine(to: CGPoint(x: sel.minX, y: sel.midY + tick))
            path.move(to: CGPoint(x: sel.maxX, y: sel.midY - tick))
            path.addLine(to: CGPoint(x: sel.maxX, y: sel.midY + tick))
        }
        handlesLayer.frame = bounds
        handlesLayer.path = path

        if let hovered = hoveredHandle {
            let hp = CGMutablePath()
            switch hovered {
            case .top:
                hp.move(to: CGPoint(x: sel.minX + arm, y: sel.maxY))
                hp.addLine(to: CGPoint(x: sel.maxX - arm, y: sel.maxY))
            case .bottom:
                hp.move(to: CGPoint(x: sel.minX + arm, y: sel.minY))
                hp.addLine(to: CGPoint(x: sel.maxX - arm, y: sel.minY))
            case .left:
                hp.move(to: CGPoint(x: sel.minX, y: sel.minY + arm))
                hp.addLine(to: CGPoint(x: sel.minX, y: sel.maxY - arm))
            case .right:
                hp.move(to: CGPoint(x: sel.maxX, y: sel.minY + arm))
                hp.addLine(to: CGPoint(x: sel.maxX, y: sel.maxY - arm))
            case .topLeft:
                hp.move(to: CGPoint(x: sel.minX, y: sel.maxY - arm))
                hp.addLine(to: CGPoint(x: sel.minX, y: sel.maxY))
                hp.addLine(to: CGPoint(x: sel.minX + arm, y: sel.maxY))
            case .topRight:
                hp.move(to: CGPoint(x: sel.maxX - arm, y: sel.maxY))
                hp.addLine(to: CGPoint(x: sel.maxX, y: sel.maxY))
                hp.addLine(to: CGPoint(x: sel.maxX, y: sel.maxY - arm))
            case .bottomRight:
                hp.move(to: CGPoint(x: sel.maxX, y: sel.minY + arm))
                hp.addLine(to: CGPoint(x: sel.maxX, y: sel.minY))
                hp.addLine(to: CGPoint(x: sel.maxX - arm, y: sel.minY))
            case .bottomLeft:
                hp.move(to: CGPoint(x: sel.minX + arm, y: sel.minY))
                hp.addLine(to: CGPoint(x: sel.minX, y: sel.minY))
                hp.addLine(to: CGPoint(x: sel.minX, y: sel.minY + arm))
            }
            hoverHandleLayer.frame = bounds
            hoverHandleLayer.path = hp
            hoverHandleLayer.isHidden = false
        } else {
            hoverHandleLayer.path = nil
            hoverHandleLayer.isHidden = true
        }
    }

    private func drawPinIcon(in rect: CGRect) {
        pinIconLayer.frame = CGRect(origin: .zero, size: rect.size)
        let cx = rect.width / 2
        let cy = rect.height / 2
        // Original slanted pushpin vector path.
        var t = CGAffineTransform(translationX: cx, y: cy).rotated(by: -CGFloat.pi / 4)
        let p = CGMutablePath()
        // Pin head
        p.addRoundedRect(in: CGRect(x: -4.5, y: 3.5, width: 9.0, height: 2.6), cornerWidth: 1.2, cornerHeight: 1.2)
        // Neck & flange
        p.move(to: CGPoint(x: -2.6, y: 3.5))
        p.addLine(to: CGPoint(x: -3.2, y: -0.5))
        p.addLine(to: CGPoint(x: -5.4, y: -2.2))
        p.addLine(to: CGPoint(x: 5.4, y: -2.2))
        p.addLine(to: CGPoint(x: 3.2, y: -0.5))
        p.addLine(to: CGPoint(x: 2.6, y: 3.5))
        p.closeSubpath()
        // Needle
        p.move(to: CGPoint(x: -1.0, y: -2.2))
        p.addLine(to: CGPoint(x: 0.0, y: -7.5))
        p.addLine(to: CGPoint(x: 1.0, y: -2.2))
        p.closeSubpath()
        pinIconLayer.path = p.copy(using: &t)
    }

    private func updateLoupe(safe: CGRect, avoiding blocked: [CGRect]) {
        let shouldShow: Bool
        if !magnifierEnabled || inlineActive {
            shouldShow = false
        } else if let active = interaction {
            switch active {
            case .creating, .resizing: shouldShow = true
            case .moving, .pressingPin, .draggingToolbar, .drawing, .draggingObject: shouldShow = false
            }
        } else {
            shouldShow = (selectedPixels == nil) || (hoveredHandle != nil)
        }
        guard shouldShow, let frozen, let pt = hoverPoint,
              let (px, py) = frozen.size.pixel(at: pt, in: bounds.size) else {
            loupeContainer.isHidden = true
            loupeImageLayer.contents = nil
            loupeFrame = nil
            return
        }

        let n = Self.loupePatchSide
        let half = n / 2
        let imgW = frozen.size.width
        let imgH = frozen.size.height

        // Read strictly the local 15x15 patch from frozen.image (never copies the full frame).
        var patch = [UInt8](repeating: 0, count: n * n * 4)
        let patchImage: CGImage? = patch.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> CGImage? in
            for i in stride(from: 0, to: n * n * 4, by: 4) {
                raw[i] = 24; raw[i + 1] = 28; raw[i + 2] = 34; raw[i + 3] = 255
            }
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: raw.baseAddress,
                    width: n,
                    height: n,
                    bitsPerComponent: 8,
                    bytesPerRow: n * 4,
                    space: space,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }
            let srcX0 = max(0, px - half)
            let srcY0 = max(0, py - half)
            let srcX1 = min(imgW, px + half + 1)
            let srcY1 = min(imgH, py + half + 1)
            if srcX1 > srcX0 && srcY1 > srcY0 {
                let cropRect = CGRect(x: srcX0, y: srcY0, width: srcX1 - srcX0, height: srcY1 - srcY0)
                if let cropped = frozen.image.cropping(to: cropRect) {
                    let dstX = srcX0 - (px - half)
                    let dstTopY = srcY0 - (py - half)
                    let dstH = srcY1 - srcY0
                    let dstBottomY = n - dstTopY - dstH
                    ctx.interpolationQuality = .none
                    ctx.setBlendMode(.copy)
                    ctx.draw(cropped, in: CGRect(x: dstX, y: dstBottomY, width: srcX1 - srcX0, height: dstH))
                }
            }
            return ctx.makeImage()
        }

        let gridSide = CGFloat(n) * Self.loupeCellSize
        let loupeW = gridSide
        let loupeH = gridSide + Self.loupeFooterHeight
        let offset: CGFloat = 20
        let candidates = [
            CGRect(x: floor(pt.x + offset), y: floor(pt.y - loupeH - offset), width: loupeW, height: loupeH),
            CGRect(x: floor(pt.x - loupeW - offset), y: floor(pt.y - loupeH - offset), width: loupeW, height: loupeH),
            CGRect(x: floor(pt.x + offset), y: floor(pt.y + offset), width: loupeW, height: loupeH),
            CGRect(x: floor(pt.x - loupeW - offset), y: floor(pt.y + offset), width: loupeW, height: loupeH),
        ]
        var chosen: CGRect?
        for c in candidates {
            if safe.contains(c) && blocked.allSatisfy({ !$0.intersects(c) }) {
                chosen = c
                break
            }
        }
        if chosen == nil {
            for c in candidates where safe.contains(c) {
                chosen = c
                break
            }
        }
        let finalRect = chosen ?? CGRect(
            origin: clampOrigin(CGPoint(x: pt.x + offset, y: pt.y - loupeH - offset),
                                size: CGSize(width: loupeW, height: loupeH), within: safe),
            size: CGSize(width: loupeW, height: loupeH)
        )

        loupeContainer.frame = finalRect
        loupeContainer.isHidden = false
        loupeFrame = finalRect
        let imageFrame = CGRect(x: 0, y: Self.loupeFooterHeight, width: gridSide, height: gridSide)
        loupeImageLayer.frame = imageFrame
        loupeImageLayer.contents = patchImage

        let grid = CGMutablePath()
        for idx in 1..<n {
            let pos = CGFloat(idx) * Self.loupeCellSize
            grid.move(to: CGPoint(x: pos, y: 0))
            grid.addLine(to: CGPoint(x: pos, y: gridSide))
            grid.move(to: CGPoint(x: 0, y: pos))
            grid.addLine(to: CGPoint(x: gridSide, y: pos))
        }
        loupeGridLayer.frame = imageFrame
        loupeGridLayer.path = grid

        let cellOrigin = CGFloat(half) * Self.loupeCellSize
        let cross = CGMutablePath()
        cross.addRect(CGRect(x: cellOrigin, y: cellOrigin, width: Self.loupeCellSize, height: Self.loupeCellSize))
        cross.move(to: CGPoint(x: cellOrigin + Self.loupeCellSize / 2, y: 0))
        cross.addLine(to: CGPoint(x: cellOrigin + Self.loupeCellSize / 2, y: cellOrigin))
        cross.move(to: CGPoint(x: cellOrigin + Self.loupeCellSize / 2, y: cellOrigin + Self.loupeCellSize))
        cross.addLine(to: CGPoint(x: cellOrigin + Self.loupeCellSize / 2, y: gridSide))
        cross.move(to: CGPoint(x: 0, y: cellOrigin + Self.loupeCellSize / 2))
        cross.addLine(to: CGPoint(x: cellOrigin, y: cellOrigin + Self.loupeCellSize / 2))
        cross.move(to: CGPoint(x: cellOrigin + Self.loupeCellSize, y: cellOrigin + Self.loupeCellSize / 2))
        cross.addLine(to: CGPoint(x: gridSide, y: cellOrigin + Self.loupeCellSize / 2))
        loupeCrosshairLayer.frame = imageFrame
        loupeCrosshairLayer.path = cross

        var footer = "(\(px), \(py))"
        if !frozen.assumedSRGB {
            let cIdx = (half * n + half) * 4
            let a = Int(patch[cIdx + 3])
            let r = a == 0 ? 0 : (a == 255 ? Int(patch[cIdx]) : min(255, (Int(patch[cIdx]) * 255 + a / 2) / a))
            let g = a == 0 ? 0 : (a == 255 ? Int(patch[cIdx + 1]) : min(255, (Int(patch[cIdx + 1]) * 255 + a / 2) / a))
            let b = a == 0 ? 0 : (a == 255 ? Int(patch[cIdx + 2]) : min(255, (Int(patch[cIdx + 2]) * 255 + a / 2) / a))
            footer += String(format: " #%02X%02X%02X", r, g, b)
        }
        loupeFooterLayer.frame = CGRect(x: 2, y: 2, width: loupeW - 4, height: Self.loupeFooterHeight - 4)
        loupeFooterLayer.string = NSAttributedString(string: footer, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.white,
        ])
    }

    private func rebuildHUD() {
        guard let frameSize = framePixelSize else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let safe = bounds.insetBy(dx: Self.edgeMargin, dy: Self.edgeMargin)
        let sel = selectedViewRect
        let annotationMode = annotationToolbarMode

        // 1. Shade & selection border / L-corner handles.
        let shadePath = CGMutablePath()
        shadePath.addRect(bounds)
        if let sel { shadePath.addRect(sel) }
        shade.frame = bounds
        shade.path = shadePath

        if let sel, let px = selectedPixels {
            border.frame = bounds
            border.path = CGPath(rect: sel, transform: nil)
            border.isHidden = false
            if inlineActive {
                handlesLayer.path = nil
                handlesLayer.isHidden = true
                hoverHandleLayer.path = nil
                hoverHandleLayer.isHidden = true
            } else {
                handlesLayer.isHidden = false
                updateHandlesPath(for: sel)
            }

            // 2. Toolbar & circular top-right Pin button (hidden during active drag).
            if isDraggingSelection {
                removeToolbar()
                pinButtonFrame = nil
                pinControlLayer.isHidden = true
            } else {
                // Determine whether floating circular Pin fits outside first.
                let wantFloatingPin = !annotationMode
                    && outsidePinRect(for: sel, within: safe, avoiding: []) != nil
                let includePinInBar = !annotationMode && !wantFloatingPin

                // Adaptive avoidance cascade (v1.7 §3.4 B):
                // 1) Regular below centered (horizontally clamped) -> Regular above centered
                // 2) Folded (low-frequency items in ⋯) below/above -> right/left outside
                // 3) Compact draggable fallback inside safe frame
                let chosenBar: SelectionToolbarContainer
                let chosenRect: CGRect
                let nextDensity: SelectionToolbarDensity
                if let manual = manualToolbarOrigin {
                    nextDensity = toolbarDensity
                    let bar = buildToolbarView(density: nextDensity, includePin: includePinInBar)
                    let clamped = clampOrigin(manual, size: bar.frame.size, within: safe)
                    chosenBar = bar
                    chosenRect = CGRect(origin: clamped, size: bar.frame.size)
                } else {
                    let regularBar = buildToolbarView(density: .regular, includePin: includePinInBar)
                    if let r = verticalOutsideToolbarRect(for: sel, size: regularBar.frame.size, within: safe) {
                        chosenBar = regularBar
                        chosenRect = r
                        nextDensity = .regular
                    } else {
                        let foldedBar = buildToolbarView(density: .folded, includePin: includePinInBar)
                        if let r = outsideToolbarRect(for: sel, size: foldedBar.frame.size, within: safe) {
                            chosenBar = foldedBar
                            chosenRect = r
                            nextDensity = .folded
                        } else {
                            let dragBar = buildToolbarView(density: .compactDraggable, includePin: includePinInBar)
                            let origin = clampOrigin(
                                CGPoint(x: sel.midX - dragBar.frame.width / 2, y: sel.minY + 12),
                                size: dragBar.frame.size,
                                within: safe
                            )
                            chosenBar = dragBar
                            chosenRect = CGRect(origin: origin, size: dragBar.frame.size)
                            nextDensity = .compactDraggable
                        }
                    }
                }

                installToolbar(chosenBar, frame: chosenRect, density: nextDensity, includePin: includePinInBar)

                // Finalize floating Pin button position avoiding toolbar.
                if wantFloatingPin, let pRect = outsidePinRect(for: sel, within: safe, avoiding: [chosenRect]) {
                    pinButtonFrame = pRect
                    pinControlLayer.frame = pRect
                    updatePinButtonColors()
                    drawPinIcon(in: pRect)
                    pinControlLayer.isHidden = false
                } else {
                    pinButtonFrame = nil
                    pinControlLayer.isHidden = true
                    if !annotationMode && !includePinInBar {
                        var fallbackDensity = nextDensity
                        var barWithPin = buildToolbarView(density: fallbackDensity, includePin: true)
                        var outside = (fallbackDensity == .regular)
                            ? verticalOutsideToolbarRect(for: sel, size: barWithPin.frame.size, within: safe)
                            : outsideToolbarRect(for: sel, size: barWithPin.frame.size, within: safe)
                        if outside == nil && fallbackDensity == .regular {
                            fallbackDensity = .folded
                            barWithPin = buildToolbarView(density: .folded, includePin: true)
                            outside = outsideToolbarRect(for: sel, size: barWithPin.frame.size, within: safe)
                        }
                        if outside == nil {
                            fallbackDensity = .compactDraggable
                            barWithPin = buildToolbarView(density: .compactDraggable, includePin: true)
                        }
                        let rect = outside
                            ?? CGRect(origin: clampOrigin(chosenRect.origin, size: barWithPin.frame.size, within: safe),
                                      size: barWithPin.frame.size)
                        installToolbar(barWithPin, frame: rect, density: fallbackDensity, includePin: true)
                    }
                }
            }

            // 3. Top-left dimension pill (px primary, pt secondary when space permits; read-only, no lock).
            let pxW = Int(px.width)
            let pxH = Int(px.height)
            let ptW = Int(sel.width.rounded())
            let ptH = Int(sel.height.rounded())
            let pxPart = "\(pxW) × \(pxH) px"
            let label = (pxW != ptW || pxH != ptH) && bounds.width >= 320
                ? "\(pxPart) · \(ptW) × \(ptH) pt"
                : pxPart
            dimensionBadgeText = label
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let textSize = label.size(withAttributes: attrs)
            let badgeSize = CGSize(width: min(safe.width, ceil(textSize.width) + 16), height: 24)
            let blockedForBadge = [toolbarFrame, pinButtonFrame].compactMap { $0 }
            let badgeRect = placeDimensionBadge(for: sel, size: badgeSize, within: safe, avoiding: blockedForBadge)
            dimensionBadgeFrame = badgeRect
            badgeBgLayer.frame = badgeRect
            badgeBgLayer.isHidden = false
            badgeTextLayer.frame = CGRect(x: 4, y: 3, width: badgeRect.width - 8, height: badgeRect.height - 6)
            badgeTextLayer.string = NSAttributedString(string: label, attributes: attrs)
        } else {
            border.path = nil
            border.isHidden = true
            handlesLayer.path = nil
            handlesLayer.isHidden = true
            hoverHandleLayer.path = nil
            hoverHandleLayer.isHidden = true
            badgeBgLayer.isHidden = true
            dimensionBadgeFrame = .zero
            dimensionBadgeText = ""
            pinControlLayer.isHidden = true
            pinButtonFrame = nil
            removeToolbar()
        }

        // 4. Notice / instruction banner (wrapped cleanly; single-language, always preserves assumed_srgb).
        let assumed = frameAssumedSRGB
        let noticeText: String?
        if let scrollNoticeText {
            noticeText = scrollNoticeText
        } else if let windowNoticeText {
            noticeText = assumed ? "\(windowNoticeText)\n\(L10n.noticeAssumedSrgb)" : windowNoticeText
        } else if let inlineNoticeText {
            noticeText = assumed ? "\(inlineNoticeText)\n\(L10n.noticeAssumedSrgb)" : inlineNoticeText
        } else if selectedPixels == nil {
            let coord = hoverPoint.flatMap { frameSize.pixel(at: $0, in: bounds.size) }
                .map { "(\($0.0), \($0.1))" }
            noticeText = L10n.noticePreSelection(
                coord: coord,
                canRestore: restorablePixels != nil,
                multiDisplay: multiDisplayNote,
                assumedSRGB: assumed
            )
        } else if assumed {
            noticeText = L10n.noticeAssumedSrgb
        } else {
            noticeText = nil
        }
        noticeTextDisplayed = noticeText

        if let noticeText {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: NSColor.white,
            ]
            let maxW = max(160, min(safe.width - 16, 620))
            let measured = NSAttributedString(string: noticeText, attributes: attrs).boundingRect(
                with: CGSize(width: maxW, height: 120),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            let nw = min(safe.width, ceil(measured.width) + 22)
            let nh = ceil(measured.height) + 12
            let topRect = CGRect(x: floor(bounds.midX - nw / 2), y: floor(safe.maxY - nh - 4), width: nw, height: nh)
            let botRect = CGRect(x: floor(bounds.midX - nw / 2), y: floor(safe.minY + 4), width: nw, height: nh)
            let midRect = CGRect(x: floor(bounds.midX - nw / 2), y: floor(bounds.midY - nh / 2), width: nw, height: nh)
            let chosenNotice: CGRect
            if selectedPixels == nil {
                chosenNotice = midRect
            } else {
                let avoid = [sel, toolbarFrame, dimensionBadgeFrame.isEmpty ? nil : dimensionBadgeFrame, pinButtonFrame].compactMap { $0 }
                if avoid.allSatisfy({ !$0.intersects(topRect) }) {
                    chosenNotice = topRect
                } else if avoid.allSatisfy({ !$0.intersects(botRect) }) {
                    chosenNotice = botRect
                } else {
                    chosenNotice = topRect
                }
            }
            noticeFrame = chosenNotice
            noticeBgLayer.frame = chosenNotice
            noticeBgLayer.backgroundColor = (scrollNoticeText != nil || inlineNoticeText != nil || windowNoticeText != nil)
                ? CGColor(srgbRed: 0.72, green: 0.25, blue: 0.12, alpha: 0.94)
                : CGColor(srgbRed: 0.10, green: 0.12, blue: 0.17, alpha: 0.88)
            noticeBgLayer.isHidden = false
            noticeTextLayer.frame = CGRect(x: 10, y: 6, width: nw - 20, height: nh - 12)
            noticeTextLayer.string = NSAttributedString(string: noticeText, attributes: attrs)
        } else {
            noticeFrame = .zero
            noticeBgLayer.isHidden = true
        }

        // 5. Local pixel magnifier (avoids pointer, dimension badge, toolbar, pin, and edges).
        var loupeAvoid = [CGRect]()
        if !dimensionBadgeFrame.isEmpty { loupeAvoid.append(dimensionBadgeFrame) }
        if let bar = toolbarFrame { loupeAvoid.append(bar) }
        if let pin = pinButtonFrame { loupeAvoid.append(pin) }
        if !noticeFrame.isEmpty { loupeAvoid.append(noticeFrame) }
        updateLoupe(safe: safe, avoiding: loupeAvoid)
        updateInlineVectorOverlay()
    }

    // MARK: - Inline Annotation

    private var cropPixelWidth: Int { inlineReady ? inlineCropWidth : Int(selectedPixels?.width ?? 0) }
    private var cropPixelHeight: Int { inlineReady ? inlineCropHeight : Int(selectedPixels?.height ?? 0) }
    private var cropW16: Int64 { Int64(cropPixelWidth) * 16 }
    private var cropH16: Int64 { Int64(cropPixelHeight) * 16 }
    private var currentRGBA: UInt32 { Self.inlinePalette[min(max(0, colorIndex), Self.inlinePalette.count - 1)] }
    private var currentWidth16: UInt32 { StrokeWidthBar.defaultOptions[min(max(0, widthIndex), StrokeWidthBar.defaultOptions.count - 1)].width16 }
    private var inlineDragActive: Bool {
        switch interaction {
        case .drawing, .draggingObject: return true
        default: return false
        }
    }

    private func clamp64(_ value: Int64, _ low: Int64, _ high: Int64) -> Int64 {
        min(max(value, low), high)
    }

    private func inlinePoint(from viewPoint: CGPoint) -> InlinePoint {
        guard let sel = selectedViewRect, let px = selectedPixels, sel.width > 0, sel.height > 0 else {
            return InlinePoint(x16: 0, y16: 0)
        }
        let w = Int64(px.width) * 16
        let h = Int64(px.height) * 16
        let fx = min(max(Double((viewPoint.x - sel.minX) / sel.width), 0), 1)
        let fy = min(max(Double((sel.maxY - viewPoint.y) / sel.height), 0), 1)
        return InlinePoint(
            x16: clamp64(Int64((fx * Double(w)).rounded()), 0, w),
            y16: clamp64(Int64((fy * Double(h)).rounded()), 0, h)
        )
    }

    private func inlineViewPoint(_ p: InlinePoint, sel: CGRect? = nil, cropW: Int? = nil, cropH: Int? = nil) -> CGPoint {
        guard let box = sel ?? selectedViewRect else { return .zero }
        let w = cropW ?? cropPixelWidth
        let h = cropH ?? cropPixelHeight
        guard w > 0, h > 0 else { return .zero }
        let x = box.minX + CGFloat(Double(p.x16) / 16.0) / CGFloat(w) * box.width
        let y = box.maxY - CGFloat(Double(p.y16) / 16.0) / CGFloat(h) * box.height
        return CGPoint(x: x, y: y)
    }

    private func inlineLocalViewPoint(_ p: InlinePoint, sel: CGRect, cropW: Int, cropH: Int) -> CGPoint {
        let v = inlineViewPoint(p, sel: sel, cropW: cropW, cropH: cropH)
        return CGPoint(x: v.x - sel.minX, y: v.y - sel.minY)
    }

    private func rgbaColor(_ rgba: UInt32) -> CGColor {
        CGColor(
            srgbRed: CGFloat((rgba >> 24) & 0xff) / 255.0,
            green: CGFloat((rgba >> 16) & 0xff) / 255.0,
            blue: CGFloat((rgba >> 8) & 0xff) / 255.0,
            alpha: CGFloat(rgba & 0xff) / 255.0
        )
    }

    static func nextStepNumber(in annotations: [InlineAnnotation]) -> UInt32? {
        let maxNumber = annotations.filter { $0.kind == .step }.map(\.aux).max() ?? 0
        guard maxNumber < 999 else { return nil }
        return maxNumber + 1
    }

    private func contrastColor(_ rgba: UInt32) -> CGColor {
        let r = Double((rgba >> 24) & 0xff), g = Double((rgba >> 16) & 0xff), b = Double((rgba >> 8) & 0xff)
        let luma = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0
        return luma > 0.58 ? CGColor(gray: 0.06, alpha: 1) : CGColor(gray: 0.98, alpha: 1)
    }

    private func draftAnnotation(tool: InlineTool, rgba: UInt32, width16: UInt32,
                                 start: InlinePoint, end: InlinePoint, points: [InlinePoint]) -> InlineAnnotation? {
        let W = cropW16, H = cropH16
        switch tool {
        case .rectangle, .ellipse, .mosaic, .highlight:
            let minX = min(start.x16, end.x16), maxX = max(start.x16, end.x16)
            let minY = min(start.y16, end.y16), maxY = max(start.y16, end.y16)
            let isHighlight = tool == .highlight
            let rgb = rgba & 0xffffff00
            let stroke = isHighlight ? (rgb | 0xb3) : rgba
            let fill: UInt32? = isHighlight ? (rgb | 0x66) : nil
            return InlineAnnotation(index: -1, kind: tool, rgba: stroke, width16: width16,
                                    start: InlinePoint(x16: minX, y16: minY),
                                    end: InlinePoint(x16: maxX, y16: maxY), points: [],
                                    fillRGBA: fill,
                                    aux: tool == .mosaic ? Self.inlineMosaicBlockPx : 0)
        case .line, .arrow:
            return InlineAnnotation(index: -1, kind: tool, rgba: rgba, width16: width16,
                                    start: start, end: end, points: [])
        case .pen:
            let s = points.first ?? start
            let e = points.last ?? end
            return InlineAnnotation(index: -1, kind: .pen, rgba: rgba, width16: width16,
                                    start: s, end: e, points: points)
        case .step:
            guard let number = Self.nextStepNumber(in: effectiveAnnotations()) else { return nil }
            let side = min(Self.inlineStepSidePx * 16, W, H)
            guard side > 0 else { return nil }
            let x0 = clamp64(start.x16 - side / 2, 0, max(0, W - side))
            let y0 = clamp64(start.y16 - side / 2, 0, max(0, H - side))
            return InlineAnnotation(index: -1, kind: .step, rgba: rgba, width16: width16,
                                    start: InlinePoint(x16: x0, y16: y0),
                                    end: InlinePoint(x16: x0 + side, y16: y0 + side), points: [],
                                    aux: number)
        case .text:
            return nil
        }
    }

    private func makeDraft(tool: InlineTool, start: InlinePoint, end: InlinePoint, points: [InlinePoint]) -> InlineAnnotation? {
        draftAnnotation(tool: tool, rgba: currentRGBA, width16: currentWidth16,
                        start: start, end: end, points: points)
    }

    // MARK: Inline open / snapshots

    private func beginInlineOpenIfNeeded() {
        guard !inlineActive else { return }
        guard let px = selectedPixels, let open = inlineOpen else { return }
        inlineActive = true
        inlineOpening = true
        hoveredHandle = nil
        hoverHandleLayer.path = nil
        hoverHandleLayer.isHidden = true
        open(px) { [weak self] result in
            guard let self else { return }
            self.inlineOpening = false
            switch result {
            case .success(let snapshot):
                do {
                    try self.installInlineSnapshot(snapshot, initial: true)
                    self.releaseFrozenForInline()
                    self.rebuildHUD()
                    self.dispatchNextInlineEdit()
                    self.performPendingInlineClickIfNeeded()
                    if let pt = self.hoverPoint { self.applyCursor(at: pt) }
                } catch {
                    self.inlineActive = false
                    self.pendingInlineClick = nil
                    self.revokeDeferredInlineOutput()
                    self.inlineNoticeText = L10n.inlineEditFailed(error.localizedDescription)
                    self.rebuildHUD()
                }
            case .failure(let error):
                self.inlineActive = false
                self.pendingInlineClick = nil
                self.revokeDeferredInlineOutput()
                self.inlineNoticeText = L10n.inlineEditFailed(error.localizedDescription)
                self.rebuildHUD()
            }
        }
    }

    private func releaseFrozenForInline() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if directPreview { layer?.contents = nil }
        layer?.backgroundColor = Self.inlineBackground
        loupeImageLayer.contents = nil
        loupeContainer.isHidden = true
        loupeFrame = nil
        frozen = nil
        CATransaction.commit()
        needsDisplay = true
    }

    private func makeInlinePreviewImage(_ snapshot: InlineSnapshot) throws -> CGImage {
        if let inlinePreviewBuilder { return try inlinePreviewBuilder(snapshot) }
        return try InlineImage.make(pixels: snapshot.frame.pixels, size: snapshot.frame.size)
    }

    private func installInlineSnapshot(_ snapshot: InlineSnapshot, initial: Bool) throws {
        let image = try makeInlinePreviewImage(snapshot)
        applyInlineDocument(snapshot, preview: image, initial: initial)
    }

    // The Rust edit was accepted even though its preview could not be built:
    // adopt the document state, drop the stale pixels and block output until a
    // later snapshot or an explicit refresh installs a fresh preview.
    private func adoptInlineDocumentWithoutPreview(_ snapshot: InlineSnapshot) {
        applyInlineDocument(snapshot, preview: nil, initial: false)
    }

    private func applyInlineDocument(_ snapshot: InlineSnapshot, preview: CGImage?, initial: Bool) {
        inlineVersion = snapshot.frame.version
        inlineAnnotations = snapshot.annotations
        inlineCropWidth = snapshot.frame.size.width
        inlineCropHeight = snapshot.frame.size.height
        inlineLastSnapshot = snapshot
        inlineReady = true
        if let preview {
            if initial { inlineBaseImage = preview }
            inlinePreviewImage = preview
            inlinePreviewStale = false
            if let sel = selectedViewRect {
                inlinePreviewLayer.frame = sel
                inlineVectorLayer.frame = sel
                inlineHandlesLayer.frame = sel
            }
            inlinePreviewLayer.contentsScale = viewScale
            inlineVectorLayer.contentsScale = viewScale
            inlineHandlesLayer.contentsScale = viewScale
            inlinePreviewLayer.contents = preview
            inlinePreviewLayer.isHidden = false
        } else {
            inlinePreviewStale = true
            inlinePreviewImage = nil
            inlinePreviewLayer.contents = nil
            inlinePreviewLayer.isHidden = true
        }
        updateInlineVectorOverlay()
    }

    // Retry installing the last accepted snapshot. Used by an explicit
    // confirmation after a preview failure; never changes the Rust document.
    @discardableResult
    private func refreshInlinePreview() -> Bool {
        guard let snapshot = inlineLastSnapshot else { return false }
        do {
            try installInlineSnapshot(snapshot, initial: false)
            rebuildHUD()
            return true
        } catch {
            inlinePreviewStale = true
            inlinePreviewImage = nil
            inlinePreviewLayer.contents = nil
            inlinePreviewLayer.isHidden = true
            inlineNoticeText = L10n.inlineEditFailed(error.localizedDescription)
            rebuildHUD()
            return false
        }
    }

    private func revokeDeferredInlineOutput() {
        deferredInlineOutput = nil
    }

    private func removePendingDraft(draftID: Int?) {
        guard let draftID else { return }
        pendingDrafts.removeAll { $0.id == draftID }
    }

    private func validateInlineSelection() {
        if let idx = selectedAnnotationIndex,
           !inlineAnnotations.contains(where: { $0.index == idx }) {
            selectedAnnotationIndex = nil
        }
    }

    private func updateHistoryCounts(after op: PendingInlineOp) {
        switch op {
        case .append, .replace, .remove:
            inlineUndoCount = min(256, inlineUndoCount + 1)
            inlineRedoCount = 0
        case .undo:
            inlineUndoCount = max(0, inlineUndoCount - 1)
            inlineRedoCount = min(256, inlineRedoCount + 1)
        case .redo:
            inlineUndoCount = min(256, inlineUndoCount + 1)
            inlineRedoCount = max(0, inlineRedoCount - 1)
        }
    }

    private func makeDrawing(for op: PendingInlineOp) -> Drawing {
        func configure(_ kind: InlineTool, _ payload: InlinePayload, index: UInt32) -> Drawing {
            var drawing = Drawing(command: kind.command, index: index, rgba: payload.rgba,
                                  width16: payload.width16)
            drawing.points = kind == .pen
                ? payload.points.map(\.capturePoint)
                : [payload.start.capturePoint, payload.end.capturePoint]
            drawing.fillRGBA = payload.fillRGBA
            drawing.aux = payload.aux
            if kind == .text {
                drawing.text = payload.text
                if payload.uploadMask, let mask = payload.maskData {
                    drawing.mask = mask
                    drawing.maskWidth = UInt32(payload.maskWidth)
                    drawing.maskHeight = UInt32(payload.maskHeight)
                }
            }
            return drawing
        }
        switch op {
        case .append(let kind, let payload, _):
            return configure(kind, payload, index: UInt32.max)
        case .replace(let index, let kind, let payload, _):
            return configure(kind, payload, index: UInt32(index))
        case .remove(let index):
            return Drawing(command: UInt32(SP_REMOVE), index: UInt32(index), points: [])
        case .undo:
            return Drawing(command: UInt32(SP_UNDO))
        case .redo:
            return Drawing(command: UInt32(SP_REDO))
        }
    }

    private func dispatchNextInlineEdit() {
        guard inlineActive else { return }
        guard inlineReady, !inlineBusy, !inlineOutputInFlight, !inlinePendingOps.isEmpty else {
            maybeDispatchDeferredOutput()
            return
        }
        let op = inlinePendingOps.removeFirst()
        guard let edit = inlineEdit else {
            removePendingDraft(draftID: op.draftID)
            revokeDeferredInlineOutput()
            inlineNoticeText = L10n.inlineEditFailed(CaptureFailure(Int32(SP_BUSY)).localizedDescription)
            validateInlineSelection()
            rebuildHUD()
            return
        }
        let drawing = makeDrawing(for: op)
        let version = inlineVersion
        inlineBusy = true
        edit(version, drawing) { [weak self] result in
            guard let self else { return }
            self.inlineBusy = false
            guard self.inlineActive else { return }
            switch result {
            case .success(let snapshot):
                self.removePendingDraft(draftID: op.draftID)
                let opensStepEditor = op.draftID != nil && self.pendingStepEditDraftID == op.draftID
                if opensStepEditor { self.pendingStepEditDraftID = nil }
                var previewInstalled = true
                do {
                    try self.installInlineSnapshot(snapshot, initial: false)
                } catch {
                    // The Rust edit was accepted but its preview could not be built:
                    // keep the accepted document, hide the stale image, revoke any
                    // deferred output and keep the failure visible for retry.
                    previewInstalled = false
                    self.adoptInlineDocumentWithoutPreview(snapshot)
                    self.revokeDeferredInlineOutput()
                    self.inlineNoticeText = L10n.inlineEditFailed(error.localizedDescription)
                }
                self.updateHistoryCounts(after: op)
                if previewInstalled {
                    if case .append = op, let last = self.inlineAnnotations.last {
                        self.selectedAnnotationIndex = last.index
                    } else {
                        self.validateInlineSelection()
                    }
                    if self.activeTool != .mosaic {
                        self.inlineNoticeText = nil
                    }
                } else {
                    self.validateInlineSelection()
                }
                self.rebuildHUD()
                if opensStepEditor, previewInstalled, let last = self.inlineAnnotations.last,
                   last.kind == .step {
                    self.selectedAnnotationIndex = last.index
                    self.beginInlineTextEdit(textIndex: nil, stepIndex: last.index, at: nil)
                }
            case .failure(let error):
                self.removePendingDraft(draftID: op.draftID)
                if op.draftID != nil, self.pendingStepEditDraftID == op.draftID { self.pendingStepEditDraftID = nil }
                self.revokeDeferredInlineOutput()
                self.inlineNoticeText = L10n.inlineEditFailed(error.localizedDescription)
                self.validateInlineSelection()
                self.rebuildHUD()
            }
            self.dispatchNextInlineEdit()
        }
    }

    private func maybeDispatchDeferredOutput() {
        guard let destination = deferredInlineOutput, inlineActive, inlineReady, !inlineBusy,
              inlinePendingOps.isEmpty, !inlineOutputInFlight, !hasConfirmed,
              !inlinePreviewStale else { return }
        switch interaction {
        case .drawing, .draggingObject: return
        default: break
        }
        deferredInlineOutput = nil
        fireInlineOutput(destination)
    }

    private func fireInlineOutput(_ destination: Destination) {
        guard !hasConfirmed, inlineActive, !inlinePreviewStale, let px = selectedPixels else { return }
        guard let handler = confirmInline else {
            inlineNoticeText = L10n.inlineEditFailed(CaptureFailure(Int32(SP_BUSY)).localizedDescription)
            rebuildHUD()
            return
        }
        hasConfirmed = true
        inlineOutputInFlight = true
        handler(px, destination)
    }

    func inlineOutputFailed(_ message: String) {
        hasConfirmed = false
        inlineOutputInFlight = false
        inlineNoticeText = message
        rebuildHUD()
        if let pt = hoverPoint { applyCursor(at: pt) }
    }

    func inlineOutputCancelled() {
        hasConfirmed = false
        inlineOutputInFlight = false
        rebuildHUD()
    }

    // MARK: Inline vector overlay and handles

    private func effectiveAnnotations() -> [InlineAnnotation] {
        var out: [InlineAnnotation] = []
        let liveReplace = liveDraft != nil ? liveDraftReplacesIndex : nil
        var pendingReplace: [Int: InlineAnnotation] = [:]
        for draft in pendingDrafts {
            if let index = draft.replacesIndex { pendingReplace[index] = draft.annotation }
        }
        for annotation in inlineAnnotations {
            if let live = liveDraft, liveReplace == annotation.index {
                out.append(live)
            } else if let replacement = pendingReplace[annotation.index] {
                out.append(replacement)
            } else {
                out.append(annotation)
            }
        }
        for draft in pendingDrafts where draft.replacesIndex == nil {
            out.append(draft.annotation)
        }
        if let live = liveDraft, liveReplace == nil {
            out.append(live)
        }
        return out
    }

    private func vectorPath(for a: InlineAnnotation, cropW: Int, cropH: Int, sel: CGRect) -> CGPath {
        func local(_ p: InlinePoint) -> CGPoint {
            CGPoint(
                x: CGFloat(Double(p.x16) / 16.0) / CGFloat(cropW) * sel.width,
                y: sel.height - CGFloat(Double(p.y16) / 16.0) / CGFloat(cropH) * sel.height
            )
        }
        let path = CGMutablePath()
        func boxPath() -> CGRect {
            let minX = min(a.start.x16, a.end.x16), maxX = max(a.start.x16, a.end.x16)
            let minY = min(a.start.y16, a.end.y16), maxY = max(a.start.y16, a.end.y16)
            let p0 = local(InlinePoint(x16: minX, y16: minY))
            let p1 = local(InlinePoint(x16: maxX, y16: maxY))
            return CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y),
                          width: abs(p1.x - p0.x), height: abs(p0.y - p1.y))
        }
        switch a.kind {
        case .rectangle, .highlight, .mosaic, .text:
            path.addRect(boxPath())
        case .ellipse, .step:
            path.addEllipse(in: boxPath())
        case .line, .arrow:
            let s = local(a.start), e = local(a.end)
            path.move(to: s)
            path.addLine(to: e)
            if a.kind == .arrow {
                let dx = e.x - s.x, dy = e.y - s.y
                let dist = hypot(dx, dy)
                let strokePt = a.strokeWidthPx * sel.width / CGFloat(cropW)
                let head = min(3 * strokePt, dist / 2)
                if dist > 0, head >= 0.5 {
                    let ux = dx / dist, uy = dy / dist
                    let bx = e.x - ux * head, by = e.y - uy * head
                    let wx = -uy * (head / 2), wy = ux * (head / 2)
                    path.move(to: CGPoint(x: bx + wx, y: by + wy))
                    path.addLine(to: e)
                    path.addLine(to: CGPoint(x: bx - wx, y: by - wy))
                }
            }
        case .pen:
            if let first = a.points.first {
                path.move(to: local(first))
                for p in a.points.dropFirst() { path.addLine(to: local(p)) }
            }
        }
        return path
    }

    private func updateInlineVectorOverlay() {
        guard let sel = selectedViewRect, let px = selectedPixels else { return }
        let cropW = inlineReady ? inlineCropWidth : Int(px.width)
        let cropH = inlineReady ? inlineCropHeight : Int(px.height)
        guard cropW > 0, cropH > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        inlinePreviewLayer.frame = sel
        inlineVectorLayer.frame = sel
        inlineHandlesLayer.frame = sel
        let needsVector = liveDraft != nil || !pendingDrafts.isEmpty
        if inlineReady && !inlinePreviewStale {
            inlinePreviewLayer.isHidden = false
            inlinePreviewLayer.contents = needsVector ? inlineBaseImage : inlinePreviewImage
        } else {
            // Never show stale pixels after a preview installation failure.
            inlinePreviewLayer.isHidden = true
            inlinePreviewLayer.contents = nil
        }
        if needsVector {
            inlineVectorLayer.isHidden = false
            inlineVectorLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
            func localRect(_ a: InlineAnnotation) -> CGRect {
                let b = a.bounds
                let p0 = inlineLocalViewPoint(InlinePoint(x16: b.minX, y16: b.minY), sel: sel, cropW: cropW, cropH: cropH)
                let p1 = inlineLocalViewPoint(InlinePoint(x16: b.maxX, y16: b.maxY), sel: sel, cropW: cropW, cropH: cropH)
                return CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y),
                              width: abs(p1.x - p0.x), height: abs(p1.y - p0.y))
            }
            for annotation in effectiveAnnotations() {
                let rect = localRect(annotation)
                if annotation.kind == .text {
                    if let mask = annotation.maskData,
                       let image = InlineImage.maskImage(mask, width: annotation.maskWidth,
                                                         height: annotation.maskHeight,
                                                         color: annotation.rgba) {
                        let textLayer = CALayer()
                        textLayer.frame = rect
                        textLayer.contents = image
                        textLayer.contentsScale = viewScale
                        textLayer.contentsGravity = .resize
                        textLayer.magnificationFilter = .nearest
                        inlineVectorLayer.addSublayer(textLayer)
                    } else {
                        let alt = CAShapeLayer()
                        alt.frame = CGRect(origin: .zero, size: sel.size)
                        alt.contentsScale = viewScale
                        alt.path = vectorPath(for: annotation, cropW: cropW, cropH: cropH, sel: sel)
                        alt.fillColor = nil
                        alt.strokeColor = rgbaColor(annotation.rgba)
                        alt.lineWidth = 1.5
                        alt.lineDashPattern = [4, 3]
                        inlineVectorLayer.addSublayer(alt)
                    }
                    continue
                }
                let shape = CAShapeLayer()
                shape.frame = CGRect(origin: .zero, size: sel.size)
                shape.contentsScale = viewScale
                let lineWidth = annotation.strokeWidthPx * sel.width / CGFloat(cropW)
                if annotation.kind == .step {
                    // Digits drawn inside the badge; the badge itself is a filled ellipse.
                    let path = CGMutablePath()
                    path.addEllipse(in: rect)
                    shape.path = path
                    shape.fillColor = rgbaColor(annotation.rgba)
                    shape.strokeColor = nil
                    inlineVectorLayer.addSublayer(shape)
                    let label = CATextLayer()
                    let textHeight = max(8, rect.height * 0.62)
                    label.frame = CGRect(x: rect.minX, y: rect.midY - textHeight * 0.62,
                                         width: rect.width, height: textHeight * 1.2)
                    label.string = "\(annotation.aux)"
                    label.alignmentMode = .center
                    label.font = CGFont("HelveticaNeue-Bold" as CFString) ?? CGFont("Helvetica-Bold" as CFString)
                    label.fontSize = textHeight * 0.86
                    label.foregroundColor = contrastColor(annotation.rgba)
                    label.contentsScale = viewScale
                    inlineVectorLayer.addSublayer(label)
                    continue
                }
                if annotation.kind == .mosaic {
                    // Block grid approximation while a live drag/pending op is in flight;
                    // committed preview pixels come straight from the Rust renderer.
                    let path = CGMutablePath()
                    path.addRect(rect)
                    let blockPx = max(2, CGFloat(annotation.aux))
                    let bw = blockPx / CGFloat(cropW) * sel.width
                    let bh = blockPx / CGFloat(cropH) * sel.height
                    if bw >= 1, bh >= 1 {
                        var x = rect.minX + bw
                        while x < rect.maxX { path.move(to: CGPoint(x: x, y: rect.minY)); path.addLine(to: CGPoint(x: x, y: rect.maxY)); x += bw }
                        var y = rect.minY + bh
                        while y < rect.maxY { path.move(to: CGPoint(x: rect.minX, y: y)); path.addLine(to: CGPoint(x: rect.maxX, y: y)); y += bh }
                    }
                    shape.path = path
                    shape.fillColor = CGColor(srgbRed: 0.45, green: 0.45, blue: 0.45, alpha: 0.35)
                    shape.strokeColor = rgbaColor(annotation.rgba)
                    shape.lineWidth = max(1, lineWidth * 0.35)
                    shape.lineCap = .butt
                    shape.lineJoin = .miter
                    inlineVectorLayer.addSublayer(shape)
                    continue
                }
                shape.path = vectorPath(for: annotation, cropW: cropW, cropH: cropH, sel: sel)
                shape.fillColor = annotation.fillRGBA.map(rgbaColor)
                shape.strokeColor = rgbaColor(annotation.rgba)
                shape.lineWidth = lineWidth
                shape.lineCap = .round
                shape.lineJoin = .round
                inlineVectorLayer.addSublayer(shape)
            }
        } else {
            inlineVectorLayer.isHidden = true
            inlineVectorLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        }
        drawInlineHandles(cropW: cropW, cropH: cropH, sel: sel)
    }

    private func drawInlineHandles(cropW: Int, cropH: Int, sel: CGRect) {
        guard let index = selectedAnnotationIndex else {
            inlineHandlesLayer.path = nil
            inlineHandlesLayer.isHidden = true
            return
        }
        let effective = effectiveAnnotations()
        guard let selected = effective.first(where: { $0.index == index }) else {
            inlineHandlesLayer.path = nil
            inlineHandlesLayer.isHidden = true
            return
        }
        var handlePoints: [InlinePoint] = []
        if selected.handlesAreCorners {
            let b = selected.bounds
            handlePoints = [
                InlinePoint(x16: b.minX, y16: b.minY),
                InlinePoint(x16: b.maxX, y16: b.minY),
                InlinePoint(x16: b.maxX, y16: b.maxY),
                InlinePoint(x16: b.minX, y16: b.maxY),
            ]
        } else if selected.kind == .line || selected.kind == .arrow {
            handlePoints = [selected.start, selected.end]
        }
        guard !handlePoints.isEmpty else {
            inlineHandlesLayer.path = nil
            inlineHandlesLayer.isHidden = true
            return
        }
        let path = CGMutablePath()
        let radius: CGFloat = 4.5
        for point in handlePoints {
            let v = inlineLocalViewPoint(point, sel: sel, cropW: cropW, cropH: cropH)
            path.addEllipse(in: CGRect(x: v.x - radius, y: v.y - radius,
                                       width: radius * 2, height: radius * 2))
        }
        inlineHandlesLayer.path = path
        inlineHandlesLayer.isHidden = false
    }

    // MARK: Inline hit testing and geometry constraints

    private func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        if len2 <= 0 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private func annotationHandle(at point: CGPoint, of a: InlineAnnotation) -> InlineHandle? {
        guard let sel = selectedViewRect else { return nil }
        let cropW = cropPixelWidth, cropH = cropPixelHeight
        guard cropW > 0, cropH > 0 else { return nil }
        var points: [(InlineHandle, InlinePoint)] = []
        if a.handlesAreCorners {
            let b = a.bounds
            points = [
                (.corner(0), InlinePoint(x16: b.minX, y16: b.minY)),
                (.corner(1), InlinePoint(x16: b.maxX, y16: b.minY)),
                (.corner(2), InlinePoint(x16: b.maxX, y16: b.maxY)),
                (.corner(3), InlinePoint(x16: b.minX, y16: b.maxY)),
            ]
        } else if a.kind == .line || a.kind == .arrow {
            points = [(.start, a.start), (.end, a.end)]
        } else {
            return nil
        }
        var best: (InlineHandle, CGFloat)?
        for (handle, p) in points {
            let v = inlineViewPoint(p, sel: sel, cropW: cropW, cropH: cropH)
            let d = hypot(point.x - v.x, point.y - v.y)
            if d <= 9, best == nil || d < best!.1 { best = (handle, d) }
        }
        return best?.0
    }

    private func hitAnnotation(at point: CGPoint) -> InlineAnnotation? {
        guard let sel = selectedViewRect else { return nil }
        let cropW = cropPixelWidth, cropH = cropPixelHeight
        guard cropW > 0, cropH > 0 else { return nil }
        let scaleFactor = sel.width / CGFloat(cropW)
        let list = inlineAnnotations
        func localRect(_ a: InlineAnnotation) -> CGRect {
            let b = a.bounds
            let p0 = inlineViewPoint(InlinePoint(x16: b.minX, y16: b.minY), sel: sel, cropW: cropW, cropH: cropH)
            let p1 = inlineViewPoint(InlinePoint(x16: b.maxX, y16: b.maxY), sel: sel, cropW: cropW, cropH: cropH)
            return CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y),
                          width: abs(p1.x - p0.x), height: abs(p0.y - p1.y))
        }
        for a in list.reversed() {
            switch a.kind {
            case .ellipse, .highlight, .mosaic, .step, .text:
                if localRect(a).insetBy(dx: -3, dy: -3).contains(point) { return a }
            case .rectangle:
                let tol = max(4.0, a.strokeWidthPx * scaleFactor / 2 + 3.0)
                let b = a.bounds
                let tl = inlineViewPoint(InlinePoint(x16: b.minX, y16: b.minY), sel: sel, cropW: cropW, cropH: cropH)
                let tr = inlineViewPoint(InlinePoint(x16: b.maxX, y16: b.minY), sel: sel, cropW: cropW, cropH: cropH)
                let br = inlineViewPoint(InlinePoint(x16: b.maxX, y16: b.maxY), sel: sel, cropW: cropW, cropH: cropH)
                let bl = inlineViewPoint(InlinePoint(x16: b.minX, y16: b.maxY), sel: sel, cropW: cropW, cropH: cropH)
                let d = min(min(distanceToSegment(point, tl, tr), distanceToSegment(point, tr, br)),
                            min(distanceToSegment(point, br, bl), distanceToSegment(point, bl, tl)))
                if d <= tol || localRect(a).contains(point) { return a }
            case .line, .arrow:
                let tol = max(4.0, a.strokeWidthPx * scaleFactor / 2 + 3.0)
                let s = inlineViewPoint(a.start, sel: sel, cropW: cropW, cropH: cropH)
                let e = inlineViewPoint(a.end, sel: sel, cropW: cropW, cropH: cropH)
                if distanceToSegment(point, s, e) <= tol { return a }
            case .pen:
                let tol = max(4.0, a.strokeWidthPx * scaleFactor / 2 + 3.0)
                if a.points.count == 1 {
                    let v = inlineViewPoint(a.points[0], sel: sel, cropW: cropW, cropH: cropH)
                    if hypot(point.x - v.x, point.y - v.y) <= tol { return a }
                } else {
                    var best = CGFloat.greatestFiniteMagnitude
                    var previous: CGPoint?
                    for p in a.points {
                        let v = inlineViewPoint(p, sel: sel, cropW: cropW, cropH: cropH)
                        if let previous { best = min(best, distanceToSegment(point, previous, v)) }
                        previous = v
                    }
                    if best <= tol { return a }
                }
            }
        }
        return nil
    }

    private func constrainedLineEnd(from: InlinePoint, candidate: InlinePoint) -> InlinePoint {
        let W = cropW16, H = cropH16
        let dx = Double(candidate.x16 - from.x16)
        let dy = Double(candidate.y16 - from.y16)
        let length = hypot(dx, dy)
        guard length > 0 else { return from }
        let snapped = (atan2(dy, dx) / (Double.pi / 4)).rounded() * (Double.pi / 4)
        var ux = cos(snapped), uy = sin(snapped)
        if abs(ux) < 1e-9 { ux = 0 }
        if abs(uy) < 1e-9 { uy = 0 }
        var projection = dx * ux + dy * uy
        guard projection > 0 else { return from }
        var maxLength = Double.greatestFiniteMagnitude
        if ux > 1e-9 { maxLength = min(maxLength, Double(W - from.x16) / ux) }
        else if ux < -1e-9 { maxLength = min(maxLength, Double(-from.x16) / ux) }
        if uy > 1e-9 { maxLength = min(maxLength, Double(H - from.y16) / uy) }
        else if uy < -1e-9 { maxLength = min(maxLength, Double(-from.y16) / uy) }
        projection = min(projection, max(0, maxLength))
        var end = InlinePoint(
            x16: clamp64(from.x16 + Int64((ux * projection).rounded()), 0, W),
            y16: clamp64(from.y16 + Int64((uy * projection).rounded()), 0, H)
        )
        if end == from {
            let sx: Int64 = ux > 0.3 ? 1 : (ux < -0.3 ? -1 : 0)
            let sy: Int64 = uy > 0.3 ? 1 : (uy < -0.3 ? -1 : 0)
            let alternate = InlinePoint(
                x16: clamp64(from.x16 + sx, 0, W),
                y16: clamp64(from.y16 + sy, 0, H)
            )
            if alternate != from { end = alternate }
        }
        return end
    }

    private func constrainedDrawingPoint(tool: InlineTool, start: InlinePoint, candidate: InlinePoint, shift: Bool) -> InlinePoint {
        let W = cropW16, H = cropH16
        switch tool {
        case .rectangle, .ellipse, .highlight, .mosaic:
            var ex = candidate.x16, ey = candidate.y16
            if shift && tool != .mosaic {
                let dx = ex - start.x16, dy = ey - start.y16
                let sx: Int64 = dx >= 0 ? 1 : -1
                let sy: Int64 = dy >= 0 ? 1 : -1
                let maxX = sx > 0 ? W - start.x16 : start.x16
                let maxY = sy > 0 ? H - start.y16 : start.y16
                var side = min(max(abs(dx), abs(dy)), maxX, maxY)
                side = max(0, side)
                ex = start.x16 + sx * side
                ey = start.y16 + sy * side
            }
            if ex == start.x16 { ex = clamp64(ex + (ex < W ? 1 : -1), 0, W) }
            if ey == start.y16 { ey = clamp64(ey + (ey < H ? 1 : -1), 0, H) }
            return InlinePoint(x16: clamp64(ex, 0, W), y16: clamp64(ey, 0, H))
        case .line, .arrow:
            if shift { return constrainedLineEnd(from: start, candidate: candidate) }
            return candidate
        case .pen, .text, .step:
            return candidate
        }
    }

    private func movedAnnotation(_ original: InlineAnnotation, delta: (Int64, Int64), shift: Bool) -> InlineAnnotation {
        let W = cropW16, H = cropH16
        var dx = delta.0, dy = delta.1
        if shift {
            if abs(dx) >= abs(dy) { dy = 0 } else { dx = 0 }
        }
        if original.kind == .text {
            // Text boxes must stay whole-pixel aligned so the stored mask origin
            // continues to match the Rust geometry exactly.
            dx = Int64((Double(dx) / 16.0).rounded()) * 16
            dy = Int64((Double(dy) / 16.0).rounded()) * 16
        }
        let b = original.bounds
        dx = clamp64(dx, -b.minX, W - b.maxX)
        dy = clamp64(dy, -b.minY, H - b.maxY)
        if original.kind == .text {
            dx = Int64((Double(dx) / 16.0).rounded()) * 16
            dy = Int64((Double(dy) / 16.0).rounded()) * 16
        }
        return original.translated(dx: dx, dy: dy)
    }

    private func resizedAnnotation(_ original: InlineAnnotation, handle: InlineHandle, delta: (Int64, Int64), shift: Bool) -> InlineAnnotation {
        let W = cropW16, H = cropH16
        if original.kind.isResizable {
            guard case .corner(let idx) = handle, idx >= 0, idx < 4 else { return original }
            let b = original.bounds
            let corners = [
                InlinePoint(x16: b.minX, y16: b.minY),
                InlinePoint(x16: b.maxX, y16: b.minY),
                InlinePoint(x16: b.maxX, y16: b.maxY),
                InlinePoint(x16: b.minX, y16: b.maxY),
            ]
            let opposite = corners[(idx + 2) % 4]
            var mx = clamp64(corners[idx].x16 + delta.0, 0, W)
            var my = clamp64(corners[idx].y16 + delta.1, 0, H)
            if shift {
                let sx: Int64 = mx >= opposite.x16 ? 1 : -1
                let sy: Int64 = my >= opposite.y16 ? 1 : -1
                let maxX = sx > 0 ? W - opposite.x16 : opposite.x16
                let maxY = sy > 0 ? H - opposite.y16 : opposite.y16
                var side = max(abs(mx - opposite.x16), abs(my - opposite.y16))
                side = min(side, maxX, maxY)
                side = max(1, side)
                mx = opposite.x16 + sx * side
                my = opposite.y16 + sy * side
            } else {
                if mx == opposite.x16 { mx = clamp64(mx + (mx < W ? 1 : -1), 0, W) }
                if my == opposite.y16 { my = clamp64(my + (my < H ? 1 : -1), 0, H) }
                if mx == opposite.x16 || my == opposite.y16 { return original }
            }
            return original.replacing(
                start: InlinePoint(x16: min(mx, opposite.x16), y16: min(my, opposite.y16)),
                end: InlinePoint(x16: max(mx, opposite.x16), y16: max(my, opposite.y16)),
                points: []
            )
        }
        if original.kind == .line || original.kind == .arrow {
            let h = handle
            let fixed: InlinePoint
            let moving: InlinePoint
            if h == .start { fixed = original.end; moving = original.start }
            else if h == .end { fixed = original.start; moving = original.end }
            else { return original }
            var candidate = InlinePoint(
                x16: clamp64(moving.x16 + delta.0, 0, W),
                y16: clamp64(moving.y16 + delta.1, 0, H)
            )
            if shift { candidate = constrainedLineEnd(from: fixed, candidate: candidate) }
            if candidate == fixed { return original }
            if h == .start { return original.movingEndpoint(start: candidate) }
            return original.movingEndpoint(end: candidate)
        }
        return original
    }

    // MARK: Inline actions

    @objc private func toolButtonPressed(_ sender: NSButton) {
        guard let tool = InlineTool(rawValue: UInt32(sender.tag)) else { return }
        selectTool(tool, toggle: true)
    }

    private func selectTool(_ tool: InlineTool, toggle: Bool) {
        guard !hasConfirmed, !inlineOutputInFlight, deferredInlineOutput == nil, !inlineDragActive else { return }
        if toggle, activeTool == tool { activeTool = nil } else { activeTool = tool }
        if let activeTool {
            let command = Int(activeTool.command)
            let style: ToolStyle
            if rememberToolStyles, let remembered = sessionToolStyles[command] {
                style = remembered
            } else if let provided = toolDefaultsProvider?(command) {
                style = provided
            } else {
                style = .defaultStyle
            }
            colorIndex = style.colorIndex
            widthIndex = style.widthIndex
        }
        if activeTool == .mosaic {
            inlineNoticeText = L10n.mosaicNotRedaction
        } else if inlineNoticeText == L10n.mosaicNotRedaction {
            inlineNoticeText = nil
        }
        liveDraft = nil
        liveDraftReplacesIndex = nil
        rebuildHUD()
        if let pt = hoverPoint { applyCursor(at: pt) }
    }

    @objc private func menuSelectTool(_ sender: NSMenuItem) {
        guard let tool = InlineTool(rawValue: UInt32(sender.tag)) else { return }
        selectTool(tool, toggle: false)
    }

    @objc private func menuSelectColor(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < Self.inlinePalette.count else { return }
        colorIndex = sender.tag
        rememberCurrentStyle()
        rebuildHUD()
    }

    @objc private func menuSelectWidth(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < StrokeWidthBar.defaultOptions.count else { return }
        widthIndex = sender.tag
        rememberCurrentStyle()
        rebuildHUD()
    }

    private func rememberCurrentStyle() {
        guard activeTool != nil else { return }
        let style = ToolStyle(colorIndex: colorIndex, widthIndex: widthIndex)
        if rememberToolStyles, let tool = activeTool {
            sessionToolStyles[Int(tool.command)] = style
        }
    }

    @objc private func menuSetDefaultStyle() {
        guard let command = activeTool.map({ Int($0.command) })
                ?? selectedAnnotationIndex.flatMap({ idx in inlineAnnotations.first(where: { $0.index == idx }).map { Int($0.kind.command) } })
        else { return }
        let style = ToolStyle(colorIndex: colorIndex, widthIndex: widthIndex)
        onSetDefaultStyle?(command, style)
        inlineNoticeText = L10n.editorStyleDefaultSet
        rebuildHUD()
    }

    @objc private func menuDeleteAnnotation() { deleteSelectedInline() }
    @objc private func deleteAnnotationAction() { deleteSelectedInline() }
    @objc private func undoInlineAction() { undoInline() }
    @objc private func redoInlineAction() { redoInline() }

    private func deleteSelectedInline() {
        guard inlineActive, inlineEditingEnabled, !inlineDragActive,
              let index = selectedAnnotationIndex,
              inlineAnnotations.contains(where: { $0.index == index }) else { return }
        selectedAnnotationIndex = nil
        liveDraft = nil
        liveDraftReplacesIndex = nil
        inlinePendingOps.append(.remove(index: index))
        dispatchNextInlineEdit()
        updateInlineVectorOverlay()
        rebuildHUD()
    }

    private func undoInline() {
        guard inlineActive, inlineEditingEnabled, !inlineDragActive, inlineUndoCount > 0 else { return }
        inlinePendingOps.append(.undo)
        dispatchNextInlineEdit()
    }

    private func redoInline() {
        guard inlineActive, inlineEditingEnabled, !inlineDragActive, inlineRedoCount > 0 else { return }
        inlinePendingOps.append(.redo)
        dispatchNextInlineEdit()
    }

    // MARK: Inline pointer handling

    private func performPendingInlineClickIfNeeded() {
        guard let pending = pendingInlineClick else { return }
        pendingInlineClick = nil
        guard inlineActive, inlineReady, inlineEditingEnabled else { return }
        let loc = inlineViewPoint(pending.local)
        switch pending.tool {
        case .text:
            if let hit = hitAnnotation(at: loc), hit.kind == .text {
                selectedAnnotationIndex = hit.index
                beginInlineTextEdit(textIndex: hit.index, stepIndex: nil, at: nil)
            } else if pending.clickCount >= 2, let hit = hitAnnotation(at: loc), hit.kind == .step {
                selectedAnnotationIndex = hit.index
                beginInlineTextEdit(textIndex: nil, stepIndex: hit.index, at: nil)
            } else {
                beginInlineTextEdit(textIndex: nil, stepIndex: nil, at: pending.local)
            }
        case .step:
            if let hit = hitAnnotation(at: loc) {
                // Existing markers win over placement: select, then edit on a double click.
                selectedAnnotationIndex = hit.index
                if pending.clickCount >= 2, hit.kind == .step {
                    beginInlineTextEdit(textIndex: nil, stepIndex: hit.index, at: nil)
                } else {
                    rebuildHUD()
                }
            } else {
                placeStep(at: pending.local, editAfter: pending.clickCount >= 2)
            }
        default:
            break
        }
    }

    private func placeStep(at local: InlinePoint, editAfter: Bool = false) {
        guard inlineActive, inlineReady, inlineEditingEnabled else { return }
        guard Self.nextStepNumber(in: effectiveAnnotations()) != nil else {
            inlineNoticeText = L10n.stepLimitReached
            rebuildHUD()
            return
        }
        guard let draft = draftAnnotation(tool: .step, rgba: currentRGBA, width16: currentWidth16,
                                          start: local, end: local, points: []) else {
            inlineNoticeText = L10n.stepLimitReached
            rebuildHUD()
            return
        }
        let id = nextDraftID
        nextDraftID += 1
        pendingDrafts.append(PendingInlineDraft(id: id, annotation: draft, replacesIndex: nil))
        inlinePendingOps.append(.append(kind: .step, payload: InlinePayload(annotation: draft), draftID: id))
        if editAfter { pendingStepEditDraftID = id }
        dispatchNextInlineEdit()
        updateInlineVectorOverlay()
        rebuildHUD()
    }

    private func beginInlineTextEdit(textIndex: Int?, stepIndex: Int?, at local: InlinePoint?) {
        guard inlineActive, inlineReady, inlineEditingEnabled else { return }
        inlineTextField?.removeFromSuperview()
        inlineTextField = nil
        inlineEditingTextIndex = textIndex
        inlineEditingStepIndex = stepIndex
        // Initialize by object type: step editors show the number, text editors
        // show the original string (never the stored font-size value).
        let editing: InlineAnnotation?
        if let stepIndex {
            editing = inlineAnnotations.first(where: { $0.index == stepIndex && $0.kind == .step })
            if editing == nil { inlineEditingStepIndex = nil; return }
        } else if let textIndex {
            editing = inlineAnnotations.first(where: { $0.index == textIndex && $0.kind == .text })
            if editing == nil { inlineEditingTextIndex = nil; return }
        } else {
            editing = nil
        }
        guard let sel = selectedViewRect else { return }
        let field: NSTextField
        if let step = editing, step.kind == .step, inlineEditingStepIndex != nil {
            let cx = inlineViewPoint(InlinePoint(x16: (step.start.x16 + step.end.x16) / 2,
                                                 y16: (step.start.y16 + step.end.y16) / 2),
                                     sel: sel, cropW: cropPixelWidth, cropH: cropPixelHeight)
            field = NSTextField(frame: CGRect(x: cx.x - 36, y: cx.y - 12, width: 72, height: 24))
            field.stringValue = "\(step.aux)"
            field.setAccessibilityLabel(L10n.stepEditorAccessibility)
        } else if let text = editing, text.kind == .text, inlineEditingTextIndex != nil {
            let b = text.bounds
            let topLeft = InlinePoint(x16: b.minX, y16: b.minY)
            let p = inlineViewPoint(topLeft, sel: sel, cropW: cropPixelWidth, cropH: cropPixelHeight)
            field = NSTextField(frame: CGRect(x: p.x, y: p.y - 26, width: min(320, max(120, sel.maxX - p.x)), height: 26))
            field.stringValue = text.text
            field.setAccessibilityLabel(L10n.textEditorAccessibility)
        } else {
            let raw = local ?? InlinePoint(x16: 0, y16: 0)
            let px = min(max(raw.x16 / 16, 0), Int64(max(0, cropPixelWidth - 1)))
            let py = min(max(raw.y16 / 16, 0), Int64(max(0, cropPixelHeight - 1)))
            inlineTextOrigin = InlinePoint(x16: px * 16, y16: py * 16)
            let p = inlineViewPoint(inlineTextOrigin, sel: sel, cropW: cropPixelWidth, cropH: cropPixelHeight)
            let maxWidth = max(120, sel.maxX - p.x)
            field = NSTextField(frame: CGRect(x: p.x, y: p.y - 26, width: min(280, maxWidth), height: 26))
            field.stringValue = ""
            field.placeholderString = L10n.toolText
            field.setAccessibilityLabel(L10n.textEditorAccessibility)
        }
        field.font = NSFont.systemFont(ofSize: 13)
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .default
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        field.currentEditor()?.moveToEndOfLine(nil)
        inlineTextField = field
    }

    private func cancelInlineTextEditor() {
        guard let field = inlineTextField else { return }
        field.delegate = nil
        field.removeFromSuperview()
        inlineTextField = nil
        inlineEditingTextIndex = nil
        inlineEditingStepIndex = nil
        window?.makeFirstResponder(self)
    }

    private func commitInlineTextEditor() {
        guard let field = inlineTextField else { return }
        let raw = field.stringValue
        let textIndex = inlineEditingTextIndex
        let stepIndex = inlineEditingStepIndex
        field.delegate = nil
        field.removeFromSuperview()
        inlineTextField = nil
        inlineEditingTextIndex = nil
        inlineEditingStepIndex = nil
        window?.makeFirstResponder(self)
        guard inlineActive, inlineReady, inlineEditingEnabled else { return }
        if let stepIndex {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let original = inlineAnnotations.first(where: { $0.index == stepIndex && $0.kind == .step }) else { return }
            guard let value = Int(trimmed), (1...999).contains(value) else {
                inlineNoticeText = (Int(trimmed) ?? 0) > 999 ? L10n.stepLimitReached : L10n.stepInvalid
                rebuildHUD()
                return
            }
            if UInt32(value) == original.aux { rebuildHUD(); return }
            let modified = original.replacing(aux: UInt32(value))
            let id = nextDraftID; nextDraftID += 1
            pendingDrafts.append(PendingInlineDraft(id: id, annotation: modified, replacesIndex: stepIndex))
            inlinePendingOps.append(.replace(index: stepIndex, kind: .step,
                                             payload: InlinePayload(annotation: modified), draftID: id))
            dispatchNextInlineEdit(); updateInlineVectorOverlay(); rebuildHUD()
            return
        }
        let original = textIndex.flatMap { idx in
            inlineAnnotations.first(where: { $0.index == idx && $0.kind == .text })
        }
        if raw.isEmpty { rebuildHUD(); return }
        if let original, raw == original.text { rebuildHUD(); return }
        if raw.count > 256 || raw.utf8.count > 1024 {
            inlineNoticeText = L10n.textTooLong; rebuildHUD(); return
        }
        let fontPx = CGFloat(original.map { $0.aux } ?? UInt32(TextMask.defaultFontSize * 16)) / 16.0
        let mask: TextMask.Result
        do {
            mask = try TextMask.make(text: raw, fontSize: fontPx)
        } catch {
            inlineNoticeText = error.localizedDescription
            rebuildHUD()
            return
        }
        let maskW16 = Int64(mask.width) * 16, maskH16 = Int64(mask.height) * 16
        guard maskW16 <= cropW16, maskH16 <= cropH16 else {
            inlineNoticeText = L10n.textTooLarge; rebuildHUD(); return
        }
        var x0 = original?.bounds.minX ?? inlineTextOrigin.x16
        var y0 = original?.bounds.minY ?? inlineTextOrigin.y16
        x0 = clamp64(x0, 0, max(0, cropW16 - maskW16))
        y0 = clamp64(y0, 0, max(0, cropH16 - maskH16))
        // Keep the text box whole-pixel aligned for mask identity.
        x0 = (x0 / 16) * 16
        y0 = (y0 / 16) * 16
        let origin = InlinePoint(x16: x0, y16: y0)
        let corner = InlinePoint(x16: x0 + maskW16, y16: y0 + maskH16)
        let font16 = UInt32((fontPx * 16).rounded())
        let annotation = InlineAnnotation(
            index: original?.index ?? -1, kind: .text,
            rgba: original?.rgba ?? currentRGBA, width16: original?.width16 ?? currentWidth16,
            start: origin, end: corner, points: [origin, corner],
            fillRGBA: nil, aux: font16, text: raw,
            maskWidth: mask.width, maskHeight: mask.height, maskData: mask.data
        )
        let id = nextDraftID; nextDraftID += 1
        if let original {
            pendingDrafts.append(PendingInlineDraft(id: id, annotation: annotation, replacesIndex: original.index))
            inlinePendingOps.append(.replace(index: original.index, kind: .text,
                                             payload: InlinePayload(annotation: annotation, uploadMask: true),
                                             draftID: id))
        } else {
            pendingDrafts.append(PendingInlineDraft(id: id, annotation: annotation, replacesIndex: nil))
            inlinePendingOps.append(.append(kind: .text,
                                            payload: InlinePayload(annotation: annotation, uploadMask: true),
                                            draftID: id))
        }
        inlineNoticeText = nil
        dispatchNextInlineEdit(); updateInlineVectorOverlay(); rebuildHUD()
    }

    private func mouseDownInline(at loc: CGPoint, clickCount: Int) {
        guard let sel = selectedViewRect, let px = selectedPixels else { return }
        let local = inlinePoint(from: loc)
        guard inlineReady else {
            // The document snapshot is still on its way: remember the latest
            // click (including its count) so it is applied once it arrives.
            if let tool = activeTool, tool == .text || tool == .step {
                pendingInlineClick = (tool, local, clickCount)
            }
            return
        }
        if clickCount >= 2 {
            if let hit = hitAnnotation(at: loc), hit.kind == .text {
                selectedAnnotationIndex = hit.index
                beginInlineTextEdit(textIndex: hit.index, stepIndex: nil, at: nil)
                return
            }
            if let hit = hitAnnotation(at: loc), hit.kind == .step {
                selectedAnnotationIndex = hit.index
                beginInlineTextEdit(textIndex: nil, stepIndex: hit.index, at: nil)
                return
            }
        }
        if let tool = activeTool, tool == .text {
            if let hit = hitAnnotation(at: loc), hit.kind == .text {
                selectedAnnotationIndex = hit.index
                beginInlineTextEdit(textIndex: hit.index, stepIndex: nil, at: nil)
            } else {
                beginInlineTextEdit(textIndex: nil, stepIndex: nil, at: local)
            }
            return
        }
        if let tool = activeTool, tool == .step {
            if let hit = hitAnnotation(at: loc) {
                // Existing markers win over placement: select now, drag to move,
                // double-click to renumber. Only blank canvas places a new step.
                selectedAnnotationIndex = hit.index
                liveDraft = nil
                liveDraftReplacesIndex = nil
                interaction = .draggingObject(index: hit.index, mode: .move, original: hit,
                                              start: local, current: local)
                rebuildHUD()
                applyCursor(at: loc)
                return
            }
            if clickCount >= 2, let pending = pendingStepDraft(at: loc) {
                // The first click is still being committed by the worker; open
                // its editor as soon as the accepted snapshot arrives.
                pendingStepEditDraftID = pending.id
                return
            }
            placeStep(at: local, editAfter: clickCount >= 2)
            return
        }
        if sel.insetBy(dx: -10, dy: -10).contains(loc),
           let index = selectedAnnotationIndex,
           let annotation = inlineAnnotations.first(where: { $0.index == index }),
           let handle = annotationHandle(at: loc, of: annotation) {
            selectedAnnotationIndex = index
            liveDraft = nil
            liveDraftReplacesIndex = nil
            interaction = .draggingObject(index: index, mode: .handle(handle), original: annotation,
                                          start: local, current: local)
            applyCursor(at: loc)
            updateInlineVectorOverlay()
            return
        }
        if let hit = hitAnnotation(at: loc) {
            selectedAnnotationIndex = hit.index
            liveDraft = nil
            liveDraftReplacesIndex = nil
            interaction = .draggingObject(index: hit.index, mode: .move, original: hit,
                                          start: local, current: local)
            rebuildHUD()
            applyCursor(at: loc)
            return
        }
        if let tool = activeTool {
            guard let draft = makeDraft(tool: tool, start: local, end: local, points: [local]) else {
                inlineNoticeText = L10n.stepLimitReached
                rebuildHUD()
                return
            }
            interaction = .drawing(tool: tool, start: local, current: local, points: [local], opened: true)
            liveDraft = draft
            liveDraftReplacesIndex = nil
            applyCursor(at: loc)
            updateInlineVectorOverlay()
            return
        }
        interaction = nil
        selectedAnnotationIndex = nil
        liveDraft = nil
        liveDraftReplacesIndex = nil
        _ = px
        rebuildHUD()
    }

    private func updateDrawingInteraction(tool: InlineTool, start: InlinePoint, current: InlinePoint,
                                          points: [InlinePoint], opened: Bool, endView: CGPoint, shift: Bool) {
        var opened = opened
        if !opened {
            let startView = inlineViewPoint(start)
            if hypot(endView.x - startView.x, endView.y - startView.y) < 2.0 { return }
            beginInlineOpenIfNeeded()
            opened = true
        }
        let raw = inlinePoint(from: endView)
        var end = current
        var nextPoints = points
        if tool == .pen {
            if nextPoints.isEmpty { nextPoints = [start] }
            if raw != nextPoints.last!, nextPoints.count < 8192 {
                nextPoints.append(raw)
            }
            end = nextPoints.last ?? raw
        } else {
            end = constrainedDrawingPoint(tool: tool, start: start, candidate: raw, shift: shift)
        }
        interaction = .drawing(tool: tool, start: start, current: end, points: nextPoints, opened: opened)
        liveDraft = makeDraft(tool: tool, start: start, end: end, points: nextPoints)
        liveDraftReplacesIndex = nil
        if liveDraft == nil { inlineNoticeText = L10n.stepLimitReached }
        updateInlineVectorOverlay()
        applyCursor(at: endView)
    }

    private func updateDraggingObject(index: Int, mode: InlineDragMode, original: InlineAnnotation,
                                      start: InlinePoint, endView: CGPoint, shift: Bool) {
        let local = inlinePoint(from: endView)
        let delta = (local.x16 - start.x16, local.y16 - start.y16)
        let modified: InlineAnnotation
        switch mode {
        case .move:
            modified = movedAnnotation(original, delta: delta, shift: shift)
        case .handle(let handle):
            modified = resizedAnnotation(original, handle: handle, delta: delta, shift: shift)
        }
        let changed = modified.start != original.start || modified.end != original.end
            || modified.points != original.points
        if changed {
            liveDraft = modified
            liveDraftReplacesIndex = index
        } else {
            liveDraft = nil
            liveDraftReplacesIndex = nil
        }
        interaction = .draggingObject(index: index, mode: mode, original: original, start: start, current: local)
        updateInlineVectorOverlay()
    }

    private func commitDrawing(tool: InlineTool) {
        guard let draft = liveDraft else {
            updateInlineVectorOverlay()
            rebuildHUD()
            return
        }
        liveDraft = nil
        liveDraftReplacesIndex = nil
        let valid: Bool
        switch tool {
        case .rectangle, .ellipse, .highlight, .mosaic, .step:
            valid = draft.end.x16 > draft.start.x16 && draft.end.y16 > draft.start.y16
        case .line, .arrow:
            valid = draft.start != draft.end
        case .pen:
            valid = draft.points.count >= 2 && zip(draft.points, draft.points.dropFirst()).allSatisfy { $0 != $1 }
        case .text:
            valid = false
        }
        guard valid else {
            updateInlineVectorOverlay()
            rebuildHUD()
            return
        }
        let id = nextDraftID
        nextDraftID += 1
        pendingDrafts.append(PendingInlineDraft(id: id, annotation: draft, replacesIndex: nil))
        inlinePendingOps.append(.append(kind: tool, payload: InlinePayload(annotation: draft, uploadMask: false), draftID: id))
        dispatchNextInlineEdit()
        updateInlineVectorOverlay()
        rebuildHUD()
    }

    private func commitObjectDrag(index: Int, original: InlineAnnotation) {
        guard let modified = liveDraft, liveDraftReplacesIndex == index else {
            liveDraft = nil
            liveDraftReplacesIndex = nil
            updateInlineVectorOverlay()
            rebuildHUD()
            return
        }
        liveDraft = nil
        liveDraftReplacesIndex = nil
        let changed = modified.start != original.start || modified.end != original.end
            || modified.points != original.points
        guard changed else {
            updateInlineVectorOverlay()
            rebuildHUD()
            return
        }
        let valid: Bool
        switch original.kind {
        case .rectangle, .ellipse, .highlight, .mosaic, .step:
            valid = modified.end.x16 > modified.start.x16 && modified.end.y16 > modified.start.y16
        case .line, .arrow:
            valid = modified.start != modified.end
        case .pen:
            valid = modified.points.count >= 2
                && zip(modified.points, modified.points.dropFirst()).allSatisfy { $0 != $1 }
        case .text:
            valid = modified.text == original.text && modified.maskWidth == original.maskWidth
                && modified.maskHeight == original.maskHeight
                && modified.start.x16 % 16 == 0 && modified.start.y16 % 16 == 0
                && modified.end.x16 > modified.start.x16 && modified.end.y16 > modified.start.y16
        }
        guard valid else {
            updateInlineVectorOverlay()
            rebuildHUD()
            return
        }
        let id = nextDraftID
        nextDraftID += 1
        pendingDrafts.append(PendingInlineDraft(id: id, annotation: modified, replacesIndex: index))
        inlinePendingOps.append(.replace(index: index, kind: original.kind,
                                         payload: InlinePayload(annotation: modified, uploadMask: false),
                                         draftID: id))
        dispatchNextInlineEdit()
        updateInlineVectorOverlay()
        rebuildHUD()
    }

    // MARK: - Mouse & Keyboard Events

    override func mouseMoved(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        hoverPoint = loc
        if inlineActive {
            hoveredHandle = nil
            hoveringPin = false
            applyCursor(at: loc)
            return
        }
        hoveredHandle = (interaction == nil) ? handle(at: loc) : nil
        hoveringPin = (interaction == nil) && (pinButtonFrame?.contains(loc) == true)
        applyCursor(at: loc)
        rebuildHUD()
    }

    override func mouseDown(with event: NSEvent) {
        guard !hasConfirmed else { return }
        let loc = convert(event.locationInWindow, from: nil)
        hoverPoint = loc
        if inlineTextField != nil {
            commitInlineTextEditor()
        }
        scrollNoticeText = nil
        if windowNoticeText != nil {
            windowNoticeText = nil
            windowCandidateIndex = nil
            rebuildHUD()
        }
        if inlineNoticeText != nil && activeTool != .mosaic {
            inlineNoticeText = nil
            rebuildHUD()
        }
        #if DEVICE_TRIALS
        DeviceProbe.mark("input")
        #endif

        // 1. Toolbar drag grip / background (when user drags toolbar out of the way).
        if let bar = toolbarContainer, !bar.isHidden, bar.frame.contains(loc) {
            interaction = .draggingToolbar(down: loc, origin: bar.frame.origin, previousManual: manualToolbarOrigin)
            applyCursor(at: loc)
            return
        }

        if inlineActive {
            guard !inlineOutputInFlight, deferredInlineOutput == nil else { return }
            mouseDownInline(at: loc, clickCount: event.clickCount)
            return
        }

        // 2. Floating top-right circular Pin button (press + release inside confirms once).
        if let pinRect = pinButtonFrame, pinRect.contains(loc) {
            interaction = .pressingPin(inside: true)
            applyCursor(at: loc)
            rebuildHUD()
            return
        }

        // 3. Corner or edge resize handle (unless Option forces move on tiny box).
        if !event.modifierFlags.contains(.option), let h = handle(at: loc), let anchor = selectedPixels {
            hoveredHandle = h
            interaction = .resizing(handle: h, down: loc, anchor: anchor)
            applyCursor(at: loc)
            rebuildHUD()
            return
        }

        // 4. Inside existing selection: draw with active tool, otherwise click retains / drag translates / double-click pins.
        if let sel = selectedViewRect, let anchor = selectedPixels, sel.contains(loc) {
            if let tool = activeTool {
                let local = inlinePoint(from: loc)
                if tool == .text || tool == .step {
                    pendingInlineClick = (tool, local, event.clickCount)
                    liveDraft = nil
                    liveDraftReplacesIndex = nil
                    beginInlineOpenIfNeeded()
                    applyCursor(at: loc)
                    return
                }
                interaction = .drawing(tool: tool, start: local, current: local, points: [local], opened: false)
                liveDraft = nil
                liveDraftReplacesIndex = nil
                applyCursor(at: loc)
                return
            }
            interaction = .moving(down: loc, anchor: anchor, moved: false)
            applyCursor(at: loc)
            return
        }

        // 5. Outside selection: drag to create a new selection (Esc rolls back).
        interaction = .creating(start: loc, rollback: selectedPixels)
        applyCursor(at: loc)
        rebuildHUD()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !hasConfirmed, let active = interaction else { return }
        let end = convert(event.locationInWindow, from: nil)
        hoverPoint = end
        let shift = event.modifierFlags.contains(.shift)
        switch active {
        case .drawing(let tool, let start, let current, let points, let opened):
            updateDrawingInteraction(tool: tool, start: start, current: current, points: points,
                                     opened: opened, endView: end, shift: shift)
            return
        case .draggingObject(let index, let mode, let original, let start, _):
            updateDraggingObject(index: index, mode: mode, original: original, start: start,
                                 endView: end, shift: shift)
            return
        default:
            break
        }
        guard let frameSize = framePixelSize else { return }
        let sx = CGFloat(frameSize.width) / max(1, bounds.width)
        let sy = CGFloat(frameSize.height) / max(1, bounds.height)

        switch active {
        case .pressingPin:
            interaction = .pressingPin(inside: pinButtonFrame?.contains(end) == true)
            rebuildHUD()
        case .draggingToolbar(let down, let origin, let prevManual):
            let safe = bounds.insetBy(dx: Self.edgeMargin, dy: Self.edgeMargin)
            let size = toolbarContainer?.frame.size ?? .zero
            let next = clampOrigin(CGPoint(x: origin.x + (end.x - down.x), y: origin.y + (end.y - down.y)),
                                   size: size, within: safe)
            manualToolbarOrigin = next
            interaction = .draggingToolbar(down: down, origin: origin, previousManual: prevManual)
            toolbarContainer?.frame.origin = next
            rebuildHUD()
        case .resizing(let h, let down, let anchor):
            windowCandidateIndex = nil
            windowNoticeText = nil
            let dxPx = Int(((end.x - down.x) * sx).rounded())
            let dyPx = Int((-(end.y - down.y) * sy).rounded())
            selectedPixels = frameSize.resizePixels(anchor, handle: h, dx: dxPx, dy: dyPx)
            manualToolbarOrigin = nil
            applyCursor(at: end)
            rebuildHUD()
        case .moving(let down, let anchor, let moved):
            windowCandidateIndex = nil
            windowNoticeText = nil
            let dxPx = Int(((end.x - down.x) * sx).rounded())
            let dyPx = Int((-(end.y - down.y) * sy).rounded())
            if moved || dxPx != 0 || dyPx != 0 {
                interaction = .moving(down: down, anchor: anchor, moved: true)
                selectedPixels = frameSize.translatePixels(anchor, dx: dxPx, dy: dyPx)
                manualToolbarOrigin = nil
                applyCursor(at: end)
                rebuildHUD()
            }
        case .creating(let startPt, _):
            windowCandidateIndex = nil
            windowNoticeText = nil
            let raw = CGRect(x: startPt.x, y: startPt.y, width: end.x - startPt.x, height: end.y - startPt.y)
                .standardized.intersection(bounds)
            if !raw.isNull && !raw.isEmpty {
                selectedPixels = frameSize.selection(raw, in: bounds.size)
                manualToolbarOrigin = nil
            }
            applyCursor(at: end)
            rebuildHUD()
        case .drawing, .draggingObject:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard !hasConfirmed, let active = interaction else { return }
        let end = convert(event.locationInWindow, from: nil)
        hoverPoint = end
        let shift = event.modifierFlags.contains(.shift)

        switch active {
        case .pressingPin:
            let inside = pinButtonFrame?.contains(end) == true
            interaction = nil
            hoveringPin = inside
            if inside {
                pinSelection()
            } else {
                rebuildHUD()
            }
            applyCursor(at: end)
        case .moving(_, _, let moved):
            interaction = nil
            if !moved && event.clickCount == 2 {
                pinSelection()
                return
            }
            hoveredHandle = handle(at: end)
            hoveringPin = pinButtonFrame?.contains(end) == true
            rebuildHUD()
            applyCursor(at: end)
        case .creating(let startPt, _):
            if let frameSize = framePixelSize {
                let raw = CGRect(x: startPt.x, y: startPt.y, width: end.x - startPt.x, height: end.y - startPt.y)
                    .standardized.intersection(bounds)
                if !raw.isNull && !raw.isEmpty {
                    selectedPixels = frameSize.selection(raw, in: bounds.size)
                    manualToolbarOrigin = nil
                } else {
                    selectedPixels = nil
                    manualToolbarOrigin = nil
                }
            }
            interaction = nil
            hoveredHandle = handle(at: end)
            hoveringPin = pinButtonFrame?.contains(end) == true
            rebuildHUD()
            applyCursor(at: end)
        case .resizing:
            mouseDragged(with: event)
            interaction = nil
            hoveredHandle = handle(at: end)
            hoveringPin = pinButtonFrame?.contains(end) == true
            rebuildHUD()
            applyCursor(at: end)
        case .draggingToolbar:
            interaction = nil
            rebuildHUD()
            applyCursor(at: end)
        case .drawing(let tool, let start, let current, let points, let opened):
            if opened {
                updateDrawingInteraction(tool: tool, start: start, current: current, points: points,
                                         opened: true, endView: end, shift: shift)
            }
            interaction = nil
            if opened {
                commitDrawing(tool: tool)
            } else {
                liveDraft = nil
                liveDraftReplacesIndex = nil
                updateInlineVectorOverlay()
            }
            applyCursor(at: end)
        case .draggingObject(let index, let mode, let original, let start, _):
            updateDraggingObject(index: index, mode: mode, original: original, start: start,
                                 endView: end, shift: shift)
            interaction = nil
            commitObjectDrag(index: index, original: original)
            applyCursor(at: end)
        }
    }

    private func confirmOnce(_ rect: CGRect, _ destination: Destination) {
        guard !hasConfirmed else { return }
        if inlineActive {
            switch interaction {
            case .drawing, .draggingObject: return
            default: break
            }
            if inlinePreviewStale {
                // Never output stale pixels: try to re-sync the accepted document first.
                guard refreshInlinePreview() else { return }
            }
            if !inlineReady || inlineOpening || inlineBusy || !inlinePendingOps.isEmpty {
                deferredInlineOutput = destination
                return
            }
            fireInlineOutput(destination)
            return
        }
        hasConfirmed = true
        confirm?(rect, destination)
    }

    @objc private func scrollSelection() {
        guard !hasConfirmed, !inlineActive, let px = selectedPixels else { return }
        guard px.width >= 64, px.height >= 64 else {
            showScrollNotice(L10n.scrollRejectMinSize)
            return
        }
        if let problem = scrollPrecheck?(px) {
            showScrollNotice(problem)
            return
        }
        confirmOnce(px, .scroll)
    }

    @objc private func editSelection() { if let px = selectedPixels { confirmOnce(px, .edit) } }
    @objc private func pinSelection() { if let px = selectedPixels, !inlineActive { confirmOnce(px, .pin) } }
    @objc private func dismiss() { guard !hasConfirmed else { return }; cancel?() }
    @objc private func saveSelection() { if let px = selectedPixels { confirmOnce(px, .save) } }
    @objc private func copySelection() { if let px = selectedPixels { confirmOnce(px, .copy) } }
    @objc private func copyHexColor() { if !inlineActive, let samplePixelRect { confirmOnce(samplePixelRect, .copyHex) } }
    @objc private func copyRgbColor() { if !inlineActive, let samplePixelRect { confirmOnce(samplePixelRect, .copyRgb) } }

    override func keyDown(with event: NSEvent) {
        guard !hasConfirmed else { return }
        if inlineTextField != nil { super.keyDown(with: event); return }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        switch event.keyCode {
        case 53: // Esc: roll back active drag first, then dismiss transient notice, else cancel capture.
            if let active = interaction {
                interaction = nil
                switch active {
                case .creating(_, let rollback):
                    selectedPixels = rollback
                case .resizing(_, _, let anchor), .moving(_, let anchor, _):
                    selectedPixels = anchor
                case .draggingToolbar(_, _, let prevManual):
                    manualToolbarOrigin = prevManual
                case .pressingPin:
                    break
                case .drawing, .draggingObject:
                    liveDraft = nil
                    liveDraftReplacesIndex = nil
                    updateInlineVectorOverlay()
                }
                hoveredHandle = inlineActive ? nil : hoverPoint.flatMap { handle(at: $0) }
                rebuildHUD()
                if let pt = hoverPoint { applyCursor(at: pt) }
                return
            }
            if scrollNoticeText != nil {
                scrollNoticeText = nil
                rebuildHUD()
                return
            }
            if deferredInlineOutput != nil {
                // Cancel a queued output first, even while a notice is visible.
                revokeDeferredInlineOutput()
                rebuildHUD()
                return
            }
            if inlineNoticeText != nil {
                inlineNoticeText = nil
                rebuildHUD()
                return
            }
            if inlineActive, selectedAnnotationIndex != nil {
                selectedAnnotationIndex = nil
                rebuildHUD()
                return
            }
            if activeTool != nil {
                activeTool = nil
                liveDraft = nil
                liveDraftReplacesIndex = nil
                rebuildHUD()
                if let pt = hoverPoint { applyCursor(at: pt) }
                return
            }
            dismiss()
        case 48: // Tab / Shift-Tab keyboard focus traversal across toolbar controls.
            let controls = focusOrderControls()
            guard controls.count > 1 else { return }
            if flags.contains(.shift) {
                window?.makeFirstResponder(controls.last)
            } else {
                window?.makeFirstResponder(controls[1])
            }
        case 51, 117: // Delete selected inline object.
            deleteSelectedInline()
        case 123, 124, 125, 126: // Arrow keys: 1 backing pixel (Shift = 10 backing pixels).
            guard !inlineActive, let frameSize = framePixelSize, let px = selectedPixels else { return }
            let step = flags.contains(.shift) ? 10 : 1
            let (dx, dy): (Int, Int)
            switch event.keyCode {
            case 123: (dx, dy) = (-step, 0) // Left
            case 124: (dx, dy) = (step, 0)  // Right
            case 126: (dx, dy) = (0, -step) // Up (smaller top-left pixel Y)
            default: (dx, dy) = (0, step)   // Down (larger top-left pixel Y)
            }
            selectedPixels = frameSize.translatePixels(px, dx: dx, dy: dy)
            manualToolbarOrigin = nil
            scrollNoticeText = nil
            windowCandidateIndex = nil
            windowNoticeText = nil
            rebuildHUD()
        case 15 where !flags.contains(.command): // R: restore last confirmed selection on matching display.
            guard !inlineActive, let frameSize = framePixelSize, let restore = restorablePixels,
                  let clamped = frameSize.clampPixels(restore) else { return }
            interaction = nil
            selectedPixels = clamped
            manualToolbarOrigin = nil
            scrollNoticeText = nil
            windowCandidateIndex = nil
            windowNoticeText = nil
            rebuildHUD()
        case 1 where !flags.contains(.command): if !inlineActive { scrollSelection() }
        case 8 where !flags.contains(.command):
            if !inlineActive {
                if flags.contains(.shift) { copyRgbColor() } else { copyHexColor() }
            }
        case 14 where !flags.contains(.command): editSelection()
        case 35 where !flags.contains(.command): if !inlineActive { pinSelection() }
        case 13 where !flags.contains(.command): // W: cycle credible window candidates, manual drag falls back.
            guard !inlineActive, !windowCandidates.isEmpty, let frameSize = framePixelSize else { return }
            let next = ((windowCandidateIndex ?? -1) + 1) % windowCandidates.count
            windowCandidateIndex = next
            interaction = nil
            selectedPixels = frameSize.clampPixels(windowCandidates[next].boundaryPixels)
            manualToolbarOrigin = nil
            scrollNoticeText = nil
            windowNoticeText = L10n.windowCandidateProgress(next + 1, windowCandidates.count)
            hoveredHandle = nil
            rebuildHUD()
            if let pt = hoverPoint { applyCursor(at: pt) }
        case 36, 76: copySelection()
        case 6: // Z key
            if flags == .command { undoInline() }
            else if flags == [.command, .shift] { redoInline() }
            else { super.keyDown(with: event) }
        default:
            // Shared ANSI key-code rule for the nine annotation tools; "=" switches nothing.
            if flags.isEmpty, let tool = AnnotationShortcut.tool(forKeyCode: event.keyCode) {
                selectTool(tool, toggle: true)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if inlineTextField != nil { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "s" {
            saveSelection()
            return true
        }
        if flags == .command, key == "z" {
            undoInline()
            return true
        }
        if flags == [.command, .shift], key == "z" {
            redoInline()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

extension SelectionView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelInlineTextEditor()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitInlineTextEditor()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === inlineTextField else { return }
        commitInlineTextEditor()
    }
}
