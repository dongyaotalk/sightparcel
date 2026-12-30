import CoreGraphics

struct PixelSize: Equatable {
    let width: Int
    let height: Int
    var stride: Int { width * 4 }
    var bytes: Int { height * stride }

    init(_ width: Int, _ height: Int) throws {
        guard (1...32768).contains(width), (1...32768).contains(height),
              width * height <= 32 * 1024 * 1024 else { throw CaptureFailure(7) }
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
}
