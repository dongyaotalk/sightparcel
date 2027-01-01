import AppKit
import UniformTypeIdentifiers

final class EditorWindow: NSWindow, NSWindowDelegate {
    enum Output { case editable, png, share, copy }
    private let worker: CaptureWorker
    private let next: () -> (UInt64, UInt64)?
    private let finished: (Error?) -> Void
    var onPinned: ((PinSnapshot, SharedPinImage, Bool) -> Void)?
    var onEditedChanged: ((Bool) -> Void)?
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
    let layers = NSPopUpButton()

    private let paletteValues: [UInt32] = [
        0xff453aff, 0x007affff, 0x20b86bff, 0xffcc00ff, 0xffffffff, 0x16161aff
    ]
    private var toolButtons: [ToolbarActionButton] = []
    private(set) var selectedToolIndex: Int = 2
    let colorSwatchBar: ColorSwatchBar
    let strokeWidthBar: StrokeWidthBar
    private let removeButton: ToolbarActionButton
    private let undoButton: ToolbarActionButton
    private let redoButton: ToolbarActionButton
    private let pinButton: ToolbarActionButton
    private let saveEditableButton: ToolbarActionButton
    private let reviewShareButton: ToolbarActionButton
    private let exportPngButton: ToolbarActionButton
    private let copyImageButton: ToolbarActionButton
    private let backButton: ToolbarActionButton
    private let saveShareButton: ToolbarActionButton
    private let stopButton: ToolbarActionButton
    private let retryButton: ToolbarActionButton
    private let options = NSStackView()
    private let actions = NSStackView()
    private let review = NSStackView()
    private let reviewPrompt = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")

    var selectedColorIndex: Int { colorSwatchBar.selectedIndex }
    var selectedWidthIndex: Int { strokeWidthBar.selectedIndex }
    var undoButtonFrame: CGRect { undoButton.frame }
    var redoButtonFrame: CGRect { redoButton.frame }
    var isUndoEnabled: Bool { undoButton.isEnabled }
    var isRedoEnabled: Bool { redoButton.isEnabled }
    var toolButtonsForTest: [ToolbarActionButton] { toolButtons }

    override var isDocumentEdited: Bool {
        didSet { onEditedChanged?(isDocumentEdited) }
    }

    init(worker: CaptureWorker, next: @escaping () -> (UInt64, UInt64)?,
         finished: @escaping (Error?) -> Void) {
        self.worker = worker
        self.next = next
        self.finished = finished

        let names = L10n.colorNames
        let entries = zip(names, paletteValues).map { ColorSwatchBar.Entry(name: $0.0, rgba: $0.1) }
        colorSwatchBar = ColorSwatchBar(entries: entries, selected: 0)
        strokeWidthBar = StrokeWidthBar(selected: 1)

        removeButton = ToolbarActionButton(id: "editor.delete", icon: .delete, title: L10n.actionDelete, target: nil, action: nil)
        undoButton = ToolbarActionButton(id: "editor.undo", icon: .undo, title: L10n.actionUndo, shortcut: "⌘Z", target: nil, action: nil)
        redoButton = ToolbarActionButton(id: "editor.redo", icon: .redo, title: L10n.actionRedo, shortcut: "⇧⌘Z", target: nil, action: nil)
        pinButton = ToolbarActionButton(id: "editor.pin", icon: .pin, title: L10n.actionPin, showTitle: true, shortcut: "⌘P", target: nil, action: nil)
        saveEditableButton = ToolbarActionButton(id: "editor.saveEditable", icon: .editableCopy, title: L10n.editorSaveEditable, showTitle: true, shortcut: "⌘S", target: nil, action: nil)
        reviewShareButton = ToolbarActionButton(id: "editor.reviewShare", icon: .reviewShare, title: L10n.editorReviewShare, showTitle: true, target: nil, action: nil)
        exportPngButton = ToolbarActionButton(id: "editor.exportPng", icon: .savePng, title: L10n.editorExportPng, showTitle: true, shortcut: "⇧⌘S", target: nil, action: nil)
        copyImageButton = ToolbarActionButton(id: "editor.copy", icon: .copy, title: L10n.editorCopyImage, showTitle: true, shortcut: "⌘C", role: .primaryCopy, target: nil, action: nil)
        backButton = ToolbarActionButton(id: "editor.back", icon: .undo, title: L10n.editorBack, showTitle: true, shortcut: "Esc", target: nil, action: nil)
        saveShareButton = ToolbarActionButton(id: "editor.saveShare", icon: .savePng, title: L10n.editorSaveShare, showTitle: true, role: .primaryCopy, target: nil, action: nil)
        stopButton = ToolbarActionButton(id: "editor.cancelWork", icon: .cancel, title: L10n.actionCancelShort, showTitle: true, shortcut: "Esc", role: .cancelAction, target: nil, action: nil)
        retryButton = ToolbarActionButton(id: "editor.refresh", icon: .redo, title: L10n.editorRefresh, showTitle: true, target: nil, action: nil)

        super.init(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 680),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        title = L10n.editorTitle
        colorSpace = .sRGB
        isReleasedWhenClosed = false
        delegate = self
        contentMinSize = NSSize(width: 920, height: 400)
        configure()
        center()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(canvas)
    }

    private func configure() {
        func wire(_ b: ToolbarActionButton, _ action: Selector) -> ToolbarActionButton {
            b.target = self
            b.action = action
            return b
        }
        func row(_ stack: NSStackView, _ views: [NSView]) {
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 6
            stack.edgeInsets = NSEdgeInsets(top: 7, left: 14, bottom: 7, right: 14)
            for view in views { stack.addArrangedSubview(view) }
        }

        let toolSpecs: [(String, ActionIcon, String, String)] = [
            ("editor.tool.rect", .toolRect, L10n.toolRectangle, "1"),
            ("editor.tool.line", .toolLine, L10n.toolLine, "2"),
            ("editor.tool.arrow", .toolArrow, L10n.toolArrow, "3"),
            ("editor.tool.pen", .toolPen, L10n.toolPen, "4"),
        ]
        toolButtons = toolSpecs.enumerated().map { idx, spec in
            let btn = ToolbarActionButton(
                id: spec.0,
                icon: spec.1,
                title: spec.2,
                shortcut: spec.3,
                role: .toolToggle(selected: idx == selectedToolIndex),
                target: self,
                action: #selector(toolButtonClicked(_:))
            )
            btn.tag = idx
            return btn
        }
        canvas.tool = UInt32(selectedToolIndex + 1)

        layers.addItem(withTitle: L10n.editorNewAnnotation)
        layers.widthAnchor.constraint(equalToConstant: 158).isActive = true
        layers.target = self
        layers.action = #selector(pickLayer)
        layers.toolTip = L10n.editorLayersTooltip
        layers.setAccessibilityLabel(L10n.editorNewAnnotation)

        // Grouped top bar: [Tools 1-4] | [Color Swatches + Stroke Widths] | [Layers + Delete] | [Undo + Redo]
        var topItems: [NSView] = []
        topItems.append(contentsOf: toolButtons)
        topItems.append(ToolbarDividerView())
        topItems.append(colorSwatchBar)
        topItems.append(strokeWidthBar)
        topItems.append(ToolbarDividerView())
        topItems.append(layers)
        topItems.append(wire(removeButton, #selector(removeLayer)))
        topItems.append(ToolbarDividerView())
        topItems.append(wire(undoButton, #selector(undoEdit)))
        topItems.append(wire(redoButton, #selector(redoEdit)))
        row(options, topItems)

        // Grouped output bar: [Pin + Save Editable + Review Share] | [Export PNG + Primary Copy]
        row(actions, [
            wire(pinButton, #selector(pinImage)),
            wire(saveEditableButton, #selector(saveEditable)),
            wire(reviewShareButton, #selector(reviewShare)),
            ToolbarDividerView(),
            wire(exportPngButton, #selector(saveImage)),
            wire(copyImageButton, #selector(copyImage)),
        ])

        reviewPrompt.stringValue = L10n.editorShareBanner
        row(review, [
            reviewPrompt,
            wire(backButton, #selector(back)),
            wire(saveShareButton, #selector(saveShare)),
        ])

        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.textColor = .secondaryLabelColor
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let footer = NSStackView()
        row(footer, [sizeLabel, status, wire(stopButton, #selector(escape)), wire(retryButton, #selector(retry))])
        let root = NSStackView(views: [options, canvas, review, actions, footer])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .centerX
        root.detachesHiddenViews = true
        contentView = root
        canvas.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        footer.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        canvas.commit = { [weak self] points in self?.draw(points) }
        canvas.overflow = { [weak self] in self?.message(L10n.editorStrokeOverflow) }
        controls()
    }

    private func message(_ text: String) {
        status.stringValue = text
        status.toolTip = text
    }

    private func updateToolVisuals() {
        for (i, btn) in toolButtons.enumerated() {
            let selected = (i == selectedToolIndex)
            btn.buttonRole = .toolToggle(selected: selected)
            btn.applyContent(title: L10n.toolName(i + 1), shortcut: "\(i + 1)")
        }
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
        colorSwatchBar.isControlEnabled = editing
        strokeWidthBar.isControlEnabled = editing
        layers.isEnabled = editing

        let canRemove = editing && layers.indexOfSelectedItem > 0
        removeButton.isEnabled = canRemove
        removeButton.applyContent(
            title: L10n.actionDelete,
            reason: canRemove ? nil : L10n.reasonNoSelectedLayer
        )

        let canUndo = editing && undoCount > 0
        undoButton.isEnabled = canUndo
        undoButton.applyContent(
            title: L10n.actionUndo,
            shortcut: "⌘Z",
            reason: canUndo ? nil : L10n.reasonNoUndoHistory
        )

        let canRedo = editing && redoCount > 0
        redoButton.isEnabled = canRedo
        redoButton.applyContent(
            title: L10n.actionRedo,
            shortcut: "⇧⌘Z",
            reason: canRedo ? nil : L10n.reasonNoRedoHistory
        )
        updateToolVisuals()
    }

    @objc private func toolButtonClicked(_ sender: NSButton) {
        selectTool(sender.tag)
    }

    func selectTool(_ index: Int) {
        guard (0..<toolButtons.count).contains(index) else { return }
        selectedToolIndex = index
        pickTool()
    }

    @objc func pickTool() {
        canvas.abortDrag()
        layers.selectItem(at: 0)
        canvas.tool = UInt32(selectedToolIndex + 1)
        message(L10n.editorHintDraw)
        controls()
    }

    @objc func pickLayer() {
        canvas.abortDrag()
        if let item = layers.selectedItem, layers.indexOfSelectedItem > 0, let snapshot {
            selectedToolIndex = max(0, min(toolButtons.count - 1, Int(snapshot.layers[item.tag]) - 1))
            message(L10n.editorHintReplaceLayer(item.title))
        } else {
            message(L10n.editorHintAddLayer)
        }
        canvas.tool = UInt32(selectedToolIndex + 1)
        controls()
    }

    private func display(_ frame: EditorFrame) throws {
        try canvas.show(frame)
        snapshot = frame
        sizeLabel.stringValue = "\(frame.size.width) × \(frame.size.height) px"
            + (frame.assumedSRGB ? L10n.editorAssumedSrgbSuffix : "")
        layers.removeAllItems()
        layers.addItem(withTitle: L10n.editorNewAnnotation)
        for (i, kind) in frame.layers.enumerated() where kind >= 1 && kind <= 4 {
            layers.addItem(withTitle: "\(L10n.toolName(Int(kind))) #\(i + 1)")
            layers.lastItem?.tag = i
        }
        layers.selectItem(at: 0)
        isDocumentEdited = frame.version != saved
        message(L10n.editorHintDraw)
    }

    // Creation and retirement stay on the worker. Deliver the ticket to
    // the main thread before submitting any potentially blocking operation.
    private func run<T>(_ supplied: Ticket? = nil, _ task: @escaping (Bridge, Ticket) throws -> T,
                        done: @escaping (Result<T, Error>, Ticket?) -> Void) {
        guard !working, !closing else { return }
        cancelled = false
        working = true
        message(L10n.editorWorking)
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

    // Continue an inline annotation document that already lives on the worker.
    func startExisting(undoCount: Int, redoCount: Int) {
        self.undoCount = max(0, min(256, undoCount))
        self.redoCount = max(0, min(256, redoCount))
        run(nil, { bridge, t in try bridge.preview(t) }, done: loaded)
    }

    func open(_ url: URL) {
        replacePinId = nil
        pinButton.applyContent(title: L10n.actionPin, shortcut: "⌘P")
        run(nil, { bridge, t in
            try bridge.openDocument(t, url)
            return try bridge.preview(t)
        }, done: loaded)
    }

    func startFromPin(_ pinId: UInt64, closePin: Bool) {
        replacePinId = closePin ? nil : pinId
        pinButton.applyContent(title: closePin ? L10n.actionPin : L10n.actionUpdatePin, shortcut: "⌘P")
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
        run(nil, { bridge, t in
            try bridge.pinReviewed(t, frame: snapshot, replaceId: replaceId,
                                   originX: Int64(screenOrigin.x.rounded()), originY: Int64(screenOrigin.y.rounded()))
        }) { [weak self] result, _ in
            guard let self else { return }
            do {
                let (snap, image) = try result.get()
                self.saved = snapshot.version
                self.isDocumentEdited = false
                self.onPinned?(snap, image, replaceId != 0)
                self.message(replaceId != 0 ? L10n.editorUpdatedPinStatus : L10n.editorPinnedStatus)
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
                retryButton.applyContent(title: L10n.editorClose)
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
        let rgba = paletteValues[colorSwatchBar.selectedIndex]
        change(Drawing(command: canvas.tool, index: index, rgba: rgba,
                       width16: strokeWidthBar.selectedWidth16, points: points))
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
                default: self.undoCount = min(256, self.undoCount + 1); self.redoCount = 0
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
        title = L10n.editorTitleShare
        message(L10n.editorShareStatus)
        controls()
    }

    @objc private func back() {
        reviewing = false
        title = L10n.editorTitle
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
        panel.prompt = kind == .editable ? L10n.editorSaveEditablePrompt : L10n.editorSavePrompt
        panel.message = kind == .editable
            ? L10n.editorSaveEditableMessage
            : L10n.editorSaveNewMessage(ext: kind == .png ? ".png" : ".capart")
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
                self.message(kind == .copy ? L10n.editorCopiedStatus : L10n.editorSavedStatus)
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
            selectTool(n - 1)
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
        alert.messageText = L10n.editorDiscardTitle
        alert.informativeText = L10n.editorDiscardMessage
        alert.addButton(withTitle: L10n.editorKeepEditing)
        alert.addButton(withTitle: L10n.editorDiscard)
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
