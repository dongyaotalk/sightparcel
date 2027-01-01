import AppKit
import QuartzCore

enum Destination {
    case copy, save, edit, pin, scroll, copyHex, copyRgb
}

final class Overlay: NSPanel {
    override var canBecomeKey: Bool { true }
    private let canvas: SelectionView

    init(display: Display, frozen: Frozen, confirm: @escaping (CGRect, Destination) -> Void,
         cancel: @escaping () -> Void) {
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
        canvas.install(frozen, scale: CGFloat(display.size.width) / display.frame.width,
                       multiDisplayNote: display.totalDisplays > 1)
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

    func detach() {
        orderOut(nil)
        canvas.reset()
        contentView = nil
        close()
    }
}

final class SelectionView: NSView {
    private var frozen: Frozen?
    private var multiDisplayNote = false
    private var directPreview = false
    #if DEVICE_TRIALS
    private(set) var hasDrawn = false
    #endif
    private let shade = CAShapeLayer()
    private let border = CAShapeLayer()
    private let hint = CATextLayer()
    var confirm: ((CGRect, Destination) -> Void)?
    var cancel: (() -> Void)?
    private var start: CGPoint?
    private var hoverPoint: CGPoint?
    private var drag = CGRect.zero
    private var toolbar: NSStackView?
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private var pixels: CGRect? { frozen?.size.selection(drag, in: bounds.size) }

    // Target 1x1 backing pixel for explicit color sampling: top-left of selection
    // when dragged, otherwise the pixel under the current pointer position.
    var samplePixelRect: CGRect? {
        if let pixels {
            return CGRect(x: pixels.minX, y: pixels.minY, width: 1, height: 1)
        }
        guard let frozen else { return nil }
        let pt = hoverPoint ?? convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        guard let (px, py) = frozen.size.pixel(at: pt, in: bounds.size) else { return nil }
        return CGRect(x: CGFloat(px), y: CGFloat(py), width: 1, height: 1)
    }

    // Present the existing sRGB image on the view's backing layer at 1:1.
    // Other profiles still go through the original Core Graphics conversion.
    // Feedback layers never own a frame. Each panel serves a single ticket.
    func install(_ frame: Frozen, scale: CGFloat, multiDisplayNote: Bool = false) {
        frozen = frame
        self.multiDisplayNote = multiDisplayNote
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
        shade.fillColor = CGColor(gray: 0, alpha: 0.36)
        border.fillColor = nil
        border.strokeColor = CGColor(gray: 1, alpha: 1)
        border.lineWidth = 1
        hint.backgroundColor = CGColor(gray: 0, alpha: 0.82)
        hint.cornerRadius = 8
        hint.alignmentMode = .center
        for part in [shade, border, hint] {
            part.contentsScale = scale
            layer?.addSublayer(part)
        }
        updateFeedback()
        needsDisplay = true
    }

    func reset() {
        // A hidden layer must not retain the snapshot through a fade or reuse.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if directPreview { layer?.contents = nil }
        frozen = nil
        confirm = nil
        cancel = nil
        hoverPoint = nil
        toolbar?.removeFromSuperview()
        toolbar = nil
        for part in [shade, border, hint] { part.removeFromSuperlayer() }
        CATransaction.commit()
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

    private func updateFeedback() {
        guard let frozen else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let path = CGMutablePath()
        path.addRect(bounds)
        if !drag.isEmpty { path.addRect(drag) }
        shade.frame = bounds
        shade.path = path
        border.frame = bounds
        border.path = drag.isEmpty ? nil : CGPath(rect: drag, transform: nil)
        let coordText: String
        if let pt = hoverPoint, let (px, py) = frozen.size.pixel(at: pt, in: bounds.size) {
            coordText = "(\(px), \(py))   ·   "
        } else {
            coordText = ""
        }
        let colorHelp = frozen.assumedSRGB ? "" : "C / ⇧C HEX / RGB   ·   "
        let scopePrefix = multiDisplayNote ? "Single-display capture   ·   " : ""
        let instructions = pixels.map { "\(Int($0.width)) × \(Int($0.height)) px" }
            ?? "\(scopePrefix)\(coordText)Drag to select   ·   \(colorHelp)S scroll   ·   E edit   ·   P pin   ·   Return copy   ·   ⌘S save   ·   Esc cancel"
        let text = frozen.assumedSRGB
            ? "Assuming sRGB, exact HEX/RGB unavailable   ·   按 sRGB 假定，不提供精确取色   ·   " + instructions
            : instructions
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white
        ]
        let width = min(bounds.width, ceil(text.size(withAttributes: attributes).width) + 20)
        let x = drag.isEmpty ? bounds.midX - width / 2 : min(drag.minX, bounds.maxX - width)
        let y = drag.isEmpty ? bounds.midY : min(bounds.height - 40, drag.maxY + 8)
        hint.string = NSAttributedString(string: text, attributes: attributes)
        hint.frame = CGRect(x: floor(x), y: floor(y), width: width, height: 24)
    }

    override func mouseMoved(with event: NSEvent) {
        hoverPoint = convert(event.locationInWindow, from: nil)
        if drag.isEmpty { updateFeedback() }
    }

    override func mouseDown(with event: NSEvent) {
        toolbar?.removeFromSuperview()
        toolbar = nil
        let loc = convert(event.locationInWindow, from: nil)
        hoverPoint = loc
        start = loc
        drag = .zero
        updateFeedback()
        #if DEVICE_TRIALS
        DeviceProbe.mark("input")
        #endif
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        hoverPoint = end
        let clipped = CGRect(x: start.x, y: start.y, width: end.x-start.x,
                             height: end.y-start.y).standardized.intersection(bounds)
        drag = clipped.isNull ? .zero : clipped
        updateFeedback()
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        start = nil
        guard let pixels else { return }
        var buttons = [
            NSButton(title: "Cancel", target: self, action: #selector(dismiss)),
        ]
        if pixels.width >= 64 && pixels.height >= 64 {
            buttons.append(NSButton(title: "Scroll", target: self, action: #selector(scrollSelection)))
        }
        buttons.append(NSButton(title: "Edit", target: self, action: #selector(editSelection)))
        buttons.append(NSButton(title: "Pin", target: self, action: #selector(pinSelection)))
        if frozen?.assumedSRGB == false {
            buttons.append(NSButton(title: "Copy HEX", target: self, action: #selector(copyHexColor)))
            buttons.append(NSButton(title: "Copy RGB", target: self, action: #selector(copyRgbColor)))
        }
        buttons.append(NSButton(title: "Save PNG…", target: self, action: #selector(saveSelection)))
        buttons.append(NSButton(title: "Copy", target: self, action: #selector(copySelection)))
        let bar = NSStackView(views: buttons)
        bar.orientation = .horizontal
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        bar.layer?.cornerRadius = 10
        bar.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        let size = bar.fittingSize
        bar.frame = CGRect(x: max(8, min(drag.maxX-size.width, bounds.maxX-size.width-8)),
                           y: max(8, drag.minY-size.height-8), width: size.width, height: size.height)
        addSubview(bar)
        toolbar = bar
    }

    @objc private func scrollSelection() {
        if let pixels, pixels.width >= 64, pixels.height >= 64 { confirm?(pixels, .scroll) }
    }
    @objc private func editSelection() { if let pixels { confirm?(pixels, .edit) } }
    @objc private func pinSelection() { if let pixels { confirm?(pixels, .pin) } }
    @objc private func dismiss() { cancel?() }
    @objc private func saveSelection() { if let pixels { confirm?(pixels, .save) } }
    @objc private func copySelection() { if let pixels { confirm?(pixels, .copy) } }
    @objc private func copyHexColor() { if let samplePixelRect { confirm?(samplePixelRect, .copyHex) } }
    @objc private func copyRgbColor() { if let samplePixelRect { confirm?(samplePixelRect, .copyRgb) } }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        switch event.keyCode {
        case 53: dismiss()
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
