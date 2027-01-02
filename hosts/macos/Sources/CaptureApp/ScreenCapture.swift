import AppKit
import ScreenCaptureKit
import CoreVideo
import CoreMedia

enum ScreenError: LocalizedError {
    case display, frame, color, permission
    var errorDescription: String? {
        switch self {
        case .display: return L10n.errorDisplay
        case .frame: return L10n.errorFrame
        case .color: return L10n.errorColor
        case .permission: return L10n.errorPermission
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

    struct RegionTarget: Equatable {
        let display: Display
        let pixelRect: CGRect
        let sourceRectPoints: CGRect
        let pixelSize: PixelSize
        let appKitScreenRect: CGRect

        // Align selection pixels inward to integer display logical points so
        // SCStreamConfiguration.sourceRect captures exact 1:1 backing pixels without resampling.
        static func make(display: Display, selectionPixels: CGRect) throws -> RegionTarget {
            let sx = CGFloat(display.size.width) / display.frame.width
            let sy = CGFloat(display.size.height) / display.frame.height
            guard sx.isFinite, sy.isFinite, sx > 0, sy > 0,
                  selectionPixels.minX.isFinite, selectionPixels.maxX.isFinite,
                  selectionPixels.minY.isFinite, selectionPixels.maxY.isFinite,
                  !selectionPixels.isEmpty, selectionPixels.minX >= 0, selectionPixels.minY >= 0,
                  selectionPixels.maxX <= CGFloat(display.size.width),
                  selectionPixels.maxY <= CGFloat(display.size.height) else { throw ScreenError.display }
            let leftPt = ceil(selectionPixels.minX / sx)
            let topPt = ceil(selectionPixels.minY / sy)
            let rightPt = floor(selectionPixels.maxX / sx)
            let bottomPt = floor(selectionPixels.maxY / sy)
            let widthPt = rightPt - leftPt
            let heightPt = bottomPt - topPt
            let widthPx = Int((widthPt * sx).rounded())
            let heightPx = Int((heightPt * sy).rounded())
            guard widthPt > 0, heightPt > 0, widthPx >= 64, heightPx >= 64,
                  leftPt >= 0, topPt >= 0,
                  rightPt <= display.frame.width, bottomPt <= display.frame.height
            else { throw CaptureFailure(Int32(SP_INVALID)) }
            let sourceRect = CGRect(x: leftPt, y: topPt, width: widthPt, height: heightPt)
            let pixelRect = CGRect(
                x: (leftPt * sx).rounded(),
                y: (topPt * sy).rounded(),
                width: CGFloat(widthPx),
                height: CGFloat(heightPx)
            )
            let appKitRect = CGRect(
                x: display.frame.minX + leftPt,
                y: display.frame.maxY - bottomPt,
                width: widthPt,
                height: heightPt
            )
            return RegionTarget(
                display: display,
                pixelRect: pixelRect,
                sourceRectPoints: sourceRect,
                pixelSize: try PixelSize(widthPx, heightPx),
                appKitScreenRect: appKitRect
            )
        }
    }

    static func prepareRegionFilter(
        _ display: Display,
        excludingWindowNumbers: Set<Int>,
        ticket: Ticket,
        completion: @escaping (Result<SCContentFilter, Error>) -> Void
    ) {
        #if DEVICE_TRIALS
        guard let stimulus = DeviceProbe.sourceWindow else {
            completion(.failure(ScreenError.frame))
            return
        }
        #endif
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            completion(Result {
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
                return filter
                #else
                let excluded = (content?.windows ?? []).filter {
                    excludingWindowNumbers.contains(Int($0.windowID))
                }
                let filter = SCContentFilter(display: source, excludingWindows: excluded)
                if #available(macOS 14.2, *) { filter.includeMenuBar = false }
                return filter
                #endif
            })
        }
    }

    struct RegionSample {
        let rgba: Data
        let size: PixelSize
        let color: DisplayColor
        let assumedSRGB: Bool
    }

    // A single cropped display stream. ScreenCaptureKit owns at most three
    // surfaces. Keep only the newest complete frame between consumer requests.
    final class RegionStream: NSObject, SCStreamOutput, SCStreamDelegate {
        private let queue = DispatchQueue(label: "SightParcel.region", qos: .userInitiated)
        private let config = SCStreamConfiguration()
        private let size: PixelSize
        private let surfaces: Lease
        private var stream: SCStream?
        private var latest: CVPixelBuffer?
        private var failed = false
        private var stopped = false

        init(filter: SCContentFilter, target: RegionTarget) throws {
            size = target.pixelSize
            let depth = 3
            surfaces = try Lease(depth * (size.stride + 1024) * size.height)
            super.init()
            config.sourceRect = target.sourceRectPoints
            config.width = size.width
            config.height = size.height
            config.captureResolution = .best
            config.scalesToFit = false
            config.showsCursor = false
            config.capturesAudio = false
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = CGColorSpace.sRGB
            if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
            config.queueDepth = depth
            config.minimumFrameInterval = CMTime(value: 1, timescale: 12)
            let source = SCStream(filter: filter, configuration: config, delegate: self)
            try source.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            stream = source
            source.startCapture { [weak self] error in
                if error != nil { self?.markFailed() }
            }
        }

        private func markFailed() {
            queue.async { self.failed = true }
        }

        func stream(_ stream: SCStream, didStopWithError error: Error) { markFailed() }

        func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                    of type: SCStreamOutputType) {
            guard !stopped, type == .screen else { return }
            guard sample.isValid,
                  let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let raw = list.first?[.status] as? Int,
                  let state = SCFrameStatus(rawValue: raw) else { failed = true; return }
            switch state {
            case .idle, .started: return
            case .complete:
                guard let buffer = sample.imageBuffer else { failed = true; return }
                latest = buffer
            default: failed = true
            }
        }

        func stop() {
            queue.async {
                guard !self.stopped else { return }
                self.stopped = true
                self.latest = nil
                let current = self.stream
                self.stream = nil
                current?.stopCapture { [surfaces = self.surfaces] _ in
                    withExtendedLifetime(surfaces) {}
                }
            }
        }

        func take(_ ticket: Ticket, completion: @escaping (Result<RegionSample?, Error>) -> Void) {
            queue.async {
                completion(Result {
                    try ticket.check()
                    guard !self.stopped, !self.failed else { throw ScreenError.frame }
                    guard let buffer = self.latest else { return nil }
                    self.latest = nil
                    return try autoreleasepool { try self.convert(buffer, ticket) }
                })
            }
        }

        private func convert(_ buffer: CVPixelBuffer, _ ticket: Ticket) throws -> RegionSample {
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            guard CVPixelBufferGetWidth(buffer) == size.width, CVPixelBufferGetHeight(buffer) == size.height,
                  CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
                  stride >= size.stride, stride <= size.stride + 1024,
                  CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
            else { throw ScreenError.frame }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let bytes = CVPixelBufferGetBaseAddress(buffer),
                  let space = CVImageBufferGetColorSpace(buffer)?.takeUnretainedValue(),
                  let provider = CGDataProvider(dataInfo: nil, data: bytes, size: stride * size.height,
                                                releaseData: { _, _, _ in }),
                  let image = CGImage(width: size.width, height: size.height, bitsPerComponent: 8,
                                      bitsPerPixel: 32, bytesPerRow: stride, space: space,
                                      bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { throw ScreenError.color }
            // No borrowed buffer escapes this lock. The compact Data has its own ledger lease.
            let frame = try Frozen(image, size: size, lease: surfaces, configuration: config)
            let data = try frame.compact(CGRect(x: 0, y: 0, width: size.width, height: size.height), ticket: ticket)
            return RegionSample(rgba: data, size: size, color: frame.color, assumedSRGB: frame.assumedSRGB)
        }
    }
}

// MARK: - UX05 credible window candidates

struct WindowBoundaryDescriptor: Equatable {
    let id: Int
    let processID: Int
    let layer: Int
    let frame: CGRect
    let onScreen: Bool
}

struct WindowCandidate: Equatable {
    let id: Int
    let boundaryPixels: CGRect
}

enum WindowCandidateFilter {
    // Keep only ordinary layer-0, on-screen, reasonably sized windows whose
    // boundary is overwhelmingly contained in the selected display. The result
    // is stable (largest credible area first) and bounded. No Accessibility or
    // Input Monitoring APIs are used.
    static func credible(_ windows: [WindowBoundaryDescriptor], displayFrame: CGRect,
                         displayPixels: PixelSize, ownPID: Int,
                         excludedIDs: Set<Int> = [], includeOwnID: Int? = nil,
                         maxCount: Int = 16) -> [WindowCandidate] {
        guard displayFrame.width > 0, displayFrame.height > 0, maxCount > 0 else { return [] }
        let full = CGRect(x: 0, y: 0, width: displayPixels.width, height: displayPixels.height)
        let sx = CGFloat(displayPixels.width) / displayFrame.width
        let sy = CGFloat(displayPixels.height) / displayFrame.height
        var result: [(WindowCandidate, CGFloat)] = []
        for window in windows {
            guard window.onScreen, window.layer == 0, !excludedIDs.contains(window.id) else { continue }
            guard window.processID != ownPID || window.id == includeOwnID else { continue }
            let frame = window.frame
            guard frame.origin.x.isFinite, frame.origin.y.isFinite,
                  frame.width.isFinite, frame.height.isFinite,
                  frame.width >= 64, frame.height >= 64 else { continue }
            let windowArea = frame.width * frame.height
            let clipped = frame.intersection(displayFrame)
            guard !clipped.isNull, !clipped.isEmpty else { continue }
            let clippedArea = clipped.width * clipped.height
            guard clippedArea >= windowArea * 0.9 else { continue }
            guard clipped.width >= 64, clipped.height >= 64 else { continue }
            let x = ((clipped.minX - displayFrame.minX) * sx).rounded()
            let y = ((displayFrame.maxY - clipped.maxY) * sy).rounded()
            let w = max(1, (clipped.width * sx).rounded())
            let h = max(1, (clipped.height * sy).rounded())
            var pixels = CGRect(x: x, y: y, width: w, height: h).intersection(full)
            guard !pixels.isNull, pixels.width >= 64, pixels.height >= 64 else { continue }
            pixels = CGRect(x: pixels.minX.rounded(), y: pixels.minY.rounded(),
                            width: pixels.width.rounded(), height: pixels.height.rounded())
            guard pixels.minX >= 0, pixels.minY >= 0, pixels.maxX <= full.maxX, pixels.maxY <= full.maxY else { continue }
            result.append((WindowCandidate(id: window.id, boundaryPixels: pixels), pixels.width * pixels.height))
        }
        result.sort { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.id < rhs.0.id
        }
        return Array(result.prefix(maxCount).map(\.0))
    }
}

extension ScreenCapture {
    static func credibleWindowCandidates(for display: Display, excludingWindowIDs: Set<Int> = [],
                                         maxCount: Int = 16,
                                         completion: @escaping ([WindowCandidate]) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            let windows: [WindowBoundaryDescriptor] = (content?.windows ?? []).map { w in
                WindowBoundaryDescriptor(id: Int(w.windowID), processID: Int(w.owningApplication?.processID ?? 0),
                                         layer: w.windowLayer, frame: w.frame, onScreen: w.isOnScreen)
            }
            #if DEVICE_TRIALS
            let includeOwn = DeviceProbe.sourceWindow.map { Int($0) }
            #else
            let includeOwn: Int? = nil
            #endif
            let found = WindowCandidateFilter.credible(
                windows, displayFrame: display.frame, displayPixels: display.size,
                ownPID: Int(getpid()), excludedIDs: excludingWindowIDs,
                includeOwnID: includeOwn, maxCount: maxCount)
            DispatchQueue.main.async { completion(found) }
        }
    }
}
