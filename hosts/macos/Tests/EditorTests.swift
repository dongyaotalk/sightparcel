import AppKit

private func expectStatus(_ code: Int, _ call: () throws -> Void) {
    do { try call(); preconditionFailure("Expected rejection") }
    catch { precondition((error as? CaptureFailure)?.code == Int32(code)) }
}

func editorTests() throws {
    precondition(MemoryLayout<CapturePoint>.size == 16 && MemoryLayout<CaptureEditorInfo>.size == 32)
    precondition(MemoryLayout<CaptureEdit>.size == 56 && MemoryLayout<CaptureEdit>.offset(of: \.count) == 48)
    precondition(MemoryLayout<CaptureEditV2>.size == 104 && MemoryLayout<CaptureEditV2>.offset(of: \.generation) == 48)
    precondition(MemoryLayout<CaptureEditV2>.offset(of: \.mask_len) == 80 && MemoryLayout<CaptureEditV2>.offset(of: \.mask_width) == 88)
    precondition(MemoryLayout<CaptureGeometryInfoV2>.size == 48 && MemoryLayout<CaptureGeometryInfoV2>.offset(of: \.width) == 32)
    precondition(MemoryLayout<CaptureAnnotationV2>.size == 112 && MemoryLayout<CaptureAnnotationV2>.offset(of: \.point_offset) == 64)
    precondition(MemoryLayout<CaptureAnnotationV2>.offset(of: \.mask_width) == 96)
    precondition(capture_api_version() == 65542)
    let box = CGRect(x: 55, y: 32, width: 200, height: 100)
    let pt = EditorCanvas.point(CGPoint(x: 105, y: 107), in: box, width: 400, height: 200)!
    precondition(pt.x16 == 1600 && pt.y16 == 800)
    let clipped = EditorCanvas.point(.zero, in: box, width: 400, height: 200)!
    precondition(clipped.x16 == 0 && clipped.y16 == 3200)

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("editable.capart")
    let flat = folder.appendingPathComponent("flat.capart")
    let worker = CaptureWorker()
    let done = DispatchSemaphore(value: 0)
    let painting = DispatchSemaphore(value: 0)
    var active: Ticket?
    var owner: UInt32 = 0
    var frame: EditorFrame?
    for i in 1...16 {
        precondition(worker.submit { result in
            try! autoreleasepool {
                let bridge = try result.get()
                if i == 1 { owner = bridge.owner }
                precondition(pthread_mach_thread_np(pthread_self()) == owner && !Thread.isMainThread)
                let ticket = try bridge.begin(UInt64(i), epoch: 0)
                let arrow = Drawing(command: UInt32(SP_ARROW),
                    points: [CapturePoint(x16: 16, y16: 16), CapturePoint(x16: 512, y16: 512)])
                switch i {
                case 1:
                    try bridge.ingest(ticket, rgba: Data(repeating: 255, count: 512*512*4), width: 512, height: 512)
                    try bridge.startEditing(ticket, assumed: true)
                    try bridge.edit(ticket, at: 0, arrow)
                    expectStatus(SP_STALE) { try bridge.edit(ticket, at: 0, arrow) }
                    let pic = try bridge.preview(ticket)
                    precondition(pic.layers == [UInt8(SP_ARROW)] && pic.assumedSRGB && pic.version == 1)
                    try bridge.writeDocument(ticket, to: file, version: 1, share: false)
                    frame = pic
                case 2:
                    try bridge.edit(ticket, at: 1, Drawing(command: UInt32(SP_UNDO)))
                    let clear = try bridge.preview(ticket)
                    precondition(clear.layers.isEmpty && clear.pixels != frame!.pixels)
                case 3:
                    try bridge.edit(ticket, at: 2, Drawing(command: UInt32(SP_REDO)))
                    expectStatus(SP_STALE) { try bridge.verifyPreview(ticket, frame!) }
                case 4:
                    try bridge.edit(ticket, at: 3, Drawing(command: UInt32(SP_REMOVE), index: 0))
                    let blank = try bridge.preview(ticket)
                    precondition(blank.layers.isEmpty)
                case 5:
                    let a = CapturePoint(x16: 0, y16: 0), b = CapturePoint(x16: 8192, y16: 8192)
                    var pen = Drawing(command: UInt32(SP_PEN))
                    pen.points = Array(repeating: [a,b], count: 4096).flatMap { $0 }
                    expectStatus(SP_LIMIT) { try bridge.edit(ticket, at: 4, pen) }
                    pen.points = Array(pen.points.prefix(128))
                    try bridge.edit(ticket, at: 4, pen)
                    active = ticket
                    painting.signal()
                    expectStatus(SP_CANCELLED) { _ = try bridge.preview(ticket) }
                case 6:
                    expectStatus(SP_INVALID) { try bridge.openDocument(ticket, URL(string:"https://invalid.invalid/a.capart")!) }
                    precondition(capture_editor_render(bridge.session, active!.raw, 5, 32, nil) == SP_INVALID)
                    var info = CaptureEditorInfo()
                    precondition(capture_editor_render(bridge.session, active!.raw, 5, 32, &info) == SP_STALE)
                    active = nil
                    try bridge.openDocument(ticket, file)
                    let current = try bridge.preview(ticket)
                    precondition(current.pixels == frame!.pixels && current.version == 0)
                    try bridge.writeDocument(ticket, to: flat, version: 0, share: true)
                default:
                    try bridge.openDocument(ticket, file)
                    let current = try bridge.preview(ticket)
                    precondition(current.pixels == frame!.pixels && current.assumedSRGB)
                    if i == 16 { frame = nil }
                }
                try bridge.end(ticket)
                if i >= 5 { try bridge.closeDocument() }
            }
            done.signal()
        })
        if i == 5 {
            precondition(painting.wait(timeout: .now()+10) == .success)
            Thread.sleep(forTimeInterval: 0.005)
            precondition(active!.cancel())
        }
        precondition(done.wait(timeout: .now()+15) == .success)
    }
    worker.shutdown { error in precondition(error == nil); done.signal() }
    precondition(done.wait(timeout: .now()+5) == .success && capture_budget_used() == 0)
    print("Swift editor, 16 worker wakeups, cancellation, stale callback, reopen and release passed")
}
