import Foundation
import CoreGraphics

// Crop-local annotation geometry in top-left units of 1/16 source px,
// mirrored from the Rust editor through ABI 1.5 for inline hit-testing.
struct InlinePoint: Equatable {
    var x16: Int64
    var y16: Int64

    init(x16: Int64, y16: Int64) {
        self.x16 = x16
        self.y16 = y16
    }

    init(_ point: CapturePoint) {
        self.x16 = point.x16
        self.y16 = point.y16
    }

    var capturePoint: CapturePoint { CapturePoint(x16: x16, y16: y16) }

    static func + (lhs: InlinePoint, rhs: (Int64, Int64)) -> InlinePoint {
        InlinePoint(x16: lhs.x16 + rhs.0, y16: lhs.y16 + rhs.1)
    }
}

enum InlineTool: UInt32, CaseIterable, Equatable {
    case rectangle = 1
    case line = 2
    case arrow = 3
    case pen = 4

    var command: UInt32 { rawValue }

    var icon: ActionIcon {
        switch self {
        case .rectangle: return .toolRect
        case .line: return .toolLine
        case .arrow: return .toolArrow
        case .pen: return .toolPen
        }
    }

    var title: String { L10n.toolName(Int(rawValue)) }

    var shortcut: String { "\(rawValue)" }
}

struct InlineAnnotation: Equatable {
    let index: Int
    let kind: InlineTool
    let rgba: UInt32
    let width16: UInt32
    let start: InlinePoint
    let end: InlinePoint
    let points: [InlinePoint]

    var strokeWidthPx: CGFloat { CGFloat(width16) / 16.0 }

    // Bounds in 1/16 px local units for clipping and hit tests.
    var bounds: (minX: Int64, minY: Int64, maxX: Int64, maxY: Int64) {
        switch kind {
        case .rectangle, .line, .arrow:
            return (min(start.x16, end.x16), min(start.y16, end.y16),
                    max(start.x16, end.x16), max(start.y16, end.y16))
        case .pen:
            let xs = points.map(\.x16)
            let ys = points.map(\.y16)
            return (xs.min() ?? start.x16, ys.min() ?? start.y16,
                    xs.max() ?? end.x16, ys.max() ?? end.y16)
        }
    }

    func translated(dx: Int64, dy: Int64) -> InlineAnnotation {
        switch kind {
        case .pen:
            return InlineAnnotation(
                index: index, kind: kind, rgba: rgba, width16: width16,
                start: start + (dx, dy), end: end + (dx, dy),
                points: points.map { $0 + (dx, dy) }
            )
        default:
            return InlineAnnotation(
                index: index, kind: kind, rgba: rgba, width16: width16,
                start: start + (dx, dy), end: end + (dx, dy), points: []
            )
        }
    }

    func movingEndpoint(start newStart: InlinePoint? = nil, end newEnd: InlinePoint? = nil) -> InlineAnnotation {
        var s = start, e = end
        if let newStart { s = newStart }
        if let newEnd { e = newEnd }
        if kind == .rectangle {
            let minX = min(s.x16, e.x16), maxX = max(s.x16, e.x16)
            let minY = min(s.y16, e.y16), maxY = max(s.y16, e.y16)
            s = InlinePoint(x16: minX, y16: minY)
            e = InlinePoint(x16: maxX, y16: maxY)
        }
        return InlineAnnotation(index: index, kind: kind, rgba: rgba, width16: width16,
                                start: s, end: e, points: [])
    }
}

struct InlineSnapshot {
    let frame: EditorFrame
    let annotations: [InlineAnnotation]
}

enum InlineImage {
    static func make(pixels: Data, size: PixelSize) throws -> CGImage {
        guard let provider = CGDataProvider(data: pixels as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                  width: size.width, height: size.height,
                  bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.stride,
                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { throw CaptureFailure(11) }
        return image
    }
}

extension Bridge {
    // Read-only annotation geometry for the current rendered version.
    func geometry(_ t: Ticket) throws -> [InlineAnnotation] {
        var info = CaptureGeometryInfo()
        try checked(capture_editor_geometry_info(
            session, t.raw, t.generation,
            UInt32(MemoryLayout<CaptureGeometryInfo>.size), &info
        ))
        guard info.items <= 4096, info.points <= 65536 else { throw CaptureFailure(Int32(SP_LIMIT)) }
        let count = Int(info.items)
        let pointCount = Int(info.points)
        var records = [CaptureAnnotation](repeating: CaptureAnnotation(), count: max(1, count))
        var points = [CapturePoint](repeating: CapturePoint(x16: 0, y16: 0), count: max(1, pointCount))
        var gotItems: UInt64 = 0
        var gotPoints: UInt64 = 0
        try records.withUnsafeMutableBufferPointer { rb in
            try points.withUnsafeMutableBufferPointer { pb in
                try checked(capture_editor_geometry_copy(
                    session, t.raw, t.generation,
                    rb.baseAddress, UInt64(count),
                    pb.baseAddress, UInt64(pointCount),
                    &gotItems, &gotPoints
                ))
            }
        }
        guard Int(gotItems) == count, Int(gotPoints) == pointCount else {
            throw CaptureFailure(Int32(SP_CAPACITY))
        }
        var result = [InlineAnnotation]()
        result.reserveCapacity(count)
        for i in 0..<count {
            let record = records[i]
            guard record.kind >= 1, record.kind <= 4, let kind = InlineTool(rawValue: record.kind) else {
                continue
            }
            let start = InlinePoint(x16: record.x0_16, y16: record.y0_16)
            let end = InlinePoint(x16: record.x1_16, y16: record.y1_16)
            var pointsList: [InlinePoint] = []
            if kind == .pen {
                let offset = Int(record.point_offset)
                let n = Int(record.point_count)
                guard offset >= 0, n >= 0, offset + n <= pointCount else {
                    throw CaptureFailure(Int32(SP_INVALID))
                }
                pointsList = (0..<n).map { InlinePoint(points[offset + $0]) }
            }
            result.append(InlineAnnotation(
                index: Int(record.index), kind: kind, rgba: record.rgba,
                width16: record.stroke_width16, start: start, end: end, points: pointsList
            ))
        }
        return result
    }

    func inlineSnapshot(_ t: Ticket) throws -> InlineSnapshot {
        let frame = try preview(t)
        let annotations = try geometry(t)
        return InlineSnapshot(frame: frame, annotations: annotations)
    }

    func startInline(_ t: Ticket, assumed: Bool) throws -> InlineSnapshot {
        try startEditing(t, assumed: assumed)
        return try inlineSnapshot(t)
    }

    // Render the current document version into the ticket's pixels without
    // copying the preview back to Swift (used before PNG copy/save).
    @discardableResult
    func renderForOutput(_ t: Ticket) throws -> UInt64 {
        var info = CaptureEditorInfo()
        try checked(capture_editor_render(
            session, t.raw, t.generation,
            UInt32(MemoryLayout<CaptureEditorInfo>.size), &info
        ))
        return info.version
    }
}
