import AppKit

enum Destination {
    case copy, save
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
        canvas.frozen = frozen
        canvas.confirm = confirm
        canvas.cancel = cancel
        contentView = canvas
        makeKeyAndOrderFront(nil)
        makeFirstResponder(canvas)
        canvas.display()
        displayIfNeeded()
    }

    func detach() {
        canvas.frozen = nil
        canvas.confirm = nil
        canvas.cancel = nil
        orderOut(nil)
        close()
    }
}

final class SelectionView: NSView {
    var frozen: Frozen?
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

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let frozen else { return }
        ctx.interpolationQuality = .none
        ctx.draw(frozen.image, in: bounds)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.36))
        ctx.addRect(bounds)
        ctx.addRect(drag)
        ctx.drawPath(using: .eoFill)
        if !drag.isEmpty {
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
            ctx.stroke(drag, width: 1)
        }
        let instructions = pixels.map { "\(Int($0.width)) × \(Int($0.height)) px" }
            ?? "Drag to select   ·   Return to copy   ·   ⌘S to save   ·   Esc to cancel"
        let text = frozen.assumedSRGB
            ? "Assuming sRGB, colors may differ   ·   按 sRGB 处理，颜色可能有偏差   ·   " + instructions
            : instructions
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white
        ]
        let width = text.size(withAttributes: attributes).width
        let x = min(max(12, drag.isEmpty ? bounds.midX - width / 2 : drag.minX), bounds.width - width - 12)
        let y = drag.isEmpty ? bounds.midY : min(bounds.height - 40, drag.maxY + 8)
        NSColor.black.withAlphaComponent(0.82).setFill()
        NSBezierPath(roundedRect: CGRect(x: x-8, y: y, width: width+16, height: 30),
                     xRadius: 8, yRadius: 8).fill()
        text.draw(at: CGPoint(x: x, y: y+7), withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        toolbar?.removeFromSuperview()
        toolbar = nil
        start = convert(event.locationInWindow, from: nil)
        drag = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        drag = CGRect(x: start.x, y: start.y, width: end.x-start.x,
                      height: end.y-start.y).standardized.intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        start = nil
        guard pixels != nil else { return }
        let bar = NSStackView(views: [
            NSButton(title: "Cancel", target: self, action: #selector(dismiss)),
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

    @objc private func dismiss() { cancel?() }
    @objc private func saveSelection() { if let pixels { confirm?(pixels, .save) } }
    @objc private func copySelection() { if let pixels { confirm?(pixels, .copy) } }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: dismiss()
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
