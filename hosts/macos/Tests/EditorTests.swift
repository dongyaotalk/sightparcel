import AppKit
import Carbon.HIToolbox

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
    try textMaskPixelContract()
    try editorWindowInteractionTests()
    try editorUX05PreferencesTest()
}

// UX04.2: host-created coverage masks must already be canonical straight RGBA:
// RGB is zero at alpha zero and white (255) wherever alpha is nonzero.
private func textMaskPixelContract() throws {
    let result = try TextMask.make(text: "你好 UX04.2 A", fontSize: 20)
    precondition(result.width > 0 && result.height > 0)
    precondition(result.data.count == result.width * result.height * 4)
    var opaque = 0
    var clear = 0
    result.data.withUnsafeBytes { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let a = bytes[i + 3]
            let rgb = (bytes[i], bytes[i + 1], bytes[i + 2])
            if a == 0 {
                precondition(rgb == (0, 0, 0), "transparent mask pixels must clear RGB")
                clear += 1
            } else {
                precondition(rgb == (255, 255, 255), "nonzero-alpha mask pixels must be white")
                opaque += 1
            }
        }
    }
    precondition(opaque > 0 && clear > 0)
    precondition(!TextMask.fontName(size: 20).isEmpty)
}

private func editorSpin(_ timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    }
    return condition()
}

// UX04.1 full-editor regressions: unified canvas/menu/delete selection,
// shared ANSI tool shortcuts, step hit-before-place and preview, repaint
// failure vs commit failure, and clean save/close after Refresh.
private func editorWindowInteractionTests() throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("sightparcel-editor-ux041-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let docURL = folder.appendingPathComponent("editor.capart")
    let worker = CaptureWorker()
    var gen: UInt64 = 0
    var allowTickets = true
    let next: () -> (UInt64, UInt64)? = {
        if !allowTickets { return nil }
        gen += 1
        return (gen, 1)
    }
    var docErr: String?
    var docReady = false
    worker.enqueue({ bridge -> Void in
        guard let (g, e) = next() else { throw CaptureFailure(4) }
        let t = try bridge.begin(g, epoch: e)
        do {
            let side = 128
            var rgba = Data(count: side * side * 4)
            rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                for y in 0..<side {
                    for x in 0..<side {
                        let i = (y * side + x) * 4
                        raw[i] = UInt8((x * 2) & 0xff)
                        raw[i + 1] = UInt8((y * 2) & 0xff)
                        raw[i + 2] = 120
                        raw[i + 3] = 255
                    }
                }
            }
            try bridge.ingest(t, rgba: rgba, width: side, height: side)
            try bridge.startEditing(t, assumed: true)
            _ = try bridge.previewSnapshot(t)
            try bridge.writeDocument(t, to: docURL, version: 0, share: false)
            try bridge.end(t)
        } catch {
            _ = try? bridge.end(t)
            throw error
        }
    }, { result in
        if case .failure(let error) = result { docErr = error.localizedDescription }
        docReady = true
    })
    precondition(editorSpin { docReady }, "document fixture timed out")
    precondition(docErr == nil, "document fixture failed: \(docErr ?? "-")")
    var docClosed = false
    worker.enqueue({ bridge in try bridge.closeDocument() }) { _ in docClosed = true }
    precondition(editorSpin { docClosed } && capture_budget_used() == 0, "document fixture close")

    var finished = false
    var editorError: String?
    let win = EditorWindow(worker: worker, next: next, finished: { error in
        if let error { editorError = error.localizedDescription }
        finished = true
    })
    win.layoutIfNeeded()
    win.open(docURL)
    let opened = editorSpin { win.snapshot != nil && win.canvas.enabled && win.canvas.imageBox.width > 0 }
    precondition(opened, "editor did not open: \(editorError ?? "-")")
    win.layoutIfNeeded()
    let canvas = win.canvas
    let box = canvas.imageBox
    func ep(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: box.minX + x / 128.0 * box.width, y: box.maxY - y / 128.0 * box.height)
    }
    func cevent(_ type: NSEvent.EventType, _ pt: CGPoint, clickCount: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: canvas.convert(pt, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
            context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1)!
    }
    func cdrag(_ a: CGPoint, _ b: CGPoint) {
        canvas.mouseDown(with: cevent(.leftMouseDown, a))
        canvas.mouseDragged(with: cevent(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)))
        canvas.mouseDragged(with: cevent(.leftMouseDragged, b))
        canvas.mouseUp(with: cevent(.leftMouseUp, b))
    }
    func cclick(_ pt: CGPoint, clickCount: Int = 1) {
        canvas.mouseDown(with: cevent(.leftMouseDown, pt, clickCount: clickCount))
        canvas.mouseUp(with: cevent(.leftMouseUp, pt, clickCount: clickCount))
    }
    func keyEvent(_ code: Int, _ chars: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
            context: nil, characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: UInt16(code))!
    }
    // Shared ANSI key-code mapping for the full editor (1-9, "=" ignored).
    let digitCodes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                      kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
    for (idx, code) in digitCodes.enumerated() {
        let handled = win.performKeyEquivalent(with: keyEvent(code, "\(idx + 1)"))
        check(handled && win.selectedToolIndex == idx, "editor shortcut \(idx + 1) selects tool \(idx)")
        check(canvas.tool == InlineTool(rawValue: UInt32(idx + 1))?.command,
              "editor canvas tool command for \(idx + 1)")
    }
    let beforeEqual = win.selectedToolIndex
    _ = win.performKeyEquivalent(with: keyEvent(kVK_ANSI_Equal, "="))
    check(win.selectedToolIndex == beforeEqual, "= must not switch editor tools")

    // Create ellipse and highlight layers.
    win.selectTool(4)
    cdrag(ep(20, 90), ep(60, 50))
    check(editorSpin { canvas.annotationsForTest.contains { $0.kind == .ellipse } }, "editor ellipse drawn")
    win.selectTool(8)
    cdrag(ep(70, 90), ep(110, 60))
    check(editorSpin { canvas.annotationsForTest.contains { $0.kind == .highlight } }, "editor highlight drawn")
    guard let ellipse = canvas.annotationsForTest.first(where: { $0.kind == .ellipse }),
          let highlight = canvas.annotationsForTest.first(where: { $0.kind == .highlight }) else {
        check(false, "editor objects missing")
        win.shutDown()
        return
    }
    let ec = ep(CGFloat(ellipse.start.x16 + ellipse.end.x16) / 32.0,
                CGFloat(ellipse.start.y16 + ellipse.end.y16) / 32.0)
    // 1) Canvas selection drives the layer menu.
    win.selectTool(2)
    cclick(ec)
    check(canvas.selectedIndexForTest == ellipse.index, "canvas click selects the ellipse")
    check(win.layers.indexOfSelectedItem == ellipse.index + 1,
          "layer menu follows canvas selection, got \(win.layers.indexOfSelectedItem)")
    check(win.layers.titleOfSelectedItem == "\(L10n.toolEllipse) #\(ellipse.index + 1)",
          "layer title matches selected ellipse, got \(win.layers.titleOfSelectedItem ?? "nil")")
    // 2) Layer menu selection drives the canvas.
    win.layers.selectItem(at: highlight.index + 1)
    win.pickLayer()
    check(canvas.selectedIndexForTest == highlight.index, "layer menu selects the highlight on canvas")
    check(win.layers.indexOfSelectedItem == highlight.index + 1, "layer menu keeps the highlight item")
    check(win.selectedToolIndex == 8, "layer menu selects the highlight tool, got \(win.selectedToolIndex)")
    // 3) Cross switch: menu highlight -> canvas ellipse -> delete removes the ellipse.
    cclick(ec)
    check(canvas.selectedIndexForTest == ellipse.index, "canvas click switches selection to the ellipse")
    check(win.layers.indexOfSelectedItem == ellipse.index + 1, "layer menu follows cross-switch to the ellipse")
    win.removeLayer()
    check(editorSpin { canvas.annotationsForTest.count == 1 }, "delete removes the canvas-selected ellipse")
    check(canvas.annotationsForTest.map(\.kind) == [.highlight], "remaining layer is the highlight")
    check(win.layers.numberOfItems == 2 && win.layers.itemTitle(at: 1) == "\(L10n.toolHighlighter) #1",
          "layer menu lists only the remaining highlight")
    _ = win.performKeyEquivalent(with: keyEvent(6, "z", .command))
    check(editorSpin { canvas.annotationsForTest.count == 2 }, "undo restores the deleted layer")
    check(canvas.annotationsForTest.map(\.kind) == [.ellipse, .highlight], "undo restores original order")
    check(canvas.annotationsForTest.first { $0.kind == .ellipse }?.start == ellipse.start
          && canvas.annotationsForTest.first { $0.kind == .highlight }?.start == highlight.start,
          "undo restores layer identities")
    // 4) Menu-selected delete removes the highlight.
    win.layers.selectItem(at: highlight.index + 1)
    win.pickLayer()
    win.removeLayer()
    check(editorSpin {
        canvas.annotationsForTest.count == 1 && canvas.annotationsForTest.first?.kind == .ellipse
    }, "menu-selected delete removes the highlight")
    _ = win.performKeyEquivalent(with: keyEvent(6, "z", .command))
    check(editorSpin { canvas.annotationsForTest.count == 2 }, "undo restores after menu delete")
    check(canvas.annotationsForTest.map(\.kind) == [.ellipse, .highlight], "order restored after menu delete undo")
    // 5) Menu highlight then canvas ellipse then delete removes the ellipse.
    win.layers.selectItem(at: highlight.index + 1)
    win.pickLayer()
    cclick(ec)
    check(win.layers.indexOfSelectedItem == ellipse.index + 1, "cross switch before delete")
    win.removeLayer()
    check(editorSpin { canvas.annotationsForTest.map(\.kind) == [.highlight] },
          "cross-switch delete removes the ellipse")
    _ = win.performKeyEquivalent(with: keyEvent(6, "z", .command))
    check(editorSpin { canvas.annotationsForTest.count == 2 }, "undo after cross-switch delete")
    check(canvas.annotationsForTest.map(\.kind) == [.ellipse, .highlight], "order after cross-switch undo")

    // New annotation, redraw of the selected layer and the unsaved reminder.
    win.layers.selectItem(at: 0)
    win.pickLayer()
    win.selectTool(0)
    cdrag(ep(8, 18), ep(36, 6))
    check(editorSpin { canvas.annotationsForTest.count == 3 }, "new annotation appended")
    check(canvas.annotationsForTest.map(\.kind) == [.ellipse, .highlight, .rectangle], "new layer order")
    win.layers.selectItem(at: 1)
    win.pickLayer()
    check(win.selectedToolIndex == 4, "redraw selects the ellipse tool")
    cdrag(ep(78, 30), ep(108, 8))
    let redrawn = editorSpin {
        canvas.annotationsForTest.count == 3
            && canvas.annotationsForTest.first { $0.kind == .ellipse }?.start != ellipse.start
    }
    check(redrawn, "redraw replaces the selected layer instead of appending")
    check(canvas.annotationsForTest.map(\.kind) == [.ellipse, .highlight, .rectangle], "redraw keeps layer identity")
    check(win.isDocumentEdited, "edits mark the document unsaved")

    // Step tool in the editor: visible next number, hit-before-place and renumber.
    win.selectTool(7)
    cclick(ep(22, 22))
    check(editorSpin { canvas.annotationsForTest.contains { $0.kind == .step && $0.aux == 1 } }, "editor step 1")
    cclick(ep(100, 100))
    check(editorSpin { canvas.annotationsForTest.filter { $0.kind == .step }.count == 2 }, "editor step 2")
    let stepLabel = win.toolButtonsForTest[7].accessibilityLabel() ?? ""
    check(stepLabel.contains("3"), "editor step tool shows next number 3, got \(stepLabel)")
    if let st = canvas.annotationsForTest.first(where: { $0.kind == .step && $0.aux == 1 }) {
        let c = ep(CGFloat(st.start.x16 + st.end.x16) / 32.0, CGFloat(st.start.y16 + st.end.y16) / 32.0)
        cclick(c, clickCount: 1)
        check(canvas.annotationsForTest.count == 5, "step tool single click selects without adding")
        cclick(c, clickCount: 2)
        check(canvas.editorActiveForTest, "double-click step opens the editor with the step tool active")
        canvas.commitEditorForTest("7")
        let stepNumbers = canvas.annotationsForTest.compactMap { $0.kind == .step ? Int($0.aux) : nil }
        check(editorSpin { canvas.annotationsForTest.compactMap { $0.kind == .step ? Int($0.aux) : nil } == [7, 2] },
              "editor step renumber yields [7,2] without a new layer, got \(stepNumbers)")
    }

    // Repaint failure after an accepted commit.
    win.selectTool(1) // line
    var failRepaint = true
    win.previewReader = { bridge, ticket in
        if failRepaint {
            failRepaint = false
            throw CaptureFailure(Int32(SP_CANCELLED))
        }
        return try bridge.previewSnapshot(ticket)
    }
    let versionBefore = win.snapshot?.version ?? 0
    let countBefore = canvas.annotationsForTest.count
    cdrag(ep(6, 122), ep(36, 118))
    let repaintDone = editorSpin { !win.working && win.snapshot == nil }
    check(repaintDone, "repaint failure hides the stale preview")
    check(!canvas.enabled, "canvas disabled while the preview is stale")
    check(!win.isUndoEnabled && !win.isRedoEnabled, "old-version history/output disabled while stale")
    check(win.isDocumentEdited, "commit success marks the document unsaved even if repaint fails")
    let stalePNG = folder.appendingPathComponent("stale.png")
    win.export(.png, to: stalePNG)
    check(!FileManager.default.fileExists(atPath: stalePNG.path), "old-version output disabled while stale")
    win.retry()
    let refreshed = editorSpin { win.snapshot != nil }
    check(refreshed, "Refresh restores the preview")
    check(win.snapshot?.version == versionBefore + 1,
          "Refresh does not resubmit the edit, version \(win.snapshot?.version ?? 0) vs \(versionBefore + 1)")
    check(canvas.annotationsForTest.count == countBefore + 1, "exactly one line committed")
    check(win.isUndoEnabled && !win.isRedoEnabled, "undo/redo counts follow the accepted edit")
    check(canvas.enabled, "canvas re-enabled after Refresh")
    // Continue editing, undo, redo, save and clean close.
    win.selectTool(0)
    cdrag(ep(6, 60), ep(30, 44))
    check(editorSpin { canvas.annotationsForTest.count == countBefore + 2 }, "continue editing after Refresh")
    _ = win.performKeyEquivalent(with: keyEvent(6, "z", .command))
    check(editorSpin { canvas.annotationsForTest.count == countBefore + 1 }, "undo after Refresh")
    _ = win.performKeyEquivalent(with: keyEvent(6, "z", [.command, .shift]))
    check(editorSpin { canvas.annotationsForTest.count == countBefore + 2 }, "redo after Refresh")
    let savedURL = folder.appendingPathComponent("saved.capart")
    win.export(.editable, to: savedURL)
    check(editorSpin {
        FileManager.default.fileExists(atPath: savedURL.appendingPathComponent("COMMITTED").path)
            && !win.isDocumentEdited
    }, "save editable clears the unsaved marker")
    check(win.windowShouldClose(win), "clean close requires no reminder")

    // Commit failure (ticket creation fails): nothing changes, editing stays usable.
    allowTickets = false
    let failedVersion = win.snapshot?.version ?? 0
    let failedCount = canvas.annotationsForTest.count
    win.selectTool(2)
    cdrag(ep(80, 50), ep(110, 40))
    let commitFailed = editorSpin { !win.working }
    check(commitFailed, "failed commit completes")
    check(win.snapshot?.version == failedVersion && canvas.annotationsForTest.count == failedCount,
          "failed commit leaves document state unchanged")
    check(canvas.enabled && win.isUndoEnabled, "failed commit keeps editing and history usable")
    allowTickets = true
    win.selectTool(2)
    cdrag(ep(80, 50), ep(110, 40))
    check(editorSpin { canvas.annotationsForTest.count == failedCount + 1 }, "edit works after a failed commit")

    win.shutDown()
    let closed = editorSpin { finished && capture_budget_used() == 0 }
    check(closed, "editor closes and releases the ledger")
    win.orderOut(nil)
    var workerClosed = false
    worker.shutdown { error in
        precondition(error == nil)
        workerClosed = true
    }
    precondition(editorSpin { workerClosed })
    flushChecks("UX04.1 full editor")
}


// UX05: default styles for new objects, current-object style edits (single undo), "set as default",
// and preferred PNG destination without touching a save panel.
private func editorUX05PreferencesTest() throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("sightparcel-editor-ux05-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let docURL = folder.appendingPathComponent("editor-ux05.capart")
    let worker = CaptureWorker()
    var gen: UInt64 = 0
    let next: () -> (UInt64, UInt64)? = { gen += 1; return (gen, 1) }
    var docReady = false
    worker.enqueue({ bridge -> Void in
        guard let (g, e) = next() else { throw CaptureFailure(4) }
        let t = try bridge.begin(g, epoch: e)
        defer { _ = try? bridge.end(t) }
        let side = 128
        var rgba = Data(count: side * side * 4)
        rgba.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            for y in 0..<side {
                for x in 0..<side {
                    let i = (y * side + x) * 4
                    raw[i] = UInt8((x * 2) & 0xff)
                    raw[i + 1] = UInt8((y * 2) & 0xff)
                    raw[i + 2] = 90
                    raw[i + 3] = 255
                }
            }
        }
        try bridge.ingest(t, rgba: rgba, width: side, height: side)
        try bridge.startEditing(t, assumed: true)
        _ = try bridge.previewSnapshot(t)
        try bridge.writeDocument(t, to: docURL, version: 0, share: false)
    }, { result in
        if case .failure(let error) = result { preconditionFailure("ux05 doc fixture: \(error)") }
        docReady = true
    })
    precondition(editorSpin { docReady }, "ux05 document fixture")
    var closed = false
    worker.enqueue({ bridge in try bridge.closeDocument() }) { _ in closed = true }
    precondition(editorSpin { closed } && capture_budget_used() == 0)

    let arrowStyle = ToolStyle(colorIndex: 2, widthIndex: 3)
    let rectStyle = ToolStyle(colorIndex: 4, widthIndex: 0)
    var defaults: [Int: ToolStyle] = [
        Int(InlineTool.arrow.command): arrowStyle,
        Int(InlineTool.rectangle.command): rectStyle
    ]
    var defaultCalls: [(Int, ToolStyle)] = []
    var preferredPNG: URL?
    var finished = false
    var editorError: String?
    let win = EditorWindow(worker: worker, next: next, finished: { error in
        if let error { editorError = error.localizedDescription }
        finished = true
    }, toolDefaults: { defaults[$0] ?? .defaultStyle }, rememberToolStyles: true,
       onSetDefaultStyle: { command, style in
           defaultCalls.append((command, style))
           defaults[command] = style
       }, resolvePNGDestination: { preferredPNG })
    win.layoutIfNeeded()
    precondition(win.currentStyleForTest == arrowStyle, "initial arrow uses configured default style")
    win.open(docURL)
    precondition(editorSpin { win.snapshot != nil && win.canvas.enabled && win.canvas.imageBox.width > 0 },
                 "ux05 editor open: \(editorError ?? "-")")
    win.layoutIfNeeded()
    let canvas = win.canvas
    let box = canvas.imageBox
    func ep(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: box.minX + x / 128.0 * box.width, y: box.maxY - y / 128.0 * box.height)
    }
    func cevent(_ type: NSEvent.EventType, _ pt: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: canvas.convert(pt, to: nil), modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    func cdrag(_ a: CGPoint, _ b: CGPoint) {
        canvas.mouseDown(with: cevent(.leftMouseDown, a))
        canvas.mouseDragged(with: cevent(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)))
        canvas.mouseDragged(with: cevent(.leftMouseDragged, b))
        canvas.mouseUp(with: cevent(.leftMouseUp, b))
    }
    func keyEvent(_ code: Int, _ chars: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                         context: nil, characters: chars, charactersIgnoringModifiers: chars,
                         isARepeat: false, keyCode: UInt16(code))!
    }

    win.selectTool(0) // rectangle
    precondition(win.currentStyleForTest == rectStyle, "rectangle uses its configured default, not arrow's")
    cdrag(ep(20, 90), ep(70, 40))
    precondition(editorSpin { canvas.annotationsForTest.contains { $0.kind == .rectangle } }, "rectangle drawn")
    guard let originalRect = canvas.annotationsForTest.first(where: { $0.kind == .rectangle }) else {
        preconditionFailure("rectangle missing")
    }
    precondition(originalRect.rgba == 0xffffffff
                 && originalRect.width16 == StrokeWidthBar.defaultOptions[0].width16)
    let depthAfterDraw = win.undoDepthForTest
    precondition(depthAfterDraw == 1)

    // Selecting an existing object syncs the style controls, and changing them edits that object in one undo step.
    win.layers.selectItem(at: originalRect.index + 1)
    win.pickLayer()
    precondition(win.currentStyleForTest == rectStyle)
    win.applyUserStyleForTest(color: 1, width: 2)
    precondition(editorSpin {
        canvas.annotationsForTest.first(where: { $0.index == originalRect.index })?.rgba == 0x007affff
    }, "current object color changed")
    precondition(canvas.annotationsForTest.first(where: { $0.index == originalRect.index })?.width16
                 == StrokeWidthBar.defaultOptions[2].width16)
    precondition(win.undoDepthForTest == depthAfterDraw + 1, "style edit is one undo step")
    _ = win.performKeyEquivalent(with: keyEvent(kVK_ANSI_Z, "z", [.command]))
    precondition(editorSpin {
        canvas.annotationsForTest.first(where: { $0.index == originalRect.index })?.rgba == 0xffffffff
    }, "undo restores prior object style")
    precondition(win.undoDepthForTest == depthAfterDraw && win.redoDepthForTest == 1)
    _ = win.performKeyEquivalent(with: keyEvent(kVK_ANSI_Z, "z", [.command, .shift]))
    precondition(editorSpin {
        canvas.annotationsForTest.first(where: { $0.index == originalRect.index })?.rgba == 0x007affff
    }, "redo reapplies object style")
    precondition(win.undoDepthForTest == depthAfterDraw + 1 && win.redoDepthForTest == 0)

    // "Set as Default" persists the current style via callback without modifying the document or undo depth.
    precondition(!win.defaultStyleButtonForTest.isHidden)
    let depthBeforeDefault = win.undoDepthForTest
    win.setAsDefaultStyleForTest()
    precondition(defaultCalls.count == 1 && defaultCalls[0].0 == Int(InlineTool.rectangle.command)
                 && defaultCalls[0].1 == ToolStyle(colorIndex: 1, widthIndex: 2))
    precondition(win.undoDepthForTest == depthBeforeDefault && win.isDocumentEdited)

    // PNG export uses the preferred destination directly (no panel) and keeps editable document unsaved state intact.
    let pngOut = folder.appendingPathComponent("SightParcel-001.png")
    preferredPNG = pngOut
    let handled = win.performKeyEquivalent(with: keyEvent(kVK_ANSI_S, "s", [.command, .shift]))
    precondition(handled, "Shift-Cmd-S triggers PNG export")
    precondition(editorSpin { FileManager.default.fileExists(atPath: pngOut.path) && !win.working },
                 "preferred PNG destination written")
    let decoded = CGImageSourceCreateWithURL(pngOut as CFURL, nil).flatMap {
        CGImageSourceCreateImageAtIndex($0, 0, nil)
    }
    precondition(decoded?.width == 128 && decoded?.height == 128)
    precondition(win.isDocumentEdited, "PNG export does not mark the editable document saved")

    let editableOut = folder.appendingPathComponent("saved.capart")
    win.export(.editable, to: editableOut)
    precondition(editorSpin {
        FileManager.default.fileExists(atPath: editableOut.appendingPathComponent("COMMITTED").path)
            && !win.isDocumentEdited
    }, "editable save after style changes")
    win.shutDown()
    precondition(editorSpin { finished && capture_budget_used() == 0 })
    win.orderOut(nil)

    // A fresh editor window created after updating defaults picks up the new default for new objects.
    var secondFinished = false
    let win2 = EditorWindow(worker: worker, next: next, finished: { _ in secondFinished = true },
                            toolDefaults: { defaults[$0] ?? .defaultStyle }, rememberToolStyles: true,
                            onSetDefaultStyle: { _, _ in }, resolvePNGDestination: { nil })
    precondition(win2.currentStyleForTest == arrowStyle)
    win2.selectTool(0)
    precondition(win2.currentStyleForTest == ToolStyle(colorIndex: 1, widthIndex: 2),
                 "fresh editor uses updated new-object default")
    win2.shutDown()
    _ = editorSpin { secondFinished }
    win2.orderOut(nil)

    var drained = false
    worker.shutdown { error in
        precondition(error == nil)
        drained = true
    }
    precondition(editorSpin { drained } && capture_budget_used() == 0)
}
