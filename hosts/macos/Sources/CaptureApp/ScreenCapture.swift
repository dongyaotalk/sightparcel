import AppKit
import ScreenCaptureKit
import CoreVideo

enum ScreenError: LocalizedError {
    case display, frame, color, permission
    var errorDescription: String? {
        switch self {
        case .display: return "Use one unrotated display. Start again after any display change."
        case .frame: return "Unable to freeze this display. Check Screen Recording access and try again."
        case .color: return "This color space or pixel format is unsupported. Use an SDR display."
        case .permission: return "Allow SightParcel in System Settings → Privacy & Security → Screen & System Audio Recording. Reopen the app if necessary."
        }
    }
}

struct Display: Equatable {
    let id: CGDirectDisplayID
    let size: PixelSize
    let frame: CGRect

    static func current() throws -> Display {
        precondition(Thread.isMainThread)
        guard NSScreen.screens.count == 1, let screen = NSScreen.screens.first,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              CGDisplayRotation(number.uint32Value) == 0 else { throw ScreenError.display }
        let backing = screen.convertRectToBacking(CGRect(origin: .zero, size: screen.frame.size))
        let size = try PixelSize(Int(backing.width), Int(backing.height))
        return Display(id: number.uint32Value, size: size, frame: screen.frame)
    }
}

final class Frozen {
    let image: CGImage
    let size: PixelSize
    let assumedSRGB: Bool
    private let lease: Lease

    // A CGImage can carry an ICC profile without a Core Graphics constant
    // name. Require a real SDR RGB source and a usable path to sRGB.
    static func sourceProfile(_ space: CGColorSpace?, boundedSDR: Bool = false) -> String? {
        guard let space, space.model == .rgb, space.numberOfComponents == 3,
              !CGColorSpaceUsesITUR_2100TF(space) else { return nil }
        // Extended sRGB has the same encoding on [0,1]. Only unsigned 8-bit
        // SDR pixels without a custom decode array establish this bound.
        if CGColorSpaceUsesExtendedRange(space) {
            guard boundedSDR, space.name == CGColorSpace.extendedSRGB else { return nil }
            return "extended-sRGB-8"
        }
        if space.name == CGColorSpace.sRGB { return "sRGB" }
        if space.name == CGColorSpace.displayP3 { return "DisplayP3" }
        guard !CFEqual(space, CGColorSpaceCreateDeviceRGB()),
              let profile = space.copyICCData(), CFDataGetLength(profile) > 0,
              let color = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        // Core Graphics may return no conversion object for identity transforms.
        if CFEqual(space, color) || CFEqual(profile, color.copyICCData()) { return "sRGB-ICC" }
        guard CGColorConversionInfo(src: space, dst: color) != nil else { return nil }
        return "SDR-ICC"
    }

    // Some macOS 15 screenshots return untagged DeviceRGB despite the sRGB
    // output request. This exception never applies to imported or tagged data.
    private static func canAssumeSRGB(_ image: CGImage, configuration: SCStreamConfiguration?) -> Bool {
        guard #available(macOS 15.0, *), let configuration,
              configuration.captureDynamicRange == .SDR,
              configuration.pixelFormat == kCVPixelFormatType_32BGRA,
              configuration.colorSpaceName == CGColorSpace.sRGB,
              configuration.width == image.width, configuration.height == image.height,
              let space = image.colorSpace, CFEqual(space, CGColorSpaceCreateDeviceRGB()),
              space.copyICCData() == nil, !CGColorSpaceUsesITUR_2100TF(space),
              !CGColorSpaceUsesExtendedRange(space) else { return false }
        return true
    }

    init(_ image: CGImage, size: PixelSize, lease: Lease, configuration: SCStreamConfiguration? = nil) throws {
        let alpha = image.alphaInfo
        guard alpha == .premultipliedFirst || alpha == .premultipliedLast ||
              alpha == .noneSkipFirst || alpha == .noneSkipLast else { throw ScreenError.color }
        let bounded = image.bitsPerComponent == 8 && image.bitsPerPixel == 32
            && !image.bitmapInfo.contains(.floatComponents) && image.decode == nil
        let tagged = Self.sourceProfile(image.colorSpace, boundedSDR: bounded)
        let assume = bounded && tagged == nil && Self.canAssumeSRGB(image, configuration: configuration)
        #if DEVICE_TRIALS
        let profile = assume ? "assumed_srgb" : tagged
        print("format \(image.width)x\(image.height) bits \(image.bitsPerComponent)/\(image.bitsPerPixel) stride \(image.bytesPerRow) alpha \(alpha.rawValue) profile \(profile ?? "unsupported")")
        if profile == nil, let space = image.colorSpace {
            print("rgb \(space.model == .rgb) bounded \(bounded) named \(space.name != nil) device \(CFEqual(space, CGColorSpaceCreateDeviceRGB()))")
            print("hdr \(CGColorSpaceUsesITUR_2100TF(space)) extended \(CGColorSpaceUsesExtendedRange(space)) icc \(space.copyICCData() != nil)")
        }
        #endif
        guard image.width == size.width, image.height == size.height,
              image.bytesPerRow >= size.stride, image.bytesPerRow <= size.stride + 4096,
              bounded else { throw ScreenError.color }
        if assume {
            // Share the provider. The preview and crop must interpret the
            // same bytes the same way, and the UI must disclose the assumption.
            guard let color = CGColorSpace(name: CGColorSpace.sRGB),
                  let assigned = image.copy(colorSpace: color) else { throw ScreenError.color }
            self.image = assigned
        } else {
            guard tagged != nil else { throw ScreenError.color }
            self.image = image
        }
        assumedSRGB = assume
        self.size = size
        self.lease = lease
    }

    // Draw only into independent compact storage. CGContext performs explicit
    // P3 -> sRGB conversion and respects the source provider's actual stride.
    func compact(_ rect: CGRect, ticket: Ticket) throws -> Data {
        try ticket.check()
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite,
              !rect.isEmpty, rect.integral == rect,
              CGRect(x: 0, y: 0, width: size.width, height: size.height).contains(rect)
        else { throw ScreenError.frame }
        let crop = try PixelSize(Int(rect.width), Int(rect.height))
        var bytes = try allocatedBytes(crop.bytes)
        try bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            guard let color = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height,
                      bitsPerComponent: 8, bytesPerRow: crop.stride, space: color,
                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw ScreenError.color }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: -rect.minX, y: rect.maxY - CGFloat(size.height),
                                           width: CGFloat(size.width), height: CGFloat(size.height)))
            for y in 0..<crop.height {
                try ticket.check()
                let row = y * crop.stride
                for x in stride(from: row, to: row + crop.stride, by: 4) {
                    let a = Int(buffer[x+3])
                    if a == 255 { continue }
                    for c in x..<(x+3) {
                        buffer[c] = a == 0 ? 0 : UInt8(clamping: (Int(buffer[c]) * 255 + a / 2) / a)
                    }
                }
            }
        }
        return bytes
    }
}

enum ScreenCapture {
    static func freeze(_ display: Display, ticket: Ticket, completion: @escaping (Result<Frozen,Error>) -> Void) {
        #if DEVICE_TRIALS
        // Resolve the window on the UI thread. A missing or stale stimulus must
        // never turn an instrumented run into a desktop capture.
        guard let stimulus = DeviceProbe.sourceWindow else {
            completion(.failure(ScreenError.frame))
            return
        }
        #endif
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            do {
                try ticket.check()
                guard let source = content?.displays.first(where: { $0.displayID == display.id }) else {
                    throw ScreenError.frame
                }
                #if DEVICE_TRIALS
                guard let window = content?.windows.first(where: {
                    $0.windowID == stimulus && $0.owningApplication?.processID == getpid() && $0.isOnScreen
                }) else { throw ScreenError.frame }
                let filter = SCContentFilter(display: source, including: [window])
                if #available(macOS 14.2, *) { filter.includeMenuBar = false }
                #else
                let filter = SCContentFilter(display: source, excludingWindows: [])
                #endif
                let config = SCStreamConfiguration()
                config.captureResolution = .best
                if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
                config.width = display.size.width
                config.height = display.size.height
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.sRGB
                config.showsCursor = false
                let lease = try Lease((display.size.stride + 4096) * display.size.height)
                try ticket.check()
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                    completion(Result {
                        try ticket.check()
                        guard let image else { throw ScreenError.frame }
                        return try Frozen(image, size: display.size, lease: lease, configuration: config)
                    })
                }
            } catch { completion(.failure(error)) }
        }
    }
}
