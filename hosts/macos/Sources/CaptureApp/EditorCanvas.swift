import AppKit

// AppKit draws only a temporary drag guide. Finished strokes and output
// always come from the straight sRGB pixels returned by the Rust editor.
final class EditorCanvas: NSView {
    var tool = UInt32(SP_ARROW)
    var enabled = false { didSet { if !enabled { abortDrag() } } }
    var commit: (([CapturePoint]) -> Void)?
    var overflow: (() -> Void)?
    private var image: CGImage?
    private var path = [CapturePoint]()
    override var acceptsFirstResponder: Bool { true }

    func show(_ frame: EditorFrame?) throws {
        image = nil
        needsDisplay = true
        guard let frame else { return }
        guard let provider = CGDataProvider(data: frame.pixels as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let decoded = CGImage(width: frame.size.width, height: frame.size.height,
                 bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: frame.size.stride,
                 space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                 provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
              else { throw CaptureFailure(11) }
        image = decoded
    }

    var imageBox: CGRect {
        guard let image else { return .zero }
        let area = bounds.insetBy(dx: 18, dy: 18)
        let scale = min(area.width / CGFloat(image.width), area.height / CGFloat(image.height))
        let w = CGFloat(image.width)*scale, h = CGFloat(image.height)*scale
        return CGRect(x: bounds.midX-w/2, y: bounds.midY-h/2, width: w, height: h)
    }

    static func point(_ p: CGPoint, in box: CGRect, width: Int, height: Int) -> CapturePoint? {
        guard p.x.isFinite, p.y.isFinite, box.width > 0, box.height > 0 else { return nil }
        let x = min(1, max(0, (p.x-box.minX)/box.width))
        let y = min(1, max(0, (box.maxY-p.y)/box.height))
        return CapturePoint(x16: Int64((x*CGFloat(width*16)).rounded()),
                            y16: Int64((y*CGFloat(height*16)).rounded()))
    }

    private func point(_ event: NSEvent) -> CapturePoint? {
        guard enabled, let image else { return nil }
        return Self.point(convert(event.locationInWindow, from: nil), in: imageBox,
                          width: image.width, height: image.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.13, alpha: 1).setFill()
        bounds.fill()
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let box = imageBox
        ctx.interpolationQuality = .high
        ctx.draw(image, in: box)
        guard path.count > 1 else { return }
        func location(_ point: CapturePoint) -> CGPoint {
            CGPoint(x: box.minX + CGFloat(point.x16)*box.width/CGFloat(image.width*16),
                    y: box.maxY - CGFloat(point.y16)*box.height/CGFloat(image.height*16))
        }
        let guide = NSBezierPath()
        let a = location(path[0]), b = location(path.last!)
        if tool == SP_RECT {
            guide.appendRect(CGRect(x: a.x, y: a.y, width: b.x-a.x, height: b.y-a.y).standardized)
        } else {
            guide.move(to: a)
            for p in path.dropFirst() { guide.line(to: location(p)) }
        }
        NSColor.black.withAlphaComponent(0.6).setStroke()
        guide.lineWidth = 3
        guide.stroke()
        NSColor.white.setStroke()
        guide.setLineDash([5, 3], count: 2, phase: 0)
        guide.lineWidth = 1
        guide.stroke()
    }

    override func resetCursorRects() {
        if enabled { addCursorRect(imageBox, cursor: .crosshair) }
    }

    @discardableResult
    func abortDrag() -> Bool {
        guard !path.isEmpty else { return false }
        path.removeAll()
        needsDisplay = true
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard imageBox.contains(convert(event.locationInWindow, from: nil)),
              let p = point(event) else { return }
        window?.makeFirstResponder(self)
        path = [p]
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = path.last, let p = point(event),
              last.x16 != p.x16 || last.y16 != p.y16 else { return }
        if tool != SP_PEN, path.count == 2 { path.removeLast() }
        if path.count == 8192 { abortDrag(); overflow?(); return }
        path.append(p)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        let points = path
        abortDrag()
        guard points.count > 1 else { return }
        commit?(points)
    }
}
