import AppKit
import ImageIO
import QuartzCore
import UniformTypeIdentifiers

// Shared straight sRGB CGImage backed by one budget-reserved Data buffer.
// Sibling PinPanel windows referencing the same Rust PinSource share this object.
final class SharedPinImage {
    let size: PixelSize
    let pixels: Data
    let image: CGImage

    init(size: PixelSize, pixels: Data) throws {
        guard pixels.count == size.bytes else { throw CaptureFailure(Int32(SP_INVALID)) }
        let decoded: CGImage = try autoreleasepool {
            guard let provider = CGDataProvider(data: pixels as CFData),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let image = CGImage(
                    width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: size.stride, space: space,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { throw CaptureFailure(Int32(SP_CODEC)) }
            return image
        }
        self.size = size
        self.pixels = pixels
        self.image = decoded
    }
}

private final class WeakPinImage {
    weak var value: SharedPinImage?
    init(_ value: SharedPinImage) { self.value = value }
}

private final class PinContentView: NSView {
    var shared: SharedPinImage? { didSet { needsDisplay = true } }
    var snapshot: PinSnapshot? { didSet { needsDisplay = true } }
    private let badge = NSTextField(labelWithString: "")
    private var badgeTimer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(srgbRed: 0.14, green: 0.56, blue: 0.98, alpha: 0.72).cgColor
        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        badge.textColor = .white
        badge.drawsBackground = true
        badge.backgroundColor = NSColor.black.withAlphaComponent(0.76)
        badge.alignment = .center
        badge.isHidden = true
        addSubview(badge)
    }

    required init?(coder: NSCoder) { nil }

    func showBadge(_ text: String) {
        badge.stringValue = " \(text) "
        badge.sizeToFit()
        let h = badge.frame.height + 4
        let w = badge.frame.width + 8
        badge.frame = NSRect(x: 4, y: max(4, bounds.height - h - 4), width: w, height: h)
        badge.isHidden = false
        badgeTimer?.invalidate()
        badgeTimer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: false) { [weak self] _ in
            self?.badge.isHidden = true
        }
    }

    func reset() {
        badgeTimer?.invalidate()
        badgeTimer = nil
        shared = nil
        snapshot = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let shared, let snap = snapshot, let ctx = NSGraphicsContext.current?.cgContext else {
            return
        }
        let scaledW = max(1, (Double(snap.size.width) * Double(snap.zoomBp) + 5_000.0) / 10_000.0)
        let scaledH = max(1, (Double(snap.size.height) * Double(snap.zoomBp) + 5_000.0) / 10_000.0)
        let scaleX = bounds.width / CGFloat(max(1, snap.viewportW))
        let scaleY = bounds.height / CGFloat(max(1, snap.viewportH))
        let drawW = CGFloat(scaledW) * scaleX
        let drawH = CGFloat(scaledH) * scaleY
        let panX = CGFloat(snap.panX) * scaleX
        let panY = CGFloat(snap.panY) * scaleY
        // Top-left pan maps to AppKit's bottom-left coordinate system.
        let dest = CGRect(x: -panX, y: bounds.height - drawH + panY, width: drawW, height: drawH)
        ctx.interpolationQuality = snap.zoomBp == 10_000 ? .none : .high
        ctx.setBlendMode(.copy)
        ctx.draw(shared.image, in: dest)
    }
}

final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    private let viewContent = PinContentView(frame: .zero)
    private weak var manager: PinManager?
    private(set) var snapshot: PinSnapshot
    private(set) var sharedImage: SharedPinImage?
    private(set) var backingScale: CGFloat
    private var zoomRemainder: CGFloat = 0
    private var opacityRemainder: CGFloat = 0
    private var resizingCorner: (Int, Int, CGPoint, CGFloat)?

    init(snapshot: PinSnapshot, image: SharedPinImage, backingScale: CGFloat, manager: PinManager) {
        self.snapshot = snapshot
        self.sharedImage = image
        self.backingScale = max(1, backingScale)
        self.manager = manager
        let rect = Self.frameFor(snapshot, scale: max(1, backingScale))
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        // Set floating flag first, then explicit NSFloatingWindowLevel so pins
        // stay above ordinary apps without ever occluding overlays or system dialogs.
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .none
        colorSpace = .sRGB
        viewContent.frame = CGRect(origin: .zero, size: rect.size)
        viewContent.autoresizingMask = [.width, .height]
        viewContent.shared = image
        viewContent.snapshot = snapshot
        contentView = viewContent
        setAccessibilityLabel(L10n.pinAccessibilityWindow)
        viewContent.setAccessibilityRole(.image)
        viewContent.setAccessibilityLabel(L10n.pinAccessibilityWindow)
        alphaValue = CGFloat(snapshot.opacity) / 255.0
        NotificationCenter.default.addObserver(
            self, selector: #selector(backingPropertiesChanged),
            name: NSWindow.didChangeBackingPropertiesNotification, object: self
        )
        orderFront(nil)
    }

    @objc private func backingPropertiesChanged() {
        let nextScale = max(1, screen?.backingScaleFactor ?? backingScaleFactor)
        guard nextScale != backingScale else { return }
        backingScale = nextScale
        setFrame(Self.frameFor(snapshot, scale: backingScale), display: snapshot.visible)
    }

    static func frameFor(_ snap: PinSnapshot, scale: CGFloat) -> CGRect {
        let s = max(1, scale)
        let w = max(16, (CGFloat(snap.viewportW) / s).rounded())
        let h = max(16, (CGFloat(snap.viewportH) / s).rounded())
        return CGRect(x: CGFloat(snap.originX), y: CGFloat(snap.originY), width: w, height: h)
    }

    func apply(_ next: PinSnapshot, image: SharedPinImage? = nil, badge: String? = nil) {
        snapshot = next
        alphaValue = CGFloat(next.opacity) / 255.0
        let target = Self.frameFor(next, scale: backingScale)
        setFrame(target, display: next.visible)
        if next.visible {
            if let image { sharedImage = image }
            viewContent.shared = sharedImage
            viewContent.snapshot = next
            if !isVisible { orderFront(nil) }
            if let badge { viewContent.showBadge(badge) }
        } else {
            // Release native CGDataProvider lease while hidden; Rust PinBoard retains canonical source.
            autoreleasepool {
                orderOut(nil)
                viewContent.shared = nil
                viewContent.snapshot = next
                viewContent.layer?.contents = nil
                sharedImage = nil
                CATransaction.flush()
            }
        }
    }

    func detach() {
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeBackingPropertiesNotification, object: self
        )
        autoreleasepool {
            orderOut(nil)
            viewContent.reset()
            viewContent.layer?.contents = nil
            sharedImage = nil
            contentView = nil
            close()
            CATransaction.flush()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            if event.modifierFlags.contains(.shift) {
                manager?.applyView(snapshot.pinId, command: Int(SP_PIN_RESET), badge: "100%")
            } else {
                manager?.handleDoubleClick(snapshot.pinId)
            }
            return
        }
        makeKey()
        let pt = event.locationInWindow
        let gx = min(10, frame.width / 3)
        let gy = min(10, frame.height / 3)
        let dx = pt.x < gx ? -1 : (pt.x >= frame.width - gx ? 1 : 0)
        let dy = pt.y < gy ? -1 : (pt.y >= frame.height - gy ? 1 : 0)
        if dx != 0 && dy != 0 {
            let anchor = CGPoint(x: dx > 0 ? frame.minX : frame.maxX,
                                 y: dy > 0 ? frame.minY : frame.maxY)
            resizingCorner = (dx, dy, anchor, max(1, frame.width))
            return
        }
        resizingCorner = nil
        performDrag(with: event)
        let movedX = Int64(frame.origin.x.rounded())
        let movedY = Int64(frame.origin.y.rounded())
        if movedX != snapshot.originX || movedY != snapshot.originY {
            manager?.applyView(snapshot.pinId, command: Int(SP_PIN_MOVE), i0: movedX, i1: movedY)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let (dx, dy, anchor, _) = resizingCorner else { return }
        let screenPt = convertPoint(toScreen: event.locationInWindow)
        let newW = max(16, (dx > 0 ? (screenPt.x - anchor.x) : (anchor.x - screenPt.x)))
        let newH = max(16, (dy > 0 ? (screenPt.y - anchor.y) : (anchor.y - screenPt.y)))
        let pxW = UInt32(min(16_000, max(1, Int((newW * backingScale).rounded()))))
        let pxH = UInt32(min(16_000, max(1, Int((newH * backingScale).rounded()))))
        manager?.applyView(snapshot.pinId, command: Int(SP_PIN_RESIZE_FIT), u0: pxW, u1: pxH)
    }

    override func mouseUp(with event: NSEvent) {
        resizingCorner = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard manager?.wheelZoomAllowed != false else { return }
        let flags = event.modifierFlags
        if flags.contains(.shift) {
            let dx = Int64((-event.scrollingDeltaX * backingScale).rounded())
            let dy = Int64((-event.scrollingDeltaY * backingScale).rounded())
            if dx != 0 || dy != 0 {
                manager?.applyView(snapshot.pinId, command: Int(SP_PIN_PAN), i0: dx, i1: dy)
            }
            return
        }
        let isOpacity = flags.contains(.option) || flags.contains(.control)
        var delta = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas { delta /= 12.0 }
        delta += isOpacity ? opacityRemainder : zoomRemainder
        let steps = Int(delta)
        if isOpacity { opacityRemainder = delta - CGFloat(steps) }
        else { zoomRemainder = delta - CGFloat(steps) }
        guard steps != 0 else { return }
        if isOpacity {
            let next = min(255, max(16, Int(snapshot.opacity) + steps * 16))
            let pct = Int((Double(next) * 100.0 / 255.0).rounded())
            manager?.applyView(snapshot.pinId, command: Int(SP_PIN_OPACITY), u0: UInt32(next), badge: "α \(pct)%")
        } else {
            manager?.applyView(snapshot.pinId, command: Int(SP_PIN_STEP_ZOOM), i0: Int64(steps))
        }
    }

    override func magnify(with event: NSEvent) {
        guard event.magnification != 0 else { return }
        let next = max(1, min(160_000, Int((Double(snapshot.zoomBp) * (1.0 + Double(event.magnification))).rounded())))
        manager?.applyView(snapshot.pinId, command: Int(SP_PIN_SET_ZOOM), u0: UInt32(next))
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        func add(_ title: String, _ icon: ActionIcon?, _ action: Selector, _ key: String = "", mods: NSEvent.ModifierFlags = [.command]) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = key.isEmpty ? [] : mods
            if let icon {
                item.image = icon.image(pointSize: 12.5, description: title)
            }
        }
        add(L10n.pinMenuCopyPng, .copy, #selector(menuCopy), "c")
        add(L10n.pinMenuSavePng, .savePng, #selector(menuSave), "s")
        add(L10n.pinMenuReedit, .annotate, #selector(menuReedit), "e", mods: [])
        add(L10n.pinMenuDuplicate, .pin, #selector(menuDuplicate), "d")
        add(L10n.pinMenuReset, nil, #selector(menuReset), "0", mods: [])
        add(L10n.pinMenuHide, nil, #selector(menuHide), "h", mods: [])
        menu.addItem(.separator())
        add(L10n.pinMenuClose, .cancel, #selector(menuClose), "w")
        NSMenu.popUpContextMenu(menu, with: event, for: viewContent)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 53 { menuClose(); return true }
        if flags == .command {
            switch key {
            case "c": menuCopy(); return true
            case "s": menuSave(); return true
            case "d": menuDuplicate(); return true
            case "w": menuClose(); return true
            default: break
            }
        }
        if flags.isEmpty, let key {
            switch key {
            case " ", "e": menuReedit(); return true
            case "h": menuHide(); return true
            case "0": menuReset(); return true
            case "+", "=":
                manager?.applyView(snapshot.pinId, command: Int(SP_PIN_STEP_ZOOM), i0: 1)
                return true
            case "-":
                manager?.applyView(snapshot.pinId, command: Int(SP_PIN_STEP_ZOOM), i0: -1)
                return true
            case "[":
                let next = max(16, Int(snapshot.opacity) - 16)
                let pct = Int((Double(next) * 100.0 / 255.0).rounded())
                manager?.applyView(snapshot.pinId, command: Int(SP_PIN_OPACITY), u0: UInt32(next), badge: "α \(pct)%")
                return true
            case "]":
                let next = min(255, Int(snapshot.opacity) + 16)
                let pct = Int((Double(next) * 100.0 / 255.0).rounded())
                manager?.applyView(snapshot.pinId, command: Int(SP_PIN_OPACITY), u0: UInt32(next), badge: "α \(pct)%")
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc private func menuCopy() { manager?.copyPinPng(snapshot.pinId) }
    @objc private func menuSave() { manager?.savePinPng(snapshot.pinId, to: nil) }
    @objc private func menuReedit() { manager?.reedit(snapshot.pinId) }
    @objc private func menuDuplicate() { manager?.duplicatePin(snapshot.pinId) }
    @objc private func menuReset() {
        manager?.applyView(snapshot.pinId, command: Int(SP_PIN_RESET), badge: "100%")
    }
    @objc private func menuHide() {
        manager?.applyView(snapshot.pinId, command: Int(SP_PIN_VISIBLE), u0: 0)
    }
    @objc private func menuClose() { manager?.closePin(snapshot.pinId) }
}

final class PinManager {
    private let worker: CaptureWorker
    private let nextTicket: () -> (UInt64, UInt64)?
    private let onStatus: (String) -> Void
    private let onError: (Error) -> Void
    private let onReedit: (UInt64, Bool) -> Void
    private let onCountChanged: () -> Void
    private var panels: [UInt64: PinPanel] = [:]
    private var textPanels: [UInt64: TextPinPanel] = [:]
    private var imageCache: [UInt64: WeakPinImage] = [:]
    private var picker: NSSavePanel?
    private var nextTextPinId: UInt64 = 1 << 63
    private var history: [PinHistoryItem] = []
    var doubleClickAction: PinDoubleClickAction = .close
    var wheelZoomEnabled: () -> Bool = { true }
    var autoFitClipboard: () -> Bool = { true }
    var resolvePNGURL: (() -> URL?)?
    var onHistoryChanged: (() -> Void)?
    let historyLimit = 8
    let historyByteLimit = 8 * 1024 * 1024
    static let maxTextCharacters = 2048
    static let maxTextBytes = 8192

    var wheelZoomAllowed: Bool { wheelZoomEnabled() }
    var openCount: Int { panels.count + textPanels.count }
    var hiddenCount: Int {
        panels.values.filter { !$0.snapshot.visible }.count
            + textPanels.values.filter { !$0.state.visible }.count
    }
    var visibleCount: Int { openCount - hiddenCount }
    var pinIds: [UInt64] { (Array(panels.keys) + Array(textPanels.keys)).sorted() }
    var historyCount: Int { history.count }
    var historyBytes: Int { history.reduce(0) { $0 + $1.byteCount } }
    func panel(_ id: UInt64) -> PinPanel? { panels[id] }
    func textPanel(_ id: UInt64) -> TextPinPanel? { textPanels[id] }
    func historyInfos() -> [PinHistoryInfo] { history.map(\.info) }

    init(worker: CaptureWorker,
         nextTicket: @escaping () -> (UInt64, UInt64)?,
         onStatus: @escaping (String) -> Void,
         onError: @escaping (Error) -> Void,
         onReedit: @escaping (UInt64, Bool) -> Void,
         onCountChanged: @escaping () -> Void,
         wheelZoomEnabled: @escaping () -> Bool = { true },
         autoFitClipboard: @escaping () -> Bool = { true },
         resolvePNGURL: (() -> URL?)? = nil) {
        self.worker = worker
        self.nextTicket = nextTicket
        self.onStatus = onStatus
        self.onError = onError
        self.onReedit = onReedit
        self.onCountChanged = onCountChanged
        self.wheelZoomEnabled = wheelZoomEnabled
        self.autoFitClipboard = autoFitClipboard
        self.resolvePNGURL = resolvePNGURL
    }

    private func cachedImage(for sourceId: UInt64) -> SharedPinImage? {
        imageCache = imageCache.filter { $0.value.value != nil }
        return imageCache[sourceId]?.value
    }

    private func cache(_ image: SharedPinImage, for id: UInt64) -> SharedPinImage {
        if let existing = cachedImage(for: id) { return existing }
        imageCache[id] = WeakPinImage(image)
        return image
    }

    func createFromIngest(_ token: Ticket, screenOrigin: CGPoint, backingScale: CGFloat,
                          assumed: Bool, initialFitBp: UInt32 = 0,
                          completion: ((Result<PinSnapshot, Error>) -> Void)? = nil) {
        let ox = Int64(screenOrigin.x.rounded())
        let oy = Int64(screenOrigin.y.rounded())
        worker.enqueue({ bridge -> (PinSnapshot, SharedPinImage) in
            defer { _ = try? bridge.end(token) }
            let snap = try bridge.pinFromIngest(token, originX: ox, originY: oy,
                                                initialFitBp: initialFitBp, assumed: assumed)
            return (snap, try bridge.imageForNewPin(snap))
        }) { [weak self] result in
            guard let self else { return }
            do {
                let (snap, image) = try result.get()
                let img = self.cache(image, for: snap.sourceId)
                let panel = PinPanel(snapshot: snap, image: img, backingScale: backingScale, manager: self)
                self.panels[snap.pinId] = panel
                self.onCountChanged()
                self.onStatus(L10n.pinStatusOpen(self.panels.count))
                completion?(.success(snap))
            } catch {
                self.onError(error)
                completion?(.failure(error))
            }
        }
    }

    func installFromEditor(snapshot: PinSnapshot, image: SharedPinImage, backingScale: CGFloat, replaced: Bool) {
        let img = cache(image, for: snapshot.sourceId)
        if replaced {
            // A close may already be queued behind the editor's worker job.
            guard let existing = panels[snapshot.pinId] else { return }
            existing.apply(snapshot, image: img)
        } else {
            panels[snapshot.pinId] = PinPanel(snapshot: snapshot, image: img, backingScale: backingScale, manager: self)
        }
        onCountChanged()
        onStatus(replaced ? L10n.pinStatusUpdated : L10n.pinStatusOpen(panels.count))
    }

    // Explicit user-triggered clipboard pin only. Never polled automatically.
    // Image and plain-text payloads are read only for this explicit command.
    func pinFromClipboard(on screen: NSScreen, board: NSPasteboard = .general,
                          completion: ((Result<PinSnapshot, Error>) -> Void)? = nil) {
        precondition(Thread.isMainThread)
        if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                let err = CaptureFailure(Int32(SP_CODEC))
                onError(err)
                completion?(.failure(err))
                return
            }
            pinImageFromClipboard(cgImage, on: screen, completion: completion)
            return
        }
        if let text = board.string(forType: .string) {
            pinTextFromClipboard(text, on: screen, completion: completion)
            return
        }
        let err = PinError.emptyClipboard
        onError(err)
        completion?(.failure(err))
    }

    private func pinImageFromClipboard(_ cgImage: CGImage, on screen: NSScreen,
                                       completion: ((Result<PinSnapshot, Error>) -> Void)?) {
        guard let (gen, ep) = nextTicket() else {
            let err = CaptureFailure(Int32(SP_CLOSED))
            onError(err)
            completion?(.failure(err))
            return
        }
        let scale = max(1, screen.backingScaleFactor)
        let visible = screen.visibleFrame
        let wPts = CGFloat(cgImage.width) / scale
        let hPts = CGFloat(cgImage.height) / scale
        let fitRatio = autoFitClipboard()
            ? min(1.0, 0.85 * min(visible.width / max(1, wPts), visible.height / max(1, hPts))) : 1.0
        let fitBp = fitRatio < 1.0 ? UInt32(max(1, Int((fitRatio * 10_000.0).rounded()))) : 0
        let drawW = wPts * (fitBp > 0 ? CGFloat(fitBp) / 10_000.0 : 1.0)
        let drawH = hPts * (fitBp > 0 ? CGFloat(fitBp) / 10_000.0 : 1.0)
        let origin = CGPoint(x: visible.midX - drawW / 2, y: visible.midY - drawH / 2)
        let size: PixelSize
        do { size = try PixelSize(cgImage.width, cgImage.height) }
        catch { onError(error); completion?(.failure(error)); return }
        precondition(Thread.isMainThread)
        worker.enqueue({ bridge -> (PinSnapshot, SharedPinImage, Data) in
            let ticket = try bridge.begin(gen, epoch: ep)
            defer { _ = try? bridge.end(ticket) }
            let bytes: Data = try autoreleasepool {
                try Self.normalizeClipboardImage(cgImage, size: size, ticket: ticket)
            }
            try bridge.ingest(ticket, rgba: bytes, width: size.width, height: size.height)
            let ox = Int64(origin.x.rounded())
            let oy = Int64(origin.y.rounded())
            let snap = try bridge.pinFromIngest(ticket, originX: ox, originY: oy,
                                                initialFitBp: fitBp, assumed: false)
            return (snap, try bridge.imageForNewPin(snap), bytes)
        }) { [weak self] result in
            guard let self else { return }
            do {
                let (snap, image, bytes) = try result.get()
                let img = self.cache(image, for: snap.sourceId)
                let panel = PinPanel(snapshot: snap, image: img, backingScale: scale, manager: self)
                self.panels[snap.pinId] = panel
                self.onCountChanged()
                self.onStatus(L10n.pinStatusFromClipboard(self.panels.count + self.textPanels.count))
                self.recordImageHistory(bytes, width: size.width, height: size.height)
                completion?(.success(snap))
            } catch {
                self.onError(error)
                completion?(.failure(error))
            }
        }
    }

    func pinTextFromClipboard(_ raw: String, on screen: NSScreen,
                              completion: ((Result<PinSnapshot, Error>) -> Void)?) {
        let text = raw
        guard !text.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let err = PinError.emptyClipboard
            onError(err)
            completion?(.failure(err))
            return
        }
        guard text.count <= Self.maxTextCharacters, text.utf8.count <= Self.maxTextBytes else {
            let err = PinError.textTooLong
            onError(err)
            completion?(.failure(err))
            return
        }
        let scalars = text.unicodeScalars
        guard !scalars.contains(where: { ($0.value < 32 && ![9, 10, 13].contains($0.value)) || $0.value == 127 }) else {
            let err = PinError.invalidText
            onError(err)
            completion?(.failure(err))
            return
        }
        let payload: BudgetedText
        do { payload = try BudgetedText(text) }
        catch {
            onError(error)
            completion?(.failure(error))
            return
        }
        let visible = screen.visibleFrame
        let scale = max(1, screen.backingScaleFactor)
        let base = TextPinPanel.measureFrame(text: text, zoomBp: 10_000, originX: 0, originY: 0)
        let fitRatio = autoFitClipboard()
            ? min(1.0, 0.85 * min(visible.width / max(1, base.width),
                                   visible.height / max(1, base.height))) : 1.0
        let zoomBp = UInt32(max(1, Int((min(1.0, max(0.25, fitRatio)) * 10_000.0).rounded())))
        let frame = TextPinPanel.measureFrame(text: text, zoomBp: zoomBp,
                                             originX: Int64((visible.midX - base.width * CGFloat(zoomBp) / 10_000.0 / 2).rounded()),
                                             originY: Int64((visible.midY - base.height * CGFloat(zoomBp) / 10_000.0 / 2).rounded()))
        let snapshot = TextPinState(pinId: nextTextPinId, text: text, originX: frame.originX,
                                    originY: frame.originY, zoomBp: zoomBp, opacity: 255, visible: true)
        nextTextPinId += 1
        let panel = TextPinPanel(snapshot: snapshot, payload: payload, backingScale: scale, manager: self)
        textPanels[snapshot.pinId] = panel
        recordTextHistory(payload)
        onCountChanged()
        onStatus(L10n.pinStatusText(textPanels.count + panels.count))
        let result = PinSnapshot(textState: snapshot)
        completion?(.success(result))
    }

    private func recordImageHistory(_ bytes: Data, width: Int, height: Int) {
        // Only explicitly pinned clipboard payloads enter the bounded session list.
        if let idx = history.firstIndex(where: { $0.matchesImage(bytes, width, height) }) {
            let existing = history.remove(at: idx)
            history.insert(existing, at: 0)
            onHistoryChanged?()
            return
        }
        let item = PinHistoryItem(info: PinHistoryInfo(id: nextHistoryID(), kind: .image,
                                                        summary: L10n.pinHistoryImageSummary(width, height),
                                                        byteCount: bytes.count),
                                  payload: .image(bytes, width, height))
        insertHistory(item)
    }

    private func recordTextHistory(_ payload: BudgetedText) {
        if let idx = history.firstIndex(where: { $0.matchesText(payload) }) {
            let existing = history.remove(at: idx)
            history.insert(existing, at: 0)
            onHistoryChanged?()
            return
        }
        let text = String(data: payload.data, encoding: .utf8) ?? ""
        let item = PinHistoryItem(info: PinHistoryInfo(id: nextHistoryID(), kind: .text,
                                                        summary: L10n.pinHistoryTextSummary(text),
                                                        byteCount: payload.count),
                                  payload: .text(payload))
        insertHistory(item)
    }

    private var historyCounter = 0
    private func nextHistoryID() -> Int { historyCounter += 1; return historyCounter }

    private func insertHistory(_ item: PinHistoryItem) {
        guard item.byteCount <= historyByteLimit else { return }
        while history.count >= historyLimit { history.removeLast() }
        while !history.isEmpty && historyBytes + item.byteCount > historyByteLimit { history.removeLast() }
        history.insert(item, at: 0)
        onHistoryChanged?()
    }

    func clearHistory() {
        history.removeAll()
        onHistoryChanged?()
    }

    func switchToHistory(at index: Int, on screen: NSScreen, completion: ((Result<PinSnapshot, Error>) -> Void)? = nil) {
        guard index >= 0, index < history.count else {
            let err = PinError.emptyClipboard
            onError(err)
            completion?(.failure(err))
            return
        }
        let item = history.remove(at: index)
        history.insert(item, at: 0)
        onHistoryChanged?()
        switch item.payload {
        case .text(let payload):
            guard let text = String(data: payload.data, encoding: .utf8) else {
                let err = PinError.invalidText
                onError(err); completion?(.failure(err)); return
            }
            pinTextFromClipboard(text, on: screen, completion: completion)
        case .image(let data, let width, let height):
            pinImageBytesFromHistory(data, width: width, height: height, on: screen, completion: completion)
        }
    }

    private func pinImageBytesFromHistory(_ data: Data, width: Int, height: Int, on screen: NSScreen,
                                          completion: ((Result<PinSnapshot, Error>) -> Void)?) {
        guard let (gen, ep) = nextTicket() else {
            let err = CaptureFailure(Int32(SP_CLOSED)); onError(err); completion?(.failure(err)); return
        }
        let size: PixelSize
        do { size = try PixelSize(width, height); guard data.count == size.bytes else { throw CaptureFailure(Int32(SP_INVALID)) } }
        catch { onError(error); completion?(.failure(error)); return }
        let scale = max(1, screen.backingScaleFactor)
        let visible = screen.visibleFrame
        let fitRatio = autoFitClipboard()
            ? min(1.0, 0.85 * min(visible.width / max(1, CGFloat(width) / scale), visible.height / max(1, CGFloat(height) / scale))) : 1.0
        let fitBp = fitRatio < 1.0 ? UInt32(max(1, Int((fitRatio * 10_000.0).rounded()))) : 0
        let drawW = CGFloat(width) / scale * (fitBp > 0 ? CGFloat(fitBp) / 10_000.0 : 1.0)
        let drawH = CGFloat(height) / scale * (fitBp > 0 ? CGFloat(fitBp) / 10_000.0 : 1.0)
        let ox = Int64((visible.midX - drawW / 2).rounded())
        let oy = Int64((visible.midY - drawH / 2).rounded())
        worker.enqueue({ bridge -> (PinSnapshot, SharedPinImage) in
            let ticket = try bridge.begin(gen, epoch: ep)
            defer { _ = try? bridge.end(ticket) }
            try bridge.ingest(ticket, rgba: data, width: width, height: height)
            let snap = try bridge.pinFromIngest(ticket, originX: ox, originY: oy,
                                                initialFitBp: fitBp, assumed: false)
            return (snap, try bridge.imageForNewPin(snap))
        }) { [weak self] result in
            guard let self else { return }
            do {
                let (snap, image) = try result.get()
                let img = self.cache(image, for: snap.sourceId)
                let panel = PinPanel(snapshot: snap, image: img, backingScale: scale, manager: self)
                self.panels[snap.pinId] = panel
                self.onHistoryChanged?()
                self.onCountChanged()
                self.onStatus(L10n.pinStatusFromClipboard(self.channels()))
                completion?(.success(snap))
            } catch { self.onError(error); completion?(.failure(error)) }
        }
    }

    private func channels() -> Int { panels.count + textPanels.count }

    private static func normalizeClipboardImage(_ image: CGImage, size: PixelSize, ticket: Ticket) throws -> Data {
        try ticket.check()
        let bounded = image.bitsPerComponent == 8 && (image.bitsPerPixel == 24 || image.bitsPerPixel == 32)
            && !image.bitmapInfo.contains(.floatComponents) && image.decode == nil
        guard bounded, Frozen.sourceProfile(image.colorSpace, boundedSDR: true) != nil else {
            throw ScreenError.color
        }
        let _sourceLease = try Lease(max(size.bytes, image.bytesPerRow * size.height))
        return try withExtendedLifetime(_sourceLease) {
            var bytes = try allocatedBytes(size.bytes)
            try bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                guard let color = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(
                        data: buffer.baseAddress, width: size.width, height: size.height,
                        bitsPerComponent: 8, bytesPerRow: size.stride, space: color,
                        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw ScreenError.color }
                context.interpolationQuality = .none
                context.setBlendMode(.copy)
                context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
                for y in 0..<size.height {
                    try ticket.check()
                    let row = y * size.stride
                    for x in stride(from: row, to: row + size.stride, by: 4) {
                        let a = Int(buffer[x + 3])
                        if a == 255 { continue }
                        for c in x..<(x + 3) {
                            buffer[c] = a == 0 ? 0 : UInt8(clamping: (Int(buffer[c]) * 255 + a / 2) / a)
                        }
                    }
                }
            }
            return bytes
        }
    }

    func duplicatePin(_ id: UInt64, completion: ((Result<PinSnapshot, Error>) -> Void)? = nil) {
        guard let existing = panels[id] else { return }
        let ox = existing.snapshot.originX + 24
        let oy = existing.snapshot.originY - 24
        let scale = existing.backingScale
        let sourceId = existing.snapshot.sourceId
        let cached = cachedImage(for: sourceId)
        worker.enqueue({ bridge -> (PinSnapshot, SharedPinImage) in
            let current = try bridge.pinInfo(id)
            guard current.sourceId == sourceId else { throw CaptureFailure(Int32(SP_STALE)) }
            let image = try cached ?? bridge.pinImage(current)
            return (try bridge.duplicatePin(id, originX: ox, originY: oy), image)
        }) { [weak self] result in
            guard let self else { return }
            do {
                let (snap, image) = try result.get()
                let img = self.cache(image, for: snap.sourceId)
                let panel = PinPanel(snapshot: snap, image: img, backingScale: scale, manager: self)
                self.panels[snap.pinId] = panel
                self.onCountChanged()
                self.onStatus(L10n.pinStatusDuplicated(self.panels.count))
                completion?(.success(snap))
            } catch {
                self.onError(error)
                completion?(.failure(error))
            }
        }
    }

    func applyView(_ id: UInt64, command: Int, u0: UInt32 = 0, u1: UInt32 = 0,
                   i0: Int64 = 0, i1: Int64 = 0, badge: String? = nil,
                   completion: ((Result<PinSnapshot, Error>) -> Void)? = nil) {
        if panels[id] == nil, let text = textPanels[id] {
            var next = text.state
            switch command {
            case Int(SP_PIN_VISIBLE):
                next = next.with(visible: u0 == 1)
            case Int(SP_PIN_RESET), Int(SP_PIN_SET_ZOOM):
                let zoom = command == Int(SP_PIN_RESET) ? 10_000 : Int(u0)
                next = next.with(zoomBp: UInt32(min(160_000, max(1_000, zoom))))
            case Int(SP_PIN_STEP_ZOOM):
                let zoom = Int(next.zoomBp) + Int(i0) * 500
                next = next.with(zoomBp: UInt32(min(160_000, max(1_000, zoom))))
            case Int(SP_PIN_OPACITY):
                next = next.with(opacity: UInt8(min(255, max(16, Int(u0)))))
            case Int(SP_PIN_MOVE):
                next = next.with(originX: i0, originY: i1)
            default:
                break
            }
            text.apply(next, badge: badge)
            onCountChanged()
            completion?(.success(PinSnapshot(textState: next)))
            return
        }
        guard let existing = panels[id] else { return }
        let showing = command == Int(SP_PIN_VISIBLE) && u0 == 1
        let sourceId = existing.snapshot.sourceId
        let cached = showing ? cachedImage(for: sourceId) : nil
        worker.enqueue({ bridge -> (PinSnapshot, SharedPinImage?) in
            var image: SharedPinImage?
            if showing {
                let current = try bridge.pinInfo(id)
                guard current.sourceId == sourceId else { throw CaptureFailure(Int32(SP_STALE)) }
                image = try cached ?? bridge.pinImage(current)
            }
            let snap = try bridge.updatePinView(id, command: command, u0: u0, u1: u1, i0: i0, i1: i1)
            return (snap, image)
        }) { [weak self] result in
            guard let self else { return }
            do {
                let (snap, prepared) = try result.get()
                guard let panel = self.panels[id] else {
                    completion?(.failure(CaptureFailure(Int32(SP_STALE))))
                    return
                }
                let img = prepared.map { self.cache($0, for: snap.sourceId) }
                    ?? (snap.visible ? self.cachedImage(for: snap.sourceId) : nil)
                let text = badge ?? ((command == Int(SP_PIN_STEP_ZOOM) || command == Int(SP_PIN_SET_ZOOM) || command == Int(SP_PIN_RESIZE_FIT))
                    ? "\(Int((Double(snap.zoomBp) / 100.0).rounded()))%" : nil)
                panel.apply(snap, image: img, badge: text)
                self.onCountChanged()
                completion?(.success(snap))
            } catch {
                self.onError(error)
                completion?(.failure(error))
            }
        }
    }

    func hideAll(completion: (() -> Void)? = nil) {
        let targets = pinIds.filter { id in
            if let p = panels[id] { return p.snapshot.visible }
            if let t = textPanels[id] { return t.state.visible }
            return false
        }
        setVisibilityBatch(targets, visible: false, completion: completion)
    }

    func showAll(completion: (() -> Void)? = nil) {
        let targets = pinIds.filter { id in
            if let p = panels[id] { return !p.snapshot.visible }
            if let t = textPanels[id] { return !t.state.visible }
            return false
        }
        setVisibilityBatch(targets, visible: true, completion: completion)
    }

    func toggleAllVisibility(completion: (() -> Void)? = nil) {
        if hiddenCount > 0 { showAll(completion: completion) }
        else if visibleCount > 0 { hideAll(completion: completion) }
        else { completion?() }
    }

    // Serialize batch view changes so 12 pins never overflow CaptureWorker's 8-job queue.
    private func setVisibilityBatch(_ remaining: [UInt64], visible: Bool, completion: (() -> Void)?) {
        guard let first = remaining.first else {
            completion?()
            return
        }
        let tail = Array(remaining.dropFirst())
        applyView(first, command: Int(SP_PIN_VISIBLE), u0: visible ? 1 : 0) { [weak self] _ in
            self?.setVisibilityBatch(tail, visible: visible, completion: completion)
        }
    }

    func handleDoubleClick(_ id: UInt64) {
        switch doubleClickAction {
        case .close: closePin(id)
        case .reEdit:
            if let text = textPanels[id] { text.beginEditing() } else { reedit(id) }
        case .resetZoom: applyView(id, command: Int(SP_PIN_RESET), badge: "100%")
        }
    }

    func reedit(_ id: UInt64) {
        if let text = textPanels[id] { text.beginEditing(); return }
        guard panels[id] != nil else { return }
        onReedit(id, false)
    }

    func editTextPin(_ id: UInt64, text: String) -> Result<Void, Error> {
        guard let panel = textPanels[id] else { return .failure(CaptureFailure(Int32(SP_STALE))) }
        do {
            let payload = try Self.budgetedTextPayload(text)
            let next = panel.state.with(text: text)
            panel.replacePayload(payload, state: next)
            onCountChanged()
            return .success(())
        } catch { onError(error); return .failure(error) }
    }

    static func budgetedTextPayload(_ text: String, requireNonEmpty: Bool = true) throws -> BudgetedText {
        if requireNonEmpty {
            guard !text.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PinError.emptyClipboard
            }
        }
        guard text.count <= maxTextCharacters, text.utf8.count <= maxTextBytes else {
            throw PinError.textTooLong
        }
        guard !text.unicodeScalars.contains(where: {
            ($0.value < 32 && ![9, 10, 13].contains($0.value)) || $0.value == 127
        }) else { throw PinError.invalidText }
        return try BudgetedText(text)
    }

    func copyTextPin(_ id: UInt64, board: NSPasteboard = .general) {
        guard let text = textPanels[id]?.state.text else { return }
        board.clearContents()
        _ = board.setString(text, forType: .string)
        onStatus(L10n.pinStatusCopied)
    }

    func copyPinPng(_ id: UInt64, completion: ((Result<Int, Error>) -> Void)? = nil) {
        guard panels[id] != nil, let (gen, ep) = nextTicket() else { return }
        worker.enqueue({ bridge -> (Ticket, Data) in
            let ticket = try bridge.begin(gen, epoch: ep)
            do {
                try bridge.preparePinPng(ticket, pinId: id)
                let png = try bridge.png(ticket)
                return (ticket, png)
            } catch {
                _ = try? bridge.end(ticket)
                throw error
            }
        }) { [weak self] result in
            guard let self else { return }
            do {
                let (ticket, png) = try result.get()
                defer { self.worker.enqueue({ try $0.end(ticket) }) { _ in } }
                try Clipboard.publish(png, ticket: ticket)
                self.onStatus(L10n.pinStatusCopied)
                completion?(.success(NSPasteboard.general.changeCount))
            } catch {
                self.onError(error)
                completion?(.failure(error))
            }
        }
    }

    func savePinPng(_ id: UInt64, to explicitUrl: URL?, completion: ((Result<Void, Error>) -> Void)? = nil) {
        guard panels[id] != nil else { return }
        if let explicitUrl {
            writePinPng(id, to: explicitUrl, completion: completion)
            return
        }
        if let url = resolvePNGURL?(), !FileManager.default.fileExists(atPath: url.path) {
            writePinPng(id, to: url, completion: completion)
            return
        }
        guard picker == nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Pin.png"
        panel.canCreateDirectories = false
        panel.message = L10n.pinSaveMessage
        picker = panel
        panel.begin { [weak self, weak panel] response in
            guard let self, let panel, self.picker === panel else { return }
            self.picker = nil
            guard response == .OK, let url = panel.url else { return }
            self.writePinPng(id, to: url, completion: completion)
        }
    }

    private func writePinPng(_ id: UInt64, to url: URL, completion: ((Result<Void, Error>) -> Void)? = nil) {
        guard let (gen, ep) = nextTicket() else { return }
        worker.enqueue({ bridge in
            let ticket = try bridge.begin(gen, epoch: ep)
            defer { _ = try? bridge.end(ticket) }
            try bridge.preparePinPng(ticket, pinId: id)
            try bridge.save(ticket, to: url)
        }) { [weak self] result in
            guard let self else { return }
            do {
                try result.get()
                self.onStatus(L10n.pinStatusSaved)
                completion?(.success(()))
            } catch {
                self.onError(error)
                completion?(.failure(error))
            }
        }
    }

    func closePin(_ id: UInt64, completion: ((Result<Void, Error>) -> Void)? = nil) {
        if let text = textPanels.removeValue(forKey: id) {
            text.detach()
            onCountChanged()
            onStatus(openCount == 0 ? L10n.statusReady : L10n.pinStatusOpen(openCount))
            completion?(.success(()))
            return
        }
        guard let panel = panels.removeValue(forKey: id) else { return }
        panel.detach()
        imageCache = imageCache.filter { $0.value.value != nil }
        onCountChanged()
        worker.enqueue({ try $0.closePin(id) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.onStatus(self.panels.isEmpty ? L10n.statusReady : L10n.pinStatusOpen(self.panels.count))
                completion?(.success(()))
            case .failure(let err):
                self.onError(err)
                completion?(.failure(err))
            }
        }
    }

    func closeAll(completion: ((Result<Void, Error>) -> Void)? = nil) {
        for panel in textPanels.values { panel.detach() }
        textPanels.removeAll()
        detachAllUI(clearHistory: false)
        onCountChanged()
        worker.enqueue({ try $0.closeAllPins() }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.onStatus(L10n.statusReady)
                completion?(.success(()))
            case .failure(let err):
                self.onError(err)
                completion?(.failure(err))
            }
        }
    }

    func detachAllUI(clearHistory: Bool = true) {
        let activePicker = picker
        picker = nil
        activePicker?.cancel(nil)
        for panel in panels.values { panel.detach() }
        panels.removeAll()
        imageCache.removeAll()
        for panel in textPanels.values { panel.detach() }
        textPanels.removeAll()
        if clearHistory { history.removeAll() }
    }
}

enum PinError: LocalizedError {
    case emptyClipboard
    case textTooLong
    case invalidText
    var errorDescription: String? {
        switch self {
        case .emptyClipboard: return L10n.pinClipboardEmpty
        case .textTooLong: return L10n.pinTextTooLong
        case .invalidText: return L10n.pinTextInvalid
        }
    }
}

enum PinHistoryKind: String, Equatable {
    case image
    case text
}

struct PinHistoryInfo: Equatable {
    let id: Int
    let kind: PinHistoryKind
    let summary: String
    let byteCount: Int
}

// Holds a small text payload and its capture-budget lease together.
// Using a dedicated object avoids Foundation small-Data inline copies
// releasing the reservation before the payload is gone.
final class BudgetedText {
    let data: Data
    private let lease: Lease
    init(_ text: String) throws {
        let data = Data(text.utf8)
        guard !data.isEmpty else { throw PinError.emptyClipboard }
        self.lease = try Lease(data.count)
        self.data = data
    }
    var count: Int { data.count }
}

private enum PinHistoryPayload {
    case image(Data, Int, Int)
    case text(BudgetedText)
}

private struct PinHistoryItem {
    let info: PinHistoryInfo
    let payload: PinHistoryPayload
    var byteCount: Int { info.byteCount }

    func matchesImage(_ data: Data, _ width: Int, _ height: Int) -> Bool {
        guard case .image(let existing, let w, let h) = payload else { return false }
        return w == width && h == height && existing == data
    }
    func matchesText(_ text: BudgetedText) -> Bool {
        guard case .text(let existing) = payload else { return false }
        return existing.data == text.data
    }
}

struct TextPinState: Equatable {
    let pinId: UInt64
    let text: String
    let originX: Int64
    let originY: Int64
    let zoomBp: UInt32
    let opacity: UInt8
    let visible: Bool

    func with(text: String? = nil, originX: Int64? = nil, originY: Int64? = nil,
              zoomBp: UInt32? = nil, opacity: UInt8? = nil, visible: Bool? = nil) -> TextPinState {
        TextPinState(pinId: pinId, text: text ?? self.text,
                     originX: originX ?? self.originX, originY: originY ?? self.originY,
                     zoomBp: zoomBp ?? self.zoomBp, opacity: opacity ?? self.opacity,
                     visible: visible ?? self.visible)
    }
}

struct TextPinFrame {
    let originX: Int64
    let originY: Int64
    let width: CGFloat
    let height: CGFloat
}

final class TextPinPanel: NSPanel, NSTextFieldDelegate {
    override var canBecomeKey: Bool { true }
    private(set) var state: TextPinState
    private(set) var payload: BudgetedText?
    private weak var manager: PinManager?
    private let field: NSTextField
    private let backingScale: CGFloat
    private var editing = false
    var isEditingForTest: Bool { editing }
    var fieldTextForTest: String { field.stringValue }
    var textForTest: String { state.text }
    var payloadForTest: Data { payload?.data ?? Data() }
    func setEditingTextForTest(_ value: String) { field.stringValue = value }

    static func font(for zoomBp: UInt32) -> NSFont {
        let scale = max(0.25, CGFloat(zoomBp) / 10_000.0)
        return .systemFont(ofSize: max(9, 14 * scale))
    }

    static func measureFrame(text: String, zoomBp: UInt32, originX: Int64, originY: Int64) -> TextPinFrame {
        let scale = max(0.25, CGFloat(zoomBp) / 10_000.0)
        let maxTextWidth = max(120, 360 * scale)
        let font = font(for: zoomBp)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let bounds = (text as NSString).boundingRect(
            with: NSSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
        let width = min(max(ceil(bounds.width) + 20, 64), maxTextWidth + 20)
        let height = max(ceil(bounds.height) + 16, 32)
        return TextPinFrame(originX: originX, originY: originY, width: width, height: height)
    }

    private static func frameRect(_ state: TextPinState) -> CGRect {
        let f = measureFrame(text: state.text, zoomBp: state.zoomBp,
                             originX: state.originX, originY: state.originY)
        return CGRect(x: CGFloat(state.originX), y: CGFloat(state.originY), width: f.width, height: f.height)
    }

    init(snapshot: TextPinState, payload: BudgetedText, backingScale: CGFloat, manager: PinManager) {
        self.state = snapshot
        self.payload = payload
        self.manager = manager
        self.backingScale = max(1, backingScale)
        self.field = NSTextField(wrappingLabelWithString: snapshot.text)
        let rect = Self.frameRect(snapshot)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hasShadow = true
        isOpaque = false
        backgroundColor = .windowBackgroundColor
        animationBehavior = .none
        field.frame = CGRect(origin: .zero, size: rect.size).insetBy(dx: 10, dy: 8)
        field.autoresizingMask = [.width, .height]
        field.isEditable = false
        field.isSelectable = false
        field.isBordered = false
        field.drawsBackground = false
        field.font = Self.font(for: snapshot.zoomBp)
        field.textColor = .labelColor
        field.alignment = .left
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        field.delegate = self
        field.textColor = .labelColor
        field.isHidden = false
        contentView = field
        alphaValue = CGFloat(snapshot.opacity) / 255.0
        setAccessibilityLabel(L10n.pinAccessibilityWindow)
        field.setAccessibilityLabel(snapshot.text)
        orderFront(nil)
    }

    func apply(_ next: TextPinState, badge: String?) {
        if editing && (!next.visible || next.text != state.text) { cancelEditing() }
        state = next
        alphaValue = CGFloat(next.opacity) / 255.0
        field.font = Self.font(for: next.zoomBp)
        if !editing { field.stringValue = next.text; field.setAccessibilityLabel(next.text) }
        setFrame(Self.frameRect(next), display: next.visible)
        if next.visible {
            if !isVisible { orderFront(nil) }
        } else {
            orderOut(nil)
        }
    }

    func replacePayload(_ next: BudgetedText, state: TextPinState) {
        payload = next
        self.state = state
        if !editing { field.stringValue = state.text; field.setAccessibilityLabel(state.text) }
        setFrame(Self.frameRect(state), display: state.visible)
    }

    func beginEditing() {
        guard !editing, state.visible else { return }
        makeKey()
        // End any previous field editor without treating the transition as a user commit.
        field.delegate = nil
        makeFirstResponder(self)
        field.isEditable = true
        field.isSelectable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.stringValue = state.text
        makeFirstResponder(field)
        let editor = field.currentEditor()
        editor?.selectedRange = NSRange(location: 0, length: (state.text as NSString).length)
        editing = true
        field.delegate = self
    }

    func commitEditing() {
        guard editing else { return }
        let raw = field.stringValue
        editing = false
        field.delegate = nil
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        makeFirstResponder(self)
        if raw != state.text, let manager {
            if case .failure = manager.editTextPin(state.pinId, text: raw) {
                field.stringValue = state.text
            }
        } else {
            field.stringValue = state.text
        }
        field.delegate = self
        field.setAccessibilityLabel(state.text)
    }

    func cancelEditing() {
        guard editing else { return }
        editing = false
        field.delegate = nil
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.stringValue = state.text
        makeFirstResponder(self)
        field.delegate = self
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelEditing()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitEditing()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if editing { commitEditing() }
    }

    func detach() {
        cancelEditing()
        manager = nil
        field.delegate = nil
        field.stringValue = ""
        payload = nil
        autoreleasepool {
            orderOut(nil)
            contentView = nil
            close()
            CATransaction.flush()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if editing { return }
        if event.clickCount == 2 {
            manager?.handleDoubleClick(state.pinId)
            return
        }
        makeKey()
        performDrag(with: event)
        let movedX = Int64(frame.origin.x.rounded())
        let movedY = Int64(frame.origin.y.rounded())
        if movedX != state.originX || movedY != state.originY {
            manager?.applyView(state.pinId, command: Int(SP_PIN_MOVE), i0: movedX, i1: movedY)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard manager?.wheelZoomAllowed != false else { return }
        var delta = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas { delta /= 12.0 }
        let steps = Int(delta)
        guard steps != 0 else { return }
        manager?.applyView(state.pinId, command: Int(SP_PIN_STEP_ZOOM), i0: Int64(steps))
    }

    override func magnify(with event: NSEvent) {
        guard manager?.wheelZoomAllowed != false, event.magnification != 0 else { return }
        let next = max(1_000, min(160_000, Int((Double(state.zoomBp) * (1.0 + Double(event.magnification))).rounded())))
        manager?.applyView(state.pinId, command: Int(SP_PIN_SET_ZOOM), u0: UInt32(next))
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "", mods: NSEvent.ModifierFlags = [.command]) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        }
        add(L10n.pinMenuCopyText, #selector(menuCopy), "c")
        add(L10n.pinMenuReedit, #selector(menuReedit), "e", mods: [])
        add(L10n.pinMenuReset, #selector(menuReset), "0", mods: [])
        add(L10n.pinMenuHide, #selector(menuHide), "h", mods: [])
        menu.addItem(.separator())
        add(L10n.pinMenuClose, #selector(menuClose), "w")
        if let view = contentView { NSMenu.popUpContextMenu(menu, with: event, for: view) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if editing { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 53 { menuClose(); return true }
        if flags == .command {
            switch key {
            case "c": menuCopy(); return true
            case "w": menuClose(); return true
            default: break
            }
        }
        if flags.isEmpty, let key {
            switch key {
            case " ", "e": menuReedit(); return true
            case "h": menuHide(); return true
            case "0": menuReset(); return true
            case "+", "=":
                manager?.applyView(state.pinId, command: Int(SP_PIN_STEP_ZOOM), i0: 1); return true
            case "-":
                manager?.applyView(state.pinId, command: Int(SP_PIN_STEP_ZOOM), i0: -1); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc private func menuCopy() { manager?.copyTextPin(state.pinId) }
    @objc private func menuReedit() { beginEditing() }
    @objc private func menuReset() { manager?.applyView(state.pinId, command: Int(SP_PIN_RESET), badge: "100%") }
    @objc private func menuHide() { manager?.applyView(state.pinId, command: Int(SP_PIN_VISIBLE), u0: 0) }
    @objc private func menuClose() { manager?.closePin(state.pinId) }
}
