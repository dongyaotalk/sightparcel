import AppKit

private func makeSyntheticScrollDocument(width: Int, height: Int) -> Data {
    var data = Data(count: width * height * 4)
    data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        for y in 0..<height {
            let band = y / 24
            for x in 0..<width {
                let i = (y * width + x) * 4
                if x % 32 == 0 || y % 24 == 0 {
                    raw[i] = 240
                    raw[i + 1] = 240
                    raw[i + 2] = 240
                    raw[i + 3] = 255
                } else {
                    let r = (y * 17 + x * 3 + band * 53) & 0xFF
                    let g = ((y * 7) ^ (x * 11)) & 0xFF
                    let b = (band * 37 + (y % 24) * 9) & 0xFF
                    raw[i] = UInt8(r)
                    raw[i + 1] = UInt8(g)
                    raw[i + 2] = UInt8(b)
                    raw[i + 3] = 255
                }
            }
        }
    }
    return data
}

private func sliceScrollFrame(
    _ doc: Data,
    width: Int,
    offsetY: Int,
    viewHeight: Int,
    stickyTop: Int = 0,
    stickyBottom: Int = 0,
    scrollbarY: Int? = nil
) -> Data {
    let row = width * 4
    var frame = Data(doc[(offsetY * row)..<((offsetY + viewHeight) * row)])
    frame.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        for y in 0..<stickyTop {
            for x in 0..<width {
                let i = (y * width + x) * 4
                raw[i] = 28; raw[i + 1] = 32; raw[i + 2] = 40; raw[i + 3] = 255
            }
        }
        for y in (viewHeight - stickyBottom)..<viewHeight {
            for x in 0..<width {
                let i = (y * width + x) * 4
                raw[i] = 215; raw[i + 1] = 220; raw[i + 2] = 225; raw[i + 3] = 255
            }
        }
        if let thumb = scrollbarY {
            let lo = min(thumb, max(0, viewHeight - 10))
            let hi = min(viewHeight, lo + 10)
            for y in lo..<hi {
                for x in (width - 8)..<width {
                    let i = (y * width + x) * 4
                    raw[i] = 128; raw[i + 1] = 128; raw[i + 2] = 128; raw[i + 3] = 255
                }
            }
        }
    }
    return frame
}

func scrollCaptureTests() throws {
    // 1. Verify ABI 1.4 layout sizes and alignments in Swift.
    precondition(MemoryLayout<CaptureScrollConfig>.size == 56 && MemoryLayout<CaptureScrollConfig>.alignment == 8)
    precondition(MemoryLayout<CaptureScrollFrame>.size == 48 && MemoryLayout<CaptureScrollFrame>.alignment == 8)
    precondition(MemoryLayout<CaptureScrollInfo>.size == 48 && MemoryLayout<CaptureScrollInfo>.alignment == 8)

    // 2. Verify pass-through border sits strictly outside selection and control bar is disjoint.
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let selection = CGRect(x: 320, y: 220, width: 640, height: 480)
    let border = ScrollBorderPanel(selectionScreenRect: selection)
    precondition(border.ignoresMouseEvents == true)
    precondition(!border.canBecomeKey)
    precondition(border.frame == selection.insetBy(dx: -ScrollBorderPanel.outset, dy: -ScrollBorderPanel.outset))
    border.detach()

    let placed = ScrollControlPanel.placement(for: selection, within: screen)
    precondition(placed != nil && !placed!.intersects(selection) && screen.contains(placed!))
    // Full-screen selection leaving zero outside margin for cancel bar must be refused.
    let tooLarge = ScrollControlPanel.placement(for: screen, within: screen)
    precondition(tooLarge == nil)

    // UX01 & UX02: Verify explicit cancel button wording & unsaved-discard disclosure in both zh-Hans and en.
    L10n.withLanguage(.zhHans) {
        let controlPanel = ScrollControlPanel(
            selectionScreenRect: selection,
            screenFrame: screen,
            onAction: { _ in },
            onCancel: {}
        )!
        precondition(controlPanel.cancelButtonTitle == "取消长截图")
        precondition(controlPanel.statusText.contains("放弃未保存"))
        controlPanel.update(frames: 3, width: 640, height: 720, segments: 0, assumed: false)
        precondition(controlPanel.statusText.contains("放弃未保存"))
        controlPanel.detach()
    }
    L10n.withLanguage(.en) {
        let controlPanel = ScrollControlPanel(
            selectionScreenRect: selection,
            screenFrame: screen,
            onAction: { _ in },
            onCancel: {}
        )!
        precondition(controlPanel.cancelButtonTitle == "Cancel Scroll")
        precondition(controlPanel.statusText.lowercased().contains("unsaved"))
        controlPanel.update(frames: 3, width: 640, height: 720, segments: 0, assumed: false)
        precondition(controlPanel.statusText.lowercased().contains("unsaved"))
        controlPanel.detach()
    }

    // UX01 §2.2 C #4: ScrollCapturePrecheck validates minimum size, rotation, and real control-bar room.
    let spec1280 = try DesktopLayout.normalize([
        DesktopLayout.RawScreen(
            id: 10,
            appKitFrame: CGRect(x: 0, y: 0, width: 1280, height: 720),
            uprightWidth: 2560,
            uprightHeight: 1440,
            rotationDegrees: 0
        )
    ])[0]
    let disp1280 = Display(id: 10, size: spec1280.nativePixels, frame: spec1280.appKitFrame, spec: spec1280, totalDisplays: 1)
    let tooBigPx = disp1280.size.selection(CGRect(x: 40, y: 30, width: 1200, height: 660), in: CGSize(width: 1280, height: 720))!
    if case .rejected(let msg) = ScrollCapturePrecheck.validate(selectionPixels: tooBigPx, display: disp1280, usableFrame: disp1280.frame) {
        precondition(msg.contains("76 pt"))
    } else {
        preconditionFailure("Expected ScrollCapturePrecheck failure for (40,30,1200,660)")
    }
    let okPx = disp1280.size.selection(CGRect(x: 120, y: 100, width: 1000, height: 500), in: CGSize(width: 1280, height: 720))!
    if case .ok(let validTarget) = ScrollCapturePrecheck.validate(selectionPixels: okPx, display: disp1280, usableFrame: disp1280.frame) {
        precondition(validTarget.appKitScreenRect == CGRect(x: 120, y: 100, width: 1000, height: 500))
    } else {
        preconditionFailure("Expected ScrollCapturePrecheck pass for (120,100,1000,500)")
    }
    if case .rejected = ScrollCapturePrecheck.validate(selectionPixels: CGRect(x: 100, y: 100, width: 32, height: 32), display: disp1280, usableFrame: disp1280.frame) {
        // Expected < 64 px refusal.
    } else {
        preconditionFailure("Expected ScrollCapturePrecheck failure for < 64 px selection")
    }

    // 3. Verify RegionTarget alignment on a 2x Retina display.
    let spec = try DesktopLayout.normalize([
        DesktopLayout.RawScreen(
            id: 1,
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            uprightWidth: 5120,
            uprightHeight: 2880,
            rotationDegrees: 0
        )
    ])[0]
    let display = Display(id: 1, size: spec.nativePixels, frame: spec.appKitFrame, spec: spec, totalDisplays: 1)
    let target = try ScreenCapture.RegionTarget.make(
        display: display,
        selectionPixels: CGRect(x: 601, y: 241, width: 1280, height: 960)
    )
    precondition(target.sourceRectPoints.integral == target.sourceRectPoints)
    precondition(target.pixelSize.width == Int(target.sourceRectPoints.width * 2))
    precondition(target.pixelSize.height == Int(target.sourceRectPoints.height * 2))

    // 4. End-to-end Swift Bridge scroll stitch with sticky header/footer, scrollbar, save .capart, reopen, and negative cases.
    let bridge = try Bridge()
    defer { try! bridge.close() }
    let width = 128
    let viewH = 100
    let docH = 240
    let doc = makeSyntheticScrollDocument(width: width, height: docH)

    let t1 = try bridge.begin(1, epoch: 1)
    try bridge.scrollStart(t1, width: width, height: viewH, color: .verifiedSrgb, minOverlapRows: 20)
    for (i, off) in [0, 35, 35, 70, 105, 140].enumerated() {
        let frame = sliceScrollFrame(doc, width: width, offsetY: off, viewHeight: viewH,
                                     stickyTop: 14, stickyBottom: 12, scrollbarY: 16 + i * 10)
        let info = try bridge.scrollFeed(t1, rgba: frame, width: width, height: viewH)
        if i == 0 { precondition(info.step == .started) }
        else if i == 2 { precondition(info.step == .unchanged) }
        else { precondition(info.step == .appended && info.stickyTopPx == 14 && info.stickyBottomPx == 12) }
    }
    let beforePreview = capture_budget_used()
    do {
        let thumb = try bridge.scrollThumbnail(t1)
        precondition(thumb.count == 64 * 48 * 4 && thumb[(24 * 64 + 32) * 4 + 3] == 255)
        withExtendedLifetime(thumb) {
            precondition(capture_budget_used() == beforePreview + 64 * 48 * 4)
        }
    }
    precondition(capture_budget_used() == beforePreview)
    let finished = try bridge.scrollFinish(t1)
    precondition(finished.completedSegments == 1 && finished.activeHeight == docH)
    try bridge.end(t1)

    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sightparcel-swift-scroll-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let capartURL = tmpDir.appendingPathComponent("stitched.capart")

    let t2 = try bridge.begin(2, epoch: 1)
    let popped = try bridge.scrollPopSegment(t2)
    precondition(popped.activeWidth == width && popped.activeHeight == docH && popped.completedSegments == 0)
    try bridge.saveScroll(t2, to: capartURL)
    try bridge.end(t2)

    // Reopen saved scroll-1 .capart in editor and verify rendered dimensions.
    do {
        let t3 = try bridge.begin(3, epoch: 1)
        try bridge.openDocument(t3, capartURL)
        let edFrame = try bridge.preview(t3)
        precondition(edFrame.size.width == width && edFrame.size.height == docH)
        try bridge.end(t3)
        try bridge.closeDocument()
    }

    // 5. Verify segmentation rollover and per-segment ticket cancellation.
    let t4 = try bridge.begin(4, epoch: 1)
    try bridge.scrollStart(t4, width: width, height: viewH, color: .convertedToSrgb,
                           minOverlapRows: 20, maxSegmentRows: 150)
    _ = try bridge.scrollFeed(t4, rgba: sliceScrollFrame(doc, width: width, offsetY: 0, viewHeight: viewH),
                              width: width, height: viewH)
    _ = try bridge.scrollFeed(t4, rgba: sliceScrollFrame(doc, width: width, offsetY: 40, viewHeight: viewH),
                              width: width, height: viewH)
    let split = try bridge.scrollFeed(t4, rgba: sliceScrollFrame(doc, width: width, offsetY: 80, viewHeight: viewH),
                                      width: width, height: viewH)
    precondition(split.step == .segmentSplit && split.completedSegments == 1)
    let fin2 = try bridge.scrollFinish(t4)
    precondition(fin2.completedSegments == 2)
    try bridge.end(t4)

    let t5 = try bridge.begin(5, epoch: 1)
    let seg0 = try bridge.scrollPopSegment(t5)
    precondition(seg0.completedSegments == 1)
    try bridge.prepare(t5)
    let seg0Png = tmpDir.appendingPathComponent("seg0.png")
    try bridge.save(t5, to: seg0Png)
    try bridge.end(t5)

    let t6 = try bridge.begin(6, epoch: 1)
    let seg1 = try bridge.scrollPopSegment(t6)
    precondition(seg1.completedSegments == 0)
    precondition(t6.cancel())
    do {
        try bridge.prepare(t6)
        preconditionFailure("Cancelled segment should not prepare")
    } catch {
        precondition((error as? CaptureFailure)?.code == Int32(SP_CANCELLED))
    }
    try bridge.end(t6)
    precondition(FileManager.default.fileExists(atPath: seg0Png.path))

    // 6. Verify reverse scroll and periodic ambiguity fail closed.
    let t7 = try bridge.begin(7, epoch: 1)
    try bridge.scrollStart(t7, width: width, height: viewH, color: .verifiedSrgb, minOverlapRows: 20)
    _ = try bridge.scrollFeed(t7, rgba: sliceScrollFrame(doc, width: width, offsetY: 60, viewHeight: viewH),
                              width: width, height: viewH)
    do {
        _ = try bridge.scrollFeed(t7, rgba: sliceScrollFrame(doc, width: width, offsetY: 20, viewHeight: viewH),
                                  width: width, height: viewH)
        preconditionFailure("Reverse scroll must fail")
    } catch {
        precondition((error as? CaptureFailure)?.code == Int32(SP_STITCH_REVERSE))
    }
    do {
        _ = try bridge.scrollFinish(t7)
        preconditionFailure("Faulted scroll must refuse finish")
    } catch {
        precondition((error as? CaptureFailure)?.code == Int32(SP_STITCH_REVERSE))
    }
    try bridge.end(t7)
    try bridge.scrollClose()

    // Periodic pattern with period 32 and zero break rows -> SP_STITCH_AMBIGUOUS.
    var periodic = Data(count: width * 200 * 4)
    periodic.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
        for y in 0..<200 {
            let v = (y % 32) * 7
            let r = UInt8(v & 0xFF)
            let g = UInt8((v + 40) & 0xFF)
            for x in 0..<width {
                let i = (y * width + x) * 4
                raw[i] = r
                raw[i + 1] = g
                raw[i + 2] = 180
                raw[i + 3] = 255
            }
        }
    }
    let t8 = try bridge.begin(8, epoch: 1)
    try bridge.scrollStart(t8, width: width, height: viewH, color: .verifiedSrgb, minOverlapRows: 20)
    _ = try bridge.scrollFeed(t8, rgba: sliceScrollFrame(periodic, width: width, offsetY: 0, viewHeight: viewH),
                              width: width, height: viewH)
    do {
        _ = try bridge.scrollFeed(t8, rgba: sliceScrollFrame(periodic, width: width, offsetY: 24, viewHeight: viewH),
                                  width: width, height: viewH)
        preconditionFailure("Periodic rows must fail with SP_STITCH_AMBIGUOUS")
    } catch {
        precondition((error as? CaptureFailure)?.code == Int32(SP_STITCH_AMBIGUOUS))
    }
    try bridge.end(t8)
    try bridge.scrollClose()

    // A live handoff consumes the stitched selection directly, without
    // round-tripping through PNG or reading the clipboard.
    func stitchedTicket(_ generation: UInt64) throws -> Ticket {
        let source = try bridge.begin(generation, epoch: 1)
        try bridge.scrollStart(source, width: width, height: viewH, color: .verifiedSrgb)
        for offset in [0, 40] {
            let slice = sliceScrollFrame(doc, width: width, offsetY: offset, viewHeight: viewH)
            _ = try bridge.scrollFeed(source, rgba: slice, width: width, height: viewH)
        }
        _ = try bridge.scrollFinish(source)
        try bridge.end(source)
        let out = try bridge.begin(generation + 1, epoch: 1)
        _ = try bridge.scrollPopSegment(out)
        return out
    }
    do {
        let handoff = try stitchedTicket(9)
        try bridge.startEditing(handoff, assumed: false)
        let review = try bridge.preview(handoff)
        precondition(review.size.height == 140 && review.pixels == doc.prefix(width * 140 * 4))
        let edited = tmpDir.appendingPathComponent("edited.capart")
        try bridge.writeDocument(handoff, to: edited, version: review.version, share: false)
        try bridge.end(handoff)
        try bridge.closeDocument()
        let json = try Data(contentsOf: edited.appendingPathComponent("manifest.json"))
        let manifest = try JSONSerialization.jsonObject(with: json) as? [String: Any]
        precondition(manifest?["required_features"] as? [String] == ["scroll-1"])
    }
    do {
        let handoff = try stitchedTicket(11)
        let pin = try bridge.pinFromIngest(handoff, originX: 13, originY: 37, assumed: false)
        try bridge.end(handoff)
        precondition(pin.size.height == 140 && pin.size.width == width)
        let pixels = try bridge.pinRgba(pin.pinId, expectedBytes: pin.rgbaLen)
        precondition(pixels == doc.prefix(width * 140 * 4))
        try bridge.closePin(pin.pinId)
    }
    // 7. UX06: regular vs compact control layout, strip viewport geometry, cumulative/segment text.
    let compactScreen = CGRect(x: 0, y: 0, width: 800, height: 600)
    let compactSelection = CGRect(x: 320, y: 180, width: 160, height: 240)
    let compactLayout = ScrollControlPanel.layout(for: compactSelection, within: compactScreen)
    precondition(compactLayout != nil && compactLayout!.compact)
    let regularLayout = ScrollControlPanel.layout(for: selection, within: screen)
    precondition(regularLayout != nil && !regularLayout!.compact)
    precondition(ScrollControlPanel.placement(for: compactSelection, within: compactScreen, size: ScrollControlPanel.panelSize) == nil)
    let compactSpec = try DesktopLayout.normalize([
        DesktopLayout.RawScreen(
            id: 11,
            appKitFrame: CGRect(x: 0, y: 0, width: 800, height: 600),
            uprightWidth: 1600, uprightHeight: 1200, rotationDegrees: 0
        )
    ])[0]
    let compactDisplay = Display(id: 11, size: compactSpec.nativePixels,
                                 frame: compactSpec.appKitFrame, spec: compactSpec, totalDisplays: 1)
    if case .ok(let compactTarget) = ScrollCapturePrecheck.validate(
        selectionPixels: CGRect(x: 640, y: 360, width: 320, height: 480),
        display: compactDisplay, usableFrame: compactDisplay.frame
    ) {
        precondition(compactTarget.appKitScreenRect == compactSelection)
    } else {
        preconditionFailure("Expected compact scroll precheck pass")
    }

    for lang in AppLanguage.allCases {
        L10n.withLanguage(lang) {
            var acted: ScrollOutputAction?
            var cancelledCount = 0
            guard let panel = ScrollControlPanel(
                selectionScreenRect: compactSelection, screenFrame: compactScreen,
                onAction: { acted = $0 }, onCancel: { cancelledCount += 1 }
            ) else { preconditionFailure("compact control panel must fit") }
            precondition(panel.isCompactLayout)
            precondition(compactScreen.insetBy(dx: 8, dy: 8).contains(panel.frame))
            precondition(!panel.frame.intersects(compactSelection))
            precondition(!panel.reviewButton.isEnabled)
            let sampleThumb = Data(repeating: 200, count: 64 * 48 * 4)
            panel.update(frames: 6, width: 1280, height: 1960, segments: 0, assumed: false,
                         totalHeight: 1960, viewportHeight: 960, minOverlapRows: 240)
            panel.updatePreview(sampleThumb)
            precondition(panel.totalSegmentsDisplayed == 1 && panel.cumulativeHeightDisplayed == 1960)
            precondition(panel.viewportHeightDisplayed == 960 && panel.minOverlapDisplayed == 240)
            precondition(panel.stripView.thumbnailData == sampleThumb)
            let bounds = CGRect(x: 0, y: 0, width: 18, height: 38)
            let band = panel.stripView.viewportBand(for: bounds)
            precondition(band.minY == 1 && band.height > 3 && band.height < bounds.height * 0.75)
            if lang == .zhHans {
                precondition(panel.statusText.contains("1280×1960"))
                precondition(panel.statusText.contains("视口 1280×960"))
                precondition(panel.statusText.contains("放弃未保存"))
                precondition(panel.cancelButtonTitle == "取消长截图")
                precondition(panel.reviewButton.baseLabel == "完成…")
            } else {
                precondition(panel.statusText.contains("1280×1960"))
                precondition(panel.statusText.contains("Viewport 1280×960"))
                precondition(panel.statusText.lowercased().contains("unsaved"))
                precondition(panel.cancelButtonTitle == "Cancel Scroll")
                precondition(panel.reviewButton.baseLabel == "Complete…")
            }
            panel.update(frames: 9, width: 1280, height: 980, segments: 1, assumed: false,
                         totalHeight: 2920, viewportHeight: 960, minOverlapRows: 240)
            precondition(panel.totalSegmentsDisplayed == 2 && panel.cumulativeHeightDisplayed == 2920)
            precondition(panel.stripView.completedSegments == 1)
            if lang == .zhHans {
                precondition(panel.statusText.contains("2 段"))
                precondition(panel.statusText.contains("相邻重叠 ≥ 240 px"))
            } else {
                precondition(panel.statusText.contains("2 part(s)"))
                precondition(panel.statusText.contains("Overlap ≥ 240 px"))
            }
            panel.setControlsEnabled(true, single: false)
            precondition(panel.reviewButton.isEnabled)
            panel.reviewButton.performClick(nil)
            precondition(acted == .review)
            panel.detach()
            precondition(panel.stripView.thumbnailData == nil)
        }
    }

    // 8. UX06: bounded review panel metadata, multi-part availability and preview release.
    for lang in AppLanguage.allCases {
        L10n.withLanguage(lang) {
            let previewPixels = Data(repeating: 255, count: 40 * 60 * 4)
            let singleInfo = ScrollReviewInfo(
                totalSegments: 1, segmentIndex: 1, width: 1280, height: 1960,
                totalHeight: 1960, viewportHeight: 960, minOverlapRows: 240,
                assumedSRGB: false, confidenceBp: 9900
            )
            let singlePreview = ScrollReviewPreview(
                sourceWidth: 1280, sourceHeight: 1960, width: 40, height: 60, rgba: previewPixels
            )
            var reviewAction: ScrollOutputAction?
            var cancels = 0
            guard let singlePanel = ScrollReviewPanel(
                info: singleInfo, preview: singlePreview, selectionRect: selection,
                anchor: CGRect(x: 100, y: 100, width: 120, height: 56), screenFrame: screen,
                onAction: { reviewAction = $0 }, onCancel: { cancels += 1 }
            ) else { preconditionFailure("review panel must fit") }
            precondition(screen.insetBy(dx: 8, dy: 8).contains(singlePanel.frame))
            precondition(singlePanel.frame.width <= ScrollReviewPanel.preferredWidth)
            precondition(singlePanel.frame.height <= 500)
            precondition(singlePanel.previewPixelSize == (try! PixelSize(40, 60)))
            precondition(singlePanel.hasPreview && singlePanel.previewByteCount == previewPixels.count)
            precondition(singlePanel.copyButton.isEnabled && singlePanel.editButton.isEnabled && singlePanel.pinButton.isEnabled)
            precondition(singlePanel.overlapLabel.isHidden)
            precondition(singlePanel.dimensionsLabel.stringValue.contains("1280 × 1960"))
            precondition(singlePanel.viewportLabel.stringValue.contains("1280 × 960"))
            precondition(singlePanel.segmentsLabel.stringValue.contains("1"))
            singlePanel.savePngButton.performClick(nil)
            precondition(reviewAction == .savePng)
            singlePanel.detach()
            precondition(!singlePanel.hasPreview && singlePanel.previewByteCount == 0)
        }
    }
    L10n.withLanguage(.zhHans) {
        let multiInfo = ScrollReviewInfo(
            totalSegments: 2, segmentIndex: 1, width: 1280, height: 980,
            totalHeight: 2920, viewportHeight: 960, minOverlapRows: 240,
            assumedSRGB: true, confidenceBp: 9800
        )
        let preview = ScrollReviewPreview(
            sourceWidth: 1280, sourceHeight: 980, width: 40, height: 40,
            rgba: Data(repeating: 120, count: 40 * 40 * 4)
        )
        var action: ScrollOutputAction?
        guard let panel = ScrollReviewPanel(
            info: multiInfo, preview: preview, selectionRect: selection,
            anchor: nil, screenFrame: screen, onAction: { action = $0 }, onCancel: {}
        ) else { preconditionFailure("multi review panel must fit") }
        precondition(!panel.copyButton.isEnabled && !panel.editButton.isEnabled && !panel.pinButton.isEnabled)
        precondition(panel.savePngButton.isEnabled && panel.saveCapartButton.isEnabled)
        precondition(!panel.overlapLabel.isHidden && panel.overlapLabel.stringValue.contains("240"))
        precondition(panel.segmentsLabel.stringValue.contains("1 / 2"))
        precondition(panel.noteLabel.stringValue.contains("多段"))
        panel.saveCapartButton.performClick(nil)
        precondition(action == .saveCapart)
        panel.detach()
    }

    // 9. UX06: bounded Rust preview keeps the held segment ticket usable and releases ledger bytes.
    do {
        let t10 = try bridge.begin(20, epoch: 1)
        try bridge.scrollStart(t10, width: width, height: viewH, color: .verifiedSrgb, minOverlapRows: 20)
        for offset in [0, 40] {
            _ = try bridge.scrollFeed(t10, rgba: sliceScrollFrame(doc, width: width, offsetY: offset, viewHeight: viewH),
                                      width: width, height: viewH)
        }
        _ = try bridge.scrollFinish(t10)
        try bridge.end(t10)
        let t11 = try bridge.begin(21, epoch: 1)
        let seg = try bridge.scrollPopSegment(t11)
        let beforePreview = capture_budget_used()
        var preview: ScrollReviewPreview? = try bridge.scrollPreview(
            t11, width: seg.activeWidth, height: seg.activeHeight, maxWidth: 64, maxHeight: 64
        )
        precondition(preview!.width <= 64 && preview!.height <= 64)
        precondition(preview!.sourceWidth == width && preview!.sourceHeight == seg.activeHeight)
        precondition(preview!.rgba.count == preview!.width * preview!.height * 4)
        precondition(capture_budget_used() > beforePreview)
        let previewURL = tmpDir.appendingPathComponent("preview-then-save.png")
        try bridge.prepare(t11)
        try bridge.save(t11, to: previewURL)
        try bridge.end(t11)
        preview = nil
        precondition(capture_budget_used() == 0)
        precondition(FileManager.default.fileExists(atPath: previewURL.path))
    }

    // 10. UX06: failure reasons and status strings stay distinct and single-language.
    for lang in AppLanguage.allCases {
        L10n.withLanguage(lang) {
            let reasons = [
                L10n.ffiError(Int32(SP_STITCH_NO_OVERLAP)),
                L10n.ffiError(Int32(SP_STITCH_REVERSE)),
                L10n.ffiError(Int32(SP_STITCH_AMBIGUOUS)),
                L10n.ffiError(Int32(SP_STITCH_LOW_CONFIDENCE)),
                L10n.scrollLimitReached,
            ]
            precondition(Set(reasons).count == reasons.count)
            let status = L10n.scrollProgressStatus(
                frames: 6, width: 1280, height: 1960, segments: 1, assumed: false,
                totalHeight: 2920, viewportHeight: 960, minOverlapRows: 240
            )
            if lang == .en {
                precondition(reasons.allSatisfy { !$0.isEmpty })
                precondition(status.contains("2920") && status.contains("2 part(s)")
                             && status.contains("Overlap ≥ 240 px"))
                precondition(L10n.scrollSaveMessage(isCapart: false, totalSegments: 2, minOverlapRows: 240)
                    .contains("-part-1"))
                precondition(L10n.scrollPartialSaveSummary(committed: 1, total: 2, reason: "x", minOverlapRows: 240)
                    .contains("Saved parts 1–1") && L10n.scrollPartialSaveSummary(committed: 1, total: 2, reason: "x", minOverlapRows: 240).contains("Parts 2–2 not saved"))
            } else {
                precondition(status.contains("2920") && status.contains("2 段")
                             && status.contains("相邻重叠 ≥ 240 px"))
                precondition(L10n.scrollSaveMessage(isCapart: false, totalSegments: 2, minOverlapRows: 240)
                    .contains("-part-1"))
                precondition(L10n.scrollPartialSaveSummary(committed: 1, total: 2, reason: "x", minOverlapRows: 240)
                    .contains("已保存第 1–1 段") && L10n.scrollPartialSaveSummary(committed: 1, total: 2, reason: "x", minOverlapRows: 240).contains("第 2–2 段未保存"))
            }
        }
    }

    do {
        var thumb: Data? = try allocatedBytes(64 * 48 * 4)
        let panel = ScrollControlPanel(
            selectionScreenRect: selection, screenFrame: screen,
            onAction: { _ in }, onCancel: {}
        )!
        panel.update(frames: 1, width: 64, height: 48, segments: 0, assumed: false)
        panel.updatePreview(thumb!)
        precondition(capture_budget_used() == 64 * 48 * 4)
        panel.detach()
        thumb = nil
        precondition(capture_budget_used() == 0)
    }

    precondition(capture_budget_used() == 0)
    print("Swift scroll border, control placement, stitch, segmentation, .capart and refusal checks passed")
}
