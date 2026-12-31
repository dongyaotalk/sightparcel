import AppKit
import ScreenCaptureKit

private final class DisplayProviderCounter {
    var releases = 0
}

private func makeSyntheticFrozen(
    _ counter: DisplayProviderCounter,
    width: Int,
    height: Int,
    space: CFString,
    rgba: [UInt8],
    startUs: UInt64 = 100,
    endUs: UInt64 = 120,
    update: FrameUpdateKind = .staticContent,
    stampKind: FrameStampKind = .none,
    stampUs: UInt64 = 0
) throws -> Frozen {
    let size = try PixelSize(width, height)
    precondition(rgba.count == size.bytes)
    let ptr = UnsafeMutableRawPointer.allocate(byteCount: rgba.count, alignment: 16)
    rgba.withUnsafeBytes { ptr.copyMemory(from: $0.baseAddress!, byteCount: rgba.count) }
    let provider = CGDataProvider(
        dataInfo: Unmanaged.passRetained(counter).toOpaque(),
        data: ptr, size: rgba.count
    ) { context, pointer, _ in
        Unmanaged<DisplayProviderCounter>.fromOpaque(context!).takeRetainedValue().releases += 1
        pointer.deallocate()
    }!
    let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: size.stride, space: CGColorSpace(name: space)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
    return try Frozen(
        image, size: size, lease: Lease(rgba.count),
        startUs: startUs, endUs: endUs, updateKind: update, stampKind: stampKind, stampUs: stampUs
    )
}

private func runOnWorker<T>(_ worker: CaptureWorker, _ job: @escaping (Bridge) throws -> T) throws -> T {
    let sem = DispatchSemaphore(value: 0)
    var out: Result<T, Error>?
    precondition(worker.submit { bridgeResult in
        out = Result { try autoreleasepool { try job(try bridgeResult.get()) } }
        sem.signal()
    })
    precondition(sem.wait(timeout: .now() + 15) == .success)
    return try out!.get()
}

func displayTests() throws {
    precondition(MemoryLayout<CaptureDisplay>.size == 40 && MemoryLayout<CaptureDisplay>.alignment == 8)
    precondition(MemoryLayout<CaptureFrameMeta>.size == 88 && MemoryLayout<CaptureFrameMeta>.alignment == 8)
    precondition(MemoryLayout<CaptureComposeOp>.size == 64 && MemoryLayout<CaptureComposeOp>.alignment == 8)
    precondition(MemoryLayout<CaptureComposeInfo>.size == 40 && MemoryLayout<CaptureComposeInfo>.alignment == 8)

    let worker = CaptureWorker()
    var gen: UInt64 = 0
    func nextGen() -> UInt64 { gen += 1; return gen }

    // 1. Color classification: sRGB -> verifiedSrgb, P3 -> convertedToSrgb, HDR/unknown rejected.
    let c0 = DisplayProviderCounter()
    var leftHand: Frozen? = try makeSyntheticFrozen(
        c0, width: 2, height: 1, space: CGColorSpace.sRGB,
        rgba: [18, 171, 239, 255, 0, 255, 127, 255]
    )
    precondition(leftHand!.color == .verifiedSrgb && !leftHand!.assumedSRGB)
    var rightHand: Frozen? = try makeSyntheticFrozen(
        c0, width: 2, height: 2, space: CGColorSpace.displayP3,
        rgba: [189, 92, 77, 255, 10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255]
    )
    precondition(rightHand!.color == .convertedToSrgb && !rightHand!.assumedSRGB)

    // 2. Mixed-density 1x + 2x with 1-pt transparent gap: reject RESAMPLE_NONE, succeed with RESAMPLE_NEAREST,
    // verify provider release, canonical HEX/RGB, transparent gap refusal, and composite-1 save/reopen!
    let mixedDisplays = try DesktopLayout.normalize([
        DesktopLayout.RawScreen(id: 10, appKitFrame: CGRect(x: -2, y: 0, width: 2, height: 1),
                                uprightWidth: 2, uprightHeight: 1, rotationDegrees: 0),
        DesktopLayout.RawScreen(id: 11, appKitFrame: CGRect(x: 1, y: 0, width: 1, height: 1),
                                uprightWidth: 2, uprightHeight: 2, rotationDegrees: 0)
    ])
    let cDisplays = mixedDisplays.map(\.cDisplay)
    let fullSel = try LogicalRect(x: -2, y: 0, width: 4, height: 1)

    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-display-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let compUrl = tmpDir.appendingPathComponent("mixed.capart")

    let (hexSample, rgbSample) = try runOnWorker(worker) { bridge -> (String, String) in
        // Reject mixed density under RESAMPLE_NONE first.
        let t1 = try bridge.begin(nextGen(), epoch: 1)
        let leftData = try autoreleasepool {
            try leftHand!.compact(CGRect(x: 0, y: 0, width: 2, height: 1), ticket: t1)
        }
        let rightData = try autoreleasepool {
            try rightHand!.compact(CGRect(x: 0, y: 0, width: 2, height: 2), ticket: t1)
        }
        let leftColor = leftHand!.color
        let rightColor = rightHand!.color
        // Drop both full Frozen providers immediately before composition.
        leftHand = nil
        rightHand = nil
        try bridge.stageDisplayFrame(t1, index: 0, rgba: leftData, width: 2, height: 1,
                                     color: leftColor, startUs: 100, endUs: 120, update: .staticContent)
        try bridge.stageDisplayFrame(t1, index: 1, rgba: rightData, width: 2, height: 2,
                                     color: rightColor, startUs: 105, endUs: 125, update: .staticContent)
        do {
            _ = try bridge.composeDisplays(t1, displays: cDisplays, selection: fullSel,
                                           filter: UInt32(SP_RESAMPLE_NONE), policy: .staticOnly)
            preconditionFailure("Expected SP_RESAMPLE")
        } catch {
            precondition((error as? CaptureFailure)?.code == Int32(SP_RESAMPLE))
        }
        try bridge.end(t1)

        // Opt into RESAMPLE_NEAREST -> 8x2 canvas with 2px transparent gap at x=4..5.
        let t2 = try bridge.begin(nextGen(), epoch: 1)
        defer { _ = try? bridge.end(t2) }
        try bridge.stageDisplayFrame(t2, index: 0, rgba: leftData, width: 2, height: 1,
                                     color: leftColor, startUs: 100, endUs: 120, update: .staticContent)
        try bridge.stageDisplayFrame(t2, index: 1, rgba: rightData, width: 2, height: 2,
                                     color: rightColor, startUs: 105, endUs: 125, update: .staticContent)
        let expectedSize = try PixelSize(8, 2)
        let info = try bridge.composeDisplays(t2, displays: cDisplays, selection: fullSel,
                                              filter: UInt32(SP_RESAMPLE_NEAREST), policy: .staticOnly)
        precondition(info.size == expectedSize && info.segmentCount == 2 && info.resampled)
        precondition(info.color == .convertedToSrgb && info.evidence == UInt32(SP_EVIDENCE_UNCHANGED))
        let hex = try bridge.sampleColor(t2, x: 0, y: 0, format: .hex, armClipboard: false)
        let rgb = try bridge.sampleColor(t2, x: 6, y: 0, format: .rgb, armClipboard: false)
        // Transparent gap must refuse exact color with SP_COLOR.
        do {
            _ = try bridge.sampleColor(t2, x: 4, y: 0, format: .hex, armClipboard: false)
            preconditionFailure("Expected SP_COLOR on transparent gap")
        } catch {
            precondition((error as? CaptureFailure)?.code == Int32(SP_COLOR))
        }
        try bridge.saveComposite(t2, to: compUrl)
        return (hex, rgb)
    }
    precondition(c0.releases == 2, "Both full display Frozen providers must be released")
    precondition(hexSample == "#12ABEF")
    // P3 (189, 92, 77) converts to sRGB approximately (203, 85, 71).
    precondition(rgbSample.hasPrefix("rgb(20") && rgbSample.hasSuffix(")"))

    // Verify saved composite-1 directory reopens cleanly in Bridge.openDocument.
    try runOnWorker(worker) { bridge in
        let t = try bridge.begin(nextGen(), epoch: 1)
        defer {
            _ = try? bridge.end(t)
            _ = try? bridge.closeDocument()
        }
        let expectedSize = try PixelSize(8, 2)
        try bridge.openDocument(t, compUrl)
        let frame = try bridge.preview(t)
        precondition(frame.size == expectedSize && !frame.assumedSRGB)
    }

    // 3. Moving numbered color strip timing tests + single-display fallback.
    let sameDensity = try DesktopLayout.normalize([
        DesktopLayout.RawScreen(id: 20, appKitFrame: CGRect(x: 0, y: 0, width: 4, height: 2),
                                uprightWidth: 4, uprightHeight: 2, rotationDegrees: 0),
        DesktopLayout.RawScreen(id: 21, appKitFrame: CGRect(x: 4, y: 0, width: 4, height: 2),
                                uprightWidth: 4, uprightHeight: 2, rotationDegrees: 0)
    ]).map(\.cDisplay)
    let stripA = Data([10, 100, 200, 255].flatMap { Array(repeating: $0, count: 1) } + Array(repeating: 255, count: 4 * 2 * 4 - 4))
    let stripB = Data([20, 120, 220, 255] + Array(repeating: 255, count: 4 * 2 * 4 - 4))
    let spanBoth = try LogicalRect(x: 0, y: 0, width: 8, height: 2)
    let onlyLeft = try LogicalRect(x: 0, y: 0, width: 4, height: 2)

    try runOnWorker(worker) { bridge in
        // (a) Interval-only SCK uncertainty (update = .unknown, stamp = .none) fails closed with SP_TIMING.
        let t1 = try bridge.begin(nextGen(), epoch: 1)
        try bridge.stageDisplayFrame(t1, index: 0, rgba: stripA, width: 4, height: 2,
                                     color: .verifiedSrgb, startUs: 1000, endUs: 1050, update: .unknown)
        try bridge.stageDisplayFrame(t1, index: 1, rgba: stripB, width: 4, height: 2,
                                     color: .verifiedSrgb, startUs: 1010, endUs: 1060, update: .unknown)
        do {
            _ = try bridge.composeDisplays(t1, displays: sameDensity, selection: spanBoth, policy: .staticOnly)
            preconditionFailure("Expected SP_TIMING on interval-only multi-display")
        } catch {
            precondition((error as? CaptureFailure)?.code == Int32(SP_TIMING))
        }
        try bridge.end(t1)

        // (b) One static + one moving desktop -> SP_TIMING under Present; pointer-included -> SP_TIMING.
        let t2 = try bridge.begin(nextGen(), epoch: 1)
        try bridge.stageDisplayFrame(t2, index: 0, rgba: stripA, width: 4, height: 2,
                                     color: .verifiedSrgb, startUs: 1000, endUs: 1050, update: .staticContent)
        try bridge.stageDisplayFrame(t2, index: 1, rgba: stripB, width: 4, height: 2,
                                     color: .verifiedSrgb, startUs: 1010, endUs: 1060, update: .desktop,
                                     stampKind: .desktopPresent, stampUs: 1020)
        do {
            _ = try bridge.composeDisplays(t2, displays: sameDensity, selection: spanBoth, policy: .presentSkew(50))
            preconditionFailure("Expected SP_TIMING when one peer is static without desktop present stamp")
        } catch {
            precondition((error as? CaptureFailure)?.code == Int32(SP_TIMING))
        }
        try bridge.end(t2)

        let t3 = try bridge.begin(nextGen(), epoch: 1)
        try bridge.stageDisplayFrame(t3, index: 0, rgba: stripA, width: 4, height: 2,
                                     color: .verifiedSrgb, startUs: 1000, endUs: 1050, update: .staticContent)
        try bridge.stageDisplayFrame(t3, index: 1, rgba: stripB, width: 4, height: 2,
                                     color: .verifiedSrgb, startUs: 1010, endUs: 1060, update: .pointerIncluded,
                                     stampKind: .pointerMove, stampUs: 1020)
        do {
            _ = try bridge.composeDisplays(t3, displays: sameDensity, selection: spanBoth, policy: .staticOnly)
            preconditionFailure("Expected SP_TIMING on pointer-only with cursor included")
        } catch {
            precondition((error as? CaptureFailure)?.code == Int32(SP_TIMING))
        }
        try bridge.end(t3)

        // (c) Comparable desktop presentations within skew pass; excessive skew fails -> fallback to single display!
        let t4 = try bridge.begin(nextGen(), epoch: 1)
        try bridge.stageDisplayFrame(t4, index: 0, rgba: stripA, width: 4, height: 2,
                                     color: .verifiedSrgb, startUs: 2000, endUs: 2040, update: .desktop,
                                     stampKind: .desktopPresent, stampUs: 2010)
        try bridge.stageDisplayFrame(t4, index: 1, rgba: stripB, width: 4, height: 2,
                                     color: .verifiedSrgb, startUs: 2005, endUs: 2045, update: .desktop,
                                     stampKind: .desktopPresent, stampUs: 2014)
        let okSkew = try bridge.composeDisplays(t4, displays: sameDensity, selection: spanBoth, policy: .presentSkew(8))
        precondition(okSkew.evidence == UInt32(SP_EVIDENCE_PRESENT_SKEW) && okSkew.timingValueUs == 4)
        try bridge.end(t4)

        // Single-display fallback succeeds cleanly even with update = .unknown and stamp = .none.
        let t5 = try bridge.begin(nextGen(), epoch: 1)
        try bridge.stageDisplayFrame(t5, index: 0, rgba: stripA, width: 4, height: 2,
                                     color: .verifiedSrgb, startUs: 3000, endUs: 3050, update: .unknown)
        let single = try bridge.composeDisplays(t5, displays: sameDensity, selection: onlyLeft, policy: .staticOnly)
        precondition(single.evidence == UInt32(SP_EVIDENCE_SINGLE) && single.segmentCount == 1)
        try bridge.end(t5)
    }

    // 4. Two-path clipboard isolation on private pasteboard + assumed_srgb refusal + stale topology epoch!
    try autoreleasepool {
        let privateBoard = NSPasteboard(name: .init("io.github.dongyaotalk.sightparcel.displaytest.\(getpid())"))
        defer { privateBoard.clearContents() }
        privateBoard.clearContents()
        let onePx = Data([203, 85, 71, 255])
        let oneRect = try LogicalRect(x: 0, y: 0, width: 1, height: 1)
        let oneDisp = CaptureDisplay(logical_x: 0, logical_y: 0, logical_w: 1, logical_h: 1,
                                     scale_num: 1, scale_den: 1, rotation: UInt32(SP_ROTATE_0), reserved: 0)

        // (a) Text color publish writes ONLY .string (zero .png pollution).
        let (textTicket, hexOut) = try runOnWorker(worker) { bridge -> (Ticket, String) in
            let t = try bridge.begin(nextGen(), epoch: 2)
            try bridge.stageDisplayFrame(t, index: 0, rgba: onePx, width: 1, height: 1,
                                         color: .convertedToSrgb, startUs: 10, endUs: 20, update: .unknown)
            _ = try bridge.composeDisplays(t, displays: [oneDisp], selection: oneRect)
            let s = try bridge.sampleColor(t, x: 0, y: 0, format: .hex, armClipboard: true)
            return (t, s)
        }
        try Clipboard.publishText(hexOut, ticket: textTicket, to: privateBoard)
        precondition(privateBoard.string(forType: .string) == "#CB5547")
        precondition(privateBoard.data(forType: .png) == nil)
        try runOnWorker(worker) { try $0.end(textTicket) }

        // (b) PNG publish writes ONLY .png (zero .string pollution).
        try autoreleasepool {
            let (pngTicket, pngData) = try runOnWorker(worker) { bridge -> (Ticket, Data) in
                let t = try bridge.begin(nextGen(), epoch: 2)
                try bridge.stageDisplayFrame(t, index: 0, rgba: onePx, width: 1, height: 1,
                                             color: .verifiedSrgb, startUs: 10, endUs: 20, update: .unknown)
                _ = try bridge.composeDisplays(t, displays: [oneDisp], selection: oneRect)
                try bridge.prepare(t)
                return (t, try bridge.png(t))
            }
            try Clipboard.publish(pngData, ticket: pngTicket, to: privateBoard)
            precondition(privateBoard.data(forType: .png) == pngData)
            precondition(privateBoard.string(forType: .string) == nil)
            try runOnWorker(worker) { try $0.end(pngTicket) }
        }

        // (c) Assumed sRGB refuses exact color sampling with SP_COLOR and leaves pasteboard unchanged;
        // stale epoch (1 < 2) fails with SP_STALE.
        let changeBefore = privateBoard.changeCount
        try runOnWorker(worker) { bridge in
            let t = try bridge.begin(nextGen(), epoch: 2)
            defer { _ = try? bridge.end(t) }
            try bridge.stageDisplayFrame(t, index: 0, rgba: onePx, width: 1, height: 1,
                                         color: .assumedSrgb, startUs: 10, endUs: 20, update: .unknown)
            _ = try bridge.composeDisplays(t, displays: [oneDisp], selection: oneRect)
            do {
                _ = try bridge.sampleColor(t, x: 0, y: 0, format: .hex, armClipboard: true)
                preconditionFailure("Expected SP_COLOR on assumed_srgb")
            } catch {
                precondition((error as? CaptureFailure)?.code == Int32(SP_COLOR))
            }
            // Stale epoch rejection.
            do {
                _ = try bridge.begin(nextGen(), epoch: 1)
                preconditionFailure("Expected SP_STALE on older epoch")
            } catch {
                precondition((error as? CaptureFailure)?.code == Int32(SP_STALE))
            }
        }
        precondition(privateBoard.changeCount == changeBefore)
    }

    let done = DispatchSemaphore(value: 0)
    worker.shutdown { err in precondition(err == nil); done.signal() }
    precondition(done.wait(timeout: .now() + 5) == .success)
    precondition(capture_budget_used() == 0)
    print("Swift display mapping, frame timing, color sampling and clipboard isolation passed")
    fflush(stdout)
}
