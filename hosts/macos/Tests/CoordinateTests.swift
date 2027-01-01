import AppKit

func coordinateTests() throws {
    // The same UHD panel can present several point and backing sizes.
    // Selection uses the returned image, independent of the panel timing.
    for (w, h, scale) in [(2560, 1440, 2), (1920, 1080, 2), (3840, 2160, 1)] {
        let view = CGSize(width: w, height: h)
        let frame = try PixelSize(w * scale, h * scale)
        let bounds = CGRect(origin: .zero, size: view)
        precondition(frame.selection(bounds, in: view) ==
                     CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        let step = 1 / CGFloat(scale)
        let corner = CGRect(x: view.width - step, y: 0, width: step, height: step)
        precondition(frame.selection(corner, in: view) ==
                     CGRect(x: frame.width - 1, y: frame.height - 1, width: 1, height: 1))
    }
    let size = try PixelSize(5120, 2880)
    let view = CGSize(width: 2560, height: 1440)
    precondition(size.selection(CGRect(x: 0, y: 1439.5, width: 0.5, height: 0.5), in: view)
                 == CGRect(x: 0, y: 0, width: 1, height: 1))
    precondition(size.selection(CGRect(x: 2560, y: 1, width: -1, height: -1), in: view)
                 == CGRect(x: 5118, y: 2878, width: 2, height: 2))
    precondition(size.selection(CGRect(x: -3, y: 3, width: 3.2, height: 1), in: view)
                 == CGRect(x: 0, y: 2872, width: 1, height: 2))
    precondition(size.selection(.zero, in: view) == nil)
    precondition((try? PixelSize(Int.max, 1)) == nil)
    precondition((try? PixelSize(32768, 1025)) == nil)
    precondition(size.pixel(at: CGPoint(x: 0.2, y: 1439.8), in: view)! == (0, 0))
    precondition(size.pixel(at: CGPoint(x: 2559.9, y: 0.1), in: view)! == (5119, 2879))

    // AppKit bottom-left multi-display frames normalize to signed top-left logical rectangles.
    let layout = try DesktopLayout.normalize([
        DesktopLayout.RawScreen(id: 1, appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                uprightWidth: 5120, uprightHeight: 2880, rotationDegrees: 0),
        DesktopLayout.RawScreen(id: 2, appKitFrame: CGRect(x: -1920, y: 360, width: 1920, height: 1080),
                                uprightWidth: 1920, uprightHeight: 1080, rotationDegrees: 0),
        DesktopLayout.RawScreen(id: 3, appKitFrame: CGRect(x: 0, y: 1440, width: 1080, height: 1920),
                                uprightWidth: 1080, uprightHeight: 1920, rotationDegrees: 90)
    ])
    let r0 = try LogicalRect(x: 0, y: 0, width: 2560, height: 1440)
    let s2 = try DisplayScale(2, 1)
    let r1 = try LogicalRect(x: -1920, y: 0, width: 1920, height: 1080)
    let s1 = try DisplayScale(1, 1)
    let r2 = try LogicalRect(x: 0, y: -1920, width: 1080, height: 1920)
    let rotNative = try PixelSize(1920, 1080)
    precondition(layout[0].logical == r0)
    precondition(layout[0].scale == s2)
    precondition(layout[1].logical == r1)
    precondition(layout[1].scale == s1)
    precondition(layout[2].logical == r2)
    precondition(layout[2].rotation == .r90 && layout[2].nativePixels == rotNative)
    // Reject non-integral screen frame or inconsistent axis scale.
    precondition((try? DesktopLayout.normalize([
        DesktopLayout.RawScreen(id: 4, appKitFrame: CGRect(x: 0.5, y: 0, width: 100, height: 100),
                                uprightWidth: 100, uprightHeight: 100, rotationDegrees: 0)
    ])) == nil)
    precondition((try? DesktopLayout.normalize([
        DesktopLayout.RawScreen(id: 5, appKitFrame: CGRect(x: 0, y: 0, width: 100, height: 100),
                                uprightWidth: 200, uprightHeight: 100, rotationDegrees: 0)
    ])) == nil)

    // UX01: Exact 1x and 2x pixel <-> view round-trips, zero-drift translation, 8-handle resize and reverse-drag flip.
    let view1280 = CGSize(width: 1280, height: 720)
    let size1x = try PixelSize(1280, 720)
    let size2x = try PixelSize(2560, 1440)
    // Fig 2.4-1 reference dimensions: 217 x 148 pt -> 217 x 148 px (1x) and 434 x 296 px (2x).
    let refView = CGRect(x: 420, y: 260, width: 217, height: 148)
    let refPx1x = size1x.selection(refView, in: view1280)!
    let refPx2x = size2x.selection(refView, in: view1280)!
    precondition(refPx1x.width == 217 && refPx1x.height == 148)
    precondition(refPx2x.width == 434 && refPx2x.height == 296)
    precondition(size1x.selection(size1x.viewRect(forPixels: refPx1x, in: view1280)!, in: view1280) == refPx1x)
    precondition(size2x.selection(size2x.viewRect(forPixels: refPx2x, in: view1280)!, in: view1280) == refPx2x)

    // Odd-pixel 0.5 pt round-trip at 2x (1 backing pixel = 0.5 pt).
    let oddPx = CGRect(x: 421, y: 103, width: 434, height: 296)
    let oddView = size2x.viewRect(forPixels: oddPx, in: view1280)!
    precondition(oddView == CGRect(x: 210.5, y: 520.5, width: 217, height: 148))
    precondition(size2x.selection(oddView, in: view1280) == oddPx)
    let nudged1 = size2x.translatePixels(oddPx, dx: 1, dy: -1)
    precondition(nudged1 == CGRect(x: 422, y: 102, width: 434, height: 296))
    let nudgedView = size2x.viewRect(forPixels: nudged1, in: view1280)!
    precondition(nudgedView.minX - oddView.minX == 0.5 && nudgedView.minY - oddView.minY == 0.5)
    // Edge clamping preserves exact pixel dimensions with zero drift.
    let clampedTL = size2x.translatePixels(oddPx, dx: -5000, dy: -5000)
    precondition(clampedTL == CGRect(x: 0, y: 0, width: 434, height: 296))
    let clampedBR = size2x.translatePixels(oddPx, dx: 5000, dy: 5000)
    precondition(clampedBR == CGRect(x: 2560 - 434, y: 1440 - 296, width: 434, height: 296))

    // 8-handle resize anchors opposite edge/corner and flips cleanly on reverse drag.
    let box = CGRect(x: 100, y: 200, width: 300, height: 200) // l=100, r=400, t=200, b=400
    precondition(size2x.resizePixels(box, handle: .left, dx: 20, dy: 99) == CGRect(x: 120, y: 200, width: 280, height: 200))
    precondition(size2x.resizePixels(box, handle: .right, dx: 50, dy: -99) == CGRect(x: 100, y: 200, width: 350, height: 200))
    precondition(size2x.resizePixels(box, handle: .top, dx: 99, dy: -30) == CGRect(x: 100, y: 170, width: 300, height: 230))
    precondition(size2x.resizePixels(box, handle: .bottom, dx: -99, dy: 40) == CGRect(x: 100, y: 200, width: 300, height: 240))
    precondition(size2x.resizePixels(box, handle: .topLeft, dx: -10, dy: -20) == CGRect(x: 90, y: 180, width: 310, height: 220))
    precondition(size2x.resizePixels(box, handle: .topRight, dx: 15, dy: -25) == CGRect(x: 100, y: 175, width: 315, height: 225))
    precondition(size2x.resizePixels(box, handle: .bottomLeft, dx: -15, dy: 25) == CGRect(x: 85, y: 200, width: 315, height: 225))
    precondition(size2x.resizePixels(box, handle: .bottomRight, dx: 30, dy: 40) == CGRect(x: 100, y: 200, width: 330, height: 240))
    // Reverse drag: drag NW past SE corner -> old SE (400, 400) stays fixed as new NW!
    precondition(size2x.resizePixels(box, handle: .topLeft, dx: 360, dy: 280) == CGRect(x: 400, y: 400, width: 60, height: 80))
    // Exact edge collapse never produces zero area.
    let collapsed = size2x.resizePixels(box, handle: .left, dx: 300, dy: 0)
    precondition(collapsed.width == 1 && collapsed.maxX == 400)

    print("Swift coordinate and limit checks passed")
}
