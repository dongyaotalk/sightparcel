import CoreGraphics

struct PixelSize: Equatable {
    let width: Int
    let height: Int
    var stride: Int { width * 4 }
    var bytes: Int { height * stride }

    init(_ width: Int, _ height: Int) throws {
        guard (1...32768).contains(width), (1...32768).contains(height),
              width * height <= 32 * 1024 * 1024 else { throw CaptureFailure(Int32(SP_LIMIT)) }
        self.width = width
        self.height = height
    }

    // Unflipped AppKit view in points -> top-left half-open box in the captured image.
    func selection(_ drag: CGRect, in view: CGSize) -> CGRect? {
        guard view.width.isFinite, view.height.isFinite, view.width > 0, view.height > 0,
              drag.minX.isFinite, drag.maxX.isFinite, drag.minY.isFinite, drag.maxY.isFinite else { return nil }
        let clipped = drag.standardized.intersection(CGRect(origin: .zero, size: view))
        guard !clipped.isEmpty else { return nil }
        let sx = CGFloat(width) / view.width
        let sy = CGFloat(height) / view.height
        let left = floor(clipped.minX * sx)
        let top = floor((view.height - clipped.maxY) * sy)
        let right = min(CGFloat(width), ceil(clipped.maxX * sx))
        let bottom = min(CGFloat(height), ceil((view.height - clipped.minY) * sy))
        guard right > left, bottom > top else { return nil }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    // Map one AppKit view point (bottom-left origin) to one exact top-left backing pixel.
    func pixel(at point: CGPoint, in view: CGSize) -> (Int, Int)? {
        guard view.width.isFinite, view.height.isFinite, view.width > 0, view.height > 0,
              point.x.isFinite, point.y.isFinite,
              point.x >= 0, point.x <= view.width, point.y >= 0, point.y <= view.height else { return nil }
        let sx = CGFloat(width) / view.width
        let sy = CGFloat(height) / view.height
        let x = min(width - 1, max(0, Int(floor(point.x * sx))))
        let y = min(height - 1, max(0, Int(floor((view.height - point.y) * sy))))
        return (x, y)
    }
}

enum DisplayRotation: UInt32, Equatable {
    case r0 = 0
    case r90 = 90
    case r180 = 180
    case r270 = 270

    init(degrees: Int) throws {
        let normalized = ((degrees % 360) + 360) % 360
        switch normalized {
        case 0: self = .r0
        case 90: self = .r90
        case 180: self = .r180
        case 270: self = .r270
        default: throw CaptureFailure(Int32(SP_INVALID))
        }
    }

    func oriented(width: Int, height: Int) -> (Int, Int) {
        switch self {
        case .r0, .r180: return (width, height)
        case .r90, .r270: return (height, width)
        }
    }
}

struct DisplayScale: Equatable {
    let num: UInt32
    let den: UInt32

    init(_ num: Int, _ den: Int) throws {
        guard num > 0, den > 0, let n = UInt32(exactly: num), let d = UInt32(exactly: den) else {
            throw CaptureFailure(Int32(SP_INVALID))
        }
        var a = n
        var b = d
        while b != 0 {
            let r = a % b
            a = b
            b = r
        }
        self.num = n / a
        self.den = d / a
    }
}

struct LogicalRect: Equatable {
    let x: Int64
    let y: Int64
    let width: Int
    let height: Int

    init(x: Int64, y: Int64, width: Int, height: Int) throws {
        guard width > 0, height > 0, width <= 32768, height <= 32768 else {
            throw CaptureFailure(Int32(SP_INVALID))
        }
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

struct HostDisplaySpec: Equatable {
    let id: UInt32
    let appKitFrame: CGRect
    let logical: LogicalRect
    let uprightPixels: PixelSize
    let nativePixels: PixelSize
    let scale: DisplayScale
    let rotation: DisplayRotation

    var cDisplay: CaptureDisplay {
        CaptureDisplay(
            logical_x: logical.x,
            logical_y: logical.y,
            logical_w: UInt32(logical.width),
            logical_h: UInt32(logical.height),
            scale_num: scale.num,
            scale_den: scale.den,
            rotation: rotation.rawValue,
            reserved: 0
        )
    }
}

enum DesktopLayout {
    struct RawScreen {
        let id: UInt32
        let appKitFrame: CGRect
        let uprightWidth: Int
        let uprightHeight: Int
        let rotationDegrees: Int
    }

    // Normalize AppKit bottom-left screen frames into signed top-left logical rectangles
    // anchored to the primary display's top edge (screens[0].maxY).
    static func normalize(_ raw: [RawScreen]) throws -> [HostDisplaySpec] {
        guard (1...32).contains(raw.count) else { throw CaptureFailure(Int32(SP_INVALID)) }
        let primaryTop = raw[0].appKitFrame.maxY
        guard primaryTop.isFinite, primaryTop == primaryTop.rounded() else {
            throw CaptureFailure(Int32(SP_INVALID))
        }
        var result = [HostDisplaySpec]()
        result.reserveCapacity(raw.count)
        for item in raw {
            let f = item.appKitFrame
            guard f.origin.x.isFinite, f.origin.y.isFinite, f.width.isFinite, f.height.isFinite,
                  f.width > 0, f.height > 0, f.integral == f else {
                throw CaptureFailure(Int32(SP_INVALID))
            }
            let lw = Int(f.width)
            let lh = Int(f.height)
            let lx = Int64(f.minX)
            let ly = Int64(primaryTop - f.maxY)
            let logical = try LogicalRect(x: lx, y: ly, width: lw, height: lh)
            let rot = try DisplayRotation(degrees: item.rotationDegrees)
            let upright = try PixelSize(item.uprightWidth, item.uprightHeight)
            let sx = try DisplayScale(upright.width, lw)
            let sy = try DisplayScale(upright.height, lh)
            guard sx == sy,
                  Int64(lw) * Int64(sx.num) == Int64(upright.width) * Int64(sx.den),
                  Int64(lh) * Int64(sy.num) == Int64(upright.height) * Int64(sy.den) else {
                throw CaptureFailure(Int32(SP_INVALID))
            }
            let (nw, nh) = rot.oriented(width: upright.width, height: upright.height)
            let native = try PixelSize(nw, nh)
            result.append(HostDisplaySpec(
                id: item.id, appKitFrame: f, logical: logical,
                uprightPixels: upright, nativePixels: native, scale: sx, rotation: rot
            ))
        }
        return result
    }

    static func logicalSelection(fromAppKitGlobal rect: CGRect, primaryTopY: CGFloat) -> LogicalRect? {
        guard rect.minX.isFinite, rect.maxX.isFinite, rect.minY.isFinite, rect.maxY.isFinite,
              primaryTopY.isFinite, !rect.isNull, !rect.isEmpty else { return nil }
        let s = rect.standardized
        let left = Int64(floor(s.minX))
        let right = Int64(ceil(s.maxX))
        let top = Int64(floor(primaryTopY - s.maxY))
        let bottom = Int64(ceil(primaryTopY - s.minY))
        guard right > left, bottom > top,
              let w = Int(exactly: right - left), let h = Int(exactly: bottom - top) else { return nil }
        return try? LogicalRect(x: left, y: top, width: w, height: h)
    }
}
