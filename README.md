<p align="center">
  <img src="Assets/AppIcon.png" width="128" height="128" alt="Luthier" />
</p>

<h1 align="center">Luthier</h1>

Luthier 是一款原生 macOS 键盘工作台。你可以在键盘布局上编排灯光、制作小屏动画、编辑固件键位，也可以给 Mac 配置按应用生效的快捷键。没有对应硬件时，可直接使用演示键盘库。

应用使用 Swift 6、SwiftUI、AppKit、`IOKit.hid` 和 `CGEventTap`。JSON 模板描述键盘外形、连接规则和能力。驱动插件负责协议握手、报告校验和设备操作。工作台根据当前设备实际提供的能力显示控件。

应用图标默认为 23 号「猫耳键帽」。点击主窗口左上角的齿轮，选择「应用图标」，可按编号、名称或主题查找 120 款图标，也可切回原版声波。选择后立即更新 Dock 图标，重启后保留。Finder 和应用退出后的 Dock 固定项使用打包图标。图标资源位于 [AppIcons](Sources/LuthierApp/Resources/AppIcons)，运行 `swift scripts/generate-icon.swift` 可从 023.png 重新生成默认 PNG 和 ICNS。

## 快速体验

需要 macOS 14 或更高版本，以及支持本仓库 Swift 6 语法与 macOS SDK 的 Xcode 工具链。部署目标与包依赖见 [Package.swift](Package.swift)。

在仓库根目录执行 `make` 即可编译 Debug 版 LuthierApp 和 kbctl。用 `make help` 查看全部快捷命令，或直接启动演示模式。

```bash
make demo
```

1. 点左上角的键盘名称，在「演示键盘库」搜索 `98%`，勾选「点阵屏」，选择 V98Pro V4。
2. 进入「动画与灯光 → 点阵屏」。从「表情」选一个动画，或点「导入图片/GIF」将素材采样到 7×7。首次修改内置表情会自动创建副本。
3. 在帧条点选一帧，复制后打开「洋葱皮」，参照上一帧绘制。点击「播放」检查节奏。分配到自定义槽位后，可在模拟设备中演练同步。
4. 搜索 `Alice` 体验双旋钮，或搜索 `QMK` 体验八个固件层与单色屏。右上角的月亮或太阳按钮切换 Obsidian Pro 与 Sakura Cream。

省略 `--demo` 会启动真实设备发现。演示模式下的固件操作由模拟器处理，系统映射和 Mac 增强规则不会写入真实输入链路。屏幕素材与灯光片段仍保存在本机。

## 支持范围

仓库包含 [9 份模板](Sources/KeyboardKit/Resources/Templates)，其中 8 份可进入演示库。用户模板会改变实际数量。

| 设备或模板 | 可用范围 |
| --- | --- |
| ROG Azoth Extreme / Extreme SE | 厂商驱动支持 USB 有线与 2.4 GHz 共享接收器。81 键、三向旋钮、6 个 Profile、184×97 RGB565 OLED、两个自定义槽位。具体功能取决于连接与握手结果 |
| VGN V98Pro V4 1K / 双 8K | 98% 配列、100 键、7×7 RGB888 点阵、四层键位、动态设置和高级键均可演示。**真机协议待验证**，当前插件跳过物理发现，默认策略拒绝写入 |
| 普通 macOS 键盘 | 使用通用 ANSI 参考布局，提供 Mac 端映射所需的设备身份。无厂商灯光、固件改键或屏幕控制，不列入演示库 |
| 四款模拟模板 | 61 键无屏、Alice 双旋钮、65% 磁轴、八层 128×64 单色 OLED，用于预览和回归测试 |

模板通过校验只说明数据结构和通用约束成立。离线策略自检也无法代替真机验证。

## 工作台

### 动画与灯光

- **键盘灯效**点选卡片即写入键盘 RAM，连续调色或拖动滑块时合并最近 80 毫秒内的更改。支持闪存提交的设备可以用 `⌘S` 保存当前 Profile。切换 Profile、修改键位或保存时会自动停止 Mac 动画、频谱或双槽互动。OLED 上传期间硬件写入受保护，可以先取消上传。
- **Mac 动画**由 Mac 实时播放。可预览动态光效，或在真实键位布局上逐帧绘制、镜像、生成过渡帧。帧率与停止后的恢复等待由驱动确定。ROG 直控上限为有线 60 FPS、无线 15 FPS。
- **点阵画板**有画笔、橡皮、四邻域油漆桶、吸管、水平镜像和清空本帧。拖动按一次笔划记录，`⌘Z` 撤销，`⇧⌘Z` 重做。可插入、复制、删除和移动帧，单独调节帧时长。洋葱皮仅在编辑画板上显示。
- **OLED 精修工作室**保留导入时的完整构图，静图最长边为 512 像素，动画和视频最长边为 320 像素，小素材不放大。可拖动取景、缩放、旋转、镜像、调色和锐化，在时间轴调整入点、出点和帧率。按住「对比原图」查看调整前的当前帧。双槽互动、打字频谱、硬件亮度和对时按设备能力提供。
- **素材导出**可按屏幕分辨率或 2 倍尺寸导出 PNG 或 GIF。要继续编辑或迁移素材库，可导出单个或全部素材的 `.luthier-oled` 文件，保留未裁剪的工作帧与完整编辑参数。导入素材包会创建新副本。

**画板保存到本机、素材同步到槽位、板载设置写入闪存是三项不同操作。** 点阵编辑自动保存。要更新键盘显示，先分配素材，再在底部选择待同步槽位。上传前按本机成功回执跳过同一素材、内容和编辑参数的重复传输。若上传中断，点击主窗口或菜单栏的「恢复槽位」从头重传。也可确认「重置为黑屏」，用一帧黑色画面覆盖中断槽位，保留本地素材和分配。两种方式均需键盘确认后才能保存到闪存。演示同步仅改变模拟设备。

### 键位与 Mac 增强

| 生效位置 | 适用场景 |
| --- | --- |
| 存在键盘里（L0） | 在设备支持的固件层上改键、设定旋钮，按能力配置 Mod-Tap、Rapid Select、DKS、Toggle、SOCD 或宏 |
| 这台 Mac · 系统级（L1） | 通过 `hidutil` 映射可定位的外接键盘。内建键盘和共享接收器禁用此路径，专用单设备接收器按身份判断 |
| 这台 Mac · Luthier（L2） | 通过 `CGEventTap` 处理所有键盘的输入，可按前台 App 限定规则，支持组合键、媒体键、打开 App、运行快捷指令和禁用动作 |

固件层与上述生效位置相互独立。应用可提示冲突，并通过「实键测试」检查输入、命中规则与结果。启用真实 Mac 增强需要辅助功能授权，规则可先保存再授权。厂商 HID 通信在用户态非独占执行，无需安装内核扩展。

## 命令行与验证

[kbctl](Sources/kbctl/CLI.swift) 共提供五个子命令。`make check` 会运行测试、校验模板并执行驱动策略自检，无需连接目标键盘。

```bash
make check
make test FILTER=EngineTests  # 只运行匹配的测试
```

| 用法 | 行为 |
| --- | --- |
| `kbctl templates` | 列出有效模板。若用户模板存在错误，报告诊断并以非零状态退出 |
| `kbctl info` | 读取首选设备身份、状态与能力。可传 `--link wired`、`--link receiver` 或 `--link bluetooth` 限定链路 |
| `kbctl events` | 监听支持事件的设备。可用同样的链路参数，`--seconds N` 指定 1–86400 秒，省略时持续监听 |
| `kbctl verify-policy` | 默认等同于 `--all`，只汇总提供自检的插件。可用 `--template ID` 检查单个模板 |
| `kbctl probe` | 枚举 HID 注册表元数据。`--json` 输出接口数组，`--emit-match-json` 输出匹配规则草案，一起使用则同时输出两者 |

`info` 和 `events` 可改用 `--demo`，此时可通过 `--template` 指定演示设备，不能同时传 `--link`。

```bash
swift run --disable-sandbox kbctl info --demo --template vgn.v98pro-v4-1k.ansi
swift run --disable-sandbox kbctl events --demo --template sim.alice-dual-knob --seconds 3
swift run --disable-sandbox kbctl probe --json --emit-match-json
```

## 打包与本机数据

```bash
make bundle
open dist/Luthier.app
# 以演示模式打开新进程
open dist/Luthier.app --args --demo
```

[打包脚本](scripts/bundle.sh) 会替换 `dist/Luthier.app`，包含 Release 主程序、`kbctl`、资源包、图标和许可证。签名优先使用 `LUTHIER_SIGN_IDENTITY`，其次使用本地的 `Luthier Local Dev` 证书，否则采用 ad-hoc 签名。打开新包或改用启动参数前，先用 `⌘Q` 退出旧进程。

- 数据根目录为 `~/Library/Application Support/Luthier/`。把自定义 JSON 放入 `Templates/`，点击「重新发现」加载。相同 ID 可覆盖内置模板。
- 「设备设置」可导入或导出本机灯光片段与 Mac 映射。JSON 不包含屏幕素材、硬件镜像或键盘闪存备份。菜单栏可切换 Profile、灯效或屏幕内容，并可设置开机自启。
- 「设备设置 → 诊断」可打开模板目录与日志。日志位于 `~/Library/Logs/Luthier/luthier.log`，达到 2 MiB 后轮转，保留一份 `luthier.old.log`。实键测试或环境变量 `LUTHIER_DEBUG_EVENTS=1` 会扩大输入记录范围。排障时避免输入敏感内容，分享日志或 `kbctl info` 输出前检查按键、应用标识和序列号。

### 双槽互动

打开「动画与灯光 → OLED 屏幕」，右侧「自定义槽位」下方就是「双槽互动」。两槽的素材和编辑版本均同步后，默认待机显示 A，按键显示 B，停止输入 5 秒后播完本轮再回 A。需要 Luthier 保持运行并能接收键盘事件。

- 手动关闭会按设备记住。启动、重连、重新同步时会检查是否可以恢复。若互动因无线通信中断而暂停，接收器仍在线时也会重试。断连期间屏幕可能停留在触发槽，恢复互动时会先显示待机槽（默认 A）。取消「同步后立即显示」会保留原显示，之前已在运行的互动仍会恢复。
- 其他硬件操作暂停互动后，可点「恢复互动」。事件通道不可用时，先检查输入监控权限和连接方式。
- Azoth Extreme SE 的模板仅配置有线和接收器。蓝牙连接时可运行 `make probe-bt` 只读查看接口。探测只显示主用途和报告大小，不能据此断言固件是否允许切换已存槽位。

### 签名与系统授权

运行 `make credentials-check` 检查 dist 包完整性、签名证书和应用自身的权限。临时签名、身份不匹配或权限不全时返回非零。检查针对新包，已运行的旧进程需用 ⌘Q 退出后重开。

1. 若为临时签名，运行 `make cert` 按引导创建固定签名身份，再运行 `make bundle`。
2. 运行 `make permissions` 打开输入监控设置。如需 Mac 键位增强，在「输入监控」和「辅助功能」中授权当前包。
3. 系统已勾选但仍无法识别时，退出 Luthier，运行 `make credentials-reset`，再重新授权、重启并复查。重置影响当前用户下所有使用 `com.penwyp.luthier` 的版本，仅清除这两类授权，保留钥匙串证书、素材和配置。

## 开发文档

- [系统架构](docs/ARCHITECTURE.md) 覆盖 13 个 SwiftPM 产品的依赖、驱动和传输边界、状态持久化及测试。
- [交互设计](docs/DESIGN.md) 说明双皮肤、工作区布局、快捷键和保存反馈。
- [添加键盘](docs/ADDING_A_KEYBOARD.md) 提供可运行的 Schema v2 示例、字段说明与插件接入步骤。

项目基于 [MIT 许可证](LICENSE) 开源。
