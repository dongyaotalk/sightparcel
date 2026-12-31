import AppKit
import UniformTypeIdentifiers

final class EditorWindow: NSWindow, NSWindowDelegate {
    enum Output { case editable, png, share, copy }
    private let worker: CaptureWorker
    private let next: () -> (UInt64, UInt64)?
    private let finished: (Error?) -> Void
    var onPinned: ((PinSnapshot, Data, Bool) -> Void)?
    private(set) var replacePinId: UInt64?
    private var active: Ticket?
    private var cancelled = false
    private var closing = false
    private var picker: NSSavePanel?
    private var saved: UInt64 = 0
    private var undoCount = 0
    private var redoCount = 0
    private(set) var working = false
    private(set) var reviewing = false
    private(set) var snapshot: EditorFrame?
    #if DEVICE_TRIALS
    private(set) var publishedChange: Int?
    #endif

    let canvas = EditorCanvas()
    let tools = NSSegmentedControl(labels: ["Rectangle", "Line", "Arrow", "Pen"],
                                   trackingMode: .selectOne, target: nil, action: nil)
    let layers = NSPopUpButton()
    private let widths = NSPopUpButton()
    private let colors = NSPopUpButton()
    private let palette: [(String, UInt32)] = [
        ("Coral", 0xff453aff), ("Blue", 0x007affff), ("Green", 0x20b86bff),
        ("Gold", 0xffcc00ff), ("White", 0xffffffff), ("Black", 0x16161aff)
    ]
    private let undoButton = NSButton()
    private let redoButton = NSButton()
    private let removeButton = NSButton()
    private let pinButton = NSButton()
    private let options = NSStackView()
    private let actions = NSStackView()
    private let review = NSStackView()
    private let stopButton = NSButton()
    private let retryButton = NSButton()
    private let status = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")

    init(worker: CaptureWorker, next: @escaping () -> (UInt64, UInt64)?,
         finished: @escaping (Error?) -> Void) {
        self.worker = worker
        self.next = next
        self.finished = finished
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 660),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        title = "SightParcel  ·  Annotate"
        colorSpace = .sRGB
        isReleasedWhenClosed = false
        delegate = self
        contentMinSize = NSSize(width: 900, height: 380)
        configure()
        center()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(canvas)
    }

    private func configure() {
        func button(_ b: NSButton, _ name: String, _ action: Selector) -> NSButton {
            b.bezelStyle = .rounded
            b.title = name
            b.target = self
            b.action = action
            return b
        }
        func row(_ stack: NSStackView, _ views: [NSView]) {
            stack.orientation = .horizontal
            stack.spacing = 8
            stack.edgeInsets = NSEdgeInsets(top: 7, left: 14, bottom: 7, right: 14)
            for view in views { stack.addArrangedSubview(view) }
        }
        for (index, symbol) in ["rectangle", "line.diagonal", "arrow.up.right", "pencil"].enumerated() {
            let name = tools.label(forSegment: index) ?? ""
            tools.setToolTip("\(name)  ·  \(index + 1)", forSegment: index)
            tools.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: name), forSegment: index)
            tools.setLabel("", forSegment: index)
            tools.setWidth(36, forSegment: index)
        }
        tools.target = self
        tools.action = #selector(pickTool)
        tools.selectedSegment = 2
        layers.addItem(withTitle: "New annotation")
        layers.widthAnchor.constraint(equalToConstant: 172).isActive = true
        layers.target = self
        layers.action = #selector(pickLayer)
        layers.toolTip = "Choose a visible layer to redraw it in place"
        widths.addItems(withTitles: ["1 px", "3 px", "6 px", "12 px"])
        widths.selectItem(at: 1)
        for (name, value) in palette {
            colors.addItem(withTitle: name)
            colors.lastItem?.image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
                NSColor(srgbRed: CGFloat(value >> 24)/255, green: CGFloat((value >> 16) & 255)/255,
                        blue: CGFloat((value >> 8) & 255)/255, alpha: 1).setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
        }
        row(options, [tools, colors, widths, layers, button(removeButton, "Delete", #selector(removeLayer)),
                      button(undoButton, "Undo", #selector(undoEdit)),
                      button(redoButton, "Redo", #selector(redoEdit))])
        row(actions, [button(pinButton, "Pin", #selector(pinImage)),
                      button(NSButton(), "Save Editable Copy…", #selector(saveEditable)),
                      button(NSButton(), "Review Share…", #selector(reviewShare)),
                      button(NSButton(), "Export PNG…", #selector(saveImage)),
                      button(NSButton(), "Copy Image", #selector(copyImage))])
        row(review, [NSTextField(labelWithString: "Check all visible pixels. A flat copy will be saved locally."),
                     button(NSButton(), "Back", #selector(back)),
                     button(NSButton(), "Save Share…", #selector(saveShare))])
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.textColor = .secondaryLabelColor
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let footer = NSStackView()
        row(footer, [sizeLabel, status, button(stopButton, "Cancel", #selector(escape)),
                     button(retryButton, "Refresh", #selector(retry))])
        let root = NSStackView(views: [options, canvas, review, actions, footer])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .centerX
        root.detachesHiddenViews = true
        contentView = root
        canvas.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        footer.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        canvas.commit = { [weak self] points in self?.draw(points) }
        canvas.overflow = { [weak self] in self?.message("Stroke too long. Try a shorter stroke.") }
        controls()
    }

    private func message(_ text: String) {
        status.stringValue = text
        status.toolTip = text
    }

    private func controls() {
        let idle = !closing && !working && picker == nil
        let editing = idle && !reviewing && snapshot != nil
        options.isHidden = reviewing
        actions.isHidden = reviewing
        review.isHidden = !reviewing
        stopButton.isHidden = !working
        retryButton.isHidden = !idle || snapshot != nil
        canvas.enabled = editing
        invalidateCursorRects(for: canvas)
        for row in [options, actions, review] {
            for case let control as NSControl in row.arrangedSubviews {
                control.isEnabled = row === review ? idle : editing
            }
        }
        removeButton.isEnabled = editing && layers.indexOfSelectedItem > 0
        undoButton.isEnabled = editing && undoCount > 0
        redoButton.isEnabled = editing && redoCount > 0
    }

    @objc func pickTool() {
        canvas.abortDrag()
        layers.selectItem(at: 0)
        canvas.tool = UInt32(tools.selectedSegment + 1)
        message("Drag to draw  ·  1–4 tools  ·  ⌘Z undo  ·  ⇧⌘Z redo")
        controls()
    }

    @objc func pickLayer() {
        canvas.abortDrag()
        if let item = layers.selectedItem, layers.indexOfSelectedItem > 0, let snapshot {
            tools.selectedSegment = Int(snapshot.layers[item.tag]) - 1
            message("Drag to replace \(item.title) using the selected color and width.")
        } else { message("Drag to add a new annotation.") }
        canvas.tool = UInt32(tools.selectedSegment + 1)
        controls()
    }

    private func display(_ frame: EditorFrame) throws {
        try canvas.show(frame)
        snapshot = frame
        sizeLabel.stringValue = "\(frame.size.width) × \(frame.size.height) px"
            + (frame.assumedSRGB ? "  ·  Assuming sRGB, colors may differ" : "")
        let names = ["", "Rectangle", "Line", "Arrow", "Pen"]
        layers.removeAllItems()
        layers.addItem(withTitle: "New annotation")
        for (i, kind) in frame.layers.enumerated() where kind > 0 && kind < names.count {
            layers.addItem(withTitle: "\(names[Int(kind)]) #\(i+1)")
            layers.lastItem?.tag = i
        }
        layers.selectItem(at: 0)
        isDocumentEdited = frame.version != saved
        message("Drag to draw  ·  1–4 tools  ·  ⌘Z undo  ·  ⇧⌘Z redo")
    }

    // Creation and retirement stay on the worker. Deliver the ticket to
    // the main thread before submitting any potentially blocking operation.
    private func run<T>(_ supplied: Ticket? = nil, _ task: @escaping (Bridge, Ticket) throws -> T,
                        done: @escaping (Result<T, Error>, Ticket?) -> Void) {
        guard !working, !closing else { return }
        cancelled = false
        working = true
        message("Working…  ·  Esc to cancel")
        controls()
        func complete(_ result: Result<T, Error>, _ ticket: Ticket?) {
            if !closing { done(result, ticket) }
            active = nil
            if let ticket {
                worker.enqueue({ try $0.end(ticket) }) { [weak self] end in
                    if case .failure(let error) = end { self?.message(error.localizedDescription) }
                }
            }
            working = false
            if closing { discard() } else { controls() }
        }
        func execute(_ result: Result<Ticket, Error>) {
            do {
                let ticket = try result.get()
                active = ticket
                if cancelled || closing {
                    ticket.cancel()
                    complete(.failure(CaptureFailure(6)), ticket)
                    return
                }
                worker.enqueue({ try task($0, ticket) }) { complete($0, ticket) }
            } catch { complete(.failure(error), nil) }
        }
        if let supplied { execute(.success(supplied)) }
        else if let (generation, epoch) = next() {
            worker.enqueue({ try $0.begin(generation, epoch: epoch) }, execute)
        } else { complete(.failure(CaptureFailure(4)), nil) }
    }

    func start(_ ticket: Ticket, assumed: Bool) {
        run(ticket, { bridge, t in
            try bridge.startEditing(t, assumed: assumed)
            return try bridge.preview(t)
        }, done: loaded)
    }

    func open(_ url: URL) {
        replacePinId = nil
        pinButton.title = "Pin"
        run(nil, { bridge, t in
            try bridge.openDocument(t, url)
            return try bridge.preview(t)
        }, done: loaded)
    }

    func startFromPin(_ pinId: UInt64, closePin: Bool) {
        replacePinId = closePin ? nil : pinId
        pinButton.title = closePin ? "Pin" : "Update Pin"
        run(nil, { bridge, t in
            try bridge.reeditPin(t, pinId: pinId, closePin: closePin)
            return try bridge.preview(t)
        }, done: loaded)
    }

    @objc func pinImage() {
        pinCurrent()
    }

    func pinCurrent(completion: ((Result<PinSnapshot, Error>) -> Void)? = nil) {
        guard picker == nil, !reviewing, let snapshot else { return }
        let replaceId = replacePinId ?? 0
        let screenOrigin = CGPoint(x: frame.minX + 36, y: frame.minY + 36)
        run(nil, { bridge, t -> (PinSnapshot, Data) in
            try bridge.verifyPreview(t, snapshot)
            let snap = try bridge.pinFromEditor(
                t, version: snapshot.version, replacePinId: replaceId,
                originX: Int64(screenOrigin.x.rounded()), originY: Int64(screenOrigin.y.rounded()))
            let pixels = try bridge.pinRgba(snap.pinId, expectedBytes: snap.rgbaLen)
            return (snap, pixels)
        }) { [weak self] result, _ in
            guard let self else { return }
            do {
                let (snap, pixels) = try result.get()
                self.saved = snapshot.version
                self.isDocumentEdited = false
                self.onPinned?(snap, pixels, replaceId != 0)
                self.message(replaceId != 0 ? "Updated floating pin" : "Pinned selection")
                completion?(.success(snap))
            } catch {
                self.message(error.localizedDescription)
                completion?(.failure(error))
            }
        }
    }

    private func loaded(_ result: Result<EditorFrame, Error>, _ ticket: Ticket?) {
        do { try display(result.get()) }
        catch {
            message(error.localizedDescription)
            if snapshot == nil {
                // No editable state has been presented yet.
                retryButton.title = "Close"
                retryButton.action = #selector(escape)
            }
        }
    }

    @objc private func retry() {
        run(nil, { try $0.preview($1) }) { result, _ in
            do { try self.display(result.get()) }
            catch { self.message(error.localizedDescription) }
        }
    }

    private func draw(_ points: [CapturePoint]) {
        let index = layers.indexOfSelectedItem == 0 ? UInt32.max : UInt32(layers.selectedTag())
        change(Drawing(command: canvas.tool, index: index, rgba: palette[colors.indexOfSelectedItem].1,
                       width16: [16,48,96,192][widths.indexOfSelectedItem], points: points))
    }

    private func change(_ drawing: Drawing) {
        guard canvas.enabled, let snapshot else { return }
        let version = snapshot.version
        run(nil, { bridge, t -> Result<EditorFrame, Error> in
            try bridge.edit(t, at: version, drawing)
            // Once the command succeeds a cancelled repaint cannot roll back
            // the journal. Hide the obsolete image until a fresh read succeeds.
            return Result { try bridge.preview(t) }
        }) { result, _ in
            do {
                let refresh = try result.get()
                switch Int(drawing.command) {
                case SP_UNDO: self.undoCount -= 1; self.redoCount += 1
                case SP_REDO: self.undoCount += 1; self.redoCount -= 1
                default: self.undoCount = min(256, self.undoCount+1); self.redoCount = 0
                }
                self.snapshot = nil
                self.isDocumentEdited = true
                try self.canvas.show(nil)
                try self.display(refresh.get())
            } catch { self.message(error.localizedDescription) }
        }
    }

    @objc private func undoEdit() { if undoCount > 0 { change(Drawing(command: UInt32(SP_UNDO))) } }
    @objc private func redoEdit() { if redoCount > 0 { change(Drawing(command: UInt32(SP_REDO))) } }
    @objc private func removeLayer() {
        guard layers.indexOfSelectedItem > 0 else { return }
        change(Drawing(command: UInt32(SP_REMOVE), index: UInt32(layers.selectedTag())))
    }

    @objc func reviewShare() {
        guard canvas.enabled, snapshot != nil else { return }
        reviewing = true
        title = "SightParcel  ·  Share Preview"
        message("Review this image before saving. No file is sent.")
        controls()
    }

    @objc private func back() {
        reviewing = false
        title = "SightParcel  ·  Annotate"
        pickTool()
    }

    @objc private func saveEditable() { choose(.editable) }
    @objc private func saveImage() { choose(.png) }
    @objc private func saveShare() { choose(.share) }
    @objc private func copyImage() { export(.copy) }

    private func choose(_ kind: Output) {
        guard !working, !closing, picker == nil, snapshot != nil, reviewing == (kind == .share) else { return }
        let panel = NSSavePanel()
        picker = panel
        panel.canCreateDirectories = false
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = kind == .png ? "Selection.png" : (reviewing ? "Share.capart" : "Selection.capart")
        if kind == .png { panel.allowedContentTypes = [.png] }
        panel.prompt = kind == .editable ? "Save Editable Copy" : "Save"
        panel.message = kind == .editable
            ? "Save Editable Copy retains the selection before cropping, hidden annotations and any existing local recognition data. 保存可编辑副本会保留裁剪前选区、隐藏标注及已有的本地识别信息。 Choose a new local .capart name."
            : "Use a new local \(kind == .png ? ".png" : ".capart") name. Existing items cannot be replaced."
        controls()
        panel.beginSheetModal(for: self) { [weak self, weak panel] response in
            guard let self, let panel, self.picker === panel else { return }
            self.picker = nil
            self.controls()
            if response == .OK, let url = panel.url { self.export(kind, to: url) }
        }
    }

    func export(_ kind: Output, to url: URL? = nil) {
        guard picker == nil, let snapshot, reviewing == (kind == .share) else { return }
        run(nil, { bridge, t -> Data? in
            try bridge.verifyPreview(t, snapshot)
            if kind == .copy || kind == .png {
                try bridge.prepare(t)
                if kind == .copy { return try bridge.png(t) }
            }
            guard let url else { throw CaptureFailure(1) }
            if kind == .png { try bridge.save(t, to: url) }
            else { try bridge.writeDocument(t, to: url, version: snapshot.version, share: kind == .share) }
            return nil
        }) { result, ticket in
            do {
                if let png = try result.get(), let ticket {
                    try Clipboard.publish(png, ticket: ticket)
                    #if DEVICE_TRIALS
                    self.publishedChange = NSPasteboard.general.changeCount
                    #endif
                }
                if kind == .editable {
                    self.saved = snapshot.version
                    self.isDocumentEdited = false
                }
                if self.reviewing { self.back() }
                self.message(kind == .copy ? "Image copied" : "Saved a new local copy")
            } catch { self.message(error.localizedDescription) }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard picker == nil, attachedSheet == nil else { return super.performKeyEquivalent(with: event) }
        if event.keyCode == 53 { escape(); return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "w" { performClose(nil); return true }
        guard canvas.enabled else { return super.performKeyEquivalent(with: event) }
        if flags.isEmpty, let key, let n = Int(key), (1...4).contains(n) {
            tools.selectedSegment = n-1
            pickTool()
            return true
        }
        if flags == [.command, .shift], key == "z" { redoEdit(); return true }
        if flags == [.command, .shift], key == "s" { saveImage(); return true }
        if flags == .command {
            switch key {
            case "z": undoEdit()
            case "s": saveEditable()
            case "c": copyImage()
            case "p": pinImage()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { escape() }

    @objc func escape() {
        if let picker { picker.cancel(nil); return }
        if working { cancelled = true; active?.cancel(); return }
        if canvas.abortDrag() { return }
        if reviewing { back(); return }
        performClose(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !working else { escape(); return false }
        guard picker == nil else { picker?.cancel(nil); return false }
        guard isDocumentEdited else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard unsaved annotations?"
        alert.informativeText = "Save an editable copy to keep the layers."
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) { shutDown() }

    func shutDown() {
        guard !closing else { return }
        closing = true
        active?.cancel()
        let sheet = picker
        picker = nil
        sheet?.cancel(nil)
        if !working { discard() }
    }

    private func discard() {
        try? canvas.show(nil)
        snapshot = nil
        worker.enqueue({ try $0.closeDocument() }) { result in
            do { try result.get(); self.finished(nil) }
            catch { self.finished(error) }
        }
    }
}
