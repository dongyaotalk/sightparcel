import Foundation

enum ScrollStepKind: UInt32 {
    case started = 1
    case unchanged = 2
    case appended = 3
    case segmentSplit = 4
}

struct ScrollProgress: Equatable {
    let activeRgbaLen: UInt64
    let stepKind: UInt32
    let activeWidth: Int
    let activeHeight: Int
    let deltaRows: Int
    let framesMerged: Int
    let completedSegments: Int
    let stickyTopPx: Int
    let stickyBottomPx: Int
    let confidenceBp: Int
    let minConfidenceBp: Int

    init(_ raw: CaptureScrollInfo) {
        activeRgbaLen = raw.active_rgba_len
        stepKind = raw.step_kind
        activeWidth = Int(raw.active_width)
        activeHeight = Int(raw.active_height)
        deltaRows = Int(raw.delta_rows)
        framesMerged = Int(raw.frames_merged)
        completedSegments = Int(raw.completed_segments)
        stickyTopPx = Int(raw.sticky_top_px)
        stickyBottomPx = Int(raw.sticky_bottom_px)
        confidenceBp = Int(raw.confidence_bp)
        minConfidenceBp = Int(raw.min_confidence_bp)
    }

    var step: ScrollStepKind? { ScrollStepKind(rawValue: stepKind) }
}

extension Bridge {
    func scrollStart(
        _ ticket: Ticket,
        width: Int,
        height: Int,
        color: DisplayColor,
        minOverlapRows: UInt32 = 0,
        maxSegmentRows: UInt32 = 0,
        minConfidenceBp: UInt32 = 0,
        frameWorkLimit: UInt64 = 0
    ) throws {
        let size = try PixelSize(width, height)
        var cfg = CaptureScrollConfig(
            abi_major: CAPTURE_MAJOR,
            abi_minor: CAPTURE_MINOR,
            struct_size: UInt32(MemoryLayout<CaptureScrollConfig>.size),
            width: UInt32(size.width),
            height: UInt32(size.height),
            color: color.rawValue,
            min_overlap_rows: minOverlapRows,
            max_segment_rows: maxSegmentRows,
            min_confidence_bp: minConfidenceBp,
            reserved: 0,
            generation: ticket.generation,
            frame_work_limit: frameWorkLimit
        )
        try checked(capture_scroll_start(session, ticket.raw, &cfg))
    }

    func scrollFeed(_ ticket: Ticket, rgba: Data, width: Int, height: Int) throws -> ScrollProgress {
        let size = try PixelSize(width, height)
        guard rgba.count == size.bytes else { throw CaptureFailure(Int32(SP_INVALID)) }
        var frame = CaptureScrollFrame(
            abi_major: CAPTURE_MAJOR,
            abi_minor: CAPTURE_MINOR,
            struct_size: UInt32(MemoryLayout<CaptureScrollFrame>.size),
            width: UInt32(size.width),
            height: UInt32(size.height),
            reserved: 0,
            generation: ticket.generation,
            stride: UInt64(size.stride),
            len: UInt64(rgba.count)
        )
        var info = CaptureScrollInfo()
        try rgba.withUnsafeBytes { bytes in
            try checked(capture_scroll_feed(
                session,
                ticket.raw,
                &frame,
                bytes.bindMemory(to: UInt8.self).baseAddress,
                UInt32(MemoryLayout<CaptureScrollInfo>.size),
                &info
            ))
        }
        return ScrollProgress(info)
    }

    func scrollFinish(_ ticket: Ticket) throws -> ScrollProgress {
        var info = CaptureScrollInfo()
        try checked(capture_scroll_finish(
            session,
            ticket.raw,
            ticket.generation,
            UInt32(MemoryLayout<CaptureScrollInfo>.size),
            &info
        ))
        return ScrollProgress(info)
    }

    func scrollPopSegment(_ ticket: Ticket) throws -> ScrollProgress {
        var info = CaptureScrollInfo()
        try checked(capture_scroll_pop_segment(
            session,
            ticket.raw,
            ticket.generation,
            UInt32(MemoryLayout<CaptureScrollInfo>.size),
            &info
        ))
        return ScrollProgress(info)
    }

    func saveScroll(_ ticket: Ticket, to url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else {
            throw CaptureFailure(Int32(SP_INVALID))
        }
        let bytes = Array(url.path.utf8)
        try bytes.withUnsafeBufferPointer {
            try checked(capture_save_scroll_new(
                session,
                ticket.raw,
                ticket.generation,
                $0.baseAddress,
                UInt64($0.count)
            ))
        }
    }

    func scrollClose() throws {
        try checked(capture_scroll_close(session))
    }
}

extension Bridge {
    func scrollThumbnail(_ ticket: Ticket) throws -> Data {
        var data = try allocatedBytes(64 * 48 * 4)
        try data.withUnsafeMutableBytes { raw in
            try checked(capture_scroll_thumbnail(session, ticket.raw, ticket.generation,
                raw.bindMemory(to: UInt8.self).baseAddress, UInt64(raw.count)))
        }
        return data
    }
}
