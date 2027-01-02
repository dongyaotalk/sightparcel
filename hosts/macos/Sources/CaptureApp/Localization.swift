import Foundation

enum AppLanguage: String, Equatable, CaseIterable {
    case zhHans = "zh-Hans"
    case en = "en"

    static func resolve(_ preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        for raw in preferredLanguages {
            let tag = raw.lowercased()
            if tag.hasPrefix("zh") { return .zhHans }
            if tag.hasPrefix("en") { return .en }
        }
        return .en
    }
}

// Single-language Simplified Chinese / English localization catalog.
// Never combines both languages in one visible UI string.
enum L10n {
    private static let lock = NSLock()
    private static var _override: AppLanguage?

    static var overrideLanguage: AppLanguage? {
        get { lock.lock(); defer { lock.unlock() }; return _override }
        set { lock.lock(); defer { lock.unlock() }; _override = newValue }
    }

    static var language: AppLanguage {
        overrideLanguage ?? AppLanguage.resolve()
    }

    static func withLanguage<T>(_ lang: AppLanguage, _ body: () throws -> T) rethrows -> T {
        let previous = overrideLanguage
        overrideLanguage = lang
        defer { overrideLanguage = previous }
        return try body()
    }

    private static func pick(_ zh: String, _ en: String) -> String {
        language == .zhHans ? zh : en
    }

    static func tooltip(_ title: String, shortcut: String? = nil, reason: String? = nil) -> String {
        let head: String
        if let shortcut, !shortcut.isEmpty {
            head = "\(title) (\(shortcut))"
        } else {
            head = title
        }
        if let reason, !reason.isEmpty {
            return language == .zhHans ? "\(head) — \(reason)" : "\(head) — \(reason)"
        }
        return head
    }

    // MARK: - App & Status Menu

    static var appName: String { "SightParcel" }
    static var menuStartCapture: String { pick("开始截图", "Start Capture") }
    static var menuCancelCapture: String { pick("取消截图", "Cancel Capture") }
    static var menuReturnToEditor: String { pick("返回标注窗口", "Return to Annotation Window") }
    static var menuOpenEditableCopy: String { pick("打开可编辑副本…", "Open Editable Copy…") }
    static var menuPinFromClipboard: String { pick("从剪贴板贴图", "Pin from Clipboard") }
    static var menuManagePins: String { pick("贴图管理", "Manage Pins") }
    static var menuShowAllPins: String { pick("显示所有贴图", "Show All Pins") }
    static var menuHideAllPins: String { pick("隐藏所有贴图", "Hide All Pins") }
    static var menuCloseAllPins: String { pick("关闭所有贴图", "Close All Pins") }
    static var menuDoubleClickPin: String { pick("双击贴图时", "Double-Click Pin") }
    static var menuDoubleClickClose: String { pick("关闭贴图", "Close Pin") }
    static var menuDoubleClickReedit: String { pick("重新标注…", "Re-edit…") }
    static var menuDoubleClickReset: String { pick("恢复 1:1", "Reset 1:1") }
    static var menuToggleAllPins: String { pick("切换全部贴图显隐", "Toggle All Pins") }
    static var menuPreferences: String { pick("偏好设置…", "Preferences…") }
    static var menuAbout: String { pick("关于 SightParcel", "About SightParcel") }
    static var menuQuit: String { pick("退出 SightParcel", "Quit SightParcel") }

    static var statusReady: String { pick("就绪", "Ready") }
    static var statusWaitingCapture: String { pick("正在等待截图…", "Waiting for capture…") }
    static var statusSelecting: String { pick("正在框选区域", "Selecting region") }
    static var statusPreparing: String { pick("正在准备选区…", "Preparing selection…") }
    static var statusFinishing: String { pick("正在完成…", "Finishing…") }
    static var statusEditing: String { pick("正在标注", "Annotating") }
    static var statusEditingUnsaved: String { pick("正在标注（有未保存修改）", "Annotating (unsaved changes)") }
    static var statusScrolling: String { pick("正在长截图…", "Scrolling capture…") }
    static var statusCopiedPng: String { pick("已复制 PNG", "Copied PNG") }
    static var statusSavedPng: String { pick("已保存 PNG", "Saved PNG") }
    static var statusCancelled: String { pick("已取消", "Cancelled") }
    static var statusWorkerUnavailable: String { pick("后台工作线程不可用，请重新打开 SightParcel", "Worker unavailable — reopen SightParcel") }
    static func statusCopiedColor(_ value: String) -> String {
        language == .zhHans ? "已复制 \(value)" : "Copied \(value)"
    }

    static func issueHotkeyUnavailable(shortcut: String) -> String {
        language == .zhHans
            ? "快捷键 \(shortcut) 被占用，请通过状态栏菜单开始截图或到偏好设置改键"
            : "Shortcut \(shortcut) unavailable — use the status menu to capture or change it in Preferences"
    }
    static var issueHotkeyUnavailable: String { issueHotkeyUnavailable(shortcut: "⌃⌥S") }
    static var issuePermissionMissing: String {
        pick("需要屏幕录制权限：前往系统设置 → 隐私与安全性开启后重试", "Screen Recording needed: enable in System Settings → Privacy & Security")
    }

    static var reasonBusyCapture: String {
        pick("请先完成或取消当前截图", "Finish or cancel the active capture first")
    }
    static var reasonCommitting: String {
        pick("正在完成输出提交，请稍候", "Finishing output commit")
    }
    static var reasonEditorOpen: String {
        pick("请先完成或关闭当前标注窗口", "Finish or close the open annotation window first")
    }
    static var reasonNoClipboardContent: String {
        pick("剪贴板中没有可用的图像或文字", "No image or text on the clipboard")
    }
    static var reasonNoClipboardImage: String { reasonNoClipboardContent }
    static var reasonNoOpenPins: String {
        pick("当前没有打开的贴图", "No open pins")
    }
    static var reasonNoHiddenPins: String {
        pick("所有贴图均已显示", "All pins are already visible")
    }
    static var reasonNoVisiblePins: String {
        pick("所有贴图均已隐藏", "All pins are already hidden")
    }

    static func aboutBody(version: String) -> String {
        if language == .zhHans {
            return "SightParcel（视笺）\(version)\n\n轻量本地桌面截图工具，基于安全 Rust 核心与原生 macOS AppKit。日常截图仅在本地复制或保存 PNG，不联网、不后台轮询屏幕。\n\n许可协议：MIT"
        }
        return "SightParcel \(version)\n\nLightweight, local-first desktop capture tool built with a safe Rust core and native macOS AppKit. Everyday captures stay local with no cloud sync or background screen polling.\n\nLicense: MIT"
    }

    // MARK: - Selection Overlay & Toolbar

    static var actionAnnotate: String { pick("标注", "Annotate") }
    static var actionUndo: String { pick("撤销", "Undo") }
    static var actionRedo: String { pick("重做", "Redo") }
    static var actionDelete: String { pick("删除图层", "Delete Layer") }
    static var actionCancelCapture: String { pick("取消本次截图", "Cancel Capture") }
    static var actionCancelShort: String { pick("取消", "Cancel") }
    static var actionScroll: String { pick("长截图", "Scroll") }
    static var actionPin: String { pick("贴图", "Pin") }
    static var actionUpdatePin: String { pick("更新贴图", "Update Pin") }
    static var actionCopyHex: String { pick("复制 HEX", "Copy HEX") }
    static var actionCopyRgb: String { pick("复制 RGB", "Copy RGB") }
    static var actionColorSampling: String { pick("精确取色", "Color Sampling") }
    static var actionMore: String { pick("更多操作", "More Actions") }
    static var actionSavePng: String { pick("保存 PNG…", "Save PNG…") }
    static var actionCopy: String { pick("复制", "Copy") }
    static var actionDragToolbar: String { pick("拖动移开工具栏", "Drag toolbar to reposition") }

    static var reasonNoInlineUndo: String {
        pick("尚无可撤销的标注", "Nothing to undo yet")
    }
    static var reasonNoInlineRedo: String {
        pick("尚无可重做的标注", "Nothing to redo yet")
    }
    static var reasonNoSelectedObject: String {
        pick("请先选择画布中的标注对象", "Select an annotation object first")
    }
    static var actionDeleteAnnotation: String {
        pick("删除对象", "Delete Object")
    }
    static func inlineEditFailed(_ detail: String) -> String {
        language == .zhHans ? "标注失败：\(detail)" : "Annotation failed: \(detail)"
    }
    static func inlineCopyFailed(_ detail: String) -> String {
        if language == .zhHans {
            return "复制失败：\(detail) 对象已保留，按 Return 重试。"
        }
        return "Copy failed: \(detail) Objects kept — press Return to retry."
    }
    static func inlineSaveFailed(_ detail: String) -> String {
        if language == .zhHans {
            return "保存失败：\(detail) 对象已保留，可再次保存或重试。"
        }
        return "Save failed: \(detail) Objects kept — try saving again."
    }
    static var inlineCanvasAccessibility: String {
        pick("原位标注画布", "Inline Annotation Canvas")
    }
    static var reasonNoUndoHistory: String {
        pick("当前没有可撤销的操作", "Nothing to undo")
    }
    static var reasonNoRedoHistory: String {
        pick("当前没有可重做的操作", "Nothing to redo")
    }
    static var reasonNoSelectedLayer: String {
        pick("请先在图层列表中选择已有标注", "Select an existing layer first")
    }
    static var reasonAssumedSrgbColorDisabled: String {
        pick("当前画面按 sRGB 假定，精确 HEX/RGB 取色已禁用", "Assuming sRGB — exact HEX/RGB sampling is disabled")
    }

    static var noticeAssumedSrgb: String {
        pick("按 sRGB 假定，不提供精确 HEX/RGB 取色", "Assuming sRGB — exact HEX/RGB sampling is unavailable")
    }
    static func noticePreSelection(coord: String?, canRestore: Bool, multiDisplay: Bool, assumedSRGB: Bool) -> String {
        let prefix: String
        if language == .zhHans {
            let scope = multiDisplay ? "单屏模式 · " : ""
            let xy = coord.map { "\($0) · " } ?? ""
            let restore = canRestore ? "R 恢复上次 · " : ""
            let color = assumedSRGB ? "" : "C/⇧C 取色 · "
            prefix = "\(scope)\(xy)拖动框选 · \(restore)\(color)S 长截图 · E 标注 · P 贴图 · Return 复制 · ⌘S 保存 · Esc 取消"
        } else {
            let scope = multiDisplay ? "Single display · " : ""
            let xy = coord.map { "\($0) · " } ?? ""
            let restore = canRestore ? "R restore · " : ""
            let color = assumedSRGB ? "" : "C/⇧C HEX/RGB · "
            prefix = "\(scope)\(xy)Drag to select · \(restore)\(color)S scroll · E annotate · P pin · Return copy · ⌘S save · Esc cancel"
        }
        return assumedSRGB ? "\(noticeAssumedSrgb)\n\(prefix)" : prefix
    }

    static var accessibilityOverlayCanvas: String { pick("截图选区画布", "Capture Selection Canvas") }
    static var accessibilitySelectionToolbar: String { pick("截图操作工具栏", "Capture Action Toolbar") }
    static var accessibilityQuickPin: String { pick("快捷贴图", "Quick Pin") }
    static var accessibilitySelected: String { pick("已选中", "Selected") }
    static var accessibilityUnselected: String { "" }

    // MARK: - Scroll Precheck & Controls

    static var scrollRejectRotated: String {
        pick("长截图仅支持未旋转显示器", "Use an unrotated display for scrolling capture")
    }
    static var scrollRejectMinSize: String {
        pick("请将选区调大至至少 64 × 64 像素（整点对齐）后再按 S", "Enlarge selection to at least 64 × 64 px (whole points) before pressing S")
    }
    static func scrollRejectMargin(verticalPt: Int, horizontalPt: Int) -> String {
        if language == .zhHans {
            return "请在选区上下留出至少 \(verticalPt) pt（或左右留出 \(horizontalPt) pt）空间安放控制条，调小选框后再按 S"
        }
        return "Leave at least \(verticalPt) pt above/below (or \(horizontalPt) pt left/right) outside the selection for scroll controls, then retry S"
    }
    static var scrollReviewButton: String { pick("完成…", "Complete…") }
    static var scrollReviewTooltip: String {
        pick("停止采样，用有界预览复核结果；此时不写入文件或剪贴板", "Stop sampling and review a bounded preview; nothing is written or copied yet")
    }
    static var scrollActionSaveCapart: String { pick("保存 .capart…", "Save .capart…") }
    static var scrollCancelButton: String { pick("取消长截图", "Cancel Scroll") }
    static var scrollCancelTooltip: String {
        pick("取消长截图并放弃本次尚未保存的拼接内容", "Cancel scrolling capture and discard unsaved stitched content")
    }
    static var scrollCancelAccessibility: String {
        pick("取消长截图，放弃未保存内容", "Cancel scrolling capture and discard unsaved content")
    }
    static var scrollStartingStatus: String {
        pick("● 长截图 · 启动中…\n取消长截图会放弃未保存内容", "● Scroll · Starting…\nCancel discards unsaved content")
    }
    static func scrollProgressStatus(
        frames: Int, width: Int, height: Int, segments: Int, assumed: Bool,
        totalHeight: Int = 0, viewportHeight: Int = 0, minOverlapRows: Int = 0
    ) -> String {
        let cumulative = totalHeight > 0 ? totalHeight : height
        let parts = max(1, segments + 1)
        let viewport = viewportHeight > 0 ? viewportHeight : height
        if language == .zhHans {
            let line1 = "● 向下滚动 · \(width)×\(cumulative) px · \(parts) 段"
            var line2 = segments > 0
                ? "视口 \(width)×\(viewport) px · 相邻重叠 ≥ \(minOverlapRows) px"
                : "视口 \(width)×\(viewport) px · \(frames) 帧"
            if assumed { line2 += " · 按 sRGB 假定" }
            return "\(line1)\n\(line2) · 取消放弃未保存内容"
        }
        let line1 = "● Scroll down · \(width)×\(cumulative) px · \(parts) part(s)"
        var line2 = segments > 0
            ? "Viewport \(width)×\(viewport) px · Overlap ≥ \(minOverlapRows) px"
            : "Viewport \(width)×\(viewport) px · \(frames) frame(s)"
        if assumed { line2 += " · Assuming sRGB" }
        return "\(line1)\n\(line2) · Cancel discards unsaved content"
    }
    static func scrollRunningSummary(frames: Int, width: Int, height: Int) -> String {
        language == .zhHans
            ? "长截图中 · \(frames) 帧 · \(width)×\(height) px"
            : "Scrolling · \(frames) frames · \(width)×\(height) px"
    }
    static var scrollPreviewAccessibility: String { pick("长截图拼接预览", "Stitched scroll preview") }
    static var scrollStripAccessibility: String { pick("长截图纵向预览条", "Vertical scroll capture preview strip") }
    static func scrollStripAccessibilityValue(height: Int, segments: Int, viewport: Int, overlap: Int) -> String {
        if language == .zhHans {
            let overlapText = segments > 1 ? "，相邻重叠至少 \(overlap) px" : ""
            return "累计高度 \(height) px，\(segments) 段，当前视口 \(viewport) px\(overlapText)"
        }
        let overlapText = segments > 1 ? ", adjacent overlap at least \(overlap) px" : ""
        return "Cumulative height \(height) px, \(segments) part(s), current viewport \(viewport) px\(overlapText)"
    }
    static var scrollReviewTitle: String { pick("长截图完成，等待确认", "Scrolling capture ready to review") }
    static func scrollReviewDimensions(_ width: Int, _ height: Int) -> String {
        "\(width) × \(height) px"
    }
    static func scrollReviewTotalHeight(_ height: Int) -> String {
        pick("累计高度 \(height) px（含分段重叠）", "Cumulative height \(height) px (includes part overlap)")
    }
    static func scrollReviewViewport(width: Int, height: Int) -> String {
        pick("当前视口 \(width) × \(height) px（底部）", "Current viewport \(width) × \(height) px (bottom)")
    }
    static func scrollReviewSegments(current: Int, total: Int) -> String {
        pick("第 \(current) / \(total) 段预览", "Previewing part \(current) of \(total)")
    }
    static func scrollReviewOverlap(_ rows: Int) -> String {
        pick("相邻段重叠至少 \(rows) px", "Adjacent parts overlap by at least \(rows) px")
    }
    static var scrollReviewNoOutput: String {
        pick("尚未写入文件或剪贴板。请明确选择输出方式或取消。", "Nothing has been written or copied yet. Choose an output or cancel.")
    }
    static var scrollReviewMultiOnlySave: String {
        pick("多段结果需分别保存：已禁用复制、编辑和贴图。", "Multi-part results must be saved separately; Copy, Edit and Pin are disabled.")
    }
    static var scrollReviewSinglePartTitle: String {
        pick("结果有效：可复制、保存、编辑或贴图。", "Valid result: copy, save, edit or pin when ready.")
    }
    static func scrollReviewStatus(width: Int, height: Int, segments: Int) -> String {
        if language == .zhHans {
            return "长截图复核 · \(width)×\(height) px · \(segments) 段 · 等待确认"
        }
        return "Scroll review · \(width)×\(height) px · \(segments) part(s) · awaiting choice"
    }
    static func scrollSavingPart(current: Int, total: Int) -> String {
        pick("正在保存第 \(current) / \(total) 段…", "Saving part \(current) of \(total)…")
    }
    static var scrollUnavailable: String { pick("长截图不可用", "Scrolling capture unavailable") }
    static var scrollStoppedNoOutput: String { pick("已停止，未生成输出", "Stopped without output") }
    static var scrollLimitReached: String { pick("已达到长截图采样上限，未保留不完整结果", "Scroll capture limit reached; no incomplete result was kept") }
    static var scrollDisplayChanged: String { pick("显示器配置已变化", "Display changed") }
    static var scrollFinalizing: String { pick("正在完成长截图拼接…", "Finalizing scrolling capture…") }
    static var scrollNoSegment: String { pick("没有可保存的拼接分段", "No stitched segment") }
    static var scrollSplitUseSave: String { pick("多段结果请使用保存 PNG 或保存 .capart", "Use Save PNG or Save .capart for multi-segment captures") }
    static var scrollCopiedPng: String { pick("已复制长截图 PNG", "Copied stitched PNG") }
    static func scrollSavedSegments(_ count: Int) -> String {
        if language == .zhHans {
            return count == 1 ? "已保存长截图分段" : "已保存 \(count) 个分段（第 1–\(count) 段）"
        }
        return count == 1 ? "Saved stitched part" : "Saved \(count) parts (parts 1–\(count))"
    }
    static func scrollPartialSaveSummary(committed: Int, total: Int, reason: String, minOverlapRows: Int = 0) -> String {
        let overlap = total > 1 && minOverlapRows > 0
            ? (language == .zhHans ? " 相邻段重叠至少 \(minOverlapRows) px。" : " Adjacent parts overlap by at least \(minOverlapRows) px.")
            : ""
        if language == .zhHans {
            let saved = committed == 0 ? "未保存任何分段" : "已保存第 1–\(committed) 段"
            return "\(saved)。第 \(committed + 1)–\(total) 段未保存。\(overlap)\(reason)"
        }
        let saved = committed == 0 ? "No parts saved" : "Saved parts 1–\(committed)"
        return "\(saved). Parts \(committed + 1)–\(total) not saved.\(overlap) \(reason)"
    }
    static func scrollSaveMessage(isCapart: Bool, totalSegments: Int, minOverlapRows: Int = 0) -> String {
        let overlap = totalSegments > 1 && minOverlapRows > 0
            ? (language == .zhHans ? "，相邻段重叠至少 \(minOverlapRows) px" : ", with adjacent parts overlapping by at least \(minOverlapRows) px")
            : ""
        if language == .zhHans {
            if isCapart {
                return totalSegments > 1
                    ? "请选择新的基础名称，共 \(totalSegments) 个分段将按 -part-1、-part-2… 写入独立 .capart 目录\(overlap)。"
                    : "请在本地文件夹中选择新的 .capart 目录名称。"
            }
            return totalSegments > 1
                ? "请选择新的基础名称，共 \(totalSegments) 个分段将按 -part-1、-part-2… 保存为独立 PNG 文件\(overlap)。"
                : "请在本地文件夹中选择新的 PNG 文件名，不会覆盖已有文件。"
        }
        if isCapart {
            return totalSegments > 1
                ? "Choose a new base name. \(totalSegments) parts will be written as separate -part-1, -part-2… .capart folders\(overlap)."
                : "Choose a new .capart folder name in a local directory."
        }
        return totalSegments > 1
            ? "Choose a new base name. \(totalSegments) parts will be saved as separate -part-1, -part-2… PNG files\(overlap)."
            : "Choose a new PNG name in a local directory. Existing files will not be replaced."
    }
    static var scrollLeaveMarginError: String {
        pick("请在选区外侧留出空间以安放长截图控制条", "Leave margin outside the selection for scroll controls")
    }

    // MARK: - Annotation Editor

    static var editorTitle: String { pick("SightParcel · 标注", "SightParcel · Annotate") }
    static var editorTitleShare: String { pick("SightParcel · 分享审阅", "SightParcel · Share Preview") }
    static var toolRectangle: String { pick("矩形", "Rectangle") }
    static var toolLine: String { pick("直线", "Line") }
    static var toolArrow: String { pick("箭头", "Arrow") }
    static var toolPen: String { pick("画笔", "Pen") }
    static var toolEllipse: String { pick("椭圆", "Ellipse") }
    static var toolMosaic: String { pick("马赛克", "Mosaic") }
    static var toolText: String { pick("文字", "Text") }
    static var toolStep: String { pick("序号", "Step") }
    static var toolHighlighter: String { pick("荧光笔", "Highlighter") }
    static var textMissingGlyph: String { pick("系统字体缺少所选字符的字形，已取消该文字标注", "The system font has no glyph for a character; text annotation was cancelled") }
    static var textTooLarge: String { pick("文字标注尺寸超出限制", "Text annotation exceeds the size limit") }
    static var textTooLong: String { pick("文字过长（最多 256 个字符）", "Text is too long (256 characters max)") }
    static var textInvalid: String { pick("文字内容无效", "Invalid text") }
    static var stepLimitReached: String { pick("序号已达上限 999，不能继续新增", "Step numbers reached the 999 limit; no new step can be added") }
    static var stepInvalid: String { pick("序号必须是 1–999 的整数", "Step number must be an integer from 1 to 999") }
    static func stepToolNext(_ next: Int) -> String {
        language == .zhHans ? "序号（下一编号 \(next)）" : "Step (next \(next))"
    }
    static var stepToolAtLimit: String {
        pick("序号（已达上限 999）", "Step (999 limit reached)")
    }
    static var mosaicNotRedaction: String { pick("马赛克不能保证不可还原，不是可靠脱敏", "Mosaic is not reversible-proof and is not reliable redaction") }
    static var editorTextHint: String { pick("文字使用 macOS 系统字体（自动回退），缺字将拒绝提交", "Text uses the macOS system font with automatic fallback; missing glyphs are rejected") }
    static var textEditorAccessibility: String { pick("编辑文字标注", "Edit text annotation") }
    static var stepEditorAccessibility: String { pick("编辑序号", "Edit step number") }
    static func toolName(_ kind: Int) -> String {
        switch kind {
        case 1: return toolRectangle
        case 2: return toolLine
        case 3: return toolArrow
        case 4: return toolPen
        case 8: return toolEllipse
        case 9: return toolHighlighter
        case 10: return toolMosaic
        case 11: return toolStep
        case 12: return toolText
        default: return ""
        }
    }
    static var colorNames: [String] {
        language == .zhHans
            ? ["珊瑚红", "蓝色", "绿色", "金黄", "白色", "黑色"]
            : ["Coral", "Blue", "Green", "Gold", "White", "Black"]
    }
    static var editorNewAnnotation: String { pick("新建标注", "New annotation") }
    static var editorLayersTooltip: String {
        pick("选择已有可见图层即可在原位重绘或删除", "Choose a visible layer to redraw or delete it in place")
    }
    static var editorSaveEditable: String { pick("保存可编辑副本…", "Save Editable Copy…") }
    static var editorReviewShare: String { pick("审阅分享副本…", "Review Share…") }
    static var editorExportPng: String { pick("导出 PNG…", "Export PNG…") }
    static var editorCopyImage: String { pick("复制图像", "Copy Image") }
    static var editorBack: String { pick("返回标注", "Back") }
    static var editorSaveShare: String { pick("保存分享副本…", "Save Share…") }
    static var editorRefresh: String { pick("刷新", "Refresh") }
    static func editorRefreshNeeded(_ detail: String) -> String {
        language == .zhHans
            ? "刷新失败：\(detail) 旧预览已隐藏，请点击刷新重试。"
            : "Refresh failed: \(detail) The stale preview is hidden — choose Refresh to retry."
    }
    static var editorClose: String { pick("关闭", "Close") }
    static var editorShareBanner: String {
        pick("请确认画面中的所有可见像素，本地将生成扁平化分享副本。", "Check all visible pixels. A flat copy will be saved locally.")
    }
    static var editorShareStatus: String {
        pick("保存前请审阅画面，不会自动发送任何文件。", "Review this image before saving. No file is sent.")
    }
    static var editorHintDraw: String {
        pick("拖动绘制 · 1–4 切换工具 · ⌘Z 撤销 · ⇧⌘Z 重做", "Drag to draw · 1–4 tools · ⌘Z undo · ⇧⌘Z redo")
    }
    static var editorHintAddLayer: String { pick("拖动以添加新标注。", "Drag to add a new annotation.") }
    static func editorHintReplaceLayer(_ title: String) -> String {
        language == .zhHans
            ? "拖动以按当前颜色和线宽重绘 \(title)。"
            : "Drag to replace \(title) using the selected color and width."
    }
    static var editorWorking: String { pick("处理中… · 按 Esc 取消", "Working… · Esc to cancel") }
    static var editorStrokeOverflow: String { pick("笔画过长，请缩短后重试。", "Stroke too long. Try a shorter stroke.") }
    static var editorAssumedSrgbSuffix: String { pick(" · 按 sRGB 假定，颜色可能存在偏差", " · Assuming sRGB, colors may differ") }
    static var editorPinnedStatus: String { pick("已创建悬浮贴图", "Pinned selection") }
    static var editorUpdatedPinStatus: String { pick("已更新悬浮贴图", "Updated floating pin") }
    static var editorCopiedStatus: String { pick("已复制图像", "Image copied") }
    static var editorSavedStatus: String { pick("已保存到新的本地副本", "Saved a new local copy") }
    static var editorSaveEditablePrompt: String { pick("保存可编辑副本", "Save Editable Copy") }
    static var editorSavePrompt: String { pick("保存", "Save") }
    static var editorSaveEditableMessage: String {
        pick(
            "保存可编辑副本会保留裁剪前选区、隐藏标注及已有的本地识别信息。请选择新的本地 .capart 目录名称。",
            "Save Editable Copy retains the selection before cropping, hidden annotations and any existing local recognition data. Choose a new local .capart name."
        )
    }
    static func editorSaveNewMessage(ext: String) -> String {
        language == .zhHans
            ? "请选择新的本地 \(ext) 名称，不会覆盖已有文件或目录。"
            : "Use a new local \(ext) name. Existing items cannot be replaced."
    }
    static var editorDiscardTitle: String { pick("放弃未保存的标注？", "Discard unsaved annotations?") }
    static var editorDiscardMessage: String {
        pick("保存可编辑副本可保留所有标注图层。", "Save an editable copy to keep the layers.")
    }
    static var editorKeepEditing: String { pick("继续编辑", "Keep Editing") }
    static var editorDiscard: String { pick("放弃", "Discard") }
    static var editorColorGroupLabel: String { pick("标注颜色", "Annotation Color") }
    static var editorWidthGroupLabel: String { pick("标注线宽", "Stroke Width") }

    // MARK: - Floating Pins & File Panels

    static var pinMenuCopyPng: String { pick("复制 PNG", "Copy PNG") }
    static var pinMenuCopyText: String { pick("复制文字", "Copy Text") }
    static var pinMenuSavePng: String { pick("保存 PNG…", "Save PNG…") }
    static var pinMenuReedit: String { pick("重新标注…", "Re-edit…") }
    static var pinMenuDuplicate: String { pick("复制共享视图", "Duplicate View") }
    static var pinMenuReset: String { pick("恢复 1:1", "Reset 1:1") }
    static var pinMenuHide: String { pick("隐藏贴图", "Hide Pin") }
    static var pinMenuClose: String { pick("关闭贴图", "Close Pin") }
    static var pinAccessibilityWindow: String { pick("SightParcel 悬浮贴图", "SightParcel Floating Pin") }
    static var pinSaveMessage: String {
        pick("按原始分辨率保存贴图像素，不会覆盖已有文件。", "Save pin pixels at original source resolution. Existing files will not be replaced.")
    }
    static func pinStatusOpen(_ count: Int) -> String {
        language == .zhHans ? "已贴图（共 \(count) 张）" : "Pinned (\(count) open)"
    }
    static func pinStatusDuplicated(_ count: Int) -> String {
        language == .zhHans ? "已创建共享贴图（共 \(count) 张）" : "Duplicated pin (\(count) open)"
    }
    static func pinStatusFromClipboard(_ count: Int) -> String {
        language == .zhHans ? "已从剪贴板贴图（共 \(count) 张）" : "Pinned from clipboard (\(count) open)"
    }
    static var pinStatusUpdated: String { pick("已更新贴图", "Updated pin") }
    static var pinStatusCopied: String { pick("已复制贴图 PNG", "Copied pin PNG") }
    static var pinStatusSaved: String { pick("已保存贴图 PNG", "Saved pin PNG") }

    static var openEditableMessage: String {
        pick("请选择本地的可编辑 .capart 文件夹。", "Select a local, editable .capart folder.")
    }
    static var savePngMessage: String {
        pick("请在本地文件夹中选择新文件名，不会覆盖已有文件。", "Choose a new name in a local folder. Existing files will not be replaced.")
    }

    // MARK: - Permissions & Errors

    static var permissionTitle: String { pick("允许屏幕录制？", "Allow screen capture?") }
    static var permissionMessage: String {
        pick(
            "SightParcel 仅在您主动触发截图时冻结当前屏幕，仅复制或保存您选中的区域，不会上传任何数据。",
            "SightParcel freezes one display after you start a capture. Only the selection you choose is copied or saved. Nothing is uploaded."
        )
    }
    static var permissionContinue: String { pick("继续", "Continue") }
    static var permissionCancel: String { pick("取消", "Cancel") }

    static var errorDisplay: String {
        pick("请使用未旋转的显示器；显示器配置变更后请重新触发截图。", "Use an unrotated display. Start again after any display change.")
    }
    static var errorFrame: String {
        pick("无法冻结当前屏幕，请检查屏幕录制权限后重试。", "Unable to freeze this display. Check Screen Recording access and try again.")
    }
    static var errorColor: String {
        pick("不支持当前色彩空间或像素格式，请使用 SDR 显示器。", "This color space or pixel format is unsupported. Use an SDR display.")
    }
    static var errorPermission: String {
        pick(
            "请在系统设置 → 隐私与安全性 → 录屏与系统录音中允许 SightParcel，必要时请重新打开应用。",
            "Allow SightParcel in System Settings → Privacy & Security → Screen & System Audio Recording. Reopen the app if necessary."
        )
    }

    static func ffiError(_ code: Int32) -> String {
        switch Int(code) {
        case SP_CANCELLED: return pick("截图已取消。", "Capture cancelled.")
        case SP_STALE: return pick("当前选区已失效，请重新截取。", "This selection is no longer current.")
        case SP_CLEARED: return pick("清空剪贴板后写入失败。", "Copy failed after the clipboard was cleared.")
        case SP_LIMIT: return pick("已达到内存或绘制上限，请缩小区域或缩短笔画。", "Memory or drawing limit reached. Try a smaller area or a shorter stroke.")
        case SP_EXISTS: return pick("目标文件已存在，请选择新的名称。", "The file already exists. Choose a new name.")
        case SP_INVALID: return pick("请检查绘制内容或保存路径，并避免保存到已有 .capart 目录内。", "Check the drawing or path. Save outside existing .capart folders.")
        case SP_CODEC: return pick("该图像或可编辑副本已损坏或格式不受支持。", "This image or editable copy is damaged or unsupported.")
        case SP_IO: return pick("请检查访问权限，并选择支持新建文件的本地目录。", "Check access and choose a local folder that supports new files.")
        case SP_BUSY: return pick("请先完成当前截图任务。", "Finish the current capture first.")
        case SP_PANIC: return pick("截图工作线程已停止，请退出并重新打开 SightParcel。", "The capture worker stopped. Quit and reopen SightParcel.")
        case SP_COLOR: return pick("精确 HEX/RGB 取色需要不透明且经验证或转换的 sRGB 像素。", "Exact HEX/RGB sampling requires an opaque, verified sRGB or converted SDR pixel.")
        case SP_RESAMPLE: return pick("混合缩放显示器需要显式启用最近邻重采样。", "Mixed-scale displays require explicit nearest-neighbor resampling.")
        case SP_TIMING: return pick("跨屏时间戳无法证明同步快照，请在单块显示器内框选。", "Cross-display timestamps could not prove a synchronized snapshot. Select within one display.")
        case SP_STITCH_NO_OVERLAP: return pick("长截图已停止：未找到有效纵向重叠（滚动过快或跨度过大），请放慢滚动速度。", "Scrolling stopped: no valid vertical overlap (scrolled too fast or too far). Scroll more slowly.")
        case SP_STITCH_AMBIGUOUS: return pick("长截图已停止：重复纹理导致重叠偏移不唯一。", "Scrolling stopped: repeated texture produced ambiguous overlap.")
        case SP_STITCH_REVERSE: return pick("长截图已停止：暂不支持向上回滚，请仅向下滚动。", "Scrolling stopped: reverse scrolling is unsupported; scroll downward only.")
        case SP_STITCH_LOW_CONFIDENCE: return pick("长截图已停止：重叠区像素发生变化（内容变化、动画或撕裂）。", "Scrolling stopped: overlap content changed (content change, animation or tearing).")
        case SP_STITCH_FLAT: return pick("长截图已停止：选区缺少足够特征行，无法确认位移。", "Scrolling stopped: region lacks enough distinct rows to verify offset.")
        default:
            return language == .zhHans
                ? "无法处理本次截图（错误码 \(code)）。"
                : "The capture could not be processed (code \(code))."
        }
    }
    // MARK: - Preferences, Shortcuts & Window Candidates (UX05)

    static var preferencesWindowTitle: String { pick("SightParcel 偏好设置", "SightParcel Preferences") }
    static var preferencesTabGeneral: String { pick("通用", "General") }
    static var preferencesTabCapture: String { pick("标注", "Annotations") }
    static var preferencesTabSave: String { pick("保存", "Saving") }
    static var preferencesTabPins: String { pick("贴图", "Pins") }
    static var preferencesTabShortcuts: String { pick("快捷键", "Shortcuts") }
    static var preferencesTabPrivacy: String { pick("隐私与关于", "Privacy & About") }
    static var preferencesFollowSystem: String { pick("跟随系统", "Follow System") }
    static var preferencesAppearanceLight: String { pick("浅色", "Light") }
    static var preferencesAppearanceDark: String { pick("深色", "Dark") }
    static var preferencesLanguage: String { pick("语言", "Language") }
    static var preferencesAppearance: String { pick("外观", "Appearance") }
    static var preferencesLaunchAtLogin: String { pick("登录时启动 SightParcel", "Launch SightParcel at login") }
    static var preferencesLaunchNote: String {
        pick("仅在您主动勾选或取消时更新系统登录项；恢复默认不会改动它。", "Only your explicit checkbox action updates the system login item; reset does not change it.")
    }
    static func preferencesLaunchFailed(_ detail: String) -> String {
        language == .zhHans ? "无法更新登录启动：\(detail)" : "Could not update launch at login: \(detail)"
    }
    static var preferencesCompletionSound: String { pick("完成后提示音", "Completion sound") }
    static var preferencesCompletionHaptic: String { pick("完成后触控板反馈", "Completion haptic") }
    static var preferencesGeneralHeader: String { pick("通用与完成反馈", "General & Completion") }
    static var preferencesCaptureShortcut: String { pick("截图快捷键", "Capture shortcut") }
    static var preferencesSaveDirectory: String { pick("保存位置", "Save location") }
    static var preferencesNoSaveDirectory: String { pick("每次询问（未选择目录）", "Ask every time (no folder selected)") }
    static var preferencesChooseDirectory: String { pick("选择…", "Choose…") }
    static var preferencesClearDirectory: String { pick("清除", "Clear") }
    static var preferencesResetFeedback: String { pick("重置反馈", "Reset Feedback") }
    static var preferencesCaptureHeader: String { pick("截图与标注", "Capture & Annotations") }
    static var preferencesShowMagnifier: String { pick("显示定位放大镜", "Show positioning magnifier") }
    static var preferencesRestoreSelection: String { pick("恢复上次选区", "Restore last selection") }
    static var preferencesToolMemory: String { pick("工具记忆", "Remember tool styles") }
    static var preferencesResetCapture: String { pick("重置标注设置", "Reset Annotation Settings") }
    static var preferencesToolDefaultsHeader: String { pick("工具默认样式", "Tool Default Styles") }
    static var preferencesToolDefaultsNote: String {
        pick("这里只影响对应工具的新对象；选中已有对象时的修改可撤销且不会自动改写默认。", "These affect only new objects for each tool; current-object edits are undoable and never rewrite defaults automatically.")
    }
    static var preferencesSetDefaultStyle: String { pick("设为默认样式", "Set as Default") }
    static var preferencesResetThisTool: String { pick("重置此工具", "Reset This Tool") }
    static var preferencesResetToolDefaults: String { pick("恢复全部工具默认", "Reset All Tool Defaults") }
    static var preferencesSaveHeader: String { pick("保存与文件名", "Saving & Filenames") }
    static var preferencesFileNameRule: String { pick("文件名规则", "File name rule") }
    static var preferencesFileNameExample: String { pick("示例", "Example") }
    static func preferencesFileNameExample(_ value: String) -> String { pick("示例：\(value)", "Example: \(value)") }
    static var preferencesRuleTimestamp: String { pick("时间", "Timestamp") }
    static var preferencesRuleSequence: String { pick("序号", "Sequence") }
    static var preferencesSaveNote: String {
        pick("显式保存仍为 PNG；目录失效或未选择时返回保存面板；重名会自动避让，不会覆盖已有文件；清除目录不会删除文件。", "Explicit saves remain PNG; an invalid or missing folder falls back to the save panel; existing names are never overwritten; clearing the folder deletes no files.")
    }
    static var preferencesResetSave: String { pick("重置保存设置", "Reset Save Settings") }
    static var preferencesPinsHeader: String { pick("贴图", "Pins") }
    static var preferencesPinDoubleClick: String { pick("双击已有贴图时", "Double-click an existing pin") }
    static var preferencesPinWheelZoom: String { pick("滚轮缩放贴图", "Scroll wheel zooms pins") }
    static var preferencesPinAutoFit: String { pick("大图自动适应屏幕", "Fit large clipboard images to screen") }
    static var preferencesPinSelectionNote: String {
        pick("双击选区空白处仍会新建贴图，与已有贴图双击行为分开。", "Double-clicking a blank selection still creates a new pin, separate from existing-pin double-click behavior.")
    }
    static var preferencesPinHistoryHeader: String { pick("本会话贴图候选", "Session Pin Candidates") }
    static var preferencesPinHistorySwitch: String { pick("贴图", "Pin") }
    static var preferencesPinHistoryClear: String { pick("清除候选", "Clear Candidates") }
    static var preferencesPinHistoryNote: String {
        pick("只保留您主动从剪贴板贴图的本次会话候选，最多 8 项且受内存预算限制；不轮询剪贴板，不保存截图历史，退出即清空。", "Retains only items you explicitly pinned from the clipboard this session, up to 8 bounded by the memory budget; no clipboard polling, no screenshot history, cleared on quit.")
    }
    static var preferencesPinHistoryEmpty: String { pick("暂无候选", "No candidates") }
    static var preferencesResetPins: String { pick("重置贴图设置", "Reset Pin Settings") }
    static var preferencesShortcutsHeader: String { pick("快捷键", "Shortcuts") }
    static var preferencesShortcutNote: String {
        pick("点击录制后按新组合键；Esc 取消录制。冲突或注册失败会保留旧键与菜单入口；输入框和中文组词时不会抢键。", "Click a recorder and press a new combination; Esc cancels recording. A conflict or failed registration keeps the old shortcut and menu entry; text fields and IME input are never intercepted.")
    }
    static func preferencesShortcutName(_ action: HotkeyAction) -> String {
        switch action {
        case .capture: return pick("开始截图", "Start Capture")
        case .pinClipboard: return pick("从剪贴板贴图", "Pin from Clipboard")
        case .toggleAllPins: return pick("切换全部贴图显隐", "Toggle All Pins")
        }
    }
    static var preferencesShortcutClear: String { pick("清除", "Clear") }
    static var preferencesShortcutRestoreDefault: String { pick("恢复默认", "Restore Default") }
    static var preferencesRecordingShortcut: String { pick("请按快捷键…", "Press shortcut…") }
    static var preferencesShortcutNone: String { pick("未设置", "Not set") }
    static var preferencesShortcutRecorderTip: String { pick("点击后录制新快捷键，Esc 取消", "Click to record a new shortcut; Esc cancels") }
    static var preferencesShortcutRecorder: String { pick("快捷键录制", "Shortcut recorder") }
    static func preferencesHotkeyConflict(_ shortcut: String) -> String {
        language == .zhHans ? "快捷键 \(shortcut) 被占用或注册失败，已保留旧键" : "Shortcut \(shortcut) is in use or failed to register; the previous shortcut was kept"
    }
    static var preferencesPrivacyHeader: String { pick("隐私与权限", "Privacy & Permissions") }
    static var preferencesPermissionGranted: String {
        pick("屏幕录制权限：已允许（仅供您主动截图时读取选区）。", "Screen Recording: allowed (used only for the selection you explicitly capture).")
    }
    static var preferencesPermissionNeeded: String {
        pick("屏幕录制权限：尚未允许。打开此窗口不会申请权限或采集屏幕，请在系统设置中由您手动开启。", "Screen Recording: not allowed. Opening this window requests nothing and captures nothing; enable it yourself in System Settings.")
    }
    static var preferencesOpenPrivacySettings: String { pick("打开系统设置…", "Open System Settings…") }
    static var preferencesPrivacyRetention: String {
        pick("选区记忆仅在本次运行内存中保留；贴图不写入磁盘，显式剪贴板候选随退出清空；不轮询剪贴板，不默认保存截图历史。", "Selection memory stays in process memory; pins are not written to disk; explicit clipboard candidates clear on quit; no clipboard polling and no default screenshot history.")
    }
    static var preferencesResetAll: String { pick("恢复全部偏好默认值", "Reset All Preferences") }
    static var preferencesAboutHeader: String { pick("关于", "About") }
    static func preferencesVersion(_ version: String) -> String {
        language == .zhHans ? "SightParcel（视笺）版本 \(version)" : "SightParcel version \(version)"
    }
    static var preferencesLicenseLine: String { pick("许可协议：MIT。所有处理均在本地完成。", "License: MIT. All processing stays local.") }
    static var pinClipboardEmpty: String { pick("剪贴板为空或没有可贴图的文字或图像",
        "Clipboard is empty or contains no pinnable text or image") }
    static var pinTextTooLong: String { pick("剪贴板文字过长，无法创建贴图（最多 2048 个字符且不超过 8192 字节）",
        "Clipboard text is too long to pin (max 2048 characters and 8192 UTF-8 bytes)") }
    static var pinTextInvalid: String { pick("剪贴板文字包含不可显示的控制字符", "Clipboard text contains unsupported control characters") }
    static func pinStatusText(_ count: Int) -> String {
        language == .zhHans ? "已贴文字（共 \(count) 张）" : "Pinned text (\(count) open)"
    }
    static func pinHistoryImageSummary(_ width: Int, _ height: Int) -> String {
        language == .zhHans ? "图像 \(width)×\(height)" : "Image \(width)×\(height)"
    }
    static func pinHistoryTextSummary(_ text: String) -> String {
        let compact = text.replacingOccurrences(of: "\n", with: " ")
        let prefix = compact.prefix(16)
        let suffix = compact.count > 16 ? "…" : ""
        return language == .zhHans ? "文字 \(prefix)\(suffix)" : "Text \(prefix)\(suffix)"
    }
    static var windowCandidateNotice: String { pick("窗口候选", "Window candidate") }
    static var windowCandidateHint: String { pick("W 切换候选窗口 · 拖动或调整改为手框", "W cycles windows · drag or resize for manual framing") }
    static func windowCandidateProgress(_ current: Int, _ total: Int) -> String {
        language == .zhHans ? "窗口候选 \(current)/\(total) · W 切换 · 拖动改手框" : "Window candidate \(current)/\(total) · W cycles · drag for manual"
    }
    static var editorSetDefaultStyle: String { pick("设为默认", "Set Default") }
    static var editorStyleDefaultSet: String { pick("已设为该工具的新对象默认样式", "Set as the new-object default for this tool") }
    static var editorStyleCurrent: String { pick("已修改所选对象的样式（可撤销）", "Changed the selected object's style (undoable)") }

}
