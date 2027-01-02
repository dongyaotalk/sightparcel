import AppKit
import ImageIO
import UniformTypeIdentifiers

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


private func ux05MakePNG(width: Int, height: Int, seed: UInt8) -> Data {
    var rgba = Data(count: width * height * 4)
    rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                raw[i] = UInt8((x + Int(seed)) & 255)
                raw[i + 1] = UInt8((y + Int(seed) * 3) & 255)
                raw[i + 2] = UInt8((Int(seed) & 0x7f) + 32)
                raw[i + 3] = 255
            }
        }
    }
    let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                        provider: CGDataProvider(data: rgba as CFData)!, decode: nil,
                        shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    precondition(CGImageDestinationFinalize(dest))
    return out as Data
}

private func ux05PinTests(worker: CaptureWorker,
                          nextTicket: @escaping () -> (UInt64, UInt64)?) throws {
    _ = NSApplication.shared
    guard let screen = NSScreen.main ?? NSScreen.screens.first else { preconditionFailure("screen required") }
    var errors: [Error] = []
    var statuses: [String] = []
    var reeditCalls: [(UInt64, Bool)] = []
    var historyNotifications = 0
    let manager = PinManager(
        worker: worker,
        nextTicket: nextTicket,
        onStatus: { statuses.append($0) },
        onError: { errors.append($0) },
        onReedit: { reeditCalls.append(($0, $1)) },
        onCountChanged: {})
    manager.onHistoryChanged = { historyNotifications += 1 }
    defer { manager.detachAllUI() }

    let board = NSPasteboard(name: NSPasteboard.Name("io.github.dongyaotalk.sightparcel.ux05.\(UUID().uuidString)"))
    board.clearContents()
    precondition(manager.openCount == 0 && manager.historyCount == 0 && capture_budget_used() == 0)

    func pinFromBoard() -> Result<PinSnapshot, Error> {
        var result: Result<PinSnapshot, Error>?
        manager.pinFromClipboard(on: screen, board: board) { result = $0 }
        precondition(result != nil, "text pin must complete synchronously on the main thread")
        return result!
    }
    func closeAndWait(_ id: UInt64) {
        var done = false
        manager.closePin(id) { _ in done = true }
        waitMain { done }
    }

    // Empty clipboard rejected without resource use.
    if case .success = pinFromBoard() { preconditionFailure("empty clipboard must fail") }
    precondition(errors.count == 1 && manager.openCount == 0 && manager.historyCount == 0
                 && capture_budget_used() == 0)
    errors.removeAll()

    // Explicit text pin: payload budget, duplicate dedup, visibility/zoom, copy, edit/cancel/invalid, double-click, keys.
    let original = "你好 UX05\nsecond"
    let originalBytes = original.utf8.count
    board.clearContents()
    precondition(board.setString(original, forType: .string))
    let first: PinSnapshot
    if case .success(let snap) = pinFromBoard() { first = snap } else { preconditionFailure("text pin failed") }
    precondition(first.textState?.text == original && first.textState?.pinId == first.pinId)
    let firstId = first.pinId
    precondition(manager.openCount == 1 && manager.historyCount == 1 && manager.historyInfos()[0].kind == .text)
    precondition(capture_budget_used() == UInt64(originalBytes), "text payload budget \(capture_budget_used())")
    precondition(historyNotifications == 1)
    // Duplicate explicit pin is de-duplicated in history but still opens a second pin.
    let second: PinSnapshot
    if case .success(let snap) = pinFromBoard() { second = snap } else { preconditionFailure("duplicate text pin failed") }
    precondition(second.pinId != firstId && manager.openCount == 2 && manager.historyCount == 1)
    precondition(capture_budget_used() == UInt64(originalBytes * 2))
    closeAndWait(second.pinId)
    precondition(capture_budget_used() == UInt64(originalBytes))

    let panel = manager.textPanel(firstId)!
    precondition(panel.state.text == original && panel.fieldTextForTest == original)
    manager.doubleClickAction = .reEdit
    manager.handleDoubleClick(firstId)
    precondition(panel.isEditingForTest)
    panel.cancelEditing()
    precondition(!panel.isEditingForTest && panel.state.text == original)

    // Space and E enter re-edit without touching the payload until commit.
    func keyEvent(_ code: UInt16, _ chars: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                         context: nil, characters: chars, charactersIgnoringModifiers: chars,
                         isARepeat: false, keyCode: code)!
    }
    precondition(panel.performKeyEquivalent(with: keyEvent(49, " ")) && panel.isEditingForTest)
    panel.cancelEditing()
    precondition(panel.performKeyEquivalent(with: keyEvent(14, "e")) && panel.isEditingForTest)
    panel.cancelEditing()

    // Valid edit updates text and payload; undo is not a text-pin concern, cancel/invalid leave original intact.
    panel.beginEditing()
    panel.setEditingTextForTest("修改后 edited")
    panel.commitEditing()
    let edited = "修改后 edited"
    precondition(panel.state.text == edited && panel.fieldTextForTest == edited)
    precondition(panel.payloadForTest == Data(edited.utf8))
    precondition(capture_budget_used() == UInt64(originalBytes + edited.utf8.count))
    let beforeCancelBudget = capture_budget_used()
    panel.beginEditing()
    panel.setEditingTextForTest("discard")
    panel.cancelEditing()
    precondition(panel.state.text == edited && capture_budget_used() == beforeCancelBudget)
    errors.removeAll()
    panel.beginEditing()
    panel.setEditingTextForTest("")
    panel.commitEditing()
    precondition(panel.state.text == edited && panel.fieldTextForTest == edited && errors.count == 1)
    panel.beginEditing()
    panel.setEditingTextForTest(String(repeating: "x", count: PinManager.maxTextCharacters + 1))
    panel.commitEditing()
    precondition(panel.state.text == edited && panel.fieldTextForTest == edited && errors.count == 2)
    precondition(capture_budget_used() == beforeCancelBudget)
    errors.removeAll()

    // Zoom, visibility and global toggle include text pins.
    var applied = false
    manager.applyView(firstId, command: Int(SP_PIN_SET_ZOOM), u0: 15000) { _ in applied = true }
    precondition(applied && panel.state.zoomBp == 15000)
    manager.doubleClickAction = .resetZoom
    manager.handleDoubleClick(firstId)
    precondition(panel.state.zoomBp == 10000)
    manager.applyView(firstId, command: Int(SP_PIN_VISIBLE), u0: 0)
    precondition(!panel.state.visible && manager.hiddenCount == 1 && !panel.isVisible)
    manager.toggleAllVisibility()
    precondition(panel.state.visible && manager.hiddenCount == 0 && panel.isVisible)
    manager.hideAll()
    precondition(!panel.state.visible && manager.hiddenCount == 1)
    manager.showAll()
    precondition(panel.state.visible && manager.hiddenCount == 0)
    let copiedBoard = NSPasteboard(name: NSPasteboard.Name("io.github.dongyaotalk.sightparcel.ux05copy.\(UUID().uuidString)"))
    copiedBoard.clearContents()
    manager.copyTextPin(firstId, board: copiedBoard)
    precondition(copiedBoard.string(forType: .string) == edited)
    manager.doubleClickAction = .close
    manager.handleDoubleClick(firstId)
    precondition(manager.openCount == 0 && manager.textPanel(firstId) == nil)
    // Session history still holds only the original explicit clipboard candidate, not the edit.
    precondition(manager.historyCount == 1 && capture_budget_used() == UInt64(originalBytes))
    manager.clearHistory()
    precondition(manager.historyCount == 0 && capture_budget_used() == 0)

    // Rejection boundaries: empty/whitespace, too many characters, >8 KiB UTF-8 grapheme, control characters.
    let rejections: [(String, String)] = [
        ("", L10n.pinClipboardEmpty),
        (" \n\t ", L10n.pinClipboardEmpty),
        (String(repeating: "a", count: PinManager.maxTextCharacters + 1), L10n.pinTextTooLong),
        ("a" + String(repeating: "\u{0301}", count: 4100), L10n.pinTextTooLong),
        ("bad\u{0000}text", L10n.pinTextInvalid)
    ]
    for (raw, expectedMessage) in rejections {
        board.clearContents()
        precondition(board.setString(raw, forType: .string))
        let beforeErrors = errors.count
        if case .success = pinFromBoard() { preconditionFailure("invalid text accepted") }
        precondition(errors.count == beforeErrors + 1 && errors.last?.localizedDescription == expectedMessage,
                     "text rejection \(errors.last?.localizedDescription ?? "none")")
        precondition(manager.openCount == 0 && manager.historyCount == 0 && capture_budget_used() == 0)
    }
    errors.removeAll()

    // Bounded candidate count (8), dedup move-to-front, switch without clipboard, and budget release.
    for i in 0..<10 {
        let text = "candidate-\(i)"
        board.clearContents()
        precondition(board.setString(text, forType: .string))
        guard case .success(let snap) = pinFromBoard() else { preconditionFailure("candidate pin failed") }
        closeAndWait(snap.pinId)
    }
    let expected8 = (2..<10).map { "candidate-\($0)" }
    precondition(manager.historyCount == 8)
    precondition(manager.historyInfos().first?.summary.contains("candidate-9") == true)
    precondition(manager.historyInfos().map(\.summary).contains { $0.contains("candidate-2") }
                 && !manager.historyInfos().map(\.summary).contains { $0.contains("candidate-1") })
    let expectedBytes = expected8.reduce(0) { $0 + $1.utf8.count }
    precondition(manager.historyBytes == expectedBytes && capture_budget_used() == UInt64(expectedBytes))

    board.clearContents()
    var switched: Result<PinSnapshot, Error>?
    manager.switchToHistory(at: 0, on: screen) { switched = $0 }
    precondition(switched != nil)
    guard case .success(let switchedSnap) = switched!, let switchedText = switchedSnap.textState else {
        preconditionFailure("text history switch failed")
    }
    precondition(switchedText.text == "candidate-9" && manager.openCount == 1 && manager.historyCount == 8)
    closeAndWait(switchedSnap.pinId)
    manager.clearHistory()
    precondition(manager.historyCount == 0 && capture_budget_used() == 0)
    var missingSwitch: Result<PinSnapshot, Error>?
    manager.switchToHistory(at: 3, on: screen) { missingSwitch = $0 }
    if case .success = missingSwitch! { preconditionFailure("missing history switch must fail") }
    errors.removeAll()

    // Image clipboard pin: normalized history budget, duplicate dedup, resolver PNG save, image double-click actions.
    let png = ux05MakePNG(width: 32, height: 24, seed: 5)
    board.clearContents()
    precondition(board.setData(png, forType: .png))
    var imgResult: Result<PinSnapshot, Error>?
    manager.pinFromClipboard(on: screen, board: board) { imgResult = $0 }
    waitMain { imgResult != nil }
    let imageSnap: PinSnapshot
    switch imgResult! {
    case .success(let snap): imageSnap = snap
    case .failure(let error): preconditionFailure("image pin failed: \(error.localizedDescription)")
    }
    precondition(manager.openCount == 1 && manager.historyCount == 1
                 && manager.historyInfos()[0].kind == .image && manager.historyBytes == 32 * 24 * 4)
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-ux05-pin-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let autoURL = tmpDir.appendingPathComponent("auto.png")
    manager.resolvePNGURL = { autoURL }
    var savedAuto = false
    manager.savePinPng(imageSnap.pinId, to: nil) { res in
        if case .success = res { savedAuto = true }
    }
    waitMain { savedAuto && FileManager.default.fileExists(atPath: autoURL.path) }
    let savedImage = CGImageSourceCreateWithURL(autoURL as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    precondition(savedImage?.width == 32 && savedImage?.height == 24)

    manager.doubleClickAction = .resetZoom
    var zoomDone = false
    manager.applyView(imageSnap.pinId, command: Int(SP_PIN_SET_ZOOM), u0: 15000) { _ in zoomDone = true }
    waitMain { zoomDone }
    zoomDone = false
    manager.doubleClickAction = .resetZoom
    manager.handleDoubleClick(imageSnap.pinId)
    // resetZoom dispatches asynchronously through the worker; verify via later close/re-edit behavior after settling.
    let resetDeadline = Date(timeIntervalSinceNow: 3)
    while manager.panel(imageSnap.pinId)?.snapshot.zoomBp != 10000 && Date() < resetDeadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    precondition(manager.panel(imageSnap.pinId)?.snapshot.zoomBp == 10000)
    manager.doubleClickAction = .reEdit
    manager.handleDoubleClick(imageSnap.pinId)
    precondition(reeditCalls.count == 1 && reeditCalls[0].0 == imageSnap.pinId)
    closeAndWait(imageSnap.pinId)
    precondition(manager.openCount == 0 && manager.historyCount == 1)
    precondition(capture_budget_used() == UInt64(32 * 24 * 4))
    manager.clearHistory()
    precondition(capture_budget_used() == 0)
    manager.resolvePNGURL = nil

    // History byte bound: two 1024x1024 images fill 8 MiB; adding text evicts the oldest image.
    let bigPngA = ux05MakePNG(width: 1024, height: 1024, seed: 1)
    let bigPngB = ux05MakePNG(width: 1024, height: 1024, seed: 9)
    for data in [bigPngA, bigPngB] {
        board.clearContents()
        precondition(board.setData(data, forType: .png))
        var r: Result<PinSnapshot, Error>?
        manager.pinFromClipboard(on: screen, board: board) { r = $0 }
        waitMain { r != nil }
        guard case .success(let snap) = r! else { preconditionFailure("big image pin failed") }
        closeAndWait(snap.pinId)
        precondition(manager.historyBytes <= manager.historyByteLimit)
    }
    precondition(manager.historyCount == 2 && manager.historyBytes == 8 * 1024 * 1024)
    precondition(capture_budget_used() == UInt64(8 * 1024 * 1024))
    board.clearContents()
    precondition(board.setString("tiny", forType: .string))
    guard case .success(let tiny) = pinFromBoard() else { preconditionFailure("tiny text failed") }
    closeAndWait(tiny.pinId)
    precondition(manager.historyCount == 2 && manager.historyBytes == 4 * 1024 * 1024 + 4
                 && capture_budget_used() == UInt64(manager.historyBytes))
    manager.clearHistory()
    precondition(manager.historyCount == 0 && capture_budget_used() == 0
                 && manager.openCount == 0 && manager.hiddenCount == 0)
    precondition(errors.isEmpty, "unexpected pin errors: \(errors.map(\.localizedDescription))")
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

    // 2. Together, six visible 4K pins use 199,065,600 source bytes and as many display bytes.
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

    // Closing one independent 4K pin returns 33,177,600 bytes to the source budget.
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
    precondition(manager.historyCount == 1)
    precondition(capture_budget_used() == UInt64(32 * 24 * 4))
    manager.clearHistory()
    precondition(manager.historyCount == 0 && capture_budget_used() == 0)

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

    // UX05 explicit clipboard text/image pins, bounded session history, configurable double-click and editing.
    try ux05PinTests(worker: worker, nextTicket: { generation += 1; return (generation, 0) })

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
