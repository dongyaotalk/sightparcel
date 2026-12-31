import AppKit
import QuartzCore

enum Destination {
    case copy, save, edit, pin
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
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hasShadow = false
        animationBehavior = .none
        colorSpace = .sRGB
        canvas.install(frozen, scale: CGFloat(display.size.width) / display.frame.width)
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
    #if DEVICE_TRIALS
    private(set) var hasDrawn = false
    #endif
    private let shade = CAShapeLayer()
    private let border = CAShapeLayer()
    private let hint = CATextLayer()
    var confirm: ((CGRect, Destination) -> Void)?
    var cancel: (() -> Void)?
    private var start: CGPoint?
    private var drag = CGRect.zero
    private var toolbar: NSStackView?
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private var pixels: CGRect? { frozen?.size.selection(drag, in: bounds.size) }

    // The expensive backing draw is independent of drag feedback. Keep
    // only paths and a small label in the moving layers, never a second image.
    func install(_ frame: Frozen, scale: CGFloat) {
        frozen = frame
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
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
        frozen = nil
        confirm = nil
        cancel = nil
        toolbar?.removeFromSuperview()
        toolbar = nil
        for part in [shade, border, hint] { part.removeFromSuperlayer() }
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
        let instructions = pixels.map { "\(Int($0.width)) × \(Int($0.height)) px" }
            ?? "Drag to select   ·   E to edit   ·   P to pin   ·   Return to copy   ·   ⌘S to save   ·   Esc to cancel"
        let text = frozen.assumedSRGB
            ? "Assuming sRGB, colors may differ   ·   按 sRGB 处理，颜色可能有偏差   ·   " + instructions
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

    override func mouseDown(with event: NSEvent) {
        toolbar?.removeFromSuperview()
        toolbar = nil
        start = convert(event.locationInWindow, from: nil)
        drag = .zero
        updateFeedback()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        let clipped = CGRect(x: start.x, y: start.y, width: end.x-start.x,
                             height: end.y-start.y).standardized.intersection(bounds)
        drag = clipped.isNull ? .zero : clipped
        updateFeedback()
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        start = nil
        guard pixels != nil else { return }
        let bar = NSStackView(views: [
            NSButton(title: "Cancel", target: self, action: #selector(dismiss)),
            NSButton(title: "Edit", target: self, action: #selector(editSelection)),
            NSButton(title: "Pin", target: self, action: #selector(pinSelection)),
            NSButton(title: "Save PNG…", target: self, action: #selector(saveSelection)),
            NSButton(title: "Copy", target: self, action: #selector(copySelection))
        ])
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

    @objc private func editSelection() { if let pixels { confirm?(pixels, .edit) } }
    @objc private func pinSelection() { if let pixels { confirm?(pixels, .pin) } }
    @objc private func dismiss() { cancel?() }
    @objc private func saveSelection() { if let pixels { confirm?(pixels, .save) } }
    @objc private func copySelection() { if let pixels { confirm?(pixels, .copy) } }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: dismiss()
        case 14 where !event.modifierFlags.contains(.command): editSelection()
        case 35 where !event.modifierFlags.contains(.command): pinSelection()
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
