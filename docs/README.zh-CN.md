# SightParcel · 视笺

**截取所见，留作素材。** · [English](../README.md)

视笺是一款开发中的轻量本地桌面视觉采集工具，采用安全 Rust 核心与原生桌面宿主架构。日常截图在本地完成像素复制或新文件 PNG 保存，无需账号、云服务或后台轮询。

**Phase A 源码候选 · 0.1.0-preview.1 · [R03 获批版本报告（Phase A）](release/approved-version.md)**

> **发布范围说明（Phase A 仅源码）**：`0.1.0-preview.1`（[R03 Phase A 报告](release/approved-version.md)、[决策 0019](decisions/0019-approved-version.md)）承接 [R01 开发者预览](release/preview-report.md)（[决策 0011](decisions/0011-preview-gates.md)），仅获批作为**无头 Rust/CLI 与 macOS Intel（`x86_64`）单平台源码版本**（无头 Rust/CLI 与 macOS Intel 源码检出结论为 `GO`；全平台发行、签名/打包二进制、Apple Silicon 真机界面、Windows 与 Linux 均为 `NO-GO`）。Phase A 不打 Git 标签、不发布签名下载、安装包或公开 GitHub Release。详见[支持矩阵](platform-support.md)。

## 开发版 macOS 选区交互与长截图

在 Phase A 之后的开发分支中，macOS 选区遮罩新增了[八手柄拖拽调框、框内零漂移平移、右上角与双击快捷贴图、`15 × 15` 局部像素放大镜、只读 `px`/`pt` 尺寸标签、`1 px`/`Shift` `10 px` 方向键微调、`R` 恢复上次选区、外置优先/可拖动工具栏与长截图前置校验](decisions/0013-macos-selection-controls.md)。

选好区域后按 **S** 或点击 **Scroll**；若四周空间不足以放置控制条，选区遮罩会原地保留并提示缩小选区，调小后可直接再按 **S** 无需重截。点击目标文档，缓慢向下滚动；选区外控制条显示纵向有界缩略预览条、当前视口位置、累计高度、分段数和相邻重叠提示，空间不足时切换紧凑布局。点 **完成…** 会停止采样、校验最后一帧并显示有界复核预览，待你明确选择 **Copy**、**Save PNG…**、**Save .capart…**、**Edit**、**Pin** 或 **取消长截图** 后才输出；复核期间不会写入文件或剪贴板。原有 **Copy**、**Save PNG…**、**Save .capart…**、**Edit**、**Pin** 快捷出口保留。点 **取消长截图** 会放弃未保存内容并退出。分段输出按段号分别保存，显示相邻段重叠提示与部分保存的已保存/未保存范围；各段从完整视口开始，相邻段可能重叠。

[长截图](decisions/0012-bounded-stitch.md) 是 Phase A 之后新增的开发功能，适用于单屏静态文档。重复纹理、内容变化、反向滚动或跨度太大时可能停止。分段后请按编号保存，各段从完整视口开始，相邻段可能重叠。已保存的部分会保留。详见 [T10 Intel Mac 实测记录](development/acceptance.md#t10-macos-scrolling-capture)、[UX01 选区交互验证记录](development/acceptance.md#ux01-macos-selection-controls-quick-pin-and-scroll-precheck)、[UX02 菜单、工具栏和辅助功能验证记录](development/acceptance.md#ux02-macos-status-menu-adaptive-toolbar-localization-and-accessibility)与 [UX03 原位标注及连续截图验证记录](development/acceptance.md#ux03-macos-inline-annotation-and-continuous-capture)与 [UX04 标注工具验证记录](development/acceptance.md#ux04-macos-annotation-tools)。

UX02 使用原生 AppKit 整理已有状态栏菜单和选区动作，根据空间调整工具栏，并按系统语言显示简体中文或英文。截图和输出契约保持不变，原位标注仍由后续任务处理。详见[决策 0014](decisions/0014-macos-capture-toolbar.md)。

UX03 在选区内直接提供矩形、直线、箭头和画笔标注，支持对象选中、移动、端点与尺寸调整、删除、撤销重做及连续截图。首次落笔会固定裁剪并释放整屏引用，复制和保存复用 Rust 渲染器，失败时保留对象并可重试。详见[决策 0015](decisions/0015-macos-inline-annotation.md)。

UX04 在原位标注和完整编辑器中新增文字、椭圆、序号、马赛克和荧光笔。文字支持中文输入、双击重编辑和系统字体回退，缺字会明确拒绝；覆盖度蒙版（`annotations-2` 的 `mask` 资源、内部 ABI 1.6）纳入资源预算和完整性校验，使重开、CLI 与分享像素一致。序号范围为 `1..=999`，超限拒绝且不回绕。马赛克仅作视觉遮挡，不能视为可靠脱敏。详见[决策 0016](decisions/0016-macos-annotation-tools.md)。[UX04.1 交互修复](development/acceptance.md#ux041-macos-annotation-interaction-fixes)在编辑失败或取消时撤销待执行输出，按对象类型初始化文字与序号输入框，两个画布共用同一 ANSI `1`–`9` 键码表，序号工具命中已有标记优先于新建并显示下一编号预告，统一完整编辑器选择，并区分提交成功与重绘失败。[UX04.2 渲染与蒙版修复](development/acceptance.md#ux042-macos-annotation-render-mask-consistency)统一马赛克预乘源块平均、图层 alpha 合成与裁剪一致性，在创建、重开、CLI 与独立读取中校验规范文字蒙版像素，允许尺寸匹配的文字共享蒙版，按当前层与撤销重做可达历史回收不可达蒙版，并验证五工具交叠像素一致与扁平分发隐私。

UX06 增加长截图复核与完成流程：控制条显示纵向有界缩略条、当前视口、累计高度、分段数与相邻重叠提示，并在空间不足时使用紧凑布局；**完成…** 停止采样、按既有规则校验最后一帧、仅在有效时保留有界预览且不写入文件或剪贴板，等待用户明确选择输出或取消；保留原有快捷复制/保存出口，并显示分段编号、相邻重叠与部分保存范围。详见[决策 0018](decisions/0018-macos-scroll-review.md) 与 [UX06 验证记录](development/acceptance.md#ux06-macos-scroll-review-and-completion)。

UX05 新增单一原生偏好设置窗口（简中/英文/跟随系统、外观、用户主动开启的登录启动、完成提示音与触控板反馈、可录制/清除/恢复默认的截图与贴图快捷键、放大镜/恢复选区/工具记忆与各工具默认样式、首选保存目录与文件名规则、显式剪贴板文字/图像贴图及有界候选列表、窗口候选框选与手框回落）。保持 CaptureArtifact 0.1、ABI 1.6、依赖、字体与权限边界不变；测试使用内存隔离偏好与模拟登录项控制器，不修改个人偏好、真实登录项或系统权限。详见[决策 0017](decisions/0017-macos-preferences-pins-window.md) 与 [UX05 验证记录](development/acceptance.md#ux05-macos-preferences-pins-and-window-candidates)。

## 原版合成 macOS 预览画面

以下两张截图严格由视笺真实 macOS AppKit 视图与 Rust PNG 编码器在原创合成几何题卡上渲染生成（零真实桌面像素、零元数据块，详见[截图来源说明](screenshots/README.md)）：

![视笺 macOS 选区遮罩与操作工具栏在原创合成几何题卡上的渲染结果](screenshots/macos-capture.png)

![视笺 macOS 原生标注编辑器与悬浮贴图在原创合成几何题卡上的渲染结果](screenshots/macos-pin.png)

## Phase A 能力与验证状态

| 模块 / 平台 | `0.1.0-preview.1` 当前状态 | 说明 |
| --- | --- | --- |
| 无头 Rust 核心、PNG 输出、`CaptureArtifact 0.1` 与 CLI | 已验证（源码） | 安全 Rust（`#![forbid(unsafe_code)]`）、有界内存账本、JSON Schema、[纯标准库 Python 读取示例](protocol/consumer-guide.md) |
| macOS Intel（`x86_64`）宿主 | 已验证单屏合成预览（源码） | 单屏主动截帧、原生比例 sRGB 直接预览、PNG 复制/保存、**E** 原生编辑器（`1–9` 工具，含文字/椭圆/序号/马赛克/荧光笔、撤销/重做、重开修订、`Review Share…`）、**P** / **⌘P** 悬浮贴图（12 张 / 192 MiB 去重子预算、共享视图零拷贝、剪贴板贴图）、显式 **C** / **⇧C** 规范 HEX/RGB 文本取色（`assumed_srgb` 拒绝） |
| macOS Apple Silicon（`arm64`） | 仅 CI 原生构建与无头验证（GUI `NO-GO`） | `mac_arm64` 定时 CI 构建与测试通过；缺乏真机界面实测 |
| Windows 11 x64 / Linux | 未实现（`NO-GO`） | Windows 宿主（`T02w`–`T09c`）与 Linux 门户（`T14`）待开发；`fs_windows` 仅覆盖无头文件库与 CLI |
| 可选扩展与二进制分发 | 未包含（`NO-GO`） | 不含长截图、ZIP 归档、离线 OCR、录屏、原生 HDR 保真或签名安装包 |

## 构建、权限与隐私边界

- **源码构建与检查**：准备 Git、Python 3.11 及以上版本、rustup 与[指定工具链](../rust-toolchain.toml)。在仓库根目录运行 `bash scripts/check.sh`（Windows 运行 `pwsh -File scripts/check.ps1`），在 Intel macOS 上运行 `bash scripts/build_macos.sh --target x86_64-apple-darwin --run-tests`（详见[macOS 宿主说明](../hosts/macos/README.md)与[本地检查说明](../scripts/README.md)）。
- **系统权限**：macOS 仅在用户主动触发（`⌃⌥S` 或状态栏菜单）时检查屏幕录制权限，不申请辅助功能、输入监控或联网权限；登录启动仅在用户于偏好设置中主动开启后通过系统 `SMAppService` 注册，默认关闭；闲置时零屏幕轮询与剪贴板轮询。
- **已知限制**：实机 macOS 实时截图当前收敛至指针所在的单块未旋转显示器；macOS 15 未标记的 `assumed_srgb` 帧会明确提示并拒绝 **C** / **⇧C** 精确取色（`SP_COLOR`）。详见[实测基准](development/benchmark.md)与[用户流程记录](development/user-flow.md)。

## 普通 PNG 与 CaptureArtifact 0.1

1. 主动触发截图并拖动选区，按 **Return** 复制 PNG 或 **⌘S** 保存到新文件（永不覆盖已有文件）；提交前按 **Esc** 干净取消。
2. 按 **E** 进入标注（矩形、直线、箭头、画笔），按 **P** 创建原生置顶悬浮贴图（整屏帧缓冲在进入编辑或贴图前即释放）。
3. 仅在需要保留原始选区与可编辑图层以便后续重开修改时，在编辑器中按 **⌘S** 保存可编辑 `.capart` 目录；对外分享前请使用 **Review Share…** 或 `sightparcel-cli share` 审阅扁平化最终像素。`CaptureArtifact 0.1` 仍为未冻结的开发格式（详见[协议规范](protocol/capture-artifact.md)与[互操作记录](development/interoperability.md)）。

```sh
cargo run --locked -p sightparcel-cli -- export-image input.capart visible.png
cargo run --locked -p sightparcel-cli -- share input.capart visible.capart
```

## 参考声明与许可

视笺是独立原创的 [MIT 许可](../LICENSE)项目（见[版权声明](../NOTICE.md)）。外部参考仓库（`MrTangLuyao/sniplite`、`hpcex/sniplite_mod`、`MMFoundation/OhMyShot`、`sw33tLie/macshot`）均长期保留在仓库外部，严格仅作只读行为与测量方法参考，零源码或素材移植；完整参考记录与 Cargo 依赖台账见[THIRD_PARTY.md](../THIRD_PARTY.md)。

## 项目入口

- [R03 获批版本报告（Phase A）](release/approved-version.md) · [决策 0019](decisions/0019-approved-version.md) · [R01 预览候选报告](release/preview-report.md) · [决策 0011](decisions/0011-preview-gates.md) · [支持矩阵](platform-support.md)
- [产品范围](product.md) · [架构](architecture.md) · [开发路线](roadmap.md)
- [真机验收](development/acceptance.md) · [实测基准](development/benchmark.md) · [用户流程](development/user-flow.md) · [互操作记录](development/interoperability.md) · [CI 规则](development/ci-policy.md)
- [macOS 宿主说明](../hosts/macos/README.md) · [参与开发](../CONTRIBUTING.md) · [Issue 与 PR 流程](../WORKFLOW.md) · [安全](../SECURITY.md)
- [变更记录](../CHANGELOG.md) · [MIT 许可](../LICENSE) · [声明](../NOTICE.md) · [参考来源](../THIRD_PARTY.md)
