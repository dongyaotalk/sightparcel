import Foundation

enum DisplayColor: UInt32, Equatable {
    case verifiedSrgb = 0
    case convertedToSrgb = 1
    case assumedSrgb = 2
    case unknown = 3
}

enum FrameUpdateKind: UInt32, Equatable {
    case staticContent = 0
    case pointerExcluded = 1
    case pointerIncluded = 2
    case desktop = 3
    case unknown = 4
}

enum FrameStampKind: UInt32, Equatable {
    case none = 0
    case desktopPresent = 1
    case pointerMove = 2
}

enum TimingPolicyKind: Equatable {
    case staticOnly
    case presentSkew(UInt64)
    case acquisitionSpan(UInt64)

    var rawKind: UInt32 {
        switch self {
        case .staticOnly: return UInt32(SP_TIMING_STATIC_ONLY)
        case .presentSkew: return UInt32(SP_TIMING_PRESENT_SKEW)
        case .acquisitionSpan: return UInt32(SP_TIMING_ACQUISITION_SPAN)
        }
    }

    var toleranceUs: UInt64 {
        switch self {
        case .staticOnly: return 0
        case .presentSkew(let us), .acquisitionSpan(let us): return us
        }
    }
}

enum ColorSampleFormat: UInt32, Equatable {
    case hex = 0
    case rgb = 1
}

struct ComposedInfo: Equatable {
    let rgbaLen: Int
    let timingValueUs: UInt64
    let size: PixelSize
    let segmentCount: Int
    let resampled: Bool
    let color: DisplayColor
    let evidence: UInt32

    init(_ raw: CaptureComposeInfo) throws {
        let size = try PixelSize(Int(raw.width), Int(raw.height))
        guard raw.rgba_len == UInt64(size.bytes),
              let color = DisplayColor(rawValue: raw.color) else {
            throw CaptureFailure(Int32(SP_INVALID))
        }
        self.rgbaLen = Int(raw.rgba_len)
        self.timingValueUs = raw.timing_value_us
        self.size = size
        self.segmentCount = Int(raw.segment_count)
        self.resampled = raw.resampled != 0
        self.color = color
        self.evidence = raw.evidence
    }
}

extension Bridge {
    func stageDisplayFrame(
        _ ticket: Ticket,
        index: Int,
        rgba: Data,
        width: Int,
        height: Int,
        stride: Int? = nil,
        color: DisplayColor,
        startUs: UInt64,
        endUs: UInt64,
        update: FrameUpdateKind,
        stampKind: FrameStampKind = .none,
        stampUs: UInt64 = 0
    ) throws {
        let size = try PixelSize(width, height)
        let rowStride = stride ?? size.stride
        guard index >= 0, index < 32, rowStride >= size.stride, rgba.count >= size.bytes else {
            throw CaptureFailure(Int32(SP_INVALID))
        }
        var meta = CaptureFrameMeta(
            abi_major: CAPTURE_MAJOR,
            abi_minor: CAPTURE_MINOR,
            struct_size: UInt32(MemoryLayout<CaptureFrameMeta>.size),
            display_index: UInt32(index),
            width: UInt32(width),
            height: UInt32(height),
            color: color.rawValue,
            update: update.rawValue,
            stamp_kind: stampKind.rawValue,
            reserved: 0,
            generation: ticket.generation,
            stride: UInt64(rowStride),
            len: UInt64(rgba.count),
            start_us: startUs,
            end_us: endUs,
            stamp_us: stampUs
        )
        try rgba.withUnsafeBytes { bytes in
            try checked(capture_display_stage_frame(
                session, ticket.raw, &meta, bytes.bindMemory(to: UInt8.self).baseAddress
            ))
        }
    }

    func clearDisplayFrames(_ ticket: Ticket) throws {
        try checked(capture_display_clear_frames(session, ticket.raw, ticket.generation))
    }

    func composeDisplays(
        _ ticket: Ticket,
        displays: [CaptureDisplay],
        selection: LogicalRect,
        filter: UInt32 = UInt32(SP_RESAMPLE_NONE),
        policy: TimingPolicyKind = .staticOnly
    ) throws -> ComposedInfo {
        guard (1...32).contains(displays.count) else { throw CaptureFailure(Int32(SP_INVALID)) }
        var op = CaptureComposeOp(
            abi_major: CAPTURE_MAJOR,
            abi_minor: CAPTURE_MINOR,
            struct_size: UInt32(MemoryLayout<CaptureComposeOp>.size),
            display_count: UInt32(displays.count),
            filter: filter,
            timing_policy: policy.rawKind,
            select_x: selection.x,
            select_y: selection.y,
            select_w: UInt32(selection.width),
            select_h: UInt32(selection.height),
            generation: ticket.generation,
            tolerance_us: policy.toleranceUs
        )
        var info = CaptureComposeInfo()
        try displays.withUnsafeBufferPointer { ptr in
            try checked(capture_display_compose(
                session, ticket.raw, &op, ptr.baseAddress,
                UInt32(MemoryLayout<CaptureComposeInfo>.size), &info
            ))
        }
        return try ComposedInfo(info)
    }

    func saveComposite(_ ticket: Ticket, to url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.pathExtension == "capart" else { throw CaptureFailure(Int32(SP_INVALID)) }
        let bytes = Array(url.path.utf8)
        try bytes.withUnsafeBufferPointer {
            try checked(capture_save_composite_new(
                session, ticket.raw, ticket.generation, $0.baseAddress, UInt64($0.count)
            ))
        }
    }

    func sampleColor(
        _ ticket: Ticket,
        x: Int,
        y: Int,
        format: ColorSampleFormat,
        armClipboard: Bool
    ) throws -> String {
        var buffer = [UInt8](repeating: 0, count: 64)
        var count: UInt64 = 0
        try buffer.withUnsafeMutableBufferPointer { ptr in
            try checked(capture_sample_color(
                session, ticket.raw, ticket.generation, Int64(x), Int64(y),
                format.rawValue, armClipboard ? 1 : 0,
                ptr.baseAddress, UInt64(ptr.count), &count
            ))
        }
        guard count > 0, Int(count) <= buffer.count,
              let text = String(bytes: buffer.prefix(Int(count)), encoding: .utf8) else {
            throw CaptureFailure(Int32(SP_INVALID))
        }
        return text
    }
}
