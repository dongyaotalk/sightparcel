#if DEVICE_TRIALS
import AppKit

// Drives visible AppKit floating PinPanel windows using only synthetic T01 grid
// fixtures or SightParcel's own isolated synthetic stimulus window.
final class PinProbe {
    private let directory: URL
    private let liveCapture: Bool
    private let manager: PinManager
    private let openPinEditor: (UInt64) -> Void
    private let sendPasteCheck: (Int, URL) -> Void
    private let sampleMemory: () -> Void
    private let finish: (Bool) -> Void
    private var primaryPinId: UInt64 = 0
    private var duplicatePinId: UInt64 = 0
    private var stage = 0
    private var activeEditor: EditorWindow?
    private var copiedChangeCount: Int?

    init(directory: URL, liveCapture: Bool, manager: PinManager,
         openPinEditor: @escaping (UInt64) -> Void,
         sendPasteCheck: @escaping (Int, URL) -> Void,
         sampleMemory: @escaping () -> Void,
         finish: @escaping (Bool) -> Void) {
        self.directory = directory
        self.liveCapture = liveCapture
        self.manager = manager
        self.openPinEditor = openPinEditor
        self.sendPasteCheck = sendPasteCheck
        self.sampleMemory = sampleMemory
        self.finish = finish
    }

    func startFixture() {
        let url = directory.appendingPathComponent("grid-1080p-0.png")
        guard let data = try? Data(contentsOf: url),
              let screen = NSScreen.main ?? NSScreen.screens.first else {
            finish(false); return
        }
        let privateBoard = NSPasteboard(name: .init("io.github.dongyaotalk.sightparcel.fixture.\(getpid())"))
        privateBoard.clearContents()
        guard privateBoard.setData(data, forType: .png) else { finish(false); return }
        sampleMemory()
        manager.pinFromClipboard(on: screen, board: privateBoard) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let snap): self.onPrimaryPinned(snap)
            case .failure: self.finish(false)
            }
        }
    }

    func onPrimaryPinned(_ snap: PinSnapshot) {
        guard snap.size.width == 1920, snap.size.height == 1080,
              let panel = manager.panel(snap.pinId),
              panel.level == .floating,
              panel.collectionBehavior.contains(.canJoinAllSpaces),
              panel.collectionBehavior.contains(.fullScreenAuxiliary),
              panel.isVisible else {
            print("pin_probe_failed_panel_state")
            finish(false)
            return
        }
        primaryPinId = snap.pinId
        print("pin_created id \(snap.pinId) source \(snap.sourceId) level \(panel.level.rawValue) budget \(capture_budget_used())")
        fflush(stdout)
        sampleMemory()

        // Step 1: zoom, opacity, hide/show, duplicate shared view.
        manager.applyView(primaryPinId, command: Int(SP_PIN_STEP_ZOOM), i0: 2) { [weak self] r1 in
            guard let self, case .success(let zSnap) = r1, zSnap.zoomBp > 10_000 else {
                self?.finish(false); return
            }
            self.manager.applyView(self.primaryPinId, command: Int(SP_PIN_OPACITY), u0: 192) { r2 in
                guard case .success(let oSnap) = r2, oSnap.opacity == 192 else {
                    self.finish(false); return
                }
                self.manager.duplicatePin(self.primaryPinId) { r3 in
                    guard case .success(let dSnap) = r3, dSnap.sourceId == snap.sourceId,
                          self.manager.panel(dSnap.pinId)?.sharedImage === self.manager.panel(self.primaryPinId)?.sharedImage else {
                        self.finish(false); return
                    }
                    self.duplicatePinId = dSnap.pinId
                    print("pin_shared id \(dSnap.pinId) open \(self.manager.openCount) budget \(capture_budget_used())")
                    fflush(stdout)
                    // Close duplicate view, verify primary survives, then open EditorWindow via re-edit.
                    self.manager.closePin(dSnap.pinId) { r4 in
                        guard case .success = r4 else { self.finish(false); return }
                        self.stage = 1
                        self.openPinEditor(self.primaryPinId)
                    }
                }
            }
        }
    }

    func attachEditor(_ editor: EditorWindow) {
        activeEditor = editor
        pollEditor(editor, step: 0)
    }

    private func pollEditor(_ editor: EditorWindow, step: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self, weak editor] in
            guard let self, let editor else { return }
            if editor.working { self.pollEditor(editor, step: step); return }
            guard let frame = editor.snapshot else { self.finish(false); return }
            let canvas = editor.canvas
            let box = canvas.imageBox
            switch step {
            case 0:
                // Draw one arrow on the reopened pin.
                let pts: [(NSEvent.EventType, CGFloat, CGFloat)] = [
                    (.leftMouseDown, 0.20, 0.20), (.leftMouseDragged, 0.45, 0.35), (.leftMouseUp, 0.65, 0.50)
                ]
                for (type, u, v) in pts {
                    let pos = CGPoint(x: box.minX + box.width * u, y: box.maxY - box.height * v)
                    guard let e = NSEvent.mouseEvent(with: type, location: canvas.convert(pos, to: nil),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: editor.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else {
                        self.finish(false); return
                    }
                    switch type {
                    case .leftMouseDown: canvas.mouseDown(with: e)
                    case .leftMouseDragged: canvas.mouseDragged(with: e)
                    default: canvas.mouseUp(with: e)
                    }
                }
                self.pollEditor(editor, step: 1)
            case 1:
                guard frame.layers == [3] else { self.finish(false); return }
                editor.pinCurrent { result in
                    guard case .success(let updated) = result, updated.pinId == self.primaryPinId else {
                        self.finish(false); return
                    }
                    print("pin_updated id \(updated.pinId) source \(updated.sourceId) opacity \(updated.opacity)")
                    fflush(stdout)
                    DispatchQueue.main.async { editor.performClose(nil) }
                }
            default:
                self.finish(false)
            }
        }
    }

    func onEditorClosed(_ error: Error?) {
        guard stage == 1 else { return }
        stage = 2
        guard error == nil else { finish(false); return }
        activeEditor = nil
        let exportUrl = directory.appendingPathComponent(liveCapture ? "pin-live.png" : "pin-fixture.png")
        manager.savePinPng(primaryPinId, to: exportUrl) { [weak self] saved in
            guard let self, case .success = saved else { self?.finish(false); return }
            if self.liveCapture {
                self.manager.copyPinPng(self.primaryPinId) { copied in
                    guard case .success(let changeCount) = copied else { self.finish(false); return }
                    self.copiedChangeCount = changeCount
                    self.sendPasteCheck(changeCount, exportUrl)
                }
            } else {
                self.runCloseAndFinish()
            }
        }
    }

    func onPasteVerified() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { finish(false); return }
        // Exercise explicit Pin from Clipboard on the synthetic PNG we just placed on the pasteboard.
        manager.pinFromClipboard(on: screen) { [weak self] clipRes in
            guard let self, case .success(let clipSnap) = clipRes,
                  clipSnap.size.width == 1920, clipSnap.size.height == 1080 else {
                self?.finish(false); return
            }
            print("pin_clipboard_ok id \(clipSnap.pinId) open \(self.manager.openCount) budget \(capture_budget_used())")
            fflush(stdout)
            self.runCloseAndFinish()
        }
    }

    private func runCloseAndFinish() {
        sampleMemory()
        manager.closeAll { [weak self] closed in
            guard let self, case .success = closed else { self?.finish(false); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.sampleMemory()
                let finalBudget = capture_budget_used()
                print("pin_probe_complete live \(self.liveCapture) budget \(finalBudget)")
                fflush(stdout)
                self.finish(true)
            }
        }
    }
}
#endif
