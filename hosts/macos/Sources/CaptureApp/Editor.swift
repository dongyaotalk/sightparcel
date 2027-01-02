import AppKit
import UniformTypeIdentifiers

final class EditorWindow: NSWindow, NSWindowDelegate {
    enum Output { case editable, png, share, copy }
    private struct EditOutcome {
        let committed: Bool
        let refresh: Result<EditorSnapshot, Error>
    }
    private let worker: CaptureWorker
    private let next: () -> (UInt64, UInt64)?
    private let finished: (Error?) -> Void
    var onPinned: ((PinSnapshot, SharedPinImage, Bool) -> Void)?
    var onEditedChanged: ((Bool) -> Void)?
    private let toolDefaultsProvider: ((Int) -> ToolStyle)?
    private let rememberToolStyles: Bool
    private let onSetDefaultStyle: ((Int, ToolStyle) -> Void)?
    private let resolvePNGDestination: (() -> URL?)?
    private var sessionToolStyles: [Int: ToolStyle] = [:]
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
    private var annotations: [InlineAnnotation] = []
    // Single source of truth for canvas selection, layer menu and Delete.
    private var selectedIndex: Int?
    private var syncingSelection = false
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
    private let defaultStyleButton: ToolbarActionButton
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
    var messageForTest: String { status.stringValue }
    var undoDepthForTest: Int { undoCount }
    var redoDepthForTest: Int { redoCount }
    var retryVisibleForTest: Bool { !retryButton.isHidden }
    // Test seam: replaces the preview read after an accepted edit so harnesses
    // can inject a repaint failure without changing the committed journal.
    var previewReader: ((Bridge, Ticket) throws -> EditorSnapshot)?
    var undoButtonFrame: CGRect { undoButton.frame }
    var redoButtonFrame: CGRect { redoButton.frame }
    var isUndoEnabled: Bool { undoButton.isEnabled }
    var isRedoEnabled: Bool { redoButton.isEnabled }
    var toolButtonsForTest: [ToolbarActionButton] { toolButtons }
    var defaultStyleButtonForTest: ToolbarActionButton { defaultStyleButton }
    var currentStyleForTest: ToolStyle { ToolStyle(colorIndex: colorSwatchBar.selectedIndex,
                                                    widthIndex: strokeWidthBar.selectedIndex) }

    override var isDocumentEdited: Bool {
        didSet { onEditedChanged?(isDocumentEdited) }
    }

    init(worker: CaptureWorker, next: @escaping () -> (UInt64, UInt64)?,
         finished: @escaping (Error?) -> Void,
         toolDefaults: ((Int) -> ToolStyle)? = nil,
         rememberToolStyles: Bool = true,
         onSetDefaultStyle: ((Int, ToolStyle) -> Void)? = nil,
         resolvePNGDestination: (() -> URL?)? = nil) {
        self.worker = worker
        self.next = next
        self.finished = finished
        self.toolDefaultsProvider = toolDefaults
        self.rememberToolStyles = rememberToolStyles
        self.onSetDefaultStyle = onSetDefaultStyle
        self.resolvePNGDestination = resolvePNGDestination

        let names = L10n.colorNames
        let entries = zip(names, paletteValues).map { ColorSwatchBar.Entry(name: $0.0, rgba: $0.1) }
        let initialStyle = toolDefaults?(Int(InlineTool.arrow.command)) ?? .defaultStyle
        colorSwatchBar = ColorSwatchBar(entries: entries, selected: initialStyle.colorIndex)
        strokeWidthBar = StrokeWidthBar(selected: initialStyle.widthIndex)

        removeButton = ToolbarActionButton(id: "editor.delete", icon: .delete, title: L10n.actionDelete, target: nil, action: nil)
        undoButton = ToolbarActionButton(id: "editor.undo", icon: .undo, title: L10n.actionUndo, shortcut: "⌘Z", target: nil, action: nil)
        redoButton = ToolbarActionButton(id: "editor.redo", icon: .redo, title: L10n.actionRedo, shortcut: "⇧⌘Z", target: nil, action: nil)
        pinButton = ToolbarActionButton(id: "editor.pin", icon: .pin, title: L10n.actionPin, showTitle: true, shortcut: "⌘P", target: nil, action: nil)
        saveEditableButton = ToolbarActionButton(id: "editor.saveEditable", icon: .editableCopy, title: L10n.editorSaveEditable, showTitle: true, shortcut: "⌘S", target: nil, action: nil)
        reviewShareButton = ToolbarActionButton(id: "editor.reviewShare", icon: .reviewShare, title: L10n.editorReviewShare, showTitle: true, target: nil, action: nil)
        exportPngButton = ToolbarActionButton(id: "editor.exportPng", icon: .savePng, title: L10n.editorExportPng, showTitle: true, shortcut: "⇧⌘S", target: nil, action: nil)
        defaultStyleButton = ToolbarActionButton(id: "editor.setDefault", icon: .toolPen, title: L10n.editorSetDefaultStyle, showTitle: true, target: nil, action: nil)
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

        let toolSpecs: [(String, ActionIcon)] = [
            ("editor.tool.rect", .toolRect),
            ("editor.tool.line", .toolLine),
            ("editor.tool.arrow", .toolArrow),
            ("editor.tool.pen", .toolPen),
            ("editor.tool.ellipse", .toolEllipse),
            ("editor.tool.mosaic", .toolMosaic),
            ("editor.tool.text", .toolText),
            ("editor.tool.step", .toolStep),
            ("editor.tool.highlight", .toolHighlight),
        ]
        toolButtons = toolSpecs.enumerated().map { idx, spec in
            let tool = InlineTool(rawValue: UInt32(idx + 1)) ?? .rectangle
            let btn = ToolbarActionButton(
                id: spec.0,
                icon: spec.1,
                title: L10n.toolName(Int(tool.command)),
                shortcut: "\(idx + 1)",
                role: .toolToggle(selected: idx == selectedToolIndex),
                target: self,
                action: #selector(toolButtonClicked(_:))
            )
            btn.tag = idx
            if tool == .mosaic {
                btn.toolTip = L10n.tooltip(L10n.toolMosaic, shortcut: "\(idx + 1)", reason: L10n.mosaicNotRedaction)
            }
            return btn
        }
        canvas.tool = selectedInlineTool.command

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
        colorSwatchBar.onSelect = { [weak self] _ in self?.userChangedStyle() }
        strokeWidthBar.onSelect = { [weak self] _ in self?.userChangedStyle() }
        row(actions, [
            wire(pinButton, #selector(pinImage)),
            wire(saveEditableButton, #selector(saveEditable)),
            wire(reviewShareButton, #selector(reviewShare)),
            wire(defaultStyleButton, #selector(setAsDefaultStyle)),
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
        canvas.selectionChanged = { [weak self] annotation in
            self?.canvasSelectionChanged(annotation)
        }
        canvas.textCommit = { [weak self] text, origin, existing, fontSize in
            self?.commitText(text, origin: origin, existing: existing, fontSize: fontSize)
        }
        canvas.stepPlace = { [weak self] local in self?.placeStep(local) }
        canvas.stepCommit = { [weak self] step, raw in self?.commitStepNumber(step, raw: raw) }
        canvas.moveCommit = { [weak self] original, modified, isHandle in
            self?.commitMove(original, modified, isHandle: isHandle)
        }
        controls()
    }

    private func message(_ text: String) {
        status.stringValue = text
        status.toolTip = text
    }

    private var selectedInlineTool: InlineTool {
        InlineTool(rawValue: UInt32(selectedToolIndex + 1)) ?? .rectangle
    }

    private static func toolIndex(forCommand kind: Int) -> Int? {
        guard let tool = InlineTool(command: UInt32(kind)) else { return nil }
        return Int(tool.rawValue) - 1
    }

    private func updateToolVisuals() {
        let next = SelectionView.nextStepNumber(in: annotations)
        for (i, btn) in toolButtons.enumerated() {
            let selected = (i == selectedToolIndex)
            let tool = InlineTool(rawValue: UInt32(i + 1)) ?? .rectangle
            btn.buttonRole = .toolToggle(selected: selected)
            let title: String
            if tool == .step {
                title = next.map { L10n.stepToolNext(Int($0)) } ?? L10n.stepToolAtLimit
            } else {
                title = L10n.toolName(Int(tool.command))
            }
            btn.applyContent(title: title, shortcut: "\(i + 1)")
            if tool == .step {
                btn.setCustomImage(StepToolIcon.image(next: next, description: title))
            }
        }
    }

    // Canvas clicks publish the selected object; keep the layer menu and the
    // Delete command pointed at the same object.
    private func canvasSelectionChanged(_ annotation: InlineAnnotation?) {
        guard !syncingSelection else { return }
        selectedIndex = annotation?.index
        if let annotation { syncStyleControls(to: annotation) }
        syncLayerPopup()
        controls()
    }

    private func syncLayerPopup() {
        guard let index = selectedIndex, let pos = layerPosition(forIndex: index) else {
            layers.selectItem(at: 0)
            return
        }
        layers.selectItem(at: pos)
    }

    private func layerPosition(forIndex index: Int) -> Int? {
        guard index >= 0 else { return nil }
        for pos in 1..<layers.numberOfItems where layers.item(at: pos)?.tag == index {
            return pos
        }
        return nil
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

        let canRemove = editing && selectedIndex != nil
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
        selectedIndex = nil
        layers.selectItem(at: 0)
        syncingSelection = true
        canvas.selectAnnotation(index: nil)
        syncingSelection = false
        let tool = selectedInlineTool
        canvas.tool = tool.command
        applyStyleForTool(tool)
        if tool == .mosaic {
            message(L10n.mosaicNotRedaction)
        } else if tool == .text {
            message(L10n.editorTextHint)
        } else {
            message(L10n.editorHintDraw)
        }
        controls()
    }

    @objc func pickLayer() {
        canvas.abortDrag()
        if let item = layers.selectedItem, layers.indexOfSelectedItem > 0, let snapshot,
           item.tag >= 0, item.tag < snapshot.layers.count {
            let index = item.tag
            selectedIndex = index
            selectedToolIndex = Self.toolIndex(forCommand: Int(snapshot.layers[index])) ?? 0
            canvas.tool = selectedInlineTool.command
            if let a = annotations.first(where: { $0.index == index }) { syncStyleControls(to: a) }
            syncingSelection = true
            canvas.selectAnnotation(index: index)
            syncingSelection = false
            message(L10n.editorHintReplaceLayer(item.title))
        } else {
            selectedIndex = nil
            syncingSelection = true
            canvas.selectAnnotation(index: nil)
            syncingSelection = false
            message(L10n.editorHintAddLayer)
        }
        canvas.tool = selectedInlineTool.command
        controls()
    }

    private func paletteIndex(for rgba: UInt32) -> Int {
        let rgb = rgba & 0xffffff00
        if let exact = paletteValues.firstIndex(where: { ($0 & 0xffffff00) == rgb }) { return exact }
        return 0
    }

    private func widthIndex(for width16: UInt32) -> Int {
        if let exact = StrokeWidthBar.defaultOptions.firstIndex(where: { $0.width16 == width16 }) { return exact }
        return 1
    }

    private func syncStyleControls(to annotation: InlineAnnotation) {
        colorSwatchBar.select(paletteIndex(for: annotation.rgba))
        strokeWidthBar.select(widthIndex(for: annotation.width16))
    }

    private func applyStyleForTool(_ tool: InlineTool) {
        let command = Int(tool.command)
        let style: ToolStyle
        if rememberToolStyles, let remembered = sessionToolStyles[command] {
            style = remembered
        } else if let provided = toolDefaultsProvider?(command) {
            style = provided
        } else {
            style = .defaultStyle
        }
        colorSwatchBar.select(style.colorIndex)
        strokeWidthBar.select(style.widthIndex)
    }

    private func currentStyle() -> ToolStyle {
        ToolStyle(colorIndex: colorSwatchBar.selectedIndex, widthIndex: strokeWidthBar.selectedIndex)
    }

    private func userChangedStyle() {
        let style = currentStyle()
        let tool = selectedInlineTool
        if rememberToolStyles { sessionToolStyles[Int(tool.command)] = style }
        guard let index = selectedIndex,
              let existing = annotations.first(where: { $0.index == index }),
              existing.kind == tool else { return }
        var drawing = Drawing(command: existing.kind.command, index: UInt32(existing.index),
                              rgba: paletteValues[style.colorIndex],
                              width16: StrokeWidthBar.defaultOptions[style.widthIndex].width16)
        drawing.points = existing.kind == .pen
            ? existing.points.map(\.capturePoint)
            : [existing.start.capturePoint, existing.end.capturePoint]
        let alpha = existing.rgba & 0xff
        drawing.rgba = (drawing.rgba & 0xffffff00) | alpha
        if let fill = existing.fillRGBA {
            let fillRGB = drawing.rgba & 0xffffff00
            drawing.fillRGBA = fillRGB | (fill & 0xff)
        }
        drawing.aux = existing.aux
        if existing.kind == .text { drawing.text = existing.text }
        message(L10n.editorStyleCurrent)
        change(drawing)
    }

    @objc private func setAsDefaultStyle() {
        let command = selectedIndex.flatMap { idx in
            annotations.first(where: { $0.index == idx }).map { Int($0.kind.command) }
        } ?? Int(selectedInlineTool.command)
        let style = currentStyle()
        onSetDefaultStyle?(command, style)
        message(L10n.editorStyleDefaultSet)
    }

    func applyUserStyleForTest(color: Int, width: Int) {
        colorSwatchBar.select(color)
        strokeWidthBar.select(width)
        userChangedStyle()
    }

    func setAsDefaultStyleForTest() { setAsDefaultStyle() }

    private func display(_ frame: EditorFrame, annotations list: [InlineAnnotation]) throws {
        try canvas.show(frame)
        annotations = list
        canvas.showAnnotations(list)
        snapshot = frame
        sizeLabel.stringValue = "\(frame.size.width) × \(frame.size.height) px"
            + (frame.assumedSRGB ? L10n.editorAssumedSrgbSuffix : "")
        layers.removeAllItems()
        layers.addItem(withTitle: L10n.editorNewAnnotation)
        let validKinds = Set([1, 2, 3, 4, 8, 9, 10, 11, 12])
        for (i, kind) in frame.layers.enumerated() where validKinds.contains(Int(kind)) {
            layers.addItem(withTitle: "\(L10n.toolName(Int(kind))) #\(i + 1)")
            layers.lastItem?.tag = i
        }
        layers.selectItem(at: 0)
        selectedIndex = nil
        isDocumentEdited = frame.version != saved
        if selectedInlineTool == .mosaic {
            message(L10n.mosaicNotRedaction)
        } else {
            message(L10n.editorHintDraw)
        }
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
            return try bridge.previewSnapshot(t)
        }, done: loaded)
    }

    // Continue an inline annotation document that already lives on the worker.
    func startExisting(undoCount: Int, redoCount: Int) {
        self.undoCount = max(0, min(256, undoCount))
        self.redoCount = max(0, min(256, redoCount))
        run(nil, { bridge, t in try bridge.previewSnapshot(t) }, done: loaded)
    }

    func open(_ url: URL) {
        replacePinId = nil
        pinButton.applyContent(title: L10n.actionPin, shortcut: "⌘P")
        run(nil, { bridge, t in
            try bridge.openDocument(t, url)
            return try bridge.previewSnapshot(t)
        }, done: loaded)
    }

    func startFromPin(_ pinId: UInt64, closePin: Bool) {
        replacePinId = closePin ? nil : pinId
        pinButton.applyContent(title: closePin ? L10n.actionPin : L10n.actionUpdatePin, shortcut: "⌘P")
        run(nil, { bridge, t in
            try bridge.reeditPin(t, pinId: pinId, closePin: closePin)
            return try bridge.previewSnapshot(t)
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

    private func loaded(_ result: Result<EditorSnapshot, Error>, _ ticket: Ticket?) {
        do {
            let snap = try result.get()
            try display(snap.frame, annotations: snap.annotations)
        }
        catch {
            message(error.localizedDescription)
            if snapshot == nil {
                // No editable state has been presented yet.
                retryButton.applyContent(title: L10n.editorClose)
                retryButton.action = #selector(escape)
            }
        }
    }

    @objc func retry() {
        run(nil, { bridge, ticket in try self.readPreview(bridge, ticket) }) { [weak self] result, _ in
            guard let self else { return }
            do {
                let snap = try result.get()
                try self.canvas.show(nil)
                try self.display(snap.frame, annotations: snap.annotations)
            } catch { self.message(error.localizedDescription) }
        }
    }

    // Test seam: allows harnesses to fail the repaint read without touching
    // the committed Rust journal.
    private func readPreview(_ bridge: Bridge, _ ticket: Ticket) throws -> EditorSnapshot {
        if let previewReader { return try previewReader(bridge, ticket) }
        return try bridge.previewSnapshot(ticket)
    }

    private func draw(_ points: [CapturePoint]) {
        let tool = selectedInlineTool
        guard tool != .text && tool != .step else { return }
        // Redraw replaces the selected layer only when its kind matches the
        // active tool; any other stroke becomes a new layer.
        let replaceIndex: UInt32? = selectedIndex.flatMap { idx in
            guard let a = annotations.first(where: { $0.index == idx }), a.kind == tool else { return nil }
            return UInt32(idx)
        }
        let index = replaceIndex ?? UInt32.max
        let rgba = paletteValues[colorSwatchBar.selectedIndex]
        var drawing = Drawing(command: tool.command, index: index, rgba: rgba,
                              width16: strokeWidthBar.selectedWidth16, points: points)
        if tool == .highlight {
            let rgb = rgba & 0xffffff00
            drawing.rgba = rgb | 0xb3
            drawing.fillRGBA = rgb | 0x66
        } else if tool == .mosaic {
            drawing.aux = 12
        }
        change(drawing)
    }

    private func placeStep(_ local: InlinePoint) {
        guard canvas.enabled, let snapshot else { return }
        guard let number = SelectionView.nextStepNumber(in: annotations) else {
            message(L10n.stepLimitReached)
            return
        }
        let W = Int64(snapshot.size.width) * 16, H = Int64(snapshot.size.height) * 16
        let side = min(44 * 16, W, H)
        guard side > 0 else { return }
        let x0 = min(max(local.x16 - side / 2, 0), max(0, W - side))
        let y0 = min(max(local.y16 - side / 2, 0), max(0, H - side))
        let start = InlinePoint(x16: x0, y16: y0)
        let end = InlinePoint(x16: x0 + side, y16: y0 + side)
        var drawing = Drawing(command: InlineTool.step.command, index: UInt32.max,
                              rgba: paletteValues[colorSwatchBar.selectedIndex],
                              width16: strokeWidthBar.selectedWidth16,
                              points: [start.capturePoint, end.capturePoint])
        drawing.aux = number
        change(drawing)
    }

    private func commitText(_ raw: String, origin: InlinePoint, existing: InlineAnnotation?, fontSize: CGFloat) {
        guard canvas.enabled, let snapshot else { return }
        if raw.isEmpty { return }
        if let existing, raw == existing.text { return }
        if raw.count > 256 || raw.utf8.count > 1024 {
            message(L10n.textTooLong); return
        }
        let mask: TextMask.Result
        do { mask = try TextMask.make(text: raw, fontSize: fontSize) }
        catch { message(error.localizedDescription); return }
        let W = Int64(snapshot.size.width) * 16, H = Int64(snapshot.size.height) * 16
        let mw = Int64(mask.width) * 16, mh = Int64(mask.height) * 16
        guard mw <= W, mh <= H else { message(L10n.textTooLarge); return }
        var x0 = existing?.bounds.minX ?? origin.x16
        var y0 = existing?.bounds.minY ?? origin.y16
        x0 = min(max(x0, 0), max(0, W - mw))
        y0 = min(max(y0, 0), max(0, H - mh))
        x0 = (x0 / 16) * 16
        y0 = (y0 / 16) * 16
        let start = InlinePoint(x16: x0, y16: y0)
        let end = InlinePoint(x16: x0 + mw, y16: y0 + mh)
        let rgba = existing?.rgba ?? paletteValues[colorSwatchBar.selectedIndex]
        let width16 = existing?.width16 ?? strokeWidthBar.selectedWidth16
        let index: UInt32 = existing.map { UInt32($0.index) } ?? UInt32.max
        var drawing = Drawing(command: InlineTool.text.command, index: index, rgba: rgba,
                              width16: width16, points: [start.capturePoint, end.capturePoint])
        drawing.aux = UInt32((fontSize * 16).rounded())
        drawing.text = raw
        drawing.mask = mask.data
        drawing.maskWidth = UInt32(mask.width)
        drawing.maskHeight = UInt32(mask.height)
        change(drawing)
    }

    private func commitStepNumber(_ step: InlineAnnotation, raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), (1...999).contains(value) else {
            message((Int(trimmed) ?? 0) > 999 ? L10n.stepLimitReached : L10n.stepInvalid)
            return
        }
        guard UInt32(value) != step.aux else { return }
        var drawing = Drawing(command: InlineTool.step.command, index: UInt32(step.index),
                              rgba: step.rgba, width16: step.width16,
                              points: [step.start.capturePoint, step.end.capturePoint])
        drawing.aux = UInt32(value)
        change(drawing)
    }

    private func commitMove(_ original: InlineAnnotation, _ modified: InlineAnnotation, isHandle: Bool) {
        var drawing = Drawing(command: original.kind.command, index: UInt32(original.index),
                              rgba: modified.rgba, width16: modified.width16)
        drawing.points = original.kind == .pen
            ? modified.points.map(\.capturePoint)
            : [modified.start.capturePoint, modified.end.capturePoint]
        drawing.fillRGBA = modified.fillRGBA
        drawing.aux = modified.aux
        if original.kind == .text {
            drawing.text = modified.text
            // Moving text omits the mask bytes; Rust verifies identical text/font/size
            // and reuses the original mask resource id.
        }
        change(drawing)
    }

    private func change(_ drawing: Drawing) {
        guard canvas.enabled, let snapshot else { return }
        let version = snapshot.version
        // Keep the commit result separate from the repaint result: a Rust
        // command that was accepted must update history and the unsaved flag
        // even when its repaint is cancelled.
        run(nil, { bridge, t -> EditOutcome in
            do {
                try bridge.edit(t, at: version, drawing)
            } catch {
                return EditOutcome(committed: false, refresh: .failure(error))
            }
            return EditOutcome(committed: true, refresh: Result { try self.readPreview(bridge, t) })
        }) { [weak self] result, _ in
            guard let self else { return }
            let outcome: EditOutcome
            switch result {
            case .failure(let error):
                self.message(error.localizedDescription)
                return
            case .success(let value):
                outcome = value
            }
            guard outcome.committed else {
                if case .failure(let error) = outcome.refresh {
                    self.message(error.localizedDescription)
                }
                return
            }
            switch Int(drawing.command) {
            case SP_UNDO: self.undoCount -= 1; self.redoCount += 1
            case SP_REDO: self.undoCount += 1; self.redoCount -= 1
            default: self.undoCount = min(256, self.undoCount + 1); self.redoCount = 0
            }
            self.isDocumentEdited = true
            switch outcome.refresh {
            case .success(let refreshed):
                do {
                    self.snapshot = nil
                    try self.canvas.show(nil)
                    try self.display(refreshed.frame, annotations: refreshed.annotations)
                } catch {
                    self.hideStalePreview()
                    self.message(L10n.editorRefreshNeeded(error.localizedDescription))
                }
            case .failure(let error):
                // The journal advanced but the new pixels are unavailable:
                // hide the obsolete image, disable old-version output and offer Refresh.
                self.hideStalePreview()
                self.message(L10n.editorRefreshNeeded(error.localizedDescription))
            }
        }
    }

    // Drop the obsolete preview without touching the committed document.
    private func hideStalePreview() {
        snapshot = nil
        annotations = []
        selectedIndex = nil
        try? canvas.show(nil)
        layers.removeAllItems()
        layers.addItem(withTitle: L10n.editorNewAnnotation)
        layers.selectItem(at: 0)
        controls()
    }

    @objc private func undoEdit() { if undoCount > 0 { change(Drawing(command: UInt32(SP_UNDO))) } }
    @objc private func redoEdit() { if redoCount > 0 { change(Drawing(command: UInt32(SP_REDO))) } }
    @objc func removeLayer() {
        guard canvas.enabled, snapshot != nil, let index = selectedIndex else { return }
        change(Drawing(command: UInt32(SP_REMOVE), index: UInt32(index)))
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
        if kind == .png, let url = resolvePNGDestination?(), !FileManager.default.fileExists(atPath: url.path) {
            export(.png, to: url)
            return
        }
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
        if firstResponder is NSTextView { return super.performKeyEquivalent(with: event) }
        if event.keyCode == 53 { escape(); return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "w" { performClose(nil); return true }
        guard canvas.enabled else { return super.performKeyEquivalent(with: event) }
        if flags.isEmpty, let tool = AnnotationShortcut.tool(forKeyCode: event.keyCode) {
            selectTool(Int(tool.rawValue) - 1)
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
        if canvas.cancelEditorIfNeeded() { return }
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
