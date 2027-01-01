import Foundation

struct CaptureFailure: LocalizedError {
    let code: Int32
    init(_ code: Int32) { self.code = code }

    var errorDescription: String? {
        switch Int(code) {
        case SP_CANCELLED: return "Capture cancelled."
        case SP_STALE: return "This selection is no longer current."
        case SP_CLEARED: return "Copy failed after the clipboard was cleared."
        case SP_LIMIT: return "Memory or drawing limit reached. Try a smaller area or a shorter stroke."
        case SP_EXISTS: return "The file already exists. Choose a new name."
        case SP_INVALID: return "Check the drawing or path. Save outside existing .capart folders."
        case SP_CODEC: return "This image or editable copy is damaged or unsupported."
        case SP_IO: return "Check access and choose a local folder that supports new files."
        case SP_BUSY: return "Finish the current capture first."
        case SP_PANIC: return "The capture worker stopped. Quit and reopen SightParcel."
        case SP_COLOR: return "Exact HEX/RGB sampling requires an opaque, verified sRGB or converted SDR pixel."
        case SP_RESAMPLE: return "Mixed-scale displays require explicit nearest-neighbor resampling."
        case SP_TIMING: return "Cross-display timestamps could not prove a synchronized snapshot. Select within one display."
        case SP_STITCH_NO_OVERLAP: return "Scrolling stopped: no valid vertical overlap found (scroll more slowly)."
        case SP_STITCH_AMBIGUOUS: return "Scrolling stopped: repeated pattern produced ambiguous overlap."
        case SP_STITCH_REVERSE: return "Scrolling stopped: upward scrolling is unsupported; scroll downward only."
        case SP_STITCH_LOW_CONFIDENCE: return "Scrolling stopped: overlap pixels changed (animation or tearing detected)."
        case SP_STITCH_FLAT: return "Scrolling stopped: region lacks enough distinct rows to verify offset."
        default: return "The capture could not be processed (code \(code))."
        }
    }
}

func checked(_ code: Int32) throws {
    if code != 0 { throw CaptureFailure(code) }
}

final class Lease {
    private let raw: OpaquePointer

    init(_ count: Int) throws {
        guard count > 0 else { throw CaptureFailure(1) }
        var pointer: OpaquePointer?
        try checked(capture_reserve(UInt64(count), &pointer))
        raw = pointer!
    }

    deinit { _ = capture_release(raw) }
}

// The lease follows all copies of the Data backing store, including handoff
// from the dedicated worker to the main thread.
func allocatedBytes(_ count: Int) throws -> Data {
    let lease = try Lease(count)
    guard let bytes = calloc(count, 1) else { throw CaptureFailure(7) }
    return Data(bytesNoCopy: bytes, count: count, deallocator: .custom { ptr, _ in
        free(ptr)
        withExtendedLifetime(lease) {}
    })
}

final class Ticket: @unchecked Sendable {
    let raw: OpaquePointer
    let generation: UInt64
    let epoch: UInt64
    private let lock = NSLock()
    private var stopped = false

    init(_ raw: OpaquePointer, _ generation: UInt64, epoch: UInt64) {
        self.raw = raw
        self.generation = generation
        self.epoch = epoch
    }

    @discardableResult
    func cancel() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if capture_cancel_token_request(raw) != 0 { return false }
        stopped = true
        return true
    }

    func check() throws {
        lock.lock()
        defer { lock.unlock() }
        if stopped { throw CaptureFailure(6) }
    }

    // Swift ARC keeps this owned token reference alive through all shared calls.
    deinit { _ = capture_cancel_token_release(raw) }
}

final class Bridge {
    private(set) var session: OpaquePointer?
    private(set) var owner = pthread_mach_thread_np(pthread_self())

    init() throws {
        guard capture_api_version() == (CAPTURE_MAJOR << 16 | CAPTURE_MINOR) else {
            throw CaptureFailure(Int32(SP_VERSION))
        }
        try checked(capture_session_new(CAPTURE_MAJOR, CAPTURE_MINOR,
                                        UInt32(MemoryLayout<CaptureInput>.size), &session))
    }

    func begin(_ generation: UInt64, epoch: UInt64) throws -> Ticket {
        var pointer: OpaquePointer?
        try checked(capture_cancel_token_new(session, generation, epoch, &pointer))
        return Ticket(pointer!, generation, epoch: epoch)
    }

    func ingest(_ ticket: Ticket, rgba: Data, width: Int, height: Int) throws {
        let size = try PixelSize(width, height)
        guard rgba.count == size.bytes else { throw CaptureFailure(Int32(SP_INVALID)) }
        var desc = CaptureInput(abi_major: CAPTURE_MAJOR, abi_minor: CAPTURE_MINOR,
            struct_size: UInt32(MemoryLayout<CaptureInput>.size),
            width: UInt32(width), height: UInt32(height), reserved: 0,
            generation: ticket.generation, stride: UInt64(size.stride), len: UInt64(rgba.count))
        try rgba.withUnsafeBytes { bytes in
            try checked(capture_session_ingest_rgba(session, ticket.raw, &desc,
                                                    bytes.bindMemory(to: UInt8.self).baseAddress))
        }
    }

    func prepare(_ ticket: Ticket) throws {
        try checked(capture_prepare_png(session, ticket.raw, ticket.generation))
    }

    func png(_ ticket: Ticket) throws -> Data {
        var count: UInt64 = 0
        try checked(capture_result_size(session, ticket.raw, ticket.generation, &count))
        guard let n = Int(exactly: count) else { throw CaptureFailure(7) }
        var data = try allocatedBytes(n)
        try data.withUnsafeMutableBytes { bytes in
            try checked(capture_result_copy_png(session, ticket.raw, ticket.generation,
                bytes.bindMemory(to: UInt8.self).baseAddress, UInt64(n), &count))
        }
        guard n == count else { throw CaptureFailure(8) }
        return data
    }

    func save(_ ticket: Ticket, to url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { throw CaptureFailure(1) }
        let bytes = Array(url.path.utf8)
        try bytes.withUnsafeBufferPointer {
            try checked(capture_save_png_new(session, ticket.raw, ticket.generation,
                                             $0.baseAddress, UInt64($0.count)))
        }
    }

    func end(_ ticket: Ticket) throws {
        try checked(capture_session_end(session, ticket.raw, ticket.generation))
    }

    func close() throws {
        guard let raw = session else { return }
        let status = capture_session_close(raw)
        if status != SP_PANIC { try checked(status) }
        try checked(capture_session_free(raw))
        session = nil
        try checked(status)
    }
}
