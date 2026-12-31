# SightParcel · 视笺

**截取所见，留作素材。** · [English](../README.md)

视笺是一款开发中的轻量本地桌面截图工具。第一个目标是按下快捷键，在单块屏幕上框选内容，再把像素准确地粘贴到另一个应用。保存普通 PNG 同样是基本操作。在 macOS 中，框选后按 **E** 打开[原生编辑器](../hosts/macos/README.md#annotate)，用矩形、直线、箭头和画笔标注；按 **P**（或在编辑器按 **⌘P**、或在状态栏点击 **Pin from Clipboard**）打开[原生悬浮贴图](../hosts/macos/README.md#floating-pins)，与文件工具共用 Rust 渲染器和贴图核心模型。Windows 悬浮贴图待开发。

**开发中 · 0.1.0-dev**

目前仓库已包含无头 Rust 核心与目录库（`sightparcel-core`、`sightparcel-artifact`）、显式文件命令行工具（`sightparcel-cli`）、`CaptureArtifact 0.1` Schema 校验以及单显示器 macOS 原生宿主（`sightparcel-ffi` + AppKit）。尚未提供签名发布版或公开安装包。各平台的验证状态见[支持矩阵](platform-support.md)。

[显示器映射与取色规则](decisions/0010-mixed-display-contract.md)已通过 Rust 核心及 [macOS ABI 1.3 宿主决策](decisions/0010b-macos-display.md)接入。macOS 宿主现已支持显式 **C** / **⇧C**（`#RRGGBB` / `rgb(r, g, b)`）纯文本取色剪贴板（与 PNG 图片复制完全隔离），在未标记的 `assumed_srgb` 帧上严格拒绝精确取色，并在无法证实跨屏同步帧时间时自动收敛到指针所在的单块未旋转显示器。物理多屏接缝、旋转屏幕与 Windows 宿主集成仍待后续实机验证。

macOS 选区窗口可以按原始像素直接显示符合条件的 sRGB 冻结帧，复制和保存仍保留原始像素尺寸。[Intel Mac 实测](development/benchmark.md#macos-selection-preview)分别记录选区可操作与外部粘贴的耗时。

## 使用方式

1. 主动触发截图，拖动选区。提交前按 Esc 可取消。
2. 复制选区或保存新的 PNG。日常截图在本机完成，无需账号。
3. 编辑时按 **1–4** 切换工具，按 **⌘Z** 撤销、**⇧⌘Z** 重做。选中图层后重新拖动可替换它。
4. **⌘S** 保存可编辑副本，可能保留裁剪前选区和隐藏标注。用菜单中的 **Open Editable Copy…** 重开本地 `.capart` 目录。修改后请另存到新路径。撤销记录只在本次窗口中有效。
5. **⌘C** 复制图片，**⇧⌘S** 导出 PNG。**Review Share…** 可先审阅最终可见像素，再把扁平副本保存到本机。应用不会自动发送文件。

Windows 与 macOS 原生宿主负责权限、窗口及剪贴板。[Rust 核心](../crates/capture-core/src/lib.rs)负责有资源上限的像素处理和编辑状态。[可选交换格式](architecture.md#captureartifact-01)独立演进。

## 本地验证

运行 `cargo run --locked -p sightparcel-cli -- export-image input.capart visible.png`，可以把矩形、直线、箭头和画笔标注渲染到新的裁剪 PNG。使用同一工具的 `share input.capart visible.capart` 可生成经验证的扁平副本。可编辑目录可能保留隐藏标注和裁剪框外的像素。详见[读回示例](protocol/consumer-guide.md)。

准备 Git、Python 3.11 及以上版本、rustup 与[指定版本的 Rust](../rust-toolchain.toml)。在仓库根目录执行对应命令。

```sh
bash scripts/check.sh
```

```powershell
pwsh -File scripts/check.ps1
```

Rust 测试覆盖核心像素/会话契约、普通 PNG 输出、`CaptureArtifact 0.1` 目录与 `sightparcel-cli`。Python 测试覆盖合并规则、任务范围、合成样例与 JSON Schema 校验。单独的依赖审计及 `--bootstrap-schema` 说明见[检查说明](../scripts/README.md)。

## 项目入口

- [产品范围](product.md) · [架构](architecture.md) · [决策记录](decisions/0001-project-boundaries.md)
- [开发路线](roadmap.md) · [真机验收](development/acceptance.md) · [CI 规则](development/ci-policy.md)
- [参与开发](../CONTRIBUTING.md) · [Issue 与 PR 流程](../WORKFLOW.md) · [安全](../SECURITY.md)
- [变更记录](../CHANGELOG.md) · [MIT 许可](../LICENSE) · [声明](../NOTICE.md) · [参考来源](../THIRD_PARTY.md)
