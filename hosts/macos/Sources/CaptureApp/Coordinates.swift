import CoreGraphics

enum SelectionHandle: CaseIterable, Equatable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    var hasWest: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    var hasEast: Bool { self == .topRight || self == .right || self == .bottomRight }
    var hasNorth: Bool { self == .topLeft || self == .top || self == .topRight }
    var hasSouth: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
    var isCorner: Bool { (hasWest || hasEast) && (hasNorth || hasSouth) }
}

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

    // Validate and clamp a top-left integral pixel box into [0, width) x [0, height).
    func clampPixels(_ rect: CGRect) -> CGRect? {
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite,
              !rect.isNull, !rect.isEmpty else { return nil }
        let s = rect.standardized
        guard s.integral == s else { return nil }
        let clipped = s.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        return clipped
    }

    // Exact inverse of selection(_:in:) for integral top-left pixel rectangles -> unflipped AppKit points.
    func viewRect(forPixels rect: CGRect, in view: CGSize) -> CGRect? {
        guard view.width.isFinite, view.height.isFinite, view.width > 0, view.height > 0,
              let clamped = clampPixels(rect) else { return nil }
        let sx = CGFloat(width) / view.width
        let sy = CGFloat(height) / view.height
        return CGRect(
            x: clamped.minX / sx,
            y: view.height - clamped.maxY / sy,
            width: clamped.width / sx,
            height: clamped.height / sy
        )
    }

    // Translate an integral top-left pixel rectangle while strictly preserving pixel width and height.
    func translatePixels(_ rect: CGRect, dx: Int, dy: Int) -> CGRect {
        guard let base = clampPixels(rect) else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let w = Int(base.width)
        let h = Int(base.height)
        let nx = min(max(0, Int(base.minX) + dx), width - w)
        let ny = min(max(0, Int(base.minY) + dy), height - h)
        return CGRect(x: nx, y: ny, width: w, height: h)
    }

    // Resize an integral top-left pixel rectangle from one of 8 handles, anchoring the opposite edge
    // or corner and flipping cleanly across that anchor on reverse drag.
    func resizePixels(_ anchor: CGRect, handle: SelectionHandle, dx: Int, dy: Int) -> CGRect {
        guard let base = clampPixels(anchor) else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let l0 = Int(base.minX)
        let r0 = Int(base.maxX)
        let t0 = Int(base.minY)
        let b0 = Int(base.maxY)

        let (newL, newR): (Int, Int)
        if handle.hasWest {
            let m = min(max(0, l0 + dx), width)
            if m < r0 {
                (newL, newR) = (m, r0)
            } else if m > r0 {
                (newL, newR) = (r0, m)
            } else {
                (newL, newR) = r0 > 0 ? (r0 - 1, r0) : (0, min(width, 1))
            }
        } else if handle.hasEast {
            let m = min(max(0, r0 + dx), width)
            if m > l0 {
                (newL, newR) = (l0, m)
            } else if m < l0 {
                (newL, newR) = (m, l0)
            } else {
                (newL, newR) = l0 < width ? (l0, l0 + 1) : (max(0, width - 1), width)
            }
        } else {
            (newL, newR) = (l0, r0)
        }

        let (newT, newB): (Int, Int)
        if handle.hasNorth {
            let m = min(max(0, t0 + dy), height)
            if m < b0 {
                (newT, newB) = (m, b0)
            } else if m > b0 {
                (newT, newB) = (b0, m)
            } else {
                (newT, newB) = b0 > 0 ? (b0 - 1, b0) : (0, min(height, 1))
            }
        } else if handle.hasSouth {
            let m = min(max(0, b0 + dy), height)
            if m > t0 {
                (newT, newB) = (t0, m)
            } else if m < t0 {
                (newT, newB) = (m, t0)
            } else {
                (newT, newB) = t0 < height ? (t0, t0 + 1) : (max(0, height - 1), height)
            }
        } else {
            (newT, newB) = (t0, b0)
        }

        return CGRect(x: newL, y: newT, width: newR - newL, height: newB - newT)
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
