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
    print("Swift coordinate and limit checks passed")
}
