import AppKit
import ScreenCaptureKit
import CoreVideo

enum ScreenError: LocalizedError {
    case display, frame, color, permission
    var errorDescription: String? {
        switch self {
        case .display: return "Use an unrotated display. Start again after any display change."
        case .frame: return "Unable to freeze this display. Check Screen Recording access and try again."
        case .color: return "This color space or pixel format is unsupported. Use an SDR display."
        case .permission: return "Allow SightParcel in System Settings → Privacy & Security → Screen & System Audio Recording. Reopen the app if necessary."
        }
    }
}

struct DisplayTopology: Equatable {
    let displays: [HostDisplaySpec]

    static func current() throws -> DisplayTopology {
        precondition(Thread.isMainThread)
        let screens = NSScreen.screens
        guard !screens.isEmpty else { throw ScreenError.display }
        let raw: [DesktopLayout.RawScreen] = try screens.map { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                throw ScreenError.display
            }
            let id = number.uint32Value
            let angle = Int(CGDisplayRotation(id).rounded())
            let backing = screen.convertRectToBacking(CGRect(origin: .zero, size: screen.frame.size))
            return DesktopLayout.RawScreen(
                id: id,
                appKitFrame: screen.frame,
                uprightWidth: Int(backing.width.rounded()),
                uprightHeight: Int(backing.height.rounded()),
                rotationDegrees: angle
            )
        }
        return DisplayTopology(displays: try DesktopLayout.normalize(raw))
    }

    // Live SCScreenshotManager provides acquisition intervals without cross-display
    // presentation timestamps. Narrow live physical capture to the active unrotated display.
    func activeSingleDisplay(at mousePoint: CGPoint) throws -> Display {
        let picked = displays.first(where: { $0.appKitFrame.contains(mousePoint) }) ?? displays[0]
        guard picked.rotation == .r0 else { throw ScreenError.display }
        return Display(
            id: picked.id,
            size: picked.nativePixels,
            frame: picked.appKitFrame,
            spec: picked,
            totalDisplays: displays.count
        )
    }
}

struct Display: Equatable {
    let id: CGDirectDisplayID
    let size: PixelSize
    let frame: CGRect
    let spec: HostDisplaySpec
    let totalDisplays: Int

    static func current() throws -> Display {
        try DisplayTopology.current().activeSingleDisplay(at: NSEvent.mouseLocation)
    }
}

final class Frozen {
    let image: CGImage
    let size: PixelSize
    let color: DisplayColor
    let startUs: UInt64
    let endUs: UInt64
    let updateKind: FrameUpdateKind
    let stampKind: FrameStampKind
    let stampUs: UInt64
    var assumedSRGB: Bool { color == .assumedSrgb }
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

    init(_ image: CGImage, size: PixelSize, lease: Lease,
         configuration: SCStreamConfiguration? = nil,
         startUs: UInt64 = 0, endUs: UInt64 = 0,
         updateKind: FrameUpdateKind = .unknown,
         stampKind: FrameStampKind = .none, stampUs: UInt64 = 0) throws {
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
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let assigned = image.copy(colorSpace: colorSpace) else { throw ScreenError.color }
            self.image = assigned
            self.color = .assumedSrgb
        } else {
            guard let tagged else { throw ScreenError.color }
            self.image = image
            // Never mark unknown or DeviceRGB profiles as verified sRGB.
            self.color = (tagged == "sRGB" || tagged == "sRGB-ICC") ? .verifiedSrgb : .convertedToSrgb
        }
        self.size = size
        self.startUs = startUs
        self.endUs = max(startUs, endUs)
        self.updateKind = updateKind
        self.stampKind = stampKind
        self.stampUs = stampUs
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
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height,
                      bitsPerComponent: 8, bytesPerRow: crop.stride, space: colorSpace,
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
    private static func monotonicMicros() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1000
    }

    static func freeze(_ display: Display, ticket: Ticket, completion: @escaping (Result<Frozen,Error>) -> Void) {
        #if DEVICE_TRIALS
        // Resolve the window on the UI thread. A missing or stale stimulus must
        // never turn an instrumented run into a desktop capture.
        guard let stimulus = DeviceProbe.sourceWindow else {
            completion(.failure(ScreenError.frame))
            return
        }
        #endif
        #if DEVICE_TRIALS
        DeviceProbe.mark("enumerate")
        #endif
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            #if DEVICE_TRIALS
            DeviceProbe.mark("content")
            #endif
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
                let startUs = monotonicMicros()
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                    let endUs = max(startUs, monotonicMicros())
                    completion(Result {
                        try ticket.check()
                        guard let image else { throw ScreenError.frame }
                        // SCScreenshotManager returns an acquisition interval only (no CMSampleBuffer
                        // presentation timestamp), so record update = .unknown and stamp = .none honestly.
                        return try Frozen(
                            image, size: display.size, lease: lease, configuration: config,
                            startUs: startUs, endUs: endUs, updateKind: .unknown,
                            stampKind: .none, stampUs: 0
                        )
                    })
                }
            } catch { completion(.failure(error)) }
        }
    }
}
