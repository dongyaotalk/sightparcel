import AppKit
import ScreenCaptureKit

private final class Counter {
    var releases = 0
}

private func fixture(_ count: Counter, _ space: CFString) throws -> Frozen {
    let size = try PixelSize(2, 2)
    // Two rows with four bytes of padding. Upper right uses premultiplied alpha.
    var values: [UInt8] = [255,0,0,255, 64,32,0,128, 99,99,99,99,
                           0,0,255,255, 0,255,0,255, 98,98,98,98]
    if space == CGColorSpace.displayP3 { values[0...2] = [189,92,77] }
    let p = UnsafeMutableRawPointer.allocate(byteCount: values.count, alignment: 4)
    values.withUnsafeBytes { p.copyMemory(from: $0.baseAddress!, byteCount: values.count) }
    let provider = CGDataProvider(dataInfo: Unmanaged.passRetained(count).toOpaque(),
                                 data: p, size: values.count) { context, pointer, _ in
        Unmanaged<Counter>.fromOpaque(context!).takeRetainedValue().releases += 1
        pointer.deallocate()
    }!
    let image = CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 12, space: CGColorSpace(name: space)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    return try Frozen(image, size: size, lease: Lease(values.count))
}

func lifetimeTests(_ ticket: Ticket) throws {
    if #available(macOS 15.0, *) { try untaggedSDRTests(ticket) }
    let count = Counter()
    let selection: Data = try autoreleasepool {
        let full = try fixture(count, CGColorSpace.sRGB)
        let lower = try full.compact(CGRect(x: 0, y: 1, width: 2, height: 1), ticket: ticket)
        precondition(Array(lower) == [0,0,255,255,0,255,0,255])
        return try full.compact(CGRect(x: 1, y: 0, width: 1, height: 1), ticket: ticket)
    }
    precondition(count.releases == 1)
    precondition(Array(selection) == [128,64,0,128])
    let p3 = try fixture(Counter(), CGColorSpace.displayP3)
    precondition(!p3.assumedSRGB)
    let converted = try p3.compact(CGRect(x: 0, y: 0, width: 1, height: 1), ticket: ticket)
    // A primary at full red clips to the same bytes in both spaces. The
    // P3 midtone instead maps to approximately (203.31,84.67,71.05).
    precondition((201...205).contains(converted[0]) && (83...87).contains(converted[1]))
    precondition((69...73).contains(converted[2]) && converted[3] == 255)
    print("P3 midtone 189 92 77 to sRGB", Array(converted))
    precondition(Frozen.sourceProfile(nil) == nil)
    precondition(Frozen.sourceProfile(CGColorSpaceCreateDeviceRGB()) == nil)
    precondition(Frozen.sourceProfile(CGColorSpace(name: CGColorSpace.extendedSRGB)) == nil)
    precondition(Frozen.sourceProfile(CGColorSpace(name: CGColorSpace.itur_2100_PQ)) == nil)
    precondition(Frozen.sourceProfile(CGColorSpace(name: CGColorSpace.itur_2100_PQ), boundedSDR: true) == nil)
    precondition(Frozen.sourceProfile(CGColorSpaceCreateDeviceRGB(), boundedSDR: true) == nil)
    let ext = try fixture(Counter(), CGColorSpace.extendedSRGB)
    let bounded = try ext.compact(CGRect(x: 1, y: 0, width: 1, height: 1), ticket: ticket)
    precondition(bounded == selection)
    let linear = try fixture(Counter(), CGColorSpace.linearSRGB)
    let midtone = try linear.compact(CGRect(x: 1, y: 0, width: 1, height: 1), ticket: ticket)
    // Linear 0.5 and 0.25 convert to approximately 188 and 137 in sRGB.
    // Rounding the premultiplied components occurs before unpremultiplication.
    precondition((185...190).contains(midtone[0]) && (134...140).contains(midtone[1]))
    precondition(midtone[2] == 0 && midtone[3] == 128)
    print("Swift padded provider released exactly once with live selection, sRGB and P3 passed")
}

@available(macOS 15.0, *)
private func untaggedSDRTests(_ ticket: Ticket) throws {
    let size = try PixelSize(1, 1)
    let provider = CGDataProvider(data: Data([27, 92, 189, 255]) as CFData)!
    let image = CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let config = SCStreamConfiguration()
    config.width = 1
    config.height = 1
    config.colorSpaceName = CGColorSpace.sRGB
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.captureDynamicRange = .SDR
    func check(_ settings: SCStreamConfiguration?) throws -> Frozen {
        try Frozen(image, size: size, lease: Lease(size.bytes), configuration: settings)
    }
    func reject(_ settings: SCStreamConfiguration?) throws {
        do {
            _ = try check(settings)
            preconditionFailure("Unexpected assumption")
        } catch ScreenError.color { }
    }
    try reject(nil)
    let decoded = try check(config)
    precondition(decoded.assumedSRGB && decoded.image.colorSpace?.name == CGColorSpace.sRGB)
    let bytes = try decoded.compact(CGRect(x: 0, y: 0, width: 1, height: 1), ticket: ticket)
    precondition(Array(bytes) == [189, 92, 27, 255])
    config.width = 2
    try reject(config)
    config.width = 1
    config.colorSpaceName = CGColorSpace.displayP3
    try reject(config)
    config.colorSpaceName = CGColorSpace.sRGB
    config.pixelFormat = kCVPixelFormatType_32RGBA
    try reject(config)
    print("Untagged SDR source, channel order and request mismatch checks passed")
}
