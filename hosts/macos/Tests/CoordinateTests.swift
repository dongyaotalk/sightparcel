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
    print("Swift coordinate and limit checks passed")
}
