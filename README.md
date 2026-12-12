<p align="center">
  <img src="Assets/AppIcon.png" width="128" height="128" alt="Luthier" />
</p>

<h1 align="center">Luthier</h1>

**Luthier** 是一个开源、原生、零驱动依赖的 **macOS 客制化键盘工作台**（Swift 6 + SwiftUI + AppKit + `IOKit.hid` + `CGEventTap`）。

应用层不写死任何键盘品牌或型号——键帽布局、三向旋钮、OLED 屏幕、连接端点与硬件能力全部由热加载的 JSON 模板与可插拔协议驱动声明。内置对 **ROG Azoth Extreme / Extreme SE**（USB 有线与 2.4GHz Omni Receiver 非独占直连）以及通用 macOS 外接键盘的完整支持，同时自带免硬件演示模式。

---

## 核心特性

### 1. 动画与灯光（Lighting & OLED）
- **10 种板载键盘灯效（中英双语对照）**：完整覆盖 `Static / Breathing / Color Cycle / Reactive / Rainbow / Ripple / Starry Night / Quicksand / Current / Raindrop`，按硬件能力动态呈现颜色模式（单色 / 双色 / 随机）、正确映射的三档速度、9 方向、波宽、最多 7 色标渐变条、背景底色与流沙 6 色板，并自动与键盘物理切灯事件双向同步。
- **Mac 动态光效与自定义帧动画编辑器**：内置多款实时光效与空间化多帧逐键编辑器（真实键盘布局缩略图、新建起点预设、毫秒快选、按行/区域填充、水平/垂直镜像、帧间过渡生成、快捷键与 `⌘Z / ⇧⌘Z` 撤销重做），支持有线 60 FPS / 2.4GHz 15 FPS 实时播放，退出或休眠自动恢复键盘自带灯效。
- **OLED 屏幕工坊（零卡顿管线）**：支持拖入本地图片、GIF 与视频，提供非破坏性帧裁剪（起止帧 / FPS / 亮度 / 对比度 / Floyd–Steinberg RGB565 抖动，预览与编码同源）、双列卡片素材画廊、单槽或 `Slot A + Slot B` 自动顺序同步队列（实时剩秒、取消保护与单槽重传）、原生预设 `#0–#5`、双槽互动触发、实时打字频谱，以及屏幕开关/硬件亮度/自动对时。

### 2. 键位与 Mac 增强（Keymap & Mac Enhancer）
- **三层统一映射体系（L0 / L1 / L2）**：
  - **L0 键盘内置（固件层）**：Base / Fn 双层改键与三向旋钮配置，按 `P1–P6` 隔离 RAM 脏状态并显式提交闪存（`⌘S`）。
  - **L1 macOS 系统映射（`hidutil`）**：面向可识别的外接设备（2.4GHz 接收器下自动安全禁用）。
  - **L2 Mac 增强（`CGEventTap`）**：一键恢复 Mac 原生 F1–F12 亮度/调度中心/聚焦搜索/媒体键（按住修饰键或 Fn 透传标准 F 键）、`Del → Esc`、单键与实时修饰键组合键录制、按前台 App 生效、启动 App / 运行快捷指令 / 禁用动作，以及冲突检查与实键诊断测试器。
- **双皮肤与菜单栏快捷栏**：内置持久化 `暗黑 · Obsidian Pro` 与 `甜美 · Sakura Cream` 两套预设皮肤（换肤绝不覆盖灯光颜色），提供热插拔无感重连（有线 ↔ 2.4GHz 按序列号重绑）、开机自启、本机配置导入导出与菜单栏快捷切换面板。

### 3. 命令行工具 `kbctl`
- 列出并校验键盘模板、查询实时设备遥测（固件/电量/回报率/OLED/配置）、监听键盘事件流及验证驱动写入安全策略。

---

## 快速开始

### 环境要求
- **macOS 14.0+**（Apple Silicon / Intel）
- **Swift 6.0+** 工具链（Xcode 16+）

### 开发构建与运行

```bash
export CLANG_MODULE_CACHE_PATH="$PWD/.build/cache"

# 运行全量单元测试（严格零警告）
swift test --disable-sandbox \
  --cache-path "$PWD/.build/spm-cache" \
  --config-path "$PWD/.build/spm-config" \
  --security-path "$PWD/.build/spm-security" \
  -Xswiftc -warnings-as-errors

# 直接启动主程序（省略 --demo 即自动扫描硬件）
swift run --disable-sandbox LuthierApp --demo

# 使用 CLI 探针查看真机或演示设备信息
swift run --disable-sandbox kbctl info
swift run --disable-sandbox kbctl info --demo
```

### 打包原生 `.app`

```bash
./scripts/bundle.sh
open dist/Luthier.app
# 或打开演示模式：open dist/Luthier.app --args --demo
```

打包脚本执行 Release 构建并生成 ad-hoc 签名的 `dist/Luthier.app`（内含主应用、`kbctl`、内置键盘模板资源与 MIT 许可证）。

若打包时提示 Luthier 仍在运行，请先用 ⌘Q 退出旧进程，再打开新包。可在「设备设置 → 诊断 → 打开诊断日志」查看启动路径、PID、权限、命中规则和派发结果。日志保存在 `~/Library/Logs/Luthier/luthier.log`，达到 2 MiB 后轮转，保留一份 `luthier.old.log`。

平时只对命中规则的输入记录按键码、修饰键、前台应用标识和动作。打开「实键测试」或以 `LUTHIER_DEBUG_EVENTS=1` 启动时，记录范围扩大到监听到的全部按键事件及硬件按键报告。排障期间请避免输入敏感内容，分享前检查日志。关闭测试弹窗即可结束临时记录，环境变量开启的记录需退出后取消变量并重新启动。

> **权限说明**：读写外接键盘 HID 与 OLED 完全在用户态非独占执行，**不需要 root 或内核驱动**；仅启用 **L2 Mac 增强（`CGEventTap` 全局/按应用改键）** 时需要授予 macOS 辅助功能权限。

---

## 模块结构

| 模块 | 职责 |
| --- | --- |
| `KeyboardKit` | 模板 JSON Schema、布局几何、设备能力协议、灯效描述符、OLED RGB565 编码器与帧策略接口 |
| `HIDTransport` | 非独占 `IOKit.hid` 传输、收发序列化、单一写出口安全校验与 `HIDDeviceMonitor` 热插拔监听 |
| `DriverASUSRog` | ROG 协议帧编解码、先拒后允白名单策略、Profile 感知状态写入、逐键直控租约与恢复 |
| `DriverGenericMac` / `DriverSimulated` | 通用 macOS 键盘支持与全能力模拟设备（用于演示与自动化回归测试） |
| `DriverRegistry` | 模板发现、驱动注册与有线优先设备匹配 |
| `LightingEngine` | 实时着色器、板载预览、多帧 `KeyframeClip` 采样/持久化与自适应帧率调度器 |
| `OledStudio` | 媒体解码、`OledAssetRepository` 分文件按需存储、LRU `OledRenderCoordinator`、双槽同步队列与互动引擎 |
| `MacRemap` | `CGEventTapEngine`（含实时组合键录制与运行状态反馈）、`HidutilRemapper` 与 `RuleConflictChecker` |
| `StateStore` | 按序列号与 Profile 隔离的本地镜像存储、OLED 同步凭据与跨进程直控租约锁 |
| `LuthierApp` / `kbctl` | SwiftUI 原生双皮肤工作台与命令行诊断工具 |

---

## 设计与扩展文档

- [系统架构与硬件安全设计](docs/ARCHITECTURE.md)
- [UX 视觉规范与交互设计](docs/DESIGN.md)
- [添加新键盘或新协议指南](docs/ADDING_A_KEYBOARD.md)

---

## 许可证

本项目采用纯净室原创实现，基于 [MIT License](LICENSE) 开源。
