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

// Toolbar wrapper that lets buttons handle clicks normally while forwarding
// background/grip drags directly to SelectionView's non-modal drag state machine.
private final class SelectionToolbarContainer: AdaptiveSurfaceView {
    private(set) var actionButtons: [ToolbarActionButton] = []

    func registerButtons(_ buttons: [ToolbarActionButton]) {
        actionButtons = buttons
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
        scrollPrecheck: ((CGRect) -> String?)? = nil,
        confirm: @escaping (CGRect, Destination) -> Void,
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
            scrollPrecheck: scrollPrecheck
        )
        canvas.confirm = confirm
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

    private static let nwseCursor: NSCursor = makeDiagonalCursor(nwse: true)
    private static let neswCursor: NSCursor = makeDiagonalCursor(nwse: false)

    private var frozen: Frozen?
    private var viewScale: CGFloat = 1
    private var multiDisplayNote = false
    private var directPreview = false
    private var restorablePixels: CGRect?
    private var scrollPrecheck: ((CGRect) -> String?)?
    private var hasConfirmed = false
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

    var confirm: ((CGRect, Destination) -> Void)?
    var cancel: (() -> Void)?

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
        guard let frozen, let selectedPixels else { return nil }
        return frozen.size.viewRect(forPixels: selectedPixels, in: bounds.size)
    }

    var toolbarFrame: CGRect? { toolbarContainer?.frame }
    var toolbarContainsPinButton: Bool { toolbarIncludesPin }
    var toolbarIsDraggable: Bool { toolbarDensity == .compactDraggable }
    var toolbarIsFolded: Bool { toolbarDensity == .folded }
    var toolbarActionIdentifiers: [String] { toolbarContainer?.actionButtons.map(\.actionIdentifier) ?? [] }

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
        return list
    }

    func moreColorMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let assumed = frozen?.assumedSRGB ?? true
        if assumed {
            let reason = NSMenuItem(title: L10n.reasonAssumedSrgbColorDisabled, action: nil, keyEquivalent: "")
            reason.isEnabled = false
            menu.addItem(reason)
        }
        let hex = NSMenuItem(title: L10n.actionCopyHex, action: #selector(copyHexColor), keyEquivalent: "c")
        hex.target = self
        hex.image = ActionIcon.colorHex.image(pointSize: 12.5, description: L10n.actionCopyHex)
        hex.isEnabled = !assumed
        hex.toolTip = L10n.tooltip(L10n.actionCopyHex, shortcut: "C", reason: assumed ? L10n.reasonAssumedSrgbColorDisabled : nil)
        menu.addItem(hex)

        let rgb = NSMenuItem(title: L10n.actionCopyRgb, action: #selector(copyRgbColor), keyEquivalent: "C")
        rgb.keyEquivalentModifierMask = [.shift]
        rgb.target = self
        rgb.image = ActionIcon.colorRgb.image(pointSize: 12.5, description: L10n.actionCopyRgb)
        rgb.isEnabled = !assumed
        rgb.toolTip = L10n.tooltip(L10n.actionCopyRgb, shortcut: "⇧C", reason: assumed ? L10n.reasonAssumedSrgbColorDisabled : nil)
        menu.addItem(rgb)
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
        scrollPrecheck: ((CGRect) -> String?)? = nil
    ) {
        frozen = frame
        viewScale = max(1, scale)
        self.multiDisplayNote = multiDisplayNote
        self.restorablePixels = restorablePixels.flatMap { frame.size.clampPixels($0) }
        self.scrollPrecheck = scrollPrecheck
        hasConfirmed = false
        selectedPixels = nil
        interaction = nil
        hoverPoint = nil
        hoveredHandle = nil
        hoveringPin = false
        manualToolbarOrigin = nil
        scrollNoticeText = nil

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

        for part in [shade, border, handlesLayer, hoverHandleLayer, badgeBgLayer, pinControlLayer, loupeContainer, noticeBgLayer] {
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
        loupeImageLayer.contents = nil
        frozen = nil
        restorablePixels = nil
        scrollPrecheck = nil
        confirm = nil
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
        manualToolbarOrigin = nil
        removeToolbar()
        for part in [shade, border, handlesLayer, hoverHandleLayer, badgeBgLayer, pinControlLayer, loupeContainer, noticeBgLayer] {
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
        guard let layer, let frozen else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = frozen.image
        CATransaction.commit()
        #if DEVICE_TRIALS
        hasDrawn = (layer.contents as AnyObject?) === frozen.image
        DeviceProbe.mark("attached")
        #endif
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let frozen else { return }
        ctx.interpolationQuality = .none
        ctx.setBlendMode(.copy)
        ctx.draw(frozen.image, in: bounds)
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
            }
        }
        if let bar = toolbarContainer, !bar.isHidden, bar.frame.contains(point) {
            return toolbarIsDraggable ? .move : .pointing
        }
        if let pinRect = pinButtonFrame, pinRect.contains(point) {
            return .pointing
        }
        if let h = handle(at: point) {
            return cursorRole(for: h)
        }
        if let sel = selectedViewRect, sel.contains(point) {
            return .move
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
        case .pressingPin, .draggingToolbar, nil: return false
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

    private func buildToolbarView(density: SelectionToolbarDensity, includePin: Bool) -> SelectionToolbarContainer {
        var views = [NSView]()
        var buttons = [ToolbarActionButton]()
        let compact = (density == .compactDraggable)
        let folded = (density == .folded || density == .compactDraggable)
        let assumed = frozen?.assumedSRGB ?? false

        func addButton(_ b: ToolbarActionButton) {
            views.append(b)
            buttons.append(b)
        }

        if compact {
            let grip = NSImageView(image: ActionIcon.dragGrip.image(pointSize: 12, description: L10n.actionDragToolbar))
            grip.contentTintColor = .secondaryLabelColor
            grip.toolTip = L10n.actionDragToolbar
            grip.setAccessibilityRole(.handle)
            grip.setAccessibilityLabel(L10n.actionDragToolbar)
            grip.widthAnchor.constraint(equalToConstant: 14).isActive = true
            views.append(grip)
        }

        // Group 1: Drawing / Annotate entry (full editor until UX03 inline drawing lands).
        let annotateBtn = ToolbarActionButton(
            id: "annotate", icon: .annotate, title: L10n.actionAnnotate,
            shortcut: "E", role: .standard, target: self, action: #selector(editSelection)
        )
        addButton(annotateBtn)

        // Group 2: Undo (disabled in place before annotations exist so layout never shifts).
        views.append(ToolbarDividerView())
        let undoBtn = ToolbarActionButton(
            id: "undo", icon: .undo, title: L10n.actionUndo,
            shortcut: "⌘Z", role: .standard, target: nil, action: nil
        )
        undoBtn.isEnabled = false
        undoBtn.applyContent(title: L10n.actionUndo, shortcut: "⌘Z", reason: L10n.reasonNoInlineUndo)
        addButton(undoBtn)

        // Group 3: Cancel (distinct spacing, ✕ glyph, auxiliary red tint, explicit accessibility label).
        let cancelSpacer = NSView(frame: NSRect(x: 0, y: 0, width: compact ? 2 : 4, height: 1))
        cancelSpacer.widthAnchor.constraint(equalToConstant: compact ? 2 : 4).isActive = true
        views.append(cancelSpacer)
        views.append(ToolbarDividerView())
        let cancelBtn = ToolbarActionButton(
            id: "cancel", icon: .cancel, title: L10n.actionCancelCapture,
            shortcut: "Esc", role: .cancelAction, target: self, action: #selector(dismiss)
        )
        addButton(cancelBtn)

        // Group 4: Scroll, optional fallback Pin, and foldable low-frequency color sampling.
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
        addButton(scrollBtn)

        if includePin {
            let pinBtn = ToolbarActionButton(
                id: "pin", icon: .pin, title: L10n.actionPin,
                shortcut: "P", role: .standard, target: self, action: #selector(pinSelection)
            )
            addButton(pinBtn)
        }

        if folded {
            if !compact {
                let moreBtn = ToolbarActionButton(
                    id: "more", icon: .more, title: L10n.actionMore,
                    shortcut: nil, role: .standard, target: self, action: #selector(openMoreMenu(_:))
                )
                if assumed {
                    moreBtn.applyContent(title: L10n.actionMore, reason: L10n.reasonAssumedSrgbColorDisabled)
                }
                addButton(moreBtn)
            }
        } else if assumed {
            let colorDisabled = ToolbarActionButton(
                id: "colorDisabled", icon: .colorRgb, title: L10n.actionColorSampling,
                shortcut: "C / ⇧C", role: .standard, target: nil, action: nil
            )
            colorDisabled.isEnabled = false
            colorDisabled.applyContent(
                title: L10n.actionColorSampling,
                shortcut: "C / ⇧C",
                reason: L10n.reasonAssumedSrgbColorDisabled
            )
            addButton(colorDisabled)
        } else {
            let hexBtn = ToolbarActionButton(
                id: "copyHex", icon: .colorHex, title: L10n.actionCopyHex,
                shortcut: "C", role: .standard, target: self, action: #selector(copyHexColor)
            )
            let rgbBtn = ToolbarActionButton(
                id: "copyRgb", icon: .colorRgb, title: L10n.actionCopyRgb,
                shortcut: "⇧C", role: .standard, target: self, action: #selector(copyRgbColor)
            )
            addButton(hexBtn)
            addButton(rgbBtn)
        }

        // Group 5: Output actions (Save PNG + prominent rightmost Copy).
        views.append(ToolbarDividerView())
        let saveBtn = ToolbarActionButton(
            id: "save", icon: .savePng, title: L10n.actionSavePng,
            shortcut: "⌘S", role: .standard, target: self, action: #selector(saveSelection)
        )
        addButton(saveBtn)

        let copyBtn = ToolbarActionButton(
            id: "copy", icon: .copy, title: L10n.actionCopy,
            showTitle: !folded, shortcut: "Return", role: .primaryCopy,
            target: self, action: #selector(copySelection)
        )
        addButton(copyBtn)

        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = compact ? 3 : 5
        stack.edgeInsets = NSEdgeInsets(top: compact ? 4 : 5, left: compact ? 6 : 8,
                                        bottom: compact ? 4 : 5, right: compact ? 6 : 8)
        let size = stack.fittingSize
        let container = SelectionToolbarContainer(frame: CGRect(origin: .zero, size: size))
        container.cornerRadius = 11
        container.setAccessibilityRole(.toolbar)
        container.setAccessibilityLabel(L10n.accessibilitySelectionToolbar)
        container.registerButtons(buttons)
        stack.frame = CGRect(origin: .zero, size: size)
        container.addSubview(stack)
        return container
    }

    @objc private func openMoreMenu(_ sender: NSButton) {
        let menu = moreColorMenu()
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
        if let active = interaction {
            switch active {
            case .creating, .resizing: shouldShow = true
            case .moving, .pressingPin, .draggingToolbar: shouldShow = false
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
        guard let frozen else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let safe = bounds.insetBy(dx: Self.edgeMargin, dy: Self.edgeMargin)
        let sel = selectedViewRect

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
            handlesLayer.isHidden = false
            updateHandlesPath(for: sel)

            // 2. Toolbar & circular top-right Pin button (hidden during active drag).
            if isDraggingSelection {
                removeToolbar()
                pinButtonFrame = nil
                pinControlLayer.isHidden = true
            } else {
                // Determine whether floating circular Pin fits outside first.
                let wantFloatingPin = outsidePinRect(for: sel, within: safe, avoiding: []) != nil
                let includePinInBar = !wantFloatingPin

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
                    // Fallback: if toolbar blocked the only pin spot, rebuild toolbar with Pin included.
                    pinButtonFrame = nil
                    pinControlLayer.isHidden = true
                    if !includePinInBar {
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

        // 4. Notice / instruction banner (wrapped cleanly inside viewport; single-language, always preserves assumed_srgb).
        let noticeText: String?
        if let scrollNoticeText {
            noticeText = scrollNoticeText
        } else if selectedPixels == nil {
            let coord = hoverPoint.flatMap { frozen.size.pixel(at: $0, in: bounds.size) }
                .map { "(\($0.0), \($0.1))" }
            noticeText = L10n.noticePreSelection(
                coord: coord,
                canRestore: restorablePixels != nil,
                multiDisplay: multiDisplayNote,
                assumedSRGB: frozen.assumedSRGB
            )
        } else if frozen.assumedSRGB {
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
            noticeBgLayer.backgroundColor = scrollNoticeText != nil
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
    }

    // MARK: - Mouse & Keyboard Events

    override func mouseMoved(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        hoverPoint = loc
        hoveredHandle = (interaction == nil) ? handle(at: loc) : nil
        hoveringPin = (interaction == nil) && (pinButtonFrame?.contains(loc) == true)
        applyCursor(at: loc)
        rebuildHUD()
    }

    override func mouseDown(with event: NSEvent) {
        guard !hasConfirmed else { return }
        let loc = convert(event.locationInWindow, from: nil)
        hoverPoint = loc
        scrollNoticeText = nil
        #if DEVICE_TRIALS
        DeviceProbe.mark("input")
        #endif

        // 1. Toolbar drag grip / background (when user drags toolbar out of the way).
        if let bar = toolbarContainer, !bar.isHidden, bar.frame.contains(loc) {
            interaction = .draggingToolbar(down: loc, origin: bar.frame.origin, previousManual: manualToolbarOrigin)
            applyCursor(at: loc)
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

        // 4. Inside existing selection: single-click retains, drag translates, double-click pins.
        if let sel = selectedViewRect, let anchor = selectedPixels, sel.contains(loc) {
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
        guard !hasConfirmed, let frozen, let active = interaction else { return }
        let end = convert(event.locationInWindow, from: nil)
        hoverPoint = end
        let sx = CGFloat(frozen.size.width) / max(1, bounds.width)
        let sy = CGFloat(frozen.size.height) / max(1, bounds.height)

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
            let dxPx = Int(((end.x - down.x) * sx).rounded())
            let dyPx = Int((-(end.y - down.y) * sy).rounded())
            selectedPixels = frozen.size.resizePixels(anchor, handle: h, dx: dxPx, dy: dyPx)
            manualToolbarOrigin = nil
            applyCursor(at: end)
            rebuildHUD()
        case .moving(let down, let anchor, let moved):
            let dxPx = Int(((end.x - down.x) * sx).rounded())
            let dyPx = Int((-(end.y - down.y) * sy).rounded())
            if moved || dxPx != 0 || dyPx != 0 {
                interaction = .moving(down: down, anchor: anchor, moved: true)
                selectedPixels = frozen.size.translatePixels(anchor, dx: dxPx, dy: dyPx)
                manualToolbarOrigin = nil
                applyCursor(at: end)
                rebuildHUD()
            }
        case .creating(let startPt, _):
            let raw = CGRect(x: startPt.x, y: startPt.y, width: end.x - startPt.x, height: end.y - startPt.y)
                .standardized.intersection(bounds)
            if !raw.isNull && !raw.isEmpty {
                selectedPixels = frozen.size.selection(raw, in: bounds.size)
                manualToolbarOrigin = nil
            }
            applyCursor(at: end)
            rebuildHUD()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard !hasConfirmed, let active = interaction else { return }
        let end = convert(event.locationInWindow, from: nil)
        hoverPoint = end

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
            if let frozen {
                let raw = CGRect(x: startPt.x, y: startPt.y, width: end.x - startPt.x, height: end.y - startPt.y)
                    .standardized.intersection(bounds)
                if !raw.isNull && !raw.isEmpty {
                    selectedPixels = frozen.size.selection(raw, in: bounds.size)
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
        }
    }

    private func confirmOnce(_ rect: CGRect, _ destination: Destination) {
        guard !hasConfirmed else { return }
        hasConfirmed = true
        confirm?(rect, destination)
    }

    @objc private func scrollSelection() {
        guard !hasConfirmed, let px = selectedPixels else { return }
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
    @objc private func pinSelection() { if let px = selectedPixels { confirmOnce(px, .pin) } }
    @objc private func dismiss() { guard !hasConfirmed else { return }; cancel?() }
    @objc private func saveSelection() { if let px = selectedPixels { confirmOnce(px, .save) } }
    @objc private func copySelection() { if let px = selectedPixels { confirmOnce(px, .copy) } }
    @objc private func copyHexColor() { if let samplePixelRect { confirmOnce(samplePixelRect, .copyHex) } }
    @objc private func copyRgbColor() { if let samplePixelRect { confirmOnce(samplePixelRect, .copyRgb) } }

    override func keyDown(with event: NSEvent) {
        guard !hasConfirmed else { return }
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
                }
                hoveredHandle = hoverPoint.flatMap { handle(at: $0) }
                rebuildHUD()
                if let pt = hoverPoint { applyCursor(at: pt) }
                return
            }
            if scrollNoticeText != nil {
                scrollNoticeText = nil
                rebuildHUD()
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
        case 123, 124, 125, 126: // Arrow keys: 1 backing pixel (Shift = 10 backing pixels).
            guard let frozen, let px = selectedPixels else { return }
            let step = flags.contains(.shift) ? 10 : 1
            let (dx, dy): (Int, Int)
            switch event.keyCode {
            case 123: (dx, dy) = (-step, 0) // Left
            case 124: (dx, dy) = (step, 0)  // Right
            case 126: (dx, dy) = (0, -step) // Up (smaller top-left pixel Y)
            default: (dx, dy) = (0, step)   // Down (larger top-left pixel Y)
            }
            selectedPixels = frozen.size.translatePixels(px, dx: dx, dy: dy)
            manualToolbarOrigin = nil
            scrollNoticeText = nil
            rebuildHUD()
        case 15 where !flags.contains(.command): // R: restore last confirmed selection on matching display.
            guard let frozen, let restore = restorablePixels,
                  let clamped = frozen.size.clampPixels(restore) else { return }
            interaction = nil
            selectedPixels = clamped
            manualToolbarOrigin = nil
            scrollNoticeText = nil
            rebuildHUD()
        case 1 where !flags.contains(.command): scrollSelection()
        case 8 where !flags.contains(.command):
            if flags.contains(.shift) { copyRgbColor() } else { copyHexColor() }
        case 14 where !flags.contains(.command): editSelection()
        case 35 where !flags.contains(.command): pinSelection()
        case 36, 76: copySelection()
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "s" {
            saveSelection()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
