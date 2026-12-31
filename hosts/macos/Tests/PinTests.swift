import AppKit

private final class ProviderCounter {
    var releases = 0
}

private func waitMain(timeout: TimeInterval = 20, until done: () -> Bool) {
    let limit = Date(timeIntervalSinceNow: timeout)
    while !done() {
        if Date() >= limit { preconditionFailure("Timed out waiting for pin worker callback") }
        autoreleasepool {
            _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
        }
    }
    autoreleasepool {
        _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
    }
}

private func make4kFixture(_ counter: ProviderCounter, seed: UInt8) throws -> Frozen {
    let size = try PixelSize(3840, 2160)
    let rowBytes = size.stride + 64
    let byteCount = rowBytes * size.height
    let ptr = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
    memset(ptr, Int32(seed), byteCount)
    // Stamp top-left 256x256 with opaque sRGB values so each tile is distinct.
    let bytes = ptr.assumingMemoryBound(to: UInt8.self)
    for y in 0..<256 {
        let row = y * rowBytes
        for x in 0..<256 {
            let p = row + x * 4
            bytes[p] = seed
            bytes[p + 1] = UInt8(x & 255)
            bytes[p + 2] = UInt8(y & 255)
            bytes[p + 3] = 255
        }
    }
    let provider = CGDataProvider(
        dataInfo: Unmanaged.passRetained(counter).toOpaque(),
        data: ptr, size: byteCount
    ) { context, pointer, _ in
        Unmanaged<ProviderCounter>.fromOpaque(context!).takeRetainedValue().releases += 1
        pointer.deallocate()
    }!
    let image = CGImage(
        width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: rowBytes, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    return try Frozen(image, size: size, lease: Lease(byteCount))
}

private func vmSample() -> (UInt64, UInt64) {
    var info = task_vm_info_data_t()
    let words = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.stride
    var count = mach_msg_type_number_t(words)
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: words) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    precondition(status == KERN_SUCCESS)
    return (info.resident_size, info.phys_footprint)
}

// Hold reservations, not hundreds of MiB of physical test memory.
// A 512-square RGBA source occupies exactly one MiB.
private func pinPressureTests(_ bridge: Bridge) throws {
    let mib = 1024 * 1024
    func remaining(_ free: Int) throws -> Lease {
        try Lease(384 * mib - Int(capture_budget_used()) - free)
    }
    func expectLimit(_ work: () throws -> Void) throws {
        do {
            try work()
            preconditionFailure("Expected a display budget rejection")
        } catch let failure as CaptureFailure {
            precondition(failure.code == Int32(SP_LIMIT))
        }
    }
    let raw = Data(repeating: 255, count: mib)
    let first = try bridge.begin(1, epoch: 0)
    try bridge.ingest(first, rgba: raw, width: 512, height: 512)
    try bridge.startEditing(first, assumed: false)
    let frame = try bridge.preview(first)
    try bridge.end(first)

    // Enough for preview verification and the committed source, but not
    // for the redundant display copy previously allocated after commit.
    let second = try bridge.begin(2, epoch: 0)
    let (pin, image) = try withExtendedLifetime(remaining(2 * mib + 8192)) {
        try bridge.pinReviewed(second, frame: frame, replaceId: 0, originX: 0, originY: 0)
    }
    precondition(image.pixels == raw)
    try bridge.end(second)
    let original = try bridge.pinCounts()
    precondition(original == PinCounts(pins: 1, sources: 1, pinnedBytes: UInt64(mib)))

    let third = try bridge.begin(3, epoch: 0)
    try withExtendedLifetime(remaining(mib)) {
        try expectLimit {
            _ = try bridge.pinReviewed(third, frame: frame, replaceId: pin.pinId, originX: 0, originY: 0)
        }
    }
    try bridge.end(third)
    let unchanged = try bridge.pinInfo(pin.pinId)
    precondition(unchanged == pin)
    try bridge.closeDocument()

    // Simulate another native lease arriving after selection ingestion.
    let fourth = try bridge.begin(4, epoch: 0)
    try bridge.ingest(fourth, rgba: raw, width: 512, height: 512)
    try withExtendedLifetime(remaining(8192)) {
        let fresh = try bridge.pinFromIngest(fourth, originX: 0, originY: 0, assumed: false)
        try expectLimit { _ = try bridge.imageForNewPin(fresh) }
        let counts = try bridge.pinCounts()
        precondition(counts == original)
    }
    try bridge.end(fourth)
    let recovered = try bridge.pinImage(pin)
    precondition(recovered.pixels == raw)
    try bridge.closePin(pin.pinId)
}

func pinTests() throws {
    precondition(MemoryLayout<CapturePinInfo>.size == 88 && MemoryLayout<CapturePinInfo>.alignment == 8)
    precondition(MemoryLayout<CapturePinInfo>.offset(of: \.origin_x) == 24)
    precondition(MemoryLayout<CapturePinInfo>.offset(of: \.width) == 56)
    precondition(MemoryLayout<CapturePinInfo>.offset(of: \.zoom_bp) == 72)
    precondition(MemoryLayout<CapturePinViewOp>.size == 48 && MemoryLayout<CapturePinViewOp>.alignment == 8)
    precondition(MemoryLayout<CapturePinViewOp>.offset(of: \.pin_id) == 40)

    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)

    let worker = CaptureWorker()
    var pressure: Result<Void, Error>?
    worker.enqueue({ try pinPressureTests($0) }) { pressure = $0 }
    waitMain { pressure != nil }
    try pressure!.get()
    precondition(capture_budget_used() == 0)
    print("Swift editor pin under pressure, failed replacement and new-pin rollback passed")
    var generation: UInt64 = 4
    var lastError: Error?
    let manager = PinManager(
        worker: worker,
        nextTicket: { generation += 1; return (generation, 0) },
        onStatus: { _ in },
        onError: { lastError = $0 },
        onReedit: { _, _ in },
        onCountChanged: {})

    func syncPin(width: Int, height: Int, rgba: Data, origin: CGPoint = CGPoint(x: 40, y: 40)) -> Result<PinSnapshot, Error> {
        generation += 1
        let gen = generation
        var ticketResult: Result<Ticket, Error>?
        worker.enqueue({ bridge -> Ticket in
            let t = try bridge.begin(gen, epoch: 0)
            do {
                try bridge.ingest(t, rgba: rgba, width: width, height: height)
                return t
            } catch {
                _ = try? bridge.end(t)
                throw error
            }
        }) { ticketResult = $0 }
        waitMain { ticketResult != nil }
        let token: Ticket
        switch ticketResult! {
        case .success(let t): token = t
        case .failure(let e): return .failure(e)
        }
        var pinResult: Result<PinSnapshot, Error>?
        manager.createFromIngest(token, screenOrigin: origin, backingScale: 2, assumed: false) {
            pinResult = $0
        }
        waitMain { pinResult != nil }
        return pinResult!
    }

    // 1. 12 independent 4K providers -> 256x256 compact pins; verify all 12 full 4K frames released while pins stay open.
    let counter = ProviderCounter()
    let tileBytes = 256 * 256 * 4
    var openIds = [UInt64]()
    for i in 0..<12 {
        try autoreleasepool {
            generation += 1
            let gen = generation
            var compactResult: Result<Ticket, Error>?
            worker.enqueue({ bridge -> Ticket in
                let t = try bridge.begin(gen, epoch: 0)
                do {
                    let compact: Data = try autoreleasepool {
                        let full = try make4kFixture(counter, seed: UInt8(i + 1))
                        return try full.compact(CGRect(x: 0, y: 0, width: 256, height: 256), ticket: t)
                    }
                    try bridge.ingest(t, rgba: compact, width: 256, height: 256)
                    return t
                } catch {
                    _ = try? bridge.end(t)
                    throw error
                }
            }) { compactResult = $0 }
            waitMain { compactResult != nil }
            let token = try compactResult!.get()
            var res: Result<PinSnapshot, Error>?
            manager.createFromIngest(token, screenOrigin: CGPoint(x: 20 + i * 12, y: 60),
                                     backingScale: 2, assumed: false) { res = $0 }
            waitMain { res != nil }
            let snap = try res!.get()
            openIds.append(snap.pinId)
        }
    }

    precondition(counter.releases == 12, "All 12 full 4K providers must be released while pins stay open")
    precondition(manager.openCount == 12)
    // Verify legitimate floating window level & Spaces flags on real NSPanel.
    for id in openIds {
        let p = manager.panel(id)!
        precondition(p.level == .floating)
        precondition(p.collectionBehavior.contains(.canJoinAllSpaces))
        precondition(p.collectionBehavior.contains(.fullScreenAuxiliary))
    }
    // 12 Rust compact sources (3 MiB) + 12 Swift SharedPinImage leases (3 MiB) = 6 MiB, not 380+ MiB.
    precondition(capture_budget_used() == UInt64(12 * tileBytes * 2))

    // 13th pin rejected with SP_LIMIT without evicting any of the 12 open pins.
    let tile13 = Data(repeating: 255, count: tileBytes)
    if case .failure(let err) = syncPin(width: 256, height: 256, rgba: tile13) {
        precondition((err as? CaptureFailure)?.code == Int32(SP_LIMIT))
    } else {
        preconditionFailure("Expected 13th pin to fail with SP_LIMIT")
    }
    precondition(manager.openCount == 12)

    // Hiding all 12 panels releases native SharedPinImage leases while Rust retains canonical sources (3 MiB).
    var batchDone = false
    manager.hideAll { batchDone = true }
    waitMain { batchDone }
    precondition(manager.hiddenCount == 12)
    precondition(capture_budget_used() == UInt64(12 * tileBytes))

    batchDone = false
    manager.showAll { batchDone = true }
    waitMain { batchDone }
    precondition(manager.hiddenCount == 0)
    precondition(capture_budget_used() == UInt64(12 * tileBytes * 2))

    // Close one pin and duplicate another -> sibling shares exact SharedPinImage & Rust PinSource (zero extra bytes).
    var closeDone = false
    manager.closePin(openIds.removeLast()) { _ in closeDone = true }
    waitMain { closeDone }
    var dupResult: Result<PinSnapshot, Error>?
    manager.duplicatePin(openIds[0]) { dupResult = $0 }
    waitMain { dupResult != nil }
    let dupSnap = try dupResult!.get()
    precondition(dupSnap.sourceId == manager.panel(openIds[0])!.snapshot.sourceId)
    precondition(manager.panel(dupSnap.pinId)!.sharedImage === manager.panel(openIds[0])!.sharedImage)
    precondition(capture_budget_used() == UInt64(11 * tileBytes * 2))

    // Close all 12 pins before 6x4K pressure test.
    var cleared = false
    manager.closeAll { _ in cleared = true }
    waitMain { cleared }
    precondition(capture_budget_used() == 0)
    print("Swift 12x4K provider release, 12-pin cap, hide lease release and shared view passed")
    fflush(stdout)

    // 2. 6 independent 4K pins -> 192 MiB Rust sub-budget + 192 MiB Swift SharedPinImage inside 384 MiB global budget.
    let one4k = 3840 * 2160 * 4
    var raw4k = Data(count: one4k)
    var fourKIds = [UInt64]()
    for i in 0..<6 {
        raw4k[0] = UInt8(i + 1)
        let snap = try syncPin(width: 3840, height: 2160, rgba: raw4k).get()
        fourKIds.append(snap.pinId)
    }
    precondition(manager.openCount == 6)
    precondition(capture_budget_used() == UInt64(6 * one4k * 2))

    // 7th independent 4K pin rejected (192 MiB sub-budget / 384 MiB global budget), keeping all 6 open.
    raw4k[0] = 7
    if case .failure(let err) = syncPin(width: 3840, height: 2160, rgba: raw4k) {
        precondition((err as? CaptureFailure)?.code == Int32(SP_LIMIT))
    } else {
        preconditionFailure("Expected 7th 4K pin to fail with SP_LIMIT")
    }
    precondition(manager.openCount == 6)

    // With all 6 4K panels visible (379.69 MiB / 384 MiB total due to native CGDataProvider buffers),
    // a new full-4K frame lease hits the 384 MiB global limit honestly without dropping existing pins.
    do {
        _ = try Lease(one4k)
        preconditionFailure("Expected global 384 MiB limit while 6 visible 4K panels hold native buffers")
    } catch {
        precondition((error as? CaptureFailure)?.code == Int32(SP_LIMIT))
    }

    // Hiding 2 visible 4K panels drops 63.28 MiB of native display leases -> a fresh 4K capture lease now fits!
    var hid2 = 0
    for id in fourKIds.prefix(2) {
        manager.applyView(id, command: Int(SP_PIN_VISIBLE), u0: 0) { _ in hid2 += 1 }
    }
    waitMain { hid2 == 2 }
    do {
        let freshCapture = try Lease(one4k)
        withExtendedLifetime(freshCapture) {}
    }

    // Closing one 4K pin frees a 192 MiB sub-budget slot -> pinning a new 4K selection recovers and succeeds!
    var closedOne = false
    manager.closePin(fourKIds.removeFirst()) { _ in closedOne = true }
    waitMain { closedOne }
    let recovered = try syncPin(width: 3840, height: 2160, rgba: raw4k).get()
    precondition(manager.openCount == 6 && recovered.size.width == 3840 && recovered.size.height == 2160)

    cleared = false
    manager.closeAll { _ in cleared = true }
    waitMain { cleared }
    raw4k = Data()
    precondition(capture_budget_used() == 0)
    print("Swift 6x4K dual-budget saturation, capture headroom and close recovery passed")
    fflush(stdout)

    // 3. Explicit private-pasteboard clipboard pin + zoomed PNG export preserves original pixels + 100-cycle loop.
    let privateBoard = NSPasteboard(name: .init("io.github.dongyaotalk.sightparcel.pintest.\(getpid())"))
    privateBoard.clearContents()
    let samplePixels = Data((0..<(32 * 24)).flatMap { i in [UInt8(i & 255), 110, 210, 255] })
    let baseSnap = try syncPin(width: 32, height: 24, rgba: samplePixels).get()
    // Zoom to 200% and lower opacity, then export PNG to temp file -> must stay 32x24 unscaled!
    var zoomed = false
    manager.applyView(baseSnap.pinId, command: Int(SP_PIN_SET_ZOOM), u0: 20_000) { _ in zoomed = true }
    waitMain { zoomed }
    var opacified = false
    manager.applyView(baseSnap.pinId, command: Int(SP_PIN_OPACITY), u0: 160) { _ in opacified = true }
    waitMain { opacified }
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-pintest-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let pngUrl = tmpDir.appendingPathComponent("zoomed-pin.png")
    var saved = false
    manager.savePinPng(baseSnap.pinId, to: pngUrl) { res in
        _ = try! res.get()
        saved = true
    }
    waitMain { saved }
    let pngBytes = try Data(contentsOf: pngUrl)
    precondition(privateBoard.setData(pngBytes, forType: .png))
    if let screen = NSScreen.main ?? NSScreen.screens.first {
        var clipResult: Result<PinSnapshot, Error>?
        manager.pinFromClipboard(on: screen, board: privateBoard) { clipResult = $0 }
        waitMain { clipResult != nil }
        let clipSnap = try clipResult!.get()
        precondition(clipSnap.size.width == 32 && clipSnap.size.height == 24)
        precondition(manager.panel(clipSnap.pinId)!.sharedImage!.pixels == samplePixels)
    }
    cleared = false
    manager.closeAll { _ in cleared = true }
    waitMain { cleared }

    let (rss0, fp0) = vmSample()
    for cycle in 1...100 {
        try autoreleasepool {
            let s = try syncPin(width: 64, height: 48, rgba: Data(repeating: UInt8(cycle & 255), count: 64 * 48 * 4)).get()
            var stepDone = false
            manager.applyView(s.pinId, command: Int(SP_PIN_STEP_ZOOM), i0: 2) { _ in stepDone = true }
            waitMain { stepDone }
            stepDone = false
            manager.applyView(s.pinId, command: Int(SP_PIN_OPACITY), u0: 192) { _ in stepDone = true }
            waitMain { stepDone }
            stepDone = false
            manager.closePin(s.pinId) { _ in stepDone = true }
            waitMain { stepDone }
        }
    }
    let (rss100, fp100) = vmSample()
    precondition(capture_budget_used() == 0)
    print("Swift 100-cycle pin open/zoom/opacity/close passed rss0=\(rss0) fp0=\(fp0) rss100=\(rss100) fp100=\(fp100)")
    fflush(stdout)

    _ = lastError
    manager.detachAllUI()
    var drained = false
    worker.shutdown { err in
        precondition(err == nil)
        drained = true
    }
    waitMain { drained }
    precondition(capture_budget_used() == 0)
}
