import AppKit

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
        precondition(layer.contentsScale == scale && layer.sublayers?.count == 3)
        // Hide just the UI decorations for exact comparison against the source.
        layer.sublayers?.forEach { $0.isHidden = true }
        var bytes = [UInt8](repeating: 0, count: 32)
        bytes.withUnsafeMutableBytes { storage in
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
        precondition(layer.contents == nil && (layer.sublayers ?? []).isEmpty)
    }
    precondition(image == nil && capture_budget_used() == 0)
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
    precondition(capture_budget_used() == 0)
    print("Swift 1x/2x preview corners, release, conversion and scale fallback passed")
}
