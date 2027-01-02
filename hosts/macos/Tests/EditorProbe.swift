#if DEVICE_TRIALS
import AppKit
import Carbon.HIToolbox

// Drive a visible native window using a preverified synthetic selection.
// Picker destinations are fresh private test paths. No screen reads here.
final class EditorProbe {
    private let folder: URL
    private let stage: Int
    private let copy: Bool
    private let finish: (Bool) -> Void
    private let deadline = ProcessInfo.processInfo.systemUptime + 40
    private var step = 0
    private var before: Data?
    private(set) var passed = false

    init(_ folder: URL, stage: Int, copy: Bool, finish: @escaping (Bool) -> Void) {
        self.folder = folder
        self.stage = stage
        self.copy = copy
        self.finish = finish
    }

    func run(_ editor: EditorWindow) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self, weak editor] in
            guard let self, let editor else { return }
            if ProcessInfo.processInfo.systemUptime >= self.deadline { self.finish(false); return }
            if editor.working { self.run(editor); return }
            do {
                try self.advance(editor)
                if !self.passed { self.step += 1; self.run(editor) }
            } catch {
                print("editor_failed_at \(self.step)")
                self.finish(false)
            }
        }
    }

    private func advance(_ w: EditorWindow) throws {
        w.displayIfNeeded()
        let canvas = w.canvas
        let box = canvas.imageBox
        guard w.isVisible, w.occlusionState.contains(.visible), let frame = w.snapshot,
              frame.size.width == 1920, frame.size.height == 1080, box.width > 400, box.height > 225
        else { throw ScreenError.frame }
        print("edit \(stage) step \(step) version \(frame.version) layers \(frame.layers.count) budget \(capture_budget_used())")
        fflush(stdout)
        func key(_ name: String, _ flags: NSEvent.ModifierFlags = []) throws {
            // Explicit ANSI key codes: the editor resolves digits by key code.
            let codes: [String: Int] = [
                "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
                "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8,
                "9": kVK_ANSI_9, "z": kVK_ANSI_Z, "c": kVK_ANSI_C
            ]
            guard let code = codes[name],
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                characters: name, charactersIgnoringModifiers: name, isARepeat: false, keyCode: UInt16(code)),
                w.performKeyEquivalent(with: event) else { throw ScreenError.frame }
        }
        func drag(_ x: CGFloat, _ y: CGFloat) throws {
            let values: [(NSEvent.EventType, CGFloat, CGFloat)] = [
                (.leftMouseDown, x, y), (.leftMouseDragged, x+0.1, y+0.04), (.leftMouseUp, x+0.18, y+0.21)
            ]
            for (type,u,v) in values {
                let pos = CGPoint(x: box.minX+box.width*u, y: box.maxY-box.height*v)
                guard let e = NSEvent.mouseEvent(with: type, location: canvas.convert(pos, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw ScreenError.frame }
                switch type {
                case .leftMouseDown: canvas.mouseDown(with: e)
                case .leftMouseDragged: canvas.mouseDragged(with: e)
                default: canvas.mouseUp(with: e)
                }
            }
        }
        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
        }
        func complete() throws {
            guard !w.isDocumentEdited else { throw ScreenError.frame }
            passed = true
            finish(true)
            w.performClose(nil)
        }
        if stage == 0 {
            switch step {
            case 0:
                try Grid.verify(frame.pixels, height: 1080)
                try key("1")
                try drag(0.05,0.1)
            case 1: try key("2"); try drag(0.28,0.18)
            case 2: try key("3"); try drag(0.50,0.22)
            case 3: try key("4"); try drag(0.75,0.26)
            case 4:
                guard frame.layers == [1,2,3,4] else { throw ScreenError.frame }
                before = frame.pixels
                try key("z", .command)
            case 5:
                guard frame.layers == [1,2,3], frame.pixels != before else { throw ScreenError.frame }
                try key("z", [.command,.shift])
            case 6:
                guard frame.version == 6, frame.pixels == before else { throw ScreenError.frame }
                before = nil
                w.export(.editable, to: folder.appendingPathComponent("original.capart"))
            default:
                guard exists("original.capart/COMMITTED") else { throw ScreenError.frame }
                try complete()
            }
        } else {
            switch step {
            case 0:
                guard frame.layers == [1,2,3,4], frame.version == 0 else { throw ScreenError.frame }
                before = frame.pixels
                w.reviewShare()
            case 1:
                guard w.reviewing, !canvas.enabled else { throw ScreenError.frame }
                w.escape()
                w.layers.selectItem(at: 3)
                w.pickLayer()
                try drag(0.47,0.6)
            case 2:
                guard frame.layers == [1,2,3,4], frame.version == 1, before != frame.pixels,
                      !w.reviewing else { throw ScreenError.frame }
                before = nil
                w.export(.png, to: folder.appendingPathComponent("cancelled.png"))
                w.escape()
            case 3:
                guard !exists("cancelled.png") else { throw ScreenError.frame }
                w.export(.editable, to: folder.appendingPathComponent("revision.capart"))
            case 4:
                guard exists("revision.capart/COMMITTED") else { throw ScreenError.frame }
                w.export(.png, to: folder.appendingPathComponent("edited.png"))
            case 5:
                guard exists("edited.png") else { throw ScreenError.frame }
                w.reviewShare()
            case 6:
                guard w.reviewing, !canvas.enabled else { throw ScreenError.frame }
                w.export(.share, to: folder.appendingPathComponent("shared.capart"))
            case 7:
                guard !w.reviewing, exists("shared.capart/COMMITTED") else { throw ScreenError.frame }
                if copy { try key("c", .command) }
            default: try complete()
            }
        }
    }
}
#endif
