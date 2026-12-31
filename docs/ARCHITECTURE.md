# Luthier 架构与硬件通信

Luthier 是面向 macOS 14 及以上版本的 Swift 6 应用。SwiftUI 工作台、菜单栏和命令行共用模板与驱动注册表。**模板描述设备，驱动决定可执行的操作，传输层在写入前逐帧检查。** 要添加设备，先看[键盘接入指南](ADDING_A_KEYBOARD.md)。

## 模块边界

下图只列 SwiftPM 包内的直接依赖，完整声明见 [Package.swift](../Package.swift)。工作台通过设备能力调用驱动，灯光、屏幕和 Mac 映射模块都只依赖 `KeyboardKit`。

```text
LuthierApp       → DriverRegistry, DriverSimulated, HIDTransport, StateStore,
                   KeyboardKit, LightingEngine, OledStudio, MacRemap
kbctl            → DriverRegistry, DriverSimulated, HIDTransport, KeyboardKit

DriverRegistry   → DriverASUSRog, DriverVgn, DriverGenericMac, DriverSimulated,
                   HIDTransport, StateStore, KeyboardKit
DriverASUSRog    → KeyboardKit, HIDTransport, StateStore
DriverVgn        → KeyboardKit, HIDTransport, StateStore
DriverSimulated  → KeyboardKit, HIDTransport
DriverGenericMac → KeyboardKit

HIDTransport, StateStore, LightingEngine, OledStudio, MacRemap → KeyboardKit
```

[KeyboardKit](../Sources/KeyboardKit) 定义模板、布局几何、设备接口、通用校验和像素量化。[KeyboardDevice](../Sources/KeyboardKit/Capabilities.swift) 提供身份、模板、状态读取和 `capability(_:)`。调用方按需请求 `OnboardEffects`、`FirmwareKeymap`、`OledSlots` 等协议。驱动根据声明、实现和实际端点决定返回哪些能力。即使模板有事件端点，实际打开失败时也可能拿不到 `KeyEventSource`。

[StudioModel](../Sources/LuthierApp/StudioModel.swift) 是主窗口和菜单栏共用的 `@MainActor @Observable` 对象。以下四个文件都是它的扩展，使用同一份选择、活动状态和任务句柄。

| 入口 | 职责 |
| --- | --- |
| [DeviceSessionCoordinator](../Sources/LuthierApp/Coordinators/DeviceSessionCoordinator.swift) | 加载模板、切换设备和 Profile、事件订阅、状态轮询、设置读写与诊断 |
| [LightingCoordinator](../Sources/LuthierApp/Coordinators/LightingCoordinator.swift) | 解析当前板载灯效、维护草稿、启动和停止实时着色、保存关键帧 |
| [DisplayStudioCoordinator](../Sources/LuthierApp/Coordinators/DisplayStudioCoordinator.swift) | 媒体导入、点阵编辑、预览、槽位分配、同步和互动模式 |
| [KeymapCoordinator](../Sources/LuthierApp/Coordinators/KeymapCoordinator.swift) | 固件键位、高级键、旋钮、系统映射、Mac 增强与权限反馈 |

`HardwareActivity` 根据灯光恢复、屏幕上传、实时直控、双槽互动和频谱状态推导当前活动。`admit` 与 `perform` 检查操作是否允许。切换设备、休眠或退出时，应用等待进行中的操作结束，取消上传、归还灯光控制权并停止互动。[StudioLifecycle](../Sources/LuthierApp/App.swift) 将 SIGINT、SIGTERM 交给应用退出流程处理。

## 从模板到设备会话

### 模板和布局

[TemplateRegistry.load()](../Sources/KeyboardKit/TemplateRegistry.swift) 先递归加载内置模板，再合并用户覆盖项。每个文件都经过 Codable 解码与 `TemplateValidator` 校验。返回的 `TemplateSnapshot` 包含按 ID 排序的模板、覆盖文件诊断以及厂商、配列、驱动三个索引。应用在重新发现时读取新快照。注册表也提供 `updates(every:)`，供需要监听变化的调用方使用。

- Schema 1 和 2 共用 [KeyboardTemplate](../Sources/KeyboardKit/KeyboardTemplate.swift)。`resolvedLedIds`、`resolvedKnobs` 兼容单 LED 和单旋钮。屏幕继续使用 JSON 键 `oled`，由 `DisplaySpec.kind` 与 `pixelFormat` 区分屏幕和像素格式。
- `LayoutFootprint` 先比较包围盒，再对旋转键使用分离轴检测。[KeyboardProjection](../Sources/LuthierApp/KeyboardProjection.swift) 根据实际包围盒缩放居中，绘制使用旋转变换，命中测试用逆变换。主键盘与关键帧缩略图复用这组坐标。
- [DevicePickerFilter](../Sources/LuthierApp/DevicePickerPopover.swift) 预先整理品牌、型号、配列、ID、键数和特性文本。搜索时所有查询词、品牌和所选特性须同时满足。演示库按选择创建模拟器，会话内可复用已有设备。

### 发现与重连

[DriverRegistry](../Sources/DriverRegistry/DriverRegistry.swift) 以 `driverID` 查找 `KeyboardDriverPlugin`，由插件执行额外模板校验、端点发现、握手和离线策略自检。插件通过 `isProtocolVerificationPending` 报告待验证状态。硬件发现默认依次尝试有线、接收器、蓝牙，按 VID、模板 ID 与非空序列号去重，最后补入未被厂商设备占用的系统键盘。

| 路径 | 当前行为 |
| --- | --- |
| [DriverASUSRog](../Sources/DriverASUSRog/RogDevice.swift) · `asus.rog.v1` | 内置 Azoth Extreme 与 Extreme SE 的有线和共享接收器规则。接收器握手核对配对 PID、控制与事件报告编号，分开保存键盘和接收器身份 |
| [DriverVgn](../Sources/DriverVgn/VgnWireProfile.swift) · `vgn.vhub.v1` | V98Pro V4 的 1K、双 8K 模板可演示。协议为 `pendingCapture`，匹配规则使用占位值，插件发现返回空结果。默认策略拒绝所有写入，[VgnSession](../Sources/DriverVgn/VgnSession.swift) 只允许在 `SimTransport` 上使用注入的已验证测试表 |
| [DriverGenericMac](../Sources/DriverGenericMac/GenericMacDevice.swift) · `generic.mac.v1` | 从系统标准键盘接口读取身份和名称，使用通用布局，提供 Mac 端映射所需的身份信息。厂商能力查询返回空 |
| [DriverSimulated](../Sources/DriverSimulated/SimulatedDevice.swift) · `sim.v1` | 用 `SimulationSnapshot` 模拟 Profile、RAM、保存、槽位与输入事件。演示库排除通用 Mac 模板，其他模板可通过插件工厂或默认模拟器预览 |

[HIDDeviceMonitor](../Sources/HIDTransport/HIDDeviceMonitor.swift) 对热插拔回调做 250 ms 防抖。热插拔、唤醒、事件流结束或接收器状态连续两次通信失败都会请求重扫，繁忙和上传期间推迟执行。

[设备会话](../Sources/LuthierApp/Coordinators/DeviceSessionCoordinator.swift) 在本机保存首选键盘，自动回退到系统键盘不会覆盖首选项。重连时按模板和键盘序列号匹配，多个匹配项优先有线。缺少键盘序列号时，优先比较同一驱动读到的接收器身份，否则比较完整设备身份。遇到无法确定的版本由用户选择。

接收器仍在但键盘未响应时，应用可根据模板中的 USB VID/PID 进入等待状态，每 5 秒尝试一次无线握手。系统 HID 接口与厂商协议返回的接收器序列号可能不同，不能跨来源比较。等待期间没有可写的活动设备，用户可以手动切换键盘。

[命令行](../Sources/kbctl/CLI.swift) 的 `probe` 仅枚举注册表，输出经脱敏的接口信息。`info` 与 `events` 默认进入真实发现和握手，传入 `--demo` 才使用模拟器。`verify-policy` 在内存中检查命令策略。对于待验证协议，通过自检意味着拒写保护按预期工作。

## HID 报告与响应处理

[IOKitTransport](../Sources/HIDTransport/IOKitTransport.swift) 按链路、VID/PID、用途、报告容量和可选的名称、接口号匹配设备。物理接口先按位置分组，无位置时使用序列号，两者都缺失时各自隔离。命令端点有歧义时放弃该组，事件端点有歧义时跳过该端点。连接以 `kIOHIDOptionsTypeNone` 非独占打开。

```text
驱动生成净载荷
  → ReportSession / AsyncGate 串行处理
  → PreparedReport 调用 FramePolicy.check
  → ReportFraming.output 添加可选报告编号并补齐长度
  → HIDConnection.write 或 SimTransport.responder
```

[ReportSession](../Sources/HIDTransport/HIDTransport.swift) 为真实传输与模拟传输提供相同的写入检查。Output 和 Set Feature 都经过 [FramePolicy](../Sources/KeyboardKit/FramePolicy.swift)。`denyReason` 优先拒绝危险命令，随后 `allowRejection` 检查允许的角色、报告类型、命令及参数。批量请求先校验整批，再发送第一帧。具体禁令归各驱动所有，例如 [ROG 策略](../Sources/DriverASUSRog/RogWirePolicy.swift) 拒绝复位、配对、固件宏及可能使接收器挂起的频谱布局。

`reportSize` 包含编号字节。无编号报告不额外插入 0，编号输入报告核对编号后去掉首字节。Get Feature 是独立读取路径，编号报告的请求长度和返回数据都包含编号。

等待应答时，传输层按端点、接收时间及驱动的 `ResponseClassifier` 区分匹配应答、NAK、主动事件和无关数据。主动事件继续送给订阅者。默认超时策略 `markUnsynchronized` 阻止该端点继续请求，避免迟到应答误配。只有幂等或可关联事务的协议才适合启用 `retryWithResync(maxAttempts:)`。

## 设备身份、镜像和保存

[StateStore](../Sources/StateStore/StateStore.swift) 用 `DeviceStorageKey` 区分硬件序列号、驱动硬件 ID、用户绑定的 UUID 和未识别只读身份。位置只作为绑定提示，接收器序列号单独记录。未识别只读身份无法写入设备镜像或申领直控租约。旧序列号文件名继续可读，其他可写身份使用带类型前缀的摘要文件名。

本地数据根目录为 `~/Library/Application Support/Luthier/`。

| 位置 | 保存内容 |
| --- | --- |
| `Templates/` | 用户模板和内置模板覆盖项 |
| `devices/` | 设备镜像、按 Profile 隔离的状态、固件操作确认记录、槽位回执及中断标记。显式绑定索引位于 `bindings/assigned-devices.json` |
| `devices/direct/` | 按设备隔离的 `direct-lease.guard` 跨进程锁与 `direct-lease.lock` 恢复标记 |
| `DemoKeymaps/` | 应用中显式提交的模拟键位、宏与 SOCD 键对，按模板与 Profile 区分 |
| `OledLibrary/` | 屏幕素材的清单、原始帧、配方与封面 |
| `lighting-clips.json`、`mac-remap.json` | 本机灯光片段和实际 Mac 映射配置 |

`DeviceMirror` 记录设备级状态，`profiles` 存放各 `ProfileMirror` 的灯效、键位、设置、宏、SOCD 键对及 `dirtyRAM`。旧字节设置与动态设置在读取时合并，动态值优先。ROG 驱动在设备确认后才更新已应用参数，NAK 标记为拒绝，其他失败标记为结果未定。应用按当前 Profile 判断是否有待保存修改。用户显式保存或选择保存后切换 Profile 时，才经 `FlashCommit` 提交。

演示模式下 L1/L2 规则存放在 `demoRemap`，跳过系统映射写入和真实配置保存。模拟板载键位可单独落盘，见 [SimulatedKeymapFlash](../Sources/DriverSimulated/SimulationSnapshot.swift)。本机素材库与灯光片段仍使用本机存储。

## 灯光与设备设置

[动态描述符](../Sources/KeyboardKit/DynamicCapabilities.swift) 把灯效参数、控件类型、值和连接限制传给工作台。旧驱动可沿用 `EffectDescriptor` 转换和默认设置列表。灯效读取优先匹配设备上报的协议码，缺少协议码时可用回读 ID。未知码会显示未识别提示，避免把旧镜像当作当前效果。

[DescriptorForm](../Sources/LuthierApp/DescriptorForm.swift) 按组显示选项、分段控件、开关和滑块。动态设置先进入草稿，应用时按描述符顺序写入并重新读取，仅清除回读一致的项目，保留失败项供重试。未声明动态设置的旧模板沿用即时应用路径。

[LightingScheduler](../Sources/LightingEngine/LightingScheduler.swift) 向 `PerKeyLighting` 申请 `DirectLightingLease`，按驱动的 `DirectLightingProfile` 限制帧率和恢复等待时间。`PerKeyShader` 计算逐键颜色，调度器过滤无 LED 的键并跳过重复输出。ROG 驱动将单键颜色展开到多个 LED 地址，有线和无线帧率上限分别为 60 和 15 FPS。

ROG 进入直控前先取得跨进程锁并写恢复标记。停止时退出直控、回读确认，再清除标记。断线或异常退出后若仍有标记，下一次激活设备时通过 `DirectLightingRecovery` 尝试恢复。

## 屏幕素材、点阵编辑与槽位同步

1. [OledMediaDecoder](../Sources/OledStudio/OledMediaDecoder.swift) 根据目标尺寸、帧数上限和最短帧时长解码素材。普通图像和点阵作品分别归类为 `rasterMedia` 与 `pixelMatrix`。点阵画板导入图片和 GIF 时按覆盖模式裁剪，默认用区域平均采样。解码 API 也提供最近邻采样。GIF 超出帧数上限时按区间抽帧并累加区间时长。
2. [OledAssetRepository](../Sources/OledStudio/OledLibraryStore.swift) 将摘要和像素分离，新导入或保存的素材包含 `manifest.json`、`frames.bin`、`recipe.json` 和 `poster.png`。调整亮度、对比度、抖动、帧区间或 FPS 时只更新配方。内容与配方各有修订号。
3. [OledRenderCoordinator](../Sources/OledStudio/OledRenderCoordinator.swift) 按素材 ID、类型、内容修订号、帧序号、目标规格和调色参数缓存图像。预览帧与封面内存缓存默认预算分别为 48 MiB 和 8 MiB。每个已保存素材可额外持久化一个有校验的编辑后首帧，身份包含所选首帧、目标规格及像素处理参数；导入后预热，失效或损坏按需重算。播放速度与未改变首帧的范围调整可复用像素。动画预取最多六个后续帧，与封面缓存分离。
4. [DisplayQuantizer](../Sources/KeyboardKit/DisplayQuantizer.swift) 把 RGBA 转为目标屏幕可表示的颜色，支持 RGB565、RGB888 和单色。字节打包由驱动决定。[RogDisplayEncoder](../Sources/DriverASUSRog/RogDisplayEncoder.swift) 生成自底向上的列序小端 RGB565，[VgnDotMatrixEncoder](../Sources/DriverVgn/VgnDotMatrixEncoder.swift) 的行序 RGB888 仅用于本地编解码与模拟测试。

[点阵画板](../Sources/LuthierApp/PixelEditorView.swift) 按目标规格编辑帧。画笔和橡皮按笔划合并撤销记录，油漆桶填充四向相邻的同色区域，吸管取色后切回画笔。洋葱皮从第二帧起叠加上一帧的轮廓，仅供编辑时参考。水平镜像作用于当前帧，在帧条中前移或后移时像素与时长一起移动。撤销与重做在单个编辑会话中保留最近 100 步，通过操作前后的快照恢复帧数组和选中位置，素材身份与修订号不会回退。首次编辑内置作品会创建副本，本地保存失败时保留草稿并允许重试。

**本地保存、同步到槽位、提交闪存是三个独立步骤。** 待机和触发的队列及图片停留时间按设备和物理槽位独立保存在 UserDefaults，当前编辑目标和硬件分配是不同状态；模拟设备单独记录。角色互换只改变逻辑角色到槽位的映射。旧播放列表保留原目标。首次修改分配前沿用旧模板分配。同步要求画板已保存，先暂停轮询、归还直控并停止互动，再按模板中的槽位顺序上传。[OledSyncJob](../Sources/OledStudio/OledSyncJob.swift) 记录各槽位的进度、预计剩余时间和结果。已完成项保留，失败项可单独重试。ROG 驱动在开始传输前标记中断风险，完成后清除标记并保存回执。中断未恢复时阻止提交闪存。未中断且没有待保存修改时，界面与上传前检查都按设备槽位比对素材 ID、内容修订号与配方参数，旧回执缺少参数时按配方修订号比对。中断后可从头重传，也可明确确认后上传一帧黑屏并清除旧回执。两者都沿用驱动的完整传输确认流程。

[屏幕播放](../Sources/LuthierApp/OledPlayback.swift) 支持一个或多个自定义槽位。[OledPlaybackPlan](../Sources/OledStudio/OledPlaybackPlan.swift) 为本地列表预览、帧预算和同步提供相同的逐段时间轴。单项复用原素材回执。多项按顺序拼接逐段处理后的帧，只替换单帧段的停留时间。按有序素材 ID、内容修订号、配方、输出时间轴及屏幕规格计算确定性回执。超出容量时拒绝同步。显式播放只向目标槽位上传一次，命中回执时只切换显示。素材库不生成副本，原合并功能保留底层实现，入口隐藏。手动同步一旦失败就取消后续槽位的写入。

[DualSlotInteractionEngine](../Sources/OledStudio/DualSlotInteractionEngine.swift) 串行管理按键互动、打字频谱和已同步画面的交替显示。前两者需要设备事件。交替显示只使用已同步的两个槽位，每次切换后读取当前页面，若页面与内置动画共用则同时核对动画编号。选择同一槽时继续播放。交替显示不上传或提交闪存。播放列表同步成功后关闭该设备的双槽自动启用，保留双槽设置。ROG 驱动在播放、启用或恢复自定义页前检查中断标记。

[定时换片](../Sources/LuthierApp/Coordinators/OledAssetMatrixCoordinator.swift) 与交替显示分开：单边从那条队列选下一段，两边从同一配对取两段；同步以当前任务逐槽报告，部分成功不算整组成功。它不提交闪存。停止计划只阻止下一轮；取消正在传输的内容由同步入口单独处理。

## 键位与 Mac 映射

[MappingResolver](../Sources/LuthierApp/MappingResolver.swift) 按物理键逐级推导输出。L0、L1、L2 表示映射发生的位置，固件内部的 0–7 层都属于 L0。

| 阶段 | 输入与输出 |
| --- | --- |
| L0 固件 | 按键 ID 和固件层解析动作。显式 `transparent` 沿已声明的较低层查找，未配置映射的键保留默认语义。只有 `isFnSemantic` 层自动附加 Fn 修饰位 |
| L1 macOS 系统 | 用 L0 输出的 HID Usage 查找 [HidutilRemapper](../Sources/MacRemap/HidutilRemapper.swift) 规则。真实目标需为可唯一定位的外接键盘。共享接收器禁用，专用接收器按具体目标恢复规则。写入时合并其他工具的映射并回读 |
| L2 Mac 增强 | 用 L1 输出的 macOS 键码与修饰键，结合前台应用和权限判断 [CGEventTapEngine](../Sources/MacRemap/CGEventTapEngine.swift) 可执行的动作。规则保存、权限就绪和实际生效分别反馈 |

有些键盘按下 Fn + F1–F12 时只上报硬件位图。对于保持默认固件键位且没有系统改键的顶排功能键，Luthier 会将 Fn 层位图的按下和松开交给同一条 L2 规则链。两路事件共用按键状态，避免重复触发。未命中规则时不会向系统补发 F 键。

[固件校验](../Sources/KeyboardKit/FirmwareValidation.swift) 检查目标键、保留键、层、模式及宏上限。SOCD 键对在同一层内不能重复占用一个键。Mod-Tap、DKS 和宏可能产生多个键盘页输出，预览使用首个输出，冲突检查还需考虑其他输出被 L2 拦截的可能性。

## 回归检查

在仓库根目录运行 `swift test --disable-sandbox -Xswiftc -warnings-as-errors`。以下用例帮助定位跨模块退化。

- [ArchitectureGuardTests](../Tests/EngineTests/ArchitectureGuardTests.swift) 检查 LuthierApp、KeyboardKit、MacRemap、HIDTransport、LightingEngine、DriverRegistry、kbctl、OledStudio、StateStore 九个模块中的厂商标识、协议常量及依赖边界。注册表中的厂商引用限定在插件接入位置。
- [ScaleTemplatesTests](../Tests/TemplateTests/ScaleTemplatesTests.swift) 在临时目录生成 120 份 Schema 2 模板及两个损坏文件，验证递归加载和错误隔离，要求单次加载用时小于 3 秒。[DevicePickerFilterTests](../Tests/AppTests/StudioInteractionTests.swift) 用另外生成的 180 个条目检查多条件检索，要求 100 次筛选合计小于 1 秒。日常使用时，`kbctl templates` 列出内置模板与用户覆盖项合并后的结果。
- [PixelEditorTests](../Tests/AppTests/PixelEditorTests.swift) 验证填充边界、吸管与副本行为、按笔划撤销、帧镜像与排序、GIF 导入和持久化。
- [AdaptiveWorkspaceRenderTests](../Tests/AppTests/AdaptiveWorkspaceRenderTests.swift) 使用模拟设备与内存位图检查两套主题下的点阵、OLED、双旋钮、设置和设备选择器，检查尺寸和可见内容，不做逐像素截图对比。
- [传输策略测试](../Tests/PolicyTests/HIDTransportPolicyTests.swift)、[协议测试](../Tests/ProtocolTests)和[模拟器测试](../Tests/SimulatorTests) 分别覆盖报告校验、驱动行为与模拟状态。离线回归通过后，真实协议仍需按设备、固件和连接方式验证。
