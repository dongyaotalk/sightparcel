import Foundation
import CoreGraphics
import Carbon.HIToolbox

// Shared ANSI virtual-key rule for the nine annotation tools. Both canvases
// resolve digits through these explicit SDK key codes instead of arithmetic
// offsets, so 5/6/7/8/9/equal always mean ellipse/mosaic/text/step/highlighter/none.
enum AnnotationShortcut {
    static let toolByKeyCode: [UInt16: InlineTool] = [
        UInt16(kVK_ANSI_1): .rectangle,
        UInt16(kVK_ANSI_2): .line,
        UInt16(kVK_ANSI_3): .arrow,
        UInt16(kVK_ANSI_4): .pen,
        UInt16(kVK_ANSI_5): .ellipse,
        UInt16(kVK_ANSI_6): .mosaic,
        UInt16(kVK_ANSI_7): .text,
        UInt16(kVK_ANSI_8): .step,
        UInt16(kVK_ANSI_9): .highlight
    ]

    static func tool(forKeyCode keyCode: UInt16) -> InlineTool? {
        toolByKeyCode[keyCode]
    }
}

// Crop-local annotation geometry in top-left units of 1/16 source px,
// mirrored from the Rust editor through ABI 1.6 for inline hit-testing.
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
    case ellipse = 5
    case mosaic = 6
    case text = 7
    case step = 8
    case highlight = 9

    var command: UInt32 {
        switch self {
        case .rectangle: return 1
        case .line: return 2
        case .arrow: return 3
        case .pen: return 4
        case .ellipse: return 8
        case .highlight: return 9
        case .mosaic: return 10
        case .step: return 11
        case .text: return 12
        }
    }

    init?(command: UInt32) {
        switch command {
        case 1: self = .rectangle
        case 2: self = .line
        case 3: self = .arrow
        case 4: self = .pen
        case 8: self = .ellipse
        case 9: self = .highlight
        case 10: self = .mosaic
        case 11: self = .step
        case 12: self = .text
        default: return nil
        }
    }

    var isBox: Bool {
        switch self {
        case .rectangle, .ellipse, .mosaic, .step, .highlight: return true
        default: return false
        }
    }

    var isResizable: Bool {
        switch self {
        case .rectangle, .ellipse, .mosaic, .highlight: return true
        default: return false
        }
    }

    var isTranslucentFill: Bool { self == .highlight }

    var defaultFillAlpha: UInt32 { isTranslucentFill ? 0x66 : 0 }
    var defaultStrokeAlpha: UInt32 { isTranslucentFill ? 0xb3 : 0xff }

    var icon: ActionIcon {
        switch self {
        case .rectangle: return .toolRect
        case .line: return .toolLine
        case .arrow: return .toolArrow
        case .pen: return .toolPen
        case .ellipse: return .toolEllipse
        case .mosaic: return .toolMosaic
        case .text: return .toolText
        case .step: return .toolStep
        case .highlight: return .toolHighlight
        }
    }

    var title: String { L10n.toolName(Int(command)) }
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
    let fillRGBA: UInt32?
    let aux: UInt32
    let text: String
    let maskWidth: Int
    let maskHeight: Int
    let maskData: Data?

    init(index: Int, kind: InlineTool, rgba: UInt32, width16: UInt32,
         start: InlinePoint, end: InlinePoint, points: [InlinePoint],
         fillRGBA: UInt32? = nil, aux: UInt32 = 0, text: String = "",
         maskWidth: Int = 0, maskHeight: Int = 0, maskData: Data? = nil) {
        self.index = index
        self.kind = kind
        self.rgba = rgba
        self.width16 = width16
        self.start = start
        self.end = end
        self.points = points
        self.fillRGBA = fillRGBA
        self.aux = aux
        self.text = text
        self.maskWidth = maskWidth
        self.maskHeight = maskHeight
        self.maskData = maskData
    }

    var strokeWidthPx: CGFloat { CGFloat(width16) / 16.0 }
    var isBox: Bool { kind.isBox }
    var boxRect16: (minX: Int64, minY: Int64, maxX: Int64, maxY: Int64) {
        (min(start.x16, end.x16), min(start.y16, end.y16),
         max(start.x16, end.x16), max(start.y16, end.y16))
    }

    // Bounds in 1/16 px local units for clipping and hit tests.
    var bounds: (minX: Int64, minY: Int64, maxX: Int64, maxY: Int64) {
        switch kind {
        case .rectangle, .ellipse, .mosaic, .step, .highlight, .line, .arrow:
            return boxRect16
        case .text, .pen:
            let xs = points.map(\.x16)
            let ys = points.map(\.y16)
            if kind == .text && points.isEmpty {
                return boxRect16
            }
            return (xs.min() ?? start.x16, ys.min() ?? start.y16,
                    xs.max() ?? end.x16, ys.max() ?? end.y16)
        }
    }

    func replacing(start s: InlinePoint? = nil, end e: InlinePoint? = nil,
                   points p: [InlinePoint]? = nil, aux a: UInt32? = nil) -> InlineAnnotation {
        InlineAnnotation(index: index, kind: kind, rgba: rgba, width16: width16,
                         start: s ?? start, end: e ?? end, points: p ?? points,
                         fillRGBA: fillRGBA, aux: a ?? aux, text: text,
                         maskWidth: maskWidth, maskHeight: maskHeight, maskData: maskData)
    }

    func translated(dx: Int64, dy: Int64) -> InlineAnnotation {
        switch kind {
        case .pen:
            return replacing(start: start + (dx, dy), end: end + (dx, dy),
                             points: points.map { $0 + (dx, dy) })
        case .text:
            return replacing(start: start + (dx, dy), end: end + (dx, dy),
                             points: points.map { $0 + (dx, dy) })
        default:
            return replacing(start: start + (dx, dy), end: end + (dx, dy), points: [])
        }
    }

    func movingEndpoint(start newStart: InlinePoint? = nil, end newEnd: InlinePoint? = nil) -> InlineAnnotation {
        var s = start, e = end
        if let newStart { s = newStart }
        if let newEnd { e = newEnd }
        if kind.isBox {
            let minX = min(s.x16, e.x16), maxX = max(s.x16, e.x16)
            let minY = min(s.y16, e.y16), maxY = max(s.y16, e.y16)
            s = InlinePoint(x16: minX, y16: minY)
            e = InlinePoint(x16: maxX, y16: maxY)
            return replacing(start: s, end: e, points: [])
        }
        return replacing(start: s, end: e, points: [])
    }

    // For text, the mask is keyed to the pixel box size; corners are not resized.
    var handlesAreCorners: Bool { kind.isBox && kind != .step && kind != .text }
}

struct InlineSnapshot {
    let frame: EditorFrame
    let annotations: [InlineAnnotation]
}

struct EditorSnapshot {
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

    static func maskImage(_ data: Data, width: Int, height: Int, color: UInt32) -> CGImage? {
        guard width > 0, height > 0, data.count == width * height * 4 else { return nil }
        let r = UInt8((color >> 24) & 0xff)
        let g = UInt8((color >> 16) & 0xff)
        let b = UInt8((color >> 8) & 0xff)
        let a = UInt8(color & 0xff)
        var tinted = Data(count: data.count)
        tinted.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                let d = dst.bindMemory(to: UInt8.self), s = src.bindMemory(to: UInt8.self)
                for i in stride(from: 0, to: data.count, by: 4) {
                    let cov = UInt32(s[i + 3])
                    let alpha = (UInt32(a) * cov + 127) / 255
                    if alpha == 0 { continue }
                    // CGImage straight-alpha premultipliedLast requires premultiplied channels.
                    d[i] = UInt8((UInt32(r) * alpha + 127) / 255)
                    d[i + 1] = UInt8((UInt32(g) * alpha + 127) / 255)
                    d[i + 2] = UInt8((UInt32(b) * alpha + 127) / 255)
                    d[i + 3] = UInt8(alpha)
                }
            }
        }
        guard let provider = CGDataProvider(data: tinted as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        return image
    }
}

extension Bridge {
    private func maskCopy(_ t: Ticket, index: UInt32, expected: Int) throws -> Data {
        var size: UInt64 = 0
        let probe = capture_editor_mask_copy(session, t.raw, t.generation, index, nil, 0, &size)
        guard probe == SP_CAPACITY || probe == SP_OK, size > 0, Int(size) == expected else {
            throw CaptureFailure(probe == SP_OK ? Int32(SP_INVALID) : probe)
        }
        var data = Data(count: Int(size))
        try data.withUnsafeMutableBytes { raw in
            var got: UInt64 = 0
            try checked(capture_editor_mask_copy(
                session, t.raw, t.generation, index,
                raw.bindMemory(to: UInt8.self).baseAddress, UInt64(size), &got
            ))
            guard got == size else { throw CaptureFailure(Int32(SP_CAPACITY)) }
        }
        return data
    }

    // Read-only annotation geometry (including text/mask metadata) for ABI 1.6.
    func geometry(_ t: Ticket) throws -> [InlineAnnotation] {
        var info = CaptureGeometryInfoV2()
        try checked(capture_editor_geometry_info_v2(
            session, t.raw, t.generation,
            UInt32(MemoryLayout<CaptureGeometryInfoV2>.size), &info
        ))
        guard info.items <= 4096, info.points <= 65536, info.text_bytes <= 262144 else {
            throw CaptureFailure(Int32(SP_LIMIT))
        }
        let count = Int(info.items)
        let pointCount = Int(info.points)
        let textCount = Int(info.text_bytes)
        var records = [CaptureAnnotationV2](repeating: CaptureAnnotationV2(), count: max(1, count))
        var points = [CapturePoint](repeating: CapturePoint(x16: 0, y16: 0), count: max(1, pointCount))
        var text = [UInt8](repeating: 0, count: max(1, textCount))
        var gotItems: UInt64 = 0
        var gotPoints: UInt64 = 0
        var gotText: UInt64 = 0
        try records.withUnsafeMutableBufferPointer { rb in
            try points.withUnsafeMutableBufferPointer { pb in
                try text.withUnsafeMutableBufferPointer { tb in
                    try checked(capture_editor_geometry_copy_v2(
                        session, t.raw, t.generation,
                        rb.baseAddress, UInt64(count),
                        pb.baseAddress, UInt64(pointCount),
                        tb.baseAddress, UInt64(textCount),
                        &gotItems, &gotPoints, &gotText
                    ))
                }
            }
        }
        guard Int(gotItems) == count, Int(gotPoints) == pointCount, Int(gotText) == textCount else {
            throw CaptureFailure(Int32(SP_CAPACITY))
        }
        var result = [InlineAnnotation]()
        result.reserveCapacity(count)
        for i in 0..<count {
            let record = records[i]
            guard record.kind >= 1, let kind = InlineTool(command: record.kind) else { continue }
            let start = InlinePoint(x16: record.x0_16, y16: record.y0_16)
            let end = InlinePoint(x16: record.x1_16, y16: record.y1_16)
            var pointsList: [InlinePoint] = []
            if kind == .pen {
                let offset = Int(record.point_offset), n = Int(record.point_count)
                guard offset >= 0, n >= 0, offset + n <= pointCount else { throw CaptureFailure(Int32(SP_INVALID)) }
                pointsList = (0..<n).map { InlinePoint(points[offset + $0]) }
            }
            var value = ""
            if kind == .text {
                let offset = Int(record.text_offset), n = Int(record.text_count)
                guard offset >= 0, n >= 0, offset + n <= textCount,
                      let decoded = String(bytes: text[offset..<(offset + n)], encoding: .utf8) else {
                    throw CaptureFailure(Int32(SP_INVALID))
                }
                value = decoded
                pointsList = [start, end]
            }
            let maskW = Int(record.mask_width), maskH = Int(record.mask_height)
            var mask: Data?
            if kind == .text {
                mask = try maskCopy(t, index: record.index, expected: maskW * maskH * 4)
            }
            let fill: UInt32? = (record.flags & 1) != 0 ? record.fill_rgba : nil
            result.append(InlineAnnotation(
                index: Int(record.index), kind: kind, rgba: record.rgba,
                width16: record.stroke_width16, start: start, end: end, points: pointsList,
                fillRGBA: fill, aux: record.aux, text: value,
                maskWidth: maskW, maskHeight: maskH, maskData: mask
            ))
        }
        return result
    }

    func previewSnapshot(_ t: Ticket) throws -> EditorSnapshot {
        let frame = try preview(t)
        let annotations = try geometry(t)
        return EditorSnapshot(frame: frame, annotations: annotations)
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
