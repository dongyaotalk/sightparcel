import Foundation

enum PinDoubleClickAction: String, CaseIterable {
    case close
    case reEdit
    case resetZoom
}

struct PinSnapshot: Equatable {
    let pinId: UInt64
    let sourceId: UInt64
    let size: PixelSize
    let originX: Int64
    let originY: Int64
    let panX: Int64
    let panY: Int64
    let viewportW: Int
    let viewportH: Int
    let zoomBp: UInt32
    let opacity: UInt8
    let visible: Bool
    let assumedSRGB: Bool
    let rgbaLen: Int
    let textState: TextPinState?

    init(_ raw: CapturePinInfo) throws {
        let size = try PixelSize(Int(raw.width), Int(raw.height))
        guard raw.rgba_len == UInt64(size.bytes),
              raw.viewport_w > 0, raw.viewport_h > 0,
              raw.opacity >= 16, raw.opacity <= 255 else { throw CaptureFailure(Int32(SP_INVALID)) }
        self.pinId = raw.pin_id
        self.sourceId = raw.source_id
        self.size = size
        self.originX = raw.origin_x
        self.originY = raw.origin_y
        self.panX = raw.pan_x
        self.panY = raw.pan_y
        self.viewportW = Int(raw.viewport_w)
        self.viewportH = Int(raw.viewport_h)
        self.zoomBp = raw.zoom_bp
        self.opacity = UInt8(raw.opacity)
        self.visible = raw.visible != 0
        self.assumedSRGB = raw.assumed_srgb != 0
        self.rgbaLen = Int(raw.rgba_len)
        self.textState = nil
    }
}

extension PinSnapshot {
    init(textState: TextPinState) {
        let size = try! PixelSize(1, 1)
        self.init(pinId: textState.pinId, sourceId: 0, size: size,
                  originX: textState.originX, originY: textState.originY,
                  panX: 0, panY: 0, viewportW: 1, viewportH: 1,
                  zoomBp: textState.zoomBp, opacity: textState.opacity,
                  visible: textState.visible, assumedSRGB: false, rgbaLen: 0,
                  textState: textState)
    }
}

extension PinSnapshot {
    init(pinId: UInt64, sourceId: UInt64, size: PixelSize,
         originX: Int64, originY: Int64, panX: Int64, panY: Int64,
         viewportW: Int, viewportH: Int, zoomBp: UInt32, opacity: UInt8,
         visible: Bool, assumedSRGB: Bool, rgbaLen: Int, textState: TextPinState? = nil) {
        self.pinId = pinId; self.sourceId = sourceId; self.size = size
        self.originX = originX; self.originY = originY; self.panX = panX; self.panY = panY
        self.viewportW = viewportW; self.viewportH = viewportH; self.zoomBp = zoomBp
        self.opacity = opacity; self.visible = visible; self.assumedSRGB = assumedSRGB
        self.rgbaLen = rgbaLen; self.textState = textState
    }
}

struct PinCounts: Equatable {
    let pins: Int
    let sources: Int
    let pinnedBytes: UInt64
}

extension Bridge {
    func pinFromIngest(_ t: Ticket, originX: Int64, originY: Int64,
                       initialFitBp: UInt32 = 0, assumed: Bool) throws -> PinSnapshot {
        var info = CapturePinInfo()
        try checked(capture_pin_from_ingest(
            session, t.raw, t.generation, originX, originY, initialFitBp,
            assumed ? 1 : 0, UInt32(MemoryLayout<CapturePinInfo>.size), &info))
        return try PinSnapshot(info)
    }

    func pinFromEditor(_ t: Ticket, version: UInt64, replacePinId: UInt64 = 0,
                       originX: Int64 = 0, originY: Int64 = 0,
                       initialFitBp: UInt32 = 0) throws -> PinSnapshot {
        var info = CapturePinInfo()
        try checked(capture_pin_from_editor(
            session, t.raw, t.generation, version, replacePinId, originX, originY,
            initialFitBp, UInt32(MemoryLayout<CapturePinInfo>.size), &info))
        return try PinSnapshot(info)
    }

    func duplicatePin(_ pinId: UInt64, originX: Int64, originY: Int64) throws -> PinSnapshot {
        var info = CapturePinInfo()
        try checked(capture_pin_duplicate(
            session, pinId, originX, originY, UInt32(MemoryLayout<CapturePinInfo>.size), &info))
        return try PinSnapshot(info)
    }

    func pinInfo(_ pinId: UInt64) throws -> PinSnapshot {
        var info = CapturePinInfo()
        try checked(capture_pin_info(
            session, pinId, UInt32(MemoryLayout<CapturePinInfo>.size), &info))
        return try PinSnapshot(info)
    }

    func pinCounts() throws -> PinCounts {
        var pins: UInt32 = 0
        var sources: UInt32 = 0
        var bytes: UInt64 = 0
        try checked(capture_pin_counts(session, &pins, &sources, &bytes))
        return PinCounts(pins: Int(pins), sources: Int(sources), pinnedBytes: bytes)
    }

    // A replacement cannot be rolled back once the old Rust source is gone.
    // Build the display from the verified, already leased editor bytes first.
    func pinReviewed(_ t: Ticket, frame: EditorFrame, replaceId: UInt64,
                     originX: Int64, originY: Int64) throws -> (PinSnapshot, SharedPinImage) {
        try verifyPreview(t, frame)
        let image = try SharedPinImage(size: frame.size, pixels: frame.pixels)
        let snap = try pinFromEditor(t, version: frame.version, replacePinId: replaceId,
                                     originX: originX, originY: originY)
        return (snap, image)
    }

    func pinImage(_ snap: PinSnapshot) throws -> SharedPinImage {
        let pixels = try pinRgba(snap.pinId, expectedBytes: snap.rgbaLen)
        return try SharedPinImage(size: snap.size, pixels: pixels)
    }

    // Ingestion consumes the compact source. If the display lease or image
    // fails, retire only this new pin before returning to the main thread.
    func imageForNewPin(_ snap: PinSnapshot) throws -> SharedPinImage {
        do { return try pinImage(snap) }
        catch {
            try closePin(snap.pinId)
            throw error
        }
    }

    func pinRgba(_ pinId: UInt64, expectedBytes: Int) throws -> Data {
        var data = try allocatedBytes(expectedBytes)
        var count: UInt64 = 0
        try data.withUnsafeMutableBytes {
            try checked(capture_pin_copy_rgba(
                session, pinId, $0.bindMemory(to: UInt8.self).baseAddress,
                UInt64($0.count), &count))
        }
        guard count == UInt64(expectedBytes) else { throw CaptureFailure(Int32(SP_CAPACITY)) }
        return data
    }

    func updatePinView(_ pinId: UInt64, command: Int, u0: UInt32 = 0, u1: UInt32 = 0,
                       i0: Int64 = 0, i1: Int64 = 0) throws -> PinSnapshot {
        var op = CapturePinViewOp(
            abi_major: CAPTURE_MAJOR, abi_minor: CAPTURE_MINOR,
            struct_size: UInt32(MemoryLayout<CapturePinViewOp>.size),
            command: UInt32(command), u0: u0, u1: u1, i0: i0, i1: i1, pin_id: pinId)
        var info = CapturePinInfo()
        try checked(capture_pin_view(
            session, &op, UInt32(MemoryLayout<CapturePinInfo>.size), &info))
        return try PinSnapshot(info)
    }

    func preparePinPng(_ t: Ticket, pinId: UInt64) throws {
        try checked(capture_pin_prepare_png(session, t.raw, t.generation, pinId))
    }

    func reeditPin(_ t: Ticket, pinId: UInt64, closePin: Bool) throws {
        try checked(capture_pin_reedit(session, t.raw, t.generation, pinId, closePin ? 1 : 0))
    }

    func closePin(_ pinId: UInt64) throws {
        try checked(capture_pin_close(session, pinId))
    }

    func closeAllPins() throws {
        try checked(capture_pin_close_all(session))
    }
}
