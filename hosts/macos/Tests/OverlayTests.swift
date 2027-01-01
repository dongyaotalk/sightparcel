import AppKit
import ImageIO
import ScreenCaptureKit

// Exercise the view's actual backing layer offscreen. Distinct corners detect
// flipped axes. Padding must never become visible pixels.
private func previewFrame(_ space: CFString) throws -> Frozen {
    let size = try PixelSize(4, 2)
    let bytes: [UInt8] = [
        255,0,0,255, 0,0,0,255, 0,0,0,255, 0,255,0,255, 17,18,19,20,
        0,0,255,255, 0,0,0,255, 0,0,0,255, 255,255,0,255, 21,22,23,24
    ]
    let image = CGImage(width: 4, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 20, space: CGColorSpace(name: space)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)!
    return try Frozen(image, size: size, lease: Lease(bytes.count))
}

private func makeSyntheticGridFrame(width: Int, height: Int, assumedSRGB: Bool = false) throws -> (Frozen, Data) {
    let size = try PixelSize(width, height)
    var rgba = Data(count: size.bytes)
    rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        for y in 0..<height {
            let gy = (y % 32 == 0)
            for x in 0..<width {
                let i = (y * width + x) * 4
                if gy || (x % 32 == 0) {
                    raw[i] = 232
                    raw[i + 1] = 238
                    raw[i + 2] = 244
                    raw[i + 3] = 255
                } else {
                    // Distinct per-pixel synthetic pattern (deliberately avoids SightParcel accent blue 18,122,242).
                    let r = ((x * 5 + y * 3) & 0x7F) + 80
                    let g = ((x * 2 + y * 7) & 0x7F) + 40
                    let b = (((x ^ y) * 3) & 0x5F) + 20
                    raw[i] = UInt8(r)
                    raw[i + 1] = UInt8(g)
                    raw[i + 2] = UInt8(b)
                    raw[i + 3] = 255
                }
            }
        }
    }
    let space: CGColorSpace = assumedSRGB
        ? CGColorSpaceCreateDeviceRGB()
        : CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    let image = CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: size.stride,
        space: space,
        bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
        provider: CGDataProvider(data: rgba as CFData)!,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    )!
    let cfg: SCStreamConfiguration?
    if assumedSRGB {
        let c = SCStreamConfiguration()
        if #available(macOS 15.0, *) { c.captureDynamicRange = .SDR }
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        c.width = width
        c.height = height
        cfg = c
    } else {
        cfg = nil
    }
    let frozen = try Frozen(image, size: size, lease: Lease(size.bytes), configuration: cfg)
    return (frozen, rgba)
}

private func mouse(_ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.mouseEvent(
        with: type,
        location: point,
        modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0,
        context: nil,
        eventNumber: 1,
        clickCount: clicks,
        pressure: 1
    )!
}

private func key(_ code: UInt16, chars: String = "", flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0,
        context: nil,
        characters: chars,
        charactersIgnoringModifiers: chars,
        isARepeat: false,
        keyCode: code
    )!
}

private func dragSelection(_ view: SelectionView, from a: CGPoint, to b: CGPoint) {
    view.mouseDown(with: mouse(.leftMouseDown, at: a))
    view.mouseDragged(with: mouse(.leftMouseDragged, at: b))
    view.mouseUp(with: mouse(.leftMouseUp, at: b))
}

private func sliceExpectedRGBA(_ full: Data, fullWidth: Int, rect: CGRect) -> Data {
    let x0 = Int(rect.minX)
    let y0 = Int(rect.minY)
    let w = Int(rect.width)
    let h = Int(rect.height)
    var out = Data(capacity: w * h * 4)
    for row in 0..<h {
        let start = ((y0 + row) * fullWidth + x0) * 4
        out.append(full[start..<(start + w * 4)])
    }
    return out
}

private func decodePngRGBA(_ png: Data) -> (Int, Int, Data) {
    let src = CGImageSourceCreateWithData(png as CFData, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let w = img.width
    let h = img.height
    var rgba = Data(count: w * h * 4)
    rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        let ctx = CGContext(
            data: raw.baseAddress,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.interpolationQuality = .none
        ctx.setBlendMode(.copy)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return (w, h, rgba)
}

private func checkPreview(_ scale: CGFloat) throws {
    let view = SelectionView(frame: CGRect(x: 0, y: 0, width: 4 / scale, height: 2 / scale))
    weak var image: CGImage?
    try autoreleasepool {
        let frame = try previewFrame(CGColorSpace.sRGB)
        image = frame.image
        view.install(frame, scale: scale)
        precondition(view.wantsUpdateLayer)
        view.updateLayer()
        let layer = view.layer!
        precondition((layer.contents as AnyObject?) === frame.image)
        precondition(layer.contentsScale == scale && (layer.sublayers?.count ?? 0) >= 3)
        // Hide just the UI decorations for exact comparison against the source.
        layer.sublayers?.forEach { $0.isHidden = true }
        var bytes = [UInt8](repeating: 0, count: 32)
        bytes.withUnsafeMutableBytes { (storage: UnsafeMutableRawBufferPointer) in
            let context = CGContext(data: storage.baseAddress, width: 4, height: 2,
                bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.scaleBy(x: scale, y: scale)
            layer.render(in: context)
        }
        precondition(Array(bytes[0..<4]) == [255,0,0,255] && Array(bytes[12..<16]) == [0,255,0,255])
        precondition(Array(bytes[16..<20]) == [0,0,255,255] && Array(bytes[28..<32]) == [255,255,0,255])
        view.reset()
        view.updateLayer()
        precondition(layer.contents == nil && (layer.sublayers ?? []).isEmpty && view.subviews.isEmpty)
    }
    precondition(image == nil && capture_budget_used() == 0)
}

private func checkXnipReferenceAndReadbacks(scale: Int) throws {
    let viewW: CGFloat = 1280
    let viewH: CGFloat = 720
    let frameW = Int(viewW) * scale
    let frameH = Int(viewH) * scale

    weak var weakImage: CGImage?
    try autoreleasepool {
        let (frozen, sourceRGBA) = try makeSyntheticGridFrame(width: frameW, height: frameH, assumedSRGB: false)
        weakImage = frozen.image
        let view = SelectionView(frame: CGRect(x: 0, y: 0, width: viewW, height: viewH))
        var confirmations = [(CGRect, Destination)]()
        view.confirm = { confirmations.append(($0, $1)) }
        view.install(frozen, scale: CGFloat(scale))

        // Hover before selection: magnifier appears and avoids edges.
        view.mouseMoved(with: mouse(.mouseMoved, at: CGPoint(x: 24, y: 24)))
        precondition(view.loupeFrame != nil && view.bounds.contains(view.loupeFrame!))

        // Drag exact Fig 2.4-1 reference size: 217 x 148 pt.
        let origin = CGPoint(x: 420, y: 260)
        let opposite = CGPoint(x: origin.x + 217, y: origin.y + 148)
        dragSelection(view, from: origin, to: opposite)

        let selPx = view.selectedPixels!
        let selView = view.selectedViewRect!
        precondition(Int(selPx.width) == 217 * scale && Int(selPx.height) == 148 * scale)
        precondition(selView == CGRect(x: 420, y: 260, width: 217, height: 148))

        // Check top-left dimension badge (read-only px/pt, no lock button) and alignment.
        precondition(view.dimensionBadgeFrame.minX == selView.minX)
        precondition(view.dimensionBadgeFrame.minY > selView.maxY)
        if scale == 1 {
            precondition(view.dimensionBadgeText == "217 × 148 px")
        } else {
            precondition(view.dimensionBadgeText == "434 × 296 px · 217 × 148 pt")
        }

        // Check top-right floating circular Pin button: outside, disjoint from NE corner handle, no duplicate in toolbar.
        let pinRect = view.pinButtonFrame!
        precondition(pinRect.minX > selView.maxX && !pinRect.intersects(selView))
        precondition(!view.toolbarContainsPinButton)

        // Check toolbar centered below selection and wider than narrow 217 pt selection without overlapping it.
        let barRect = view.toolbarFrame!
        precondition(barRect.maxY < selView.minY && !barRect.intersects(selView))
        precondition(barRect.width > selView.width)

        // Check all 4 corners, 4 edges, interior, pin button, and outside cursor roles.
        precondition(view.cursorRole(at: CGPoint(x: selView.minX, y: selView.maxY)) == .resizeNWSE) // NW
        precondition(view.cursorRole(at: CGPoint(x: selView.maxX, y: selView.maxY)) == .resizeNESW) // NE
        precondition(view.cursorRole(at: CGPoint(x: selView.maxX, y: selView.minY)) == .resizeNWSE) // SE
        precondition(view.cursorRole(at: CGPoint(x: selView.minX, y: selView.minY)) == .resizeNESW) // SW
        precondition(view.cursorRole(at: CGPoint(x: selView.midX, y: selView.maxY)) == .resizeNS)   // N
        precondition(view.cursorRole(at: CGPoint(x: selView.midX, y: selView.minY)) == .resizeNS)   // S
        precondition(view.cursorRole(at: CGPoint(x: selView.minX, y: selView.midY)) == .resizeEW)   // W
        precondition(view.cursorRole(at: CGPoint(x: selView.maxX, y: selView.midY)) == .resizeEW)   // E
        precondition(view.cursorRole(at: CGPoint(x: selView.midX, y: selView.midY)) == .move)       // Interior
        precondition(view.cursorRole(at: CGPoint(x: pinRect.midX, y: pinRect.midY)) == .pointing)   // Pin button
        precondition(view.cursorRole(at: CGPoint(x: 16, y: 16)) == .crosshair)                      // Outside

        // Export PNG, clipboard PNG (private pasteboard), and Pin RGBA via real Bridge -> confirm dimensions match badge
        // and pixels match pure source (zero border, handle, magnifier, badge, pin button, or toolbar leakage).
        let expectedRGBA = sliceExpectedRGBA(sourceRGBA, fullWidth: frameW, rect: selPx)
        let bridge = try Bridge()
        defer { try! bridge.close() }
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sightparcel-ux01-\(scale)x-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let pngURL = tmpDir.appendingPathComponent("ux01-\(scale)x.png")

        do {
            // 1) Saved PNG readback.
            let t1 = try bridge.begin(1, epoch: 1)
            let compact = try frozen.compact(selPx, ticket: t1)
            precondition(compact == expectedRGBA)
            try bridge.stageDisplayFrame(
                t1, index: 0, rgba: compact, width: Int(selPx.width), height: Int(selPx.height),
                color: .verifiedSrgb, startUs: 1, endUs: 2, update: .staticContent, stampKind: .none, stampUs: 0
            )
            let desc = CaptureDisplay(
                logical_x: 0, logical_y: 0, logical_w: UInt32(selPx.width), logical_h: UInt32(selPx.height),
                scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0
            )
            _ = try bridge.composeDisplays(
                t1, displays: [desc], selection: try LogicalRect(x: 0, y: 0, width: Int(selPx.width), height: Int(selPx.height)),
                filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
            )
            try bridge.prepare(t1)
            try bridge.save(t1, to: pngURL)
            try bridge.end(t1)
            let filePng = try Data(contentsOf: pngURL)
            let (fw, fh, fRgba) = decodePngRGBA(filePng)
            precondition(fw == 217 * scale && fh == 148 * scale && fRgba == expectedRGBA)

            // 2) Private clipboard PNG readback (separate ticket, independent commit).
            let tClip = try bridge.begin(2, epoch: 1)
            let compactClip = try frozen.compact(selPx, ticket: tClip)
            try bridge.stageDisplayFrame(
                tClip, index: 0, rgba: compactClip, width: Int(selPx.width), height: Int(selPx.height),
                color: .verifiedSrgb, startUs: 1, endUs: 2, update: .staticContent, stampKind: .none, stampUs: 0
            )
            _ = try bridge.composeDisplays(
                tClip, displays: [desc], selection: try LogicalRect(x: 0, y: 0, width: Int(selPx.width), height: Int(selPx.height)),
                filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
            )
            try bridge.prepare(tClip)
            let clipPng = try bridge.png(tClip)
            precondition(clipPng == filePng)
            let privateBoard = NSPasteboard(name: NSPasteboard.Name("sightparcel.ux01.test.\(UUID().uuidString)"))
            defer { privateBoard.releaseGlobally() }
            try Clipboard.publish(clipPng, ticket: tClip, to: privateBoard)
            try bridge.end(tClip)
            let pastedPng = privateBoard.data(forType: .png)!
            precondition(pastedPng == filePng)
            let (cw, ch, cRgba) = decodePngRGBA(pastedPng)
            precondition(cw == 217 * scale && ch == 148 * scale && cRgba == expectedRGBA)
        }
        // 3) Floating Pin RGBA readback.
        do {
            let t3 = try bridge.begin(3, epoch: 1)
            let compact = try frozen.compact(selPx, ticket: t3)
            try bridge.stageDisplayFrame(
                t3, index: 0, rgba: compact, width: Int(selPx.width), height: Int(selPx.height),
                color: .verifiedSrgb, startUs: 1, endUs: 2, update: .staticContent, stampKind: .none, stampUs: 0
            )
            let desc = CaptureDisplay(
                logical_x: 0, logical_y: 0, logical_w: UInt32(selPx.width), logical_h: UInt32(selPx.height),
                scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0
            )
            _ = try bridge.composeDisplays(
                t3, displays: [desc], selection: try LogicalRect(x: 0, y: 0, width: Int(selPx.width), height: Int(selPx.height)),
                filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly
            )
            let snap = try bridge.pinFromIngest(t3, originX: 420, originY: 260, assumed: false)
            try bridge.end(t3)
            precondition(snap.size.width == 217 * scale && snap.size.height == 148 * scale)
            let pinPixels = try bridge.pinRgba(snap.pinId, expectedBytes: snap.rgbaLen)
            precondition(pinPixels == expectedRGBA)
            try bridge.closePin(snap.pinId)
        }

        // Core Xnip interaction check: drag NE corner right across the floating Pin button and release on top of it ->
        // must ONLY resize selection, NEVER trigger Pin!
        let neCorner = CGPoint(x: selView.maxX, y: selView.maxY)
        let pinCenter = CGPoint(x: pinRect.midX, y: pinRect.midY)
        view.mouseDown(with: mouse(.leftMouseDown, at: neCorner))
        view.mouseDragged(with: mouse(.leftMouseDragged, at: pinCenter))
        view.mouseUp(with: mouse(.leftMouseUp, at: pinCenter))
        precondition(confirmations.isEmpty)
        precondition(view.selectedPixels!.width > selPx.width)

        // Pressing Pin button and releasing outside must NOT trigger Pin.
        let newPin = view.pinButtonFrame!
        view.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: newPin.midX, y: newPin.midY)))
        view.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: newPin.maxX + 30, y: newPin.midY)))
        view.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: newPin.maxX + 30, y: newPin.midY)))
        precondition(confirmations.isEmpty)

        // Now single-click Pin button (press + release inside) -> must trigger .pin exactly ONCE, even on rapid repeat!
        view.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: newPin.midX, y: newPin.midY)))
        view.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: newPin.midX, y: newPin.midY)))
        view.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: newPin.midX, y: newPin.midY)))
        view.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: newPin.midX, y: newPin.midY)))
        precondition(confirmations.count == 1 && confirmations[0].1 == .pin)

        view.reset()
    }
    precondition(weakImage == nil && capture_budget_used() == 0)
}

private func ux01Section22CAndEdgeCaseTests() throws {
    let viewSize = CGSize(width: 1280, height: 720)
    let spec = try DesktopLayout.normalize([
        DesktopLayout.RawScreen(
            id: 1,
            appKitFrame: CGRect(origin: .zero, size: viewSize),
            uprightWidth: 2560,
            uprightHeight: 1440,
            rotationDegrees: 0
        )
    ])[0]
    let display = Display(id: 1, size: spec.nativePixels, frame: spec.appKitFrame, spec: spec, totalDisplays: 1)

    // Test both verified sRGB and assumed sRGB against all four §2.2 C scenarios.
    for assumed in [false, true] {
        try autoreleasepool {
            let (frozen, _) = try makeSyntheticGridFrame(width: 2560, height: 1440, assumedSRGB: assumed)
            let view = SelectionView(frame: CGRect(origin: .zero, size: viewSize))
            var confirms = [(CGRect, Destination)]()
            var cancels = 0
            view.confirm = { confirms.append(($0, $1)) }
            view.cancel = { cancels += 1 }
            view.install(
                frozen,
                scale: 2,
                restorablePixels: CGRect(x: 420, y: 520, width: 640, height: 360),
                scrollPrecheck: { px in
                    if case .rejected(let msg) = ScrollCapturePrecheck.validate(
                        selectionPixels: px,
                        display: display,
                        usableFrame: CGRect(origin: .zero, size: viewSize)
                    ) {
                        return msg
                    }
                    return nil
                }
            )

            // Pre-selection notice must fit cleanly within 1280 pt (never 1088+ overflow).
            precondition(view.noticeFrame.width <= 660 && view.bounds.contains(view.noticeFrame))

            // §2.2 C #1: (210, 280, 320, 180) -> 640 x 360 px.
            dragSelection(view, from: CGPoint(x: 210, y: 280), to: CGPoint(x: 530, y: 460))
            precondition(view.selectedPixels == CGRect(x: 420, y: 520, width: 640, height: 360))
            precondition(!view.toolbarFrame!.intersects(view.selectedViewRect!))

            // §2.2 C #2: Move same box to bottom edge (210, 0, 320, 180) -> toolbar flips ABOVE with 0 overlap area!
            let startCenter = CGPoint(x: 370, y: 370)
            let movedCenter = CGPoint(x: 370, y: 90) // dy = -280 pt -> minY becomes 0
            view.mouseDown(with: mouse(.leftMouseDown, at: startCenter))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: movedCenter))
            view.mouseUp(with: mouse(.leftMouseUp, at: movedCenter))
            precondition(view.selectedViewRect == CGRect(x: 210, y: 0, width: 320, height: 180))
            precondition(view.selectedPixels == CGRect(x: 420, y: 1080, width: 640, height: 360)) // zero dimension drift!
            let barAbove = view.toolbarFrame!
            precondition(barAbove.minY >= view.selectedViewRect!.maxY)
            precondition(barAbove.intersection(view.selectedViewRect!).isEmpty) // 0 overlap area!
            precondition(view.dimensionBadgeFrame.intersection(view.selectedViewRect!).isEmpty)
            precondition(view.dimensionBadgeFrame.intersection(barAbove).isEmpty)

            // §2.2 C #3a: Single-click inside selection retains box and toolbar (never resets).
            let innerPt = CGPoint(x: 370, y: 90)
            view.mouseDown(with: mouse(.leftMouseDown, at: innerPt, clicks: 1))
            view.mouseUp(with: mouse(.leftMouseUp, at: innerPt, clicks: 1))
            precondition(view.selectedPixels == CGRect(x: 420, y: 1080, width: 640, height: 360))
            precondition(view.toolbarFrame != nil && confirms.isEmpty)

            // Arrow-key 1 px (0.5 pt at 2x) and Shift+Arrow 10 px (5 pt at 2x) nudging with edge clamping.
            view.keyDown(with: key(124)) // Right +1 px
            precondition(view.selectedPixels == CGRect(x: 421, y: 1080, width: 640, height: 360))
            precondition(view.selectedViewRect!.minX == 210.5)
            view.keyDown(with: key(126, flags: [.shift])) // Up -10 px (top-left Y decreases)
            precondition(view.selectedPixels == CGRect(x: 421, y: 1070, width: 640, height: 360))
            view.keyDown(with: key(125, flags: [.shift])) // Down +10 px -> clamped at bottom edge 1080
            precondition(view.selectedPixels == CGRect(x: 421, y: 1080, width: 640, height: 360))

            // Esc mid-drag rolls back ONLY the active drag and preserves selection + does NOT cancel capture.
            let beforeDrag = view.selectedPixels!
            view.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: 370, y: 90)))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: 470, y: 190)))
            precondition(view.selectedPixels != beforeDrag)
            view.keyDown(with: key(53)) // Esc rolls back active drag
            precondition(view.selectedPixels == beforeDrag && cancels == 0)

            // §2.2 C #4: Scroll precheck on (40, 30, 1200, 660) rejects WITHOUT tearing down selection,
            // then resizing inward to (120, 100, 1000, 500) succeeds on retry S!
            dragSelection(view, from: CGPoint(x: 40, y: 30), to: CGPoint(x: 1240, y: 690))
            precondition(view.selectedViewRect == CGRect(x: 40, y: 30, width: 1200, height: 660))
            view.keyDown(with: key(1, chars: "s"))
            precondition(confirms.isEmpty)
            precondition(view.selectedPixels != nil && view.scrollNoticeText != nil)
            // First Esc dismisses scroll notice without cancelling capture.
            view.keyDown(with: key(53))
            precondition(view.scrollNoticeText == nil && cancels == 0 && view.selectedPixels != nil)
            // Shrink via SW and NE handles to (120, 100, 1000, 500) and retry S -> succeeds!
            view.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: 40, y: 30)))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: 120, y: 100)))
            view.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: 120, y: 100)))
            view.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: 1240, y: 690)))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: 1120, y: 600)))
            view.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: 1120, y: 600)))
            precondition(view.selectedViewRect == CGRect(x: 120, y: 100, width: 1000, height: 500))
            view.keyDown(with: key(1, chars: "s"))
            precondition(confirms.count == 1 && confirms[0].1 == .scroll)

            view.reset()
        }
    }

    // Separate view: double-click blank interior pins ONCE; R restores last selection; tiny box stays movable & toolbar holds Pin.
    try autoreleasepool {
        let (frozen, _) = try makeSyntheticGridFrame(width: 2560, height: 1440, assumedSRGB: false)
        let view = SelectionView(frame: CGRect(origin: .zero, size: viewSize))
        var confirms = [(CGRect, Destination)]()
        var cancels = 0
        view.confirm = { confirms.append(($0, $1)) }
        view.cancel = { cancels += 1 }
        let savedPx = CGRect(x: 420, y: 520, width: 640, height: 360)
        view.install(frozen, scale: 2, restorablePixels: savedPx)

        // Press R to restore previous selection on fresh frozen frame.
        view.keyDown(with: key(15, chars: "r"))
        precondition(view.selectedPixels == savedPx)

        // Tiny 8 x 8 pt (16 x 16 px) selection: interior stays movable, floating pin moves to toolbar (no overlap).
        dragSelection(view, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 108, y: 108))
        precondition(view.selectedPixels == CGRect(x: 200, y: 1224, width: 16, height: 16))
        precondition(view.pinButtonFrame == nil && view.toolbarContainsPinButton)
        precondition(view.cursorRole(at: CGPoint(x: 104, y: 104)) == .move)
        view.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: 104, y: 104)))
        view.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: 124, y: 124)))
        view.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: 124, y: 124)))
        precondition(view.selectedPixels == CGRect(x: 240, y: 1184, width: 16, height: 16))

        // Nearly full-screen selection: toolbar enters draggable fallback mode and can be moved out of the way.
        dragSelection(view, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 1280, y: 720))
        precondition(view.toolbarIsDraggable && view.toolbarDensity == .compactDraggable)
        let beforeBar = view.toolbarFrame!
        view.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: beforeBar.minX + 6, y: beforeBar.midY)))
        view.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: beforeBar.minX + 86, y: beforeBar.midY + 90)))
        view.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: beforeBar.minX + 86, y: beforeBar.midY + 90)))
        precondition(view.toolbarFrame!.origin != beforeBar.origin)

        // §2.2 C #3b: Double-click blank interior pins ONCE even if followed by extra clicks.
        view.keyDown(with: key(15, chars: "r"))
        let mid = CGPoint(x: view.selectedViewRect!.midX, y: view.selectedViewRect!.midY)
        view.mouseDown(with: mouse(.leftMouseDown, at: mid, clicks: 1))
        view.mouseUp(with: mouse(.leftMouseUp, at: mid, clicks: 1))
        view.mouseDown(with: mouse(.leftMouseDown, at: mid, clicks: 2))
        view.mouseUp(with: mouse(.leftMouseUp, at: mid, clicks: 2))
        view.mouseDown(with: mouse(.leftMouseDown, at: mid, clicks: 3))
        view.mouseUp(with: mouse(.leftMouseUp, at: mid, clicks: 3))
        precondition(confirms.count == 1 && confirms[0].1 == .pin && confirms[0].0 == savedPx)
        precondition(cancels == 0)

        view.reset()
    }
    precondition(capture_budget_used() == 0)
}

func overlayTests() throws {
    _ = NSApplication.shared
    try checkPreview(1)
    try checkPreview(2)
    try autoreleasepool {
        for (profile, scale) in [(CGColorSpace.displayP3, 1), (CGColorSpace.sRGB, 2)] {
            let view = SelectionView(frame: CGRect(x: 0, y: 0, width: 4, height: 2))
            view.install(try previewFrame(profile), scale: CGFloat(scale))
            precondition(!view.wantsUpdateLayer)
            view.reset()
        }
    }
    try checkXnipReferenceAndReadbacks(scale: 1)
    try checkXnipReferenceAndReadbacks(scale: 2)
    try ux01Section22CAndEdgeCaseTests()
    precondition(capture_budget_used() == 0)
    print("Swift 1x/2x preview corners, release, conversion, scale fallback and UX01 selection controls passed")
}
