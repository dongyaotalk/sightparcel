import AppKit

// AppKit draws temporary guides, live object drag previews, and text/step input.
// Finished strokes and output always come from the straight sRGB pixels returned
// by the Rust editor (including text masks, mosaic blocks, and translucent fills).
final class EditorCanvas: NSView, NSTextFieldDelegate {
    var tool = UInt32(SP_ARROW)
    var enabled = false { didSet { if !enabled { abortDrag(); cancelEditor() } } }
    var commit: (([CapturePoint]) -> Void)?
    var overflow: (() -> Void)?
    var textCommit: ((String, InlinePoint, InlineAnnotation?, CGFloat) -> Void)?
    var stepPlace: ((InlinePoint) -> Void)?
    var stepCommit: ((InlineAnnotation, String) -> Void)?
    var moveCommit: ((InlineAnnotation, InlineAnnotation, Bool) -> Void)?
    var selectionChanged: ((InlineAnnotation?) -> Void)?

    private var image: CGImage?
    private var path = [InlinePoint]()
    private var annotations: [InlineAnnotation] = []
    private var selectedIndex: Int?
    private var dragging: (original: InlineAnnotation, handle: InlineHandle?)?
    private var dragStart: InlinePoint?
    private var dragPreview: InlineAnnotation?

    private var editorField: NSTextField?
    private var editingText: InlineAnnotation?
    private var editingStep: InlineAnnotation?
    private var editingOrigin = InlinePoint(x16: 0, y16: 0)
    private var editingFontSize: CGFloat = TextMask.defaultFontSize

    override var acceptsFirstResponder: Bool { true }
    var inlineTool: InlineTool? { InlineTool(command: tool) }
    var annotationsForTest: [InlineAnnotation] { annotations }
    var selectedIndexForTest: Int? { selectedIndex }
    var editorActiveForTest: Bool { editorField != nil }
    var editorValueForTest: String? { editorField?.stringValue }
    var editorAccessibilityLabelForTest: String? { editorField?.accessibilityLabel() }
    var editorFieldForTest: NSTextField? { editorField }

    func commitEditorForTest(_ value: String) {
        editorField?.stringValue = value
        commitEditor()
    }

    func cancelEditorForTest() { cancelEditor() }

    func show(_ frame: EditorFrame?) throws {
        image = nil
        annotations = []
        selectedIndex = nil
        dragging = nil
        dragPreview = nil
        path.removeAll()
        cancelEditor()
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

    func showAnnotations(_ list: [InlineAnnotation]) {
        annotations = list
        if let selectedIndex, !list.contains(where: { $0.index == selectedIndex }) {
            self.selectedIndex = nil
            selectionChanged?(nil)
        }
        needsDisplay = true
    }

    func selectAnnotation(index: Int?) {
        selectedIndex = index
        needsDisplay = true
        selectionChanged?(annotations.first(where: { $0.index == index }))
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

    private func localPoint(_ event: NSEvent) -> InlinePoint? {
        guard enabled, let image else { return nil }
        guard let p = Self.point(convert(event.locationInWindow, from: nil), in: imageBox,
                                 width: image.width, height: image.height) else { return nil }
        return InlinePoint(p)
    }

    private func localPoint(_ viewPoint: CGPoint) -> InlinePoint? {
        guard let image else { return nil }
        guard let p = Self.point(viewPoint, in: imageBox, width: image.width, height: image.height) else { return nil }
        return InlinePoint(p)
    }

    private func viewPoint(_ p: InlinePoint) -> CGPoint {
        guard let image else { return .zero }
        let box = imageBox
        return CGPoint(
            x: box.minX + CGFloat(p.x16) / 16.0 * box.width / CGFloat(image.width),
            y: box.maxY - CGFloat(p.y16) / 16.0 * box.height / CGFloat(image.height)
        )
    }

    private func viewRect(_ a: InlineAnnotation) -> CGRect {
        let b = a.bounds
        let p0 = viewPoint(InlinePoint(x16: b.minX, y16: b.minY))
        let p1 = viewPoint(InlinePoint(x16: b.maxX, y16: b.maxY))
        return CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y),
                      width: abs(p1.x - p0.x), height: abs(p1.y - p0.y))
    }

    private var cropW16: Int64 { Int64(image?.width ?? 0) * 16 }
    private var cropH16: Int64 { Int64(image?.height ?? 0) * 16 }

    private func clamp64(_ v: Int64, _ lo: Int64, _ hi: Int64) -> Int64 { min(max(v, lo), hi) }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.13, alpha: 1).setFill()
        bounds.fill()
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let box = imageBox
        ctx.interpolationQuality = .high
        ctx.draw(image, in: box)

        if let preview = dragPreview {
            drawAnnotationOverlay(preview, in: ctx)
        }
        if let selectedIndex, dragging == nil, path.isEmpty,
           let a = annotations.first(where: { $0.index == selectedIndex }) {
            drawSelectionOutline(a)
        }
        if !path.isEmpty {
            drawGuide()
        }
    }

    private func drawSelectionOutline(_ a: InlineAnnotation) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = viewRect(a)
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(srgbRed: 0.11, green: 0.55, blue: 1.0, alpha: 0.95))
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [5, 3])
        if a.kind == .ellipse || a.kind == .step {
            ctx.strokeEllipse(in: rect.insetBy(dx: -2, dy: -2))
        } else {
            ctx.stroke(rect.insetBy(dx: -2, dy: -2))
        }
        ctx.restoreGState()
        // Handles
        var handles: [InlinePoint] = []
        if a.handlesAreCorners {
            let b = a.bounds
            handles = [InlinePoint(x16: b.minX, y16: b.minY), InlinePoint(x16: b.maxX, y16: b.minY),
                       InlinePoint(x16: b.maxX, y16: b.maxY), InlinePoint(x16: b.minX, y16: b.maxY)]
        } else if a.kind == .line || a.kind == .arrow {
            handles = [a.start, a.end]
        }
        for h in handles {
            let p = viewPoint(h)
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.95))
            ctx.fillEllipse(in: CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9))
            ctx.setStrokeColor(CGColor(srgbRed: 0.07, green: 0.48, blue: 0.95, alpha: 1))
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9))
        }
    }

    private func drawAnnotationOverlay(_ a: InlineAnnotation, in ctx: CGContext) {
        let rect = viewRect(a)
        if a.kind == .text {
            if let mask = a.maskData,
               let maskImage = InlineImage.maskImage(mask, width: a.maskWidth, height: a.maskHeight, color: a.rgba) {
                ctx.saveGState()
                ctx.interpolationQuality = .none
                ctx.draw(maskImage, in: rect)
                ctx.restoreGState()
            }
            return
        }
        let color = NSColor(srgbRed: CGFloat((a.rgba >> 24) & 0xff) / 255.0,
                            green: CGFloat((a.rgba >> 16) & 0xff) / 255.0,
                            blue: CGFloat((a.rgba >> 8) & 0xff) / 255.0,
                            alpha: CGFloat(a.rgba & 0xff) / 255.0)
        let lineWidth = max(1, CGFloat(a.width16) / 16.0 * imageBox.width / CGFloat(image?.width ?? 1))
        switch a.kind {
        case .rectangle, .mosaic, .highlight:
            if let fill = a.fillRGBA {
                ctx.saveGState()
                ctx.setFillColor(CGColor(srgbRed: CGFloat((fill >> 24) & 0xff) / 255.0,
                                         green: CGFloat((fill >> 16) & 0xff) / 255.0,
                                         blue: CGFloat((fill >> 8) & 0xff) / 255.0,
                                         alpha: CGFloat(fill & 0xff) / 255.0))
                ctx.fill(rect)
                ctx.restoreGState()
            }
            if a.kind == .mosaic {
                ctx.saveGState()
                ctx.setFillColor(CGColor(gray: 0.45, alpha: 0.32))
                ctx.fill(rect)
                let block = max(2.0, CGFloat(a.aux) / 16.0 * imageBox.width / CGFloat(image?.width ?? 1))
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35))
                ctx.setLineWidth(1)
                var x = rect.minX + block
                while x < rect.maxX { ctx.move(to: CGPoint(x: x, y: rect.minY)); ctx.addLine(to: CGPoint(x: x, y: rect.maxY)); x += block }
                var y = rect.minY + block
                while y < rect.maxY { ctx.move(to: CGPoint(x: rect.minX, y: y)); ctx.addLine(to: CGPoint(x: rect.maxX, y: y)); y += block }
                ctx.strokePath()
                ctx.restoreGState()
            }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(a.kind == .mosaic ? max(1, lineWidth * 0.35) : lineWidth)
            ctx.stroke(rect)
        case .ellipse:
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: rect)
        case .step:
            let side = min(rect.width, rect.height)
            let circle = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: circle)
            let text = "\(a.aux)"
            let font = NSFont.boldSystemFont(ofSize: max(8, side * 0.52))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white, // contrast approximation
            ]
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: CGPoint(x: circle.midX - size.width / 2, y: circle.midY - size.height / 2 - 0.5),
                                    withAttributes: attrs)
        case .line, .arrow:
            let s = viewPoint(a.start), e = viewPoint(a.end)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.move(to: s); ctx.addLine(to: e); ctx.strokePath()
            if a.kind == .arrow {
                let dx = e.x - s.x, dy = e.y - s.y
                let dist = hypot(dx, dy)
                let head = min(3 * lineWidth, dist / 2)
                if dist > 0, head >= 0.5 {
                    let ux = dx / dist, uy = dy / dist
                    let bx = e.x - ux * head, by = e.y - uy * head
                    let wx = -uy * head / 2, wy = ux * head / 2
                    ctx.move(to: CGPoint(x: bx + wx, y: by + wy)); ctx.addLine(to: e)
                    ctx.addLine(to: CGPoint(x: bx - wx, y: by - wy)); ctx.strokePath()
                }
            }
        case .pen:
            guard a.points.count > 1 else { return }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.move(to: viewPoint(a.points[0]))
            for p in a.points.dropFirst() { ctx.addLine(to: viewPoint(p)) }
            ctx.strokePath()
        case .text:
            break
        }
    }

    private func drawGuide() {
        guard let image, NSGraphicsContext.current?.cgContext != nil else { return }
        let guide = NSBezierPath()
        let pts = path.map { CGPoint(x: imageBox.minX + CGFloat($0.x16)*imageBox.width/CGFloat(image.width*16),
                                     y: imageBox.maxY - CGFloat($0.y16)*imageBox.height/CGFloat(image.height*16)) }
        guard let first = pts.first, let last = pts.last else { return }
        let t = inlineTool ?? .arrow
        let box = CGRect(x: first.x, y: first.y, width: last.x - first.x, height: last.y - first.y).standardized
        switch t {
        case .rectangle, .mosaic, .highlight:
            guide.appendRect(box)
            if t == .highlight {
                NSColor(srgbRed: 1.0, green: 0.8, blue: 0.0, alpha: 0.35).setFill()
                guide.fill()
            }
        case .ellipse:
            guide.appendOval(in: box)
        case .line, .arrow, .pen:
            guide.move(to: first)
            if t == .pen {
                for p in pts.dropFirst() { guide.line(to: p) }
            } else {
                guide.line(to: last)
            }
        case .text, .step:
            return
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
        guard !path.isEmpty || dragging != nil || dragPreview != nil else { return false }
        path.removeAll()
        dragging = nil
        dragStart = nil
        dragPreview = nil
        needsDisplay = true
        return true
    }

    // MARK: Hit testing and geometry

    private func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let l2 = dx * dx + dy * dy
        if l2 <= 0 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private func hitAnnotation(at viewP: CGPoint) -> InlineAnnotation? {
        guard let image else { return nil }
        let scale = imageBox.width / CGFloat(image.width)
        for a in annotations.reversed() {
            let rect = viewRect(a)
            let tol = max(4.0, a.strokeWidthPx * scale / 2 + 3.0)
            switch a.kind {
            case .ellipse, .highlight, .mosaic, .step, .text:
                if rect.insetBy(dx: -3, dy: -3).contains(viewP) { return a }
            case .rectangle:
                let corners = [viewPoint(InlinePoint(x16: a.bounds.minX, y16: a.bounds.minY)),
                               viewPoint(InlinePoint(x16: a.bounds.maxX, y16: a.bounds.minY)),
                               viewPoint(InlinePoint(x16: a.bounds.maxX, y16: a.bounds.maxY)),
                               viewPoint(InlinePoint(x16: a.bounds.minX, y16: a.bounds.maxY))]
                let d = min(min(distance(viewP, corners[0], corners[1]), distance(viewP, corners[1], corners[2])),
                            min(distance(viewP, corners[2], corners[3]), distance(viewP, corners[3], corners[0])))
                if d <= tol || rect.contains(viewP) { return a }
            case .line, .arrow:
                if distance(viewP, viewPoint(a.start), viewPoint(a.end)) <= tol { return a }
            case .pen:
                if a.points.count == 1 {
                    let p = viewPoint(a.points[0])
                    if hypot(viewP.x - p.x, viewP.y - p.y) <= tol { return a }
                } else {
                    var best = CGFloat.greatestFiniteMagnitude
                    var prev: CGPoint?
                    for p in a.points {
                        let v = viewPoint(p)
                        if let prev { best = min(best, distance(viewP, prev, v)) }
                        prev = v
                    }
                    if best <= tol { return a }
                }
            }
        }
        return nil
    }

    private func handle(at viewP: CGPoint, of a: InlineAnnotation) -> InlineHandle? {
        guard a.handlesAreCorners || a.kind == .line || a.kind == .arrow else { return nil }
        var points: [(InlineHandle, InlinePoint)] = []
        if a.handlesAreCorners {
            let b = a.bounds
            points = [(.corner(0), InlinePoint(x16: b.minX, y16: b.minY)),
                      (.corner(1), InlinePoint(x16: b.maxX, y16: b.minY)),
                      (.corner(2), InlinePoint(x16: b.maxX, y16: b.maxY)),
                      (.corner(3), InlinePoint(x16: b.minX, y16: b.maxY))]
        } else {
            points = [(.start, a.start), (.end, a.end)]
        }
        var best: (InlineHandle, CGFloat)?
        for (h, p) in points {
            let v = viewPoint(p)
            let d = hypot(viewP.x - v.x, viewP.y - v.y)
            if d <= 9, best == nil || d < best!.1 { best = (h, d) }
        }
        return best?.0
    }

    private func moved(_ original: InlineAnnotation, delta: (Int64, Int64), shift: Bool) -> InlineAnnotation {
        var dx = delta.0, dy = delta.1
        if shift {
            if abs(dx) >= abs(dy) { dy = 0 } else { dx = 0 }
        }
        let b = original.bounds
        if original.kind == .text {
            dx = Int64((Double(dx) / 16.0).rounded()) * 16
            dy = Int64((Double(dy) / 16.0).rounded()) * 16
        }
        dx = clamp64(dx, -b.minX, cropW16 - b.maxX)
        dy = clamp64(dy, -b.minY, cropH16 - b.maxY)
        if original.kind == .text {
            dx = Int64((Double(dx) / 16.0).rounded()) * 16
            dy = Int64((Double(dy) / 16.0).rounded()) * 16
        }
        return original.translated(dx: dx, dy: dy)
    }

    private func resized(_ original: InlineAnnotation, handle: InlineHandle, delta: (Int64, Int64), shift: Bool) -> InlineAnnotation {
        let W = cropW16, H = cropH16
        if original.kind.isResizable {
            guard case .corner(let idx) = handle, idx >= 0, idx < 4 else { return original }
            let b = original.bounds
            let corners = [InlinePoint(x16: b.minX, y16: b.minY), InlinePoint(x16: b.maxX, y16: b.minY),
                           InlinePoint(x16: b.maxX, y16: b.maxY), InlinePoint(x16: b.minX, y16: b.maxY)]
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
                points: [])
        }
        if original.kind == .line || original.kind == .arrow {
            let fixed: InlinePoint
            let moving: InlinePoint
            if handle == .start { fixed = original.end; moving = original.start }
            else if handle == .end { fixed = original.start; moving = original.end }
            else { return original }
            let candidate = InlinePoint(x16: clamp64(moving.x16 + delta.0, 0, W),
                                        y16: clamp64(moving.y16 + delta.1, 0, H))
            if candidate == fixed { return original }
            if handle == .start { return original.movingEndpoint(start: candidate) }
            return original.movingEndpoint(end: candidate)
        }
        return original
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard enabled, imageBox.contains(convert(event.locationInWindow, from: nil)),
              let local = localPoint(event) else { return }
        window?.makeFirstResponder(self)
        if editorField != nil { commitEditor() }
        let viewP = convert(event.locationInWindow, from: nil)
        let t = inlineTool ?? .arrow

        if event.clickCount >= 2 {
            if let hit = hitAnnotation(at: viewP), hit.kind == .text {
                selectAnnotation(index: hit.index)
                beginTextEditor(existing: hit, at: local)
                return
            }
            if let hit = hitAnnotation(at: viewP), hit.kind == .step {
                selectAnnotation(index: hit.index)
                beginStepEditor(hit)
                return
            }
        }
        if t == .text {
            if let hit = hitAnnotation(at: viewP), hit.kind == .text {
                selectAnnotation(index: hit.index)
                beginTextEditor(existing: hit, at: local)
            } else {
                beginTextEditor(existing: nil, at: local)
            }
            return
        }
        if t == .step {
            if let hit = hitAnnotation(at: viewP) {
                // Existing markers win over placement: select now, drag to move,
                // double-click to renumber. Only blank canvas places a new step.
                selectAnnotation(index: hit.index)
                dragging = (hit, nil)
                dragStart = local
                dragPreview = nil
                needsDisplay = true
                return
            }
            stepPlace?(local)
            return
        }
        if let idx = selectedIndex, let a = annotations.first(where: { $0.index == idx }),
           let h = handle(at: viewP, of: a) {
            dragging = (a, h)
            dragStart = local
            dragPreview = nil
            needsDisplay = true
            return
        }
        if let hit = hitAnnotation(at: viewP) {
            selectAnnotation(index: hit.index)
            dragging = (hit, nil)
            dragStart = local
            dragPreview = nil
            needsDisplay = true
            return
        }
        // Keep the current selection until this stroke commits or is abandoned:
        // a redraw replaces the selected layer, a plain click clears it on mouseUp.
        path = [local]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let local = localPoint(event) else { return }
        if let drag = dragging, let start = dragStart {
            let delta = (local.x16 - start.x16, local.y16 - start.y16)
            let shift = event.modifierFlags.contains(.shift)
            let modified: InlineAnnotation
            if let h = drag.handle {
                modified = resized(drag.original, handle: h, delta: delta, shift: shift)
            } else {
                if drag.original.kind.isBox && drag.original.kind != .step {
                    // Moving a box: same uniform translation as text/line.
                }
                modified = moved(drag.original, delta: delta, shift: shift)
            }
            dragPreview = modified
            needsDisplay = true
            return
        }
        guard let first = path.first, let last = path.last,
              last.x16 != local.x16 || last.y16 != local.y16 else { return }
        let t = inlineTool ?? .arrow
        if t != .pen {
            if path.count == 2 { path.removeLast() }
            guard first.x16 != local.x16 || first.y16 != local.y16 else { return }
            var constrained = local
            if event.modifierFlags.contains(.shift), t == .rectangle || t == .ellipse || t == .highlight {
                let dx = local.x16 - first.x16, dy = local.y16 - first.y16
                let sx: Int64 = dx >= 0 ? 1 : -1
                let sy: Int64 = dy >= 0 ? 1 : -1
                let maxX = sx > 0 ? cropW16 - first.x16 : first.x16
                let maxY = sy > 0 ? cropH16 - first.y16 : first.y16
                let side = max(1, min(max(abs(dx), abs(dy)), maxX, maxY))
                constrained = InlinePoint(x16: clamp64(first.x16 + sx * side, 0, cropW16),
                                          y16: clamp64(first.y16 + sy * side, 0, cropH16))
            }
            path.append(constrained)
            needsDisplay = true
            return
        }
        if path.count == 8192 { abortDrag(); overflow?(); return }
        path.append(local)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let drag = dragging {
            let preview = dragPreview
            dragging = nil
            dragStart = nil
            dragPreview = nil
            if let preview, preview != drag.original {
                moveCommit?(drag.original, preview, drag.handle != nil)
            }
            needsDisplay = true
            return
        }
        guard !path.isEmpty else { return }
        if let local = localPoint(event) {
            // Use the final mouse sample for click-created shapes (e.g. step handled on down).
            if path.count >= 1, inlineTool != .pen, path.count == 1,
               let first = path.first, (first.x16 != local.x16 || first.y16 != local.y16) {
                path.append(local)
            }
        }
        let points = path
        let t = inlineTool ?? .arrow
        path.removeAll()
        needsDisplay = true
        guard points.count > 1 else {
            selectAnnotation(index: nil)
            return
        }
        if t != .pen, let first = points.first, let last = points.last, first == last {
            selectAnnotation(index: nil)
            return
        }
        commit?(points.map(\.capturePoint))
        // The commit closure already captured the redraw target; clear the
        // selection so the menu returns to New annotation for the next stroke.
        selectAnnotation(index: nil)
    }

    // MARK: Text / step editing

    private func beginTextEditor(existing: InlineAnnotation?, at click: InlinePoint) {
        cancelEditor()
        guard let image else { return }
        editingText = existing
        editingStep = nil
        editingFontSize = existing.map { CGFloat($0.aux) / 16.0 } ?? TextMask.defaultFontSize
        if let existing {
            let b = existing.bounds
            editingOrigin = InlinePoint(x16: b.minX, y16: b.minY)
        } else {
            let px = min(max(click.x16 / 16, 0), Int64(max(0, image.width - 1)))
            let py = min(max(click.y16 / 16, 0), Int64(max(0, image.height - 1)))
            editingOrigin = InlinePoint(x16: px * 16, y16: py * 16)
        }
        let p = viewPoint(editingOrigin)
        let maxW = max(120, imageBox.maxX - p.x)
        let field = NSTextField(frame: CGRect(x: p.x, y: p.y - 26, width: min(300, maxW), height: 26))
        field.stringValue = existing?.text ?? ""
        field.placeholderString = L10n.toolText
        field.font = NSFont.systemFont(ofSize: 13)
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.setAccessibilityLabel(L10n.textEditorAccessibility)
        addSubview(field)
        window?.makeFirstResponder(field)
        field.currentEditor()?.moveToEndOfLine(nil)
        editorField = field
    }

    private func beginStepEditor(_ step: InlineAnnotation) {
        cancelEditor()
        editingStep = step
        editingText = nil
        let center = viewPoint(InlinePoint(x16: (step.start.x16 + step.end.x16) / 2,
                                           y16: (step.start.y16 + step.end.y16) / 2))
        let field = NSTextField(frame: CGRect(x: center.x - 36, y: center.y - 12, width: 72, height: 24))
        field.stringValue = "\(step.aux)"
        field.font = NSFont.systemFont(ofSize: 13)
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.setAccessibilityLabel(L10n.stepEditorAccessibility)
        addSubview(field)
        window?.makeFirstResponder(field)
        field.currentEditor()?.moveToEndOfLine(nil)
        editorField = field
    }

    func cancelEditorIfNeeded() -> Bool {
        guard editorField != nil else { return false }
        cancelEditor()
        return true
    }

    func cancelEditor() {
        guard let field = editorField else { return }
        field.delegate = nil
        field.removeFromSuperview()
        editorField = nil
        editingText = nil
        editingStep = nil
        window?.makeFirstResponder(self)
    }

    private func commitEditor() {
        guard let field = editorField else { return }
        let raw = field.stringValue
        let text = editingText
        let step = editingStep
        let origin = editingOrigin
        let fontSize = editingFontSize
        field.delegate = nil
        field.removeFromSuperview()
        editorField = nil
        editingText = nil
        editingStep = nil
        window?.makeFirstResponder(self)
        if let step {
            stepCommit?(step, raw)
        } else if let text {
            textCommit?(raw, origin, text, fontSize)
        } else {
            textCommit?(raw, origin, nil, fontSize)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelEditor()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitEditor()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === editorField else { return }
        commitEditor()
    }
}
