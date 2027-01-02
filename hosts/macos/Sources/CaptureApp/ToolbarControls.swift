import AppKit
import QuartzCore

// Unified semantic icons shared across selection overlay, editor, pin menu, and scroll controls.
enum ActionIcon: CaseIterable {
    case toolRect
    case toolLine
    case toolArrow
    case toolPen
    case toolEllipse
    case toolMosaic
    case toolText
    case toolStep
    case toolHighlight
    case annotate
    case undo
    case redo
    case delete
    case cancel
    case cancelScroll
    case scroll
    case pin
    case colorHex
    case colorRgb
    case more
    case editableCopy
    case reviewShare
    case savePng
    case copy
    case dragGrip

    private var symbolCandidates: [String] {
        switch self {
        case .toolRect: return ["rectangle"]
        case .toolLine: return ["line.diagonal"]
        case .toolArrow: return ["arrow.up.right"]
        case .toolPen: return ["pencil"]
        case .toolEllipse: return ["circle"]
        case .toolMosaic: return ["squareshape.split.3x3", "square.grid.3x3"]
        case .toolText: return ["textformat"]
        case .toolStep: return ["number.circle"]
        case .toolHighlight: return ["highlighter"]
        case .annotate: return ["square.and.pencil", "pencil"]
        case .undo: return ["arrow.uturn.backward"]
        case .redo: return ["arrow.uturn.forward"]
        case .delete: return ["trash"]
        case .cancel: return ["xmark"]
        case .cancelScroll: return ["xmark.circle", "xmark"]
        case .scroll: return ["arrow.up.and.down.square", "arrow.up.and.down"]
        case .pin: return ["pin"]
        case .colorHex: return ["number"]
        case .colorRgb: return ["eyedropper", "drop"]
        case .more: return ["ellipsis.circle", "ellipsis"]
        case .editableCopy: return ["folder.badge.plus", "folder"]
        case .reviewShare: return ["checkmark.shield", "square.and.arrow.up"]
        case .savePng: return ["square.and.arrow.down"]
        case .copy: return ["doc.on.doc"]
        case .dragGrip: return ["line.3.horizontal"]
        }
    }

    func image(pointSize: CGFloat = 13.5, weight: NSFont.Weight = .medium, description: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        for name in symbolCandidates {
            if let sym = NSImage(systemSymbolName: name, accessibilityDescription: description)?
                .withSymbolConfiguration(config) {
                sym.isTemplate = true
                return sym
            }
        }
        return fallbackVector(description: description)
    }

    private func fallbackVector(description: String) -> NSImage {
        let img = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            NSColor.labelColor.setStroke()
            let p = NSBezierPath()
            p.lineWidth = 1.6
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            switch self {
            case .cancel, .cancelScroll:
                p.move(to: NSPoint(x: 3, y: 3)); p.line(to: NSPoint(x: 11, y: 11))
                p.move(to: NSPoint(x: 11, y: 3)); p.line(to: NSPoint(x: 3, y: 11))
            case .copy:
                p.appendRect(NSRect(x: 2.5, y: 2.5, width: 6.5, height: 8))
                p.appendRect(NSRect(x: 5, y: 4.5, width: 6.5, height: 7.5))
            default:
                p.appendRoundedRect(rect.insetBy(dx: 2.5, dy: 2.5), xRadius: 2, yRadius: 2)
            }
            p.stroke()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = description
        return img
    }
}

// Step tool icon that visibly shows the next number (or the 999 ceiling).
enum StepToolIcon {
    static func image(next: UInt32?, description: String, pointSize: CGFloat = 13.5) -> NSImage {
        let side = max(14, pointSize + 2)
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.labelColor.setStroke()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 1.1, dy: 1.1))
            ring.lineWidth = 1.2
            ring.stroke()
            let text = next.map { "\($0)" } ?? "999"
            let fontSize: CGFloat = text.count >= 3 ? side * 0.36 : (text.count == 2 ? side * 0.46 : side * 0.58)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: NSColor.labelColor,
            ]
            let str = text as NSString
            let size = str.size(withAttributes: attrs)
            str.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2 + 0.2),
                     withAttributes: attrs)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = description
        return img
    }
}

enum ToolbarButtonRole: Equatable {
    case standard
    case primaryCopy
    case cancelAction
    case toolToggle(selected: Bool)
    case cautionAction
}

// Native AppKit toolbar button with unified icons, clear selected/pressed/hover/disabled states,
// keyboard focus ring, Light/Dark dynamic color resolution, and explicit disabled-reason tooltips.
final class ToolbarActionButton: NSButton {
    let actionIdentifier: String
    var buttonRole: ToolbarButtonRole {
        didSet { updateAppearanceColors() }
    }
    private(set) var shortcutHint: String?
    private(set) var baseLabel: String
    private(set) var disabledReason: String?
    private var iconKind: ActionIcon?
    private var customImage: NSImage?
    private var showsTitleText: Bool
    private let iconWidth: CGFloat
    private var hovered = false
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }

    init(
        id: String,
        icon: ActionIcon?,
        title: String,
        showTitle: Bool = false,
        shortcut: String? = nil,
        role: ToolbarButtonRole = .standard,
        iconWidth: CGFloat = 30,
        target: AnyObject?,
        action: Selector?
    ) {
        self.actionIdentifier = id
        self.iconKind = icon
        self.baseLabel = title
        self.showsTitleText = showTitle
        self.iconWidth = iconWidth
        self.shortcutHint = shortcut
        self.buttonRole = role
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.identifier = NSUserInterfaceItemIdentifier(id)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 1
        focusRingType = .exterior
        imagePosition = showTitle ? (icon != nil ? .imageLeading : .noImage) : .imageOnly
        imageScaling = .scaleProportionallyDown
        font = NSFont.systemFont(ofSize: 12, weight: role == .primaryCopy ? .semibold : .medium)
        setButtonType(.momentaryPushIn)
        applyContent(title: title, shortcut: shortcut, reason: nil)
        updateAppearanceColors()
    }

    required init?(coder: NSCoder) { nil }

    func applyContent(title: String, shortcut: String? = nil, reason: String? = nil) {
        baseLabel = title
        shortcutHint = shortcut
        disabledReason = reason
        self.title = showsTitleText ? title : ""
        if let customImage {
            image = customImage
        } else if let iconKind {
            let weight: NSFont.Weight = (buttonRole == .cancelAction || buttonRole == .primaryCopy) ? .semibold : .medium
            image = iconKind.image(pointSize: showsTitleText ? 12.5 : 13.5, weight: weight, description: title)
        }
        let tip = L10n.tooltip(title, shortcut: shortcut, reason: reason)
        toolTip = tip
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilityTitle(title)
        setAccessibilityHelp(tip)
        if case .toolToggle(let selected) = buttonRole {
            setAccessibilityValue(selected ? L10n.accessibilitySelected : L10n.accessibilityUnselected)
        } else {
            setAccessibilityValue(nil)
        }
        invalidateIntrinsicContentSize()
        updateAppearanceColors()
    }

    // Replace the semantic symbol with a custom template image (e.g. the step
    // tool icon that shows the next number) while keeping tinting and labels.
    func setCustomImage(_ image: NSImage?) {
        customImage = image
        if let image {
            self.image = image
        } else if let iconKind {
            let weight: NSFont.Weight = (buttonRole == .cancelAction || buttonRole == .primaryCopy) ? .semibold : .medium
            self.image = iconKind.image(pointSize: showsTitleText ? 12.5 : 13.5, weight: weight, description: baseLabel)
        }
        invalidateIntrinsicContentSize()
    }

    override var isEnabled: Bool {
        didSet { updateAppearanceColors() }
    }

    override var intrinsicContentSize: NSSize {
        if showsTitleText {
            let attrs: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 12, weight: .medium)]
            let textW = ceil((baseLabel as NSString).size(withAttributes: attrs).width)
            let iconW: CGFloat = iconKind != nil ? 18 : 0
            let minimumWidth: CGFloat = buttonRole == .primaryCopy ? 116 : 54
            return NSSize(width: max(minimumWidth, textW + iconW + 18), height: 28)
        }
        return NSSize(width: iconWidth, height: 28)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateAppearanceColors()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateAppearanceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else { super.keyDown(with: event); return }
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            performClick(nil)
            return
        }
        super.keyDown(with: event)
    }

    func resolvedBackgroundRGBA() -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        var out: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = currentFillColor().usingColorSpace(.sRGB) ?? .clear
            out = (color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent)
        }
        return out
    }

    private func isDarkAppearance() -> Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func currentFillColor() -> NSColor {
        let dark = isDarkAppearance()
        switch buttonRole {
        case .primaryCopy:
            if !isEnabled { return NSColor.controlAccentColor.withAlphaComponent(0.35) }
            return hovered
                ? NSColor(srgbRed: 0.05, green: 0.42, blue: 0.88, alpha: 1.0)
                : NSColor(srgbRed: 0.08, green: 0.48, blue: 0.96, alpha: 1.0)
        case .toolToggle(let selected):
            if selected {
                return dark
                    ? NSColor(srgbRed: 0.14, green: 0.44, blue: 0.88, alpha: 0.92)
                    : NSColor(srgbRed: 0.08, green: 0.48, blue: 0.96, alpha: 0.18)
            }
            return hovered
                ? (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.07))
                : .clear
        case .cancelAction:
            if hovered && isEnabled {
                return NSColor.systemRed.withAlphaComponent(dark ? 0.24 : 0.13)
            }
            return .clear
        case .cautionAction:
            return hovered
                ? NSColor.systemOrange.withAlphaComponent(dark ? 0.22 : 0.14)
                : NSColor.systemOrange.withAlphaComponent(dark ? 0.10 : 0.07)
        case .standard:
            if hovered && isEnabled {
                return dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.07)
            }
            return .clear
        }
    }

    func updateAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = isDarkAppearance()
            let fill = currentFillColor()
            layer?.backgroundColor = fill.cgColor

            let tint: NSColor
            let borderColor: NSColor
            switch buttonRole {
            case .primaryCopy:
                tint = .white
                borderColor = NSColor(srgbRed: 0.04, green: 0.36, blue: 0.78, alpha: 0.9)
            case .cancelAction:
                tint = isEnabled ? .systemRed : .tertiaryLabelColor
                borderColor = hovered && isEnabled ? NSColor.systemRed.withAlphaComponent(0.45) : .clear
            case .toolToggle(let selected):
                if selected {
                    tint = dark ? .white : NSColor(srgbRed: 0.04, green: 0.36, blue: 0.82, alpha: 1.0)
                    borderColor = NSColor(srgbRed: 0.08, green: 0.48, blue: 0.96, alpha: dark ? 0.95 : 0.70)
                } else {
                    tint = isEnabled ? .labelColor : .tertiaryLabelColor
                    borderColor = .clear
                }
            case .cautionAction:
                tint = isEnabled ? .systemOrange : .tertiaryLabelColor
                borderColor = NSColor.systemOrange.withAlphaComponent(0.45)
            case .standard:
                tint = isEnabled ? .labelColor : .tertiaryLabelColor
                borderColor = .clear
            }
            layer?.borderColor = borderColor.cgColor
            contentTintColor = tint
            alphaValue = isEnabled ? 1.0 : 0.45
            if showsTitleText {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font ?? NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: tint,
                ]
                attributedTitle = NSAttributedString(string: baseLabel, attributes: attrs)
            }
        }
        needsDisplay = true
    }
}

// Thin semantic vertical divider between toolbar action groups.
final class ToolbarDividerView: NSView {
    override init(frame frameRect: NSRect = NSRect(x: 0, y: 0, width: 1, height: 18)) {
        super.init(frame: frameRect)
        wantsLayer = true
        updateColor()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 1, height: 18) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = (dark
                ? NSColor.white.withAlphaComponent(0.18)
                : NSColor.black.withAlphaComponent(0.14)).cgColor
        }
    }
}

// Dynamic Light/Dark surface for floating bars (Selection overlay & Scroll control panel).
class AdaptiveSurfaceView: NSView {
    var borderAccent: NSColor? {
        didSet { updateSurfaceColors() }
    }
    var cornerRadius: CGFloat = 12 {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1
        layer?.shadowColor = CGColor(gray: 0, alpha: 0.28)
        layer?.shadowOpacity = 1
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        updateSurfaceColors()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurfaceColors()
    }

    func resolvedSurfaceRGBA() -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        var out: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let bg = (dark
                ? NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 0.96)
                : NSColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.97))
            out = (bg.redComponent, bg.greenComponent, bg.blueComponent, bg.alphaComponent)
        }
        return out
    }

    func updateSurfaceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let bg = dark
                ? NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 0.96)
                : NSColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.97)
            let border = borderAccent ?? (dark
                ? NSColor.white.withAlphaComponent(0.18)
                : NSColor.black.withAlphaComponent(0.12))
            layer?.backgroundColor = bg.cgColor
            layer?.borderColor = border.cgColor
        }
        needsDisplay = true
    }
}

// Accessible color swatch control combining color fill, contrast ring, checkmark, and localized name.
final class ColorSwatchBar: NSView {
    struct Entry {
        let name: String
        let rgba: UInt32
    }

    private(set) var entries: [Entry]
    private(set) var selectedIndex: Int = 0
    private var buttons: [ColorSwatchButton] = []
    var onSelect: ((Int) -> Void)?

    var isControlEnabled: Bool = true {
        didSet { buttons.forEach { $0.isEnabled = isControlEnabled } }
    }

    var swatchButtons: [NSButton] { buttons }

    init(entries: [Entry], selected: Int = 0) {
        self.entries = entries
        self.selectedIndex = max(0, min(selected, max(0, entries.count - 1)))
        super.init(frame: .zero)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(L10n.editorColorGroupLabel)
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    func select(_ index: Int) {
        guard index >= 0, index < buttons.count else { return }
        selectedIndex = index
        for (i, b) in buttons.enumerated() {
            b.swatchSelected = (i == selectedIndex)
        }
    }

    func updateEntries(_ next: [Entry]) {
        entries = next
        for (i, b) in buttons.enumerated() where i < next.count {
            b.updateName(next[i].name)
        }
        setAccessibilityLabel(L10n.editorColorGroupLabel)
    }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        for (i, entry) in entries.enumerated() {
            let b = ColorSwatchButton(name: entry.name, rgba: entry.rgba, selected: i == selectedIndex)
            b.tag = i
            b.target = self
            b.action = #selector(picked(_:))
            buttons.append(b)
            stack.addArrangedSubview(b)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @objc private func picked(_ sender: NSButton) {
        select(sender.tag)
        onSelect?(selectedIndex)
    }
}

private final class ColorSwatchButton: NSButton {
    let rgba: UInt32
    var swatchSelected: Bool {
        didSet {
            setAccessibilityValue(swatchSelected ? L10n.accessibilitySelected : L10n.accessibilityUnselected)
            needsDisplay = true
        }
    }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }

    init(name: String, rgba: UInt32, selected: Bool) {
        self.rgba = rgba
        self.swatchSelected = selected
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        isBordered = false
        title = ""
        focusRingType = .exterior
        setAccessibilityRole(.radioButton)
        updateName(name)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    func updateName(_ name: String) {
        toolTip = name
        setAccessibilityLabel(name)
        setAccessibilityValue(swatchSelected ? L10n.accessibilitySelected : L10n.accessibilityUnselected)
    }

    override func drawFocusRingMask() {
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let r = CGFloat((rgba >> 24) & 255) / 255.0
            let g = CGFloat((rgba >> 16) & 255) / 255.0
            let b = CGFloat((rgba >> 8) & 255) / 255.0
            let fill = NSColor(srgbRed: r, green: g, blue: b, alpha: isEnabled ? 1.0 : 0.45)

            if swatchSelected {
                NSColor.controlAccentColor.setStroke()
                let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
                ring.lineWidth = 2.0
                ring.stroke()
            }

            let dotRect = bounds.insetBy(dx: 4, dy: 4)
            fill.setFill()
            NSBezierPath(ovalIn: dotRect).fill()

            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            (dark ? NSColor.white.withAlphaComponent(0.32) : NSColor.black.withAlphaComponent(0.24)).setStroke()
            let hairline = NSBezierPath(ovalIn: dotRect)
            hairline.lineWidth = 0.8
            hairline.stroke()

            if swatchSelected {
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                (luma > 0.62 ? NSColor.black : NSColor.white).setStroke()
                let check = NSBezierPath()
                check.lineWidth = 1.6
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                check.move(to: NSPoint(x: bounds.midX - 3.2, y: bounds.midY - 0.2))
                check.line(to: NSPoint(x: bounds.midX - 0.8, y: bounds.midY - 2.6))
                check.line(to: NSPoint(x: bounds.midX + 3.4, y: bounds.midY + 2.4))
                check.stroke()
            }
        }
    }
}

// Accessible stroke-width selector combining visual thickness bar, pressed state, and text label.
final class StrokeWidthBar: NSView {
    struct Option {
        let label: String
        let width16: UInt32
        let visualThickness: CGFloat
    }

    static let defaultOptions: [Option] = [
        Option(label: "1 px", width16: 16, visualThickness: 1.2),
        Option(label: "3 px", width16: 48, visualThickness: 2.4),
        Option(label: "6 px", width16: 96, visualThickness: 4.0),
        Option(label: "12 px", width16: 192, visualThickness: 5.8),
    ]

    let options: [Option]
    private(set) var selectedIndex: Int
    private var buttons: [StrokeWidthButton] = []
    var onSelect: ((Int) -> Void)?

    var isControlEnabled: Bool = true {
        didSet { buttons.forEach { $0.isEnabled = isControlEnabled } }
    }

    var widthButtons: [NSButton] { buttons }
    var selectedWidth16: UInt32 { options[selectedIndex].width16 }

    init(options: [Option] = StrokeWidthBar.defaultOptions, selected: Int = 1) {
        self.options = options
        self.selectedIndex = max(0, min(selected, max(0, options.count - 1)))
        super.init(frame: .zero)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(L10n.editorWidthGroupLabel)
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    func select(_ index: Int) {
        guard index >= 0, index < buttons.count else { return }
        selectedIndex = index
        for (i, b) in buttons.enumerated() {
            b.widthSelected = (i == selectedIndex)
        }
    }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 3
        stack.alignment = .centerY
        for (i, opt) in options.enumerated() {
            let b = StrokeWidthButton(option: opt, selected: i == selectedIndex)
            b.tag = i
            b.target = self
            b.action = #selector(picked(_:))
            buttons.append(b)
            stack.addArrangedSubview(b)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @objc private func picked(_ sender: NSButton) {
        select(sender.tag)
        onSelect?(selectedIndex)
    }
}

private final class StrokeWidthButton: NSButton {
    let option: StrokeWidthBar.Option
    var widthSelected: Bool {
        didSet {
            setAccessibilityValue(widthSelected ? L10n.accessibilitySelected : L10n.accessibilityUnselected)
            needsDisplay = true
        }
    }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }

    init(option: StrokeWidthBar.Option, selected: Bool) {
        self.option = option
        self.widthSelected = selected
        super.init(frame: NSRect(x: 0, y: 0, width: 42, height: 28))
        isBordered = false
        title = ""
        focusRingType = .exterior
        toolTip = "\(L10n.editorWidthGroupLabel): \(option.label)"
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(option.label)
        setAccessibilityValue(selected ? L10n.accessibilitySelected : L10n.accessibilityUnselected)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 42, height: 28) }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let bg: NSColor
            let border: NSColor
            let fg: NSColor
            if widthSelected {
                bg = dark
                    ? NSColor(srgbRed: 0.14, green: 0.44, blue: 0.88, alpha: 0.90)
                    : NSColor(srgbRed: 0.08, green: 0.48, blue: 0.96, alpha: 0.16)
                border = NSColor(srgbRed: 0.08, green: 0.48, blue: 0.96, alpha: dark ? 0.95 : 0.72)
                fg = dark ? .white : NSColor(srgbRed: 0.04, green: 0.36, blue: 0.82, alpha: 1.0)
            } else {
                bg = dark ? NSColor.white.withAlphaComponent(0.05) : NSColor.black.withAlphaComponent(0.03)
                border = dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)
                fg = .labelColor
            }
            let alpha: CGFloat = isEnabled ? 1.0 : 0.42
            let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            bg.withAlphaComponent(bg.alphaComponent * alpha).setFill()
            pill.fill()
            border.withAlphaComponent(border.alphaComponent * alpha).setStroke()
            pill.lineWidth = 1
            pill.stroke()

            // Visual stroke thickness bar above the numeric text label.
            let lineY = bounds.height - 9.0
            let bar = NSBezierPath()
            bar.lineWidth = option.visualThickness
            bar.lineCapStyle = .round
            bar.move(to: NSPoint(x: 9, y: lineY))
            bar.line(to: NSPoint(x: bounds.width - 9, y: lineY))
            fg.withAlphaComponent(alpha).setStroke()
            bar.stroke()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: widthSelected ? .semibold : .medium),
                .foregroundColor: fg.withAlphaComponent(alpha),
            ]
            let size = (option.label as NSString).size(withAttributes: attrs)
            (option.label as NSString).draw(
                at: NSPoint(x: floor((bounds.width - size.width) / 2), y: 2.5),
                withAttributes: attrs
            )
        }
    }
}
