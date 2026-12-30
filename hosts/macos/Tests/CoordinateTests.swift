import AppKit

func coordinateTests() throws {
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
