# SightParcel · 视笺

**截取所见，留作素材。** · [English](../README.md)

视笺是一款开发中的轻量本地桌面截图工具。第一个目标是按下快捷键，在单块屏幕上框选内容，再把像素准确地粘贴到另一个应用。保存普通 PNG 同样是基本操作。Rust 核心支持编辑和撤销标注，文件工具可从可编辑副本渲染结果。原生标注界面和悬浮贴图待开发。

**开发中 · 0.1.0-dev**

目前仓库已包含无头 Rust 核心与目录库（`sightparcel-core`、`sightparcel-artifact`）、显式文件命令行工具（`sightparcel-cli`）、`CaptureArtifact 0.1` Schema 校验以及单显示器 macOS 原生宿主（`sightparcel-ffi` + AppKit）。尚未提供签名发布版或公开安装包。各平台的验证状态见[支持矩阵](platform-support.md)。

## 计划中的使用方式

1. 主动触发截图，拖动选区。提交前按 Esc 可取消。
2. 复制选区或保存新的 PNG。日常截图在本机完成，无需账号。
3. 要保留选区原图和编辑记录时，单独保存可编辑副本。分享前查看最终导出的画面。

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
