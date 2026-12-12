# 接入一把新键盘

模板描述设备，驱动负责发现硬件和收发报告。可先在演示模式中预览新布局。要连接真机，还需要插件支持对应的端点、握手和命令格式。

| 目标 | 从哪里开始 |
| --- | --- |
| 验证布局、灯光、屏幕或多层改键 | 使用 `sim.v1` 和空的 `matches`，按下方示例创建模板 |
| 接入协议与现有驱动一致的设备 | 从[内置模板](../Sources/KeyboardKit/Resources/Templates)复制同协议样例，核对匹配规则与驱动限制 |
| 接入新的 HID 协议 | 先完成演示模板，再[新增驱动插件](#新增驱动插件) |
| 给普通外接键盘做 Mac 端映射 | 先使用现有 `generic.mac.v1`。它枚举系统键盘，不提供厂商写入能力，也不进入演示库 |

## 从可运行的 Schema 2 模板开始

在「设备设置 → 诊断 → 打开模板文件夹」进入 `~/Library/Application Support/Luthier/Templates/`，将以下完整 JSON 保存为 `local.two-key.json`。它模拟两个按键、三个 LED、一块 7×7 点阵屏和两个固件层，无需连接硬件。

```json
{
  "schema": 2,
  "id": "local.two-key",
  "vendor": "Local",
  "model": "Two Key Pad",
  "formFactor": "2-key",
  "driver": "sim.v1",
  "matches": [],
  "layout": {
    "unit": "u", "width": 3, "height": 1,
    "keys": [
      {"id": "KeyA", "label": "A", "x": 0, "y": 0, "w": 1, "h": 1, "fnReserved": false,
       "fwCode": 4, "hidUsage": 4, "macKeyCode": 0, "ledIds": [256, 257], "matrix": {"row": 0, "col": 0}},
      {"id": "KeyB", "label": "B", "x": 1, "y": 0, "w": 1, "h": 1, "fnReserved": false,
       "fwCode": 5, "hidUsage": 5, "macKeyCode": 11, "ledIds": [258], "matrix": {"row": 0, "col": 1}}
    ],
    "oledRect": {"x": 2, "y": 0, "w": 1, "h": 1}
  },
  "oled": {
    "kind": "dotMatrix", "pixelFormat": "rgb888", "width": 7, "height": 7,
    "maxFrames": 60, "minFrameMs": 50, "slots": [{"id": "art", "label": "自定义", "page": 1}]
  },
  "capabilities": {
    "battery": false, "onboardEffects": true, "perKeyDirect": true, "firmwareKeymap": true,
    "oledSlots": true, "oledSpectrum": false, "oledOverlays": false, "knob": false,
    "saveToFlash": true, "profileCount": 1, "deviceSettings": true
  },
  "firmwareLayers": [
    {"id": "base", "index": 0, "name": "基础层", "isFnSemantic": false},
    {"id": "fn", "index": 1, "name": "Fn 层", "isFnSemantic": true}
  ],
  "advancedKeys": {"supportedModes": ["modTap", "toggle"]},
  "dynamicEffects": [
    {"id": "static", "title": "常亮", "englishName": "Static", "params": [{"singleColor": {}}]}
  ],
  "dynamicSettings": [
    {"id": "indicator", "group": "灯光", "title": "指示灯", "control": {"toggle": {}},
     "defaultValue": true, "requiresWired": false}
  ]
}
```

在仓库根目录执行以下命令。第一条应列出 `local.two-key` 和 `2 keys`，第二条应显示模拟连接、点阵尺寸与两个固件层。

```bash
swift run --disable-sandbox kbctl templates
swift run --disable-sandbox kbctl info --demo --template local.two-key
swift run --disable-sandbox kbctl events --demo --template local.two-key --seconds 3
swift run --disable-sandbox LuthierApp --demo
```

在顶部设备选择器的「演示键盘库」搜索 `local.two-key`，检查按键位置、点阵画板、层切换和设备设置。修改 JSON 后点击「重新发现」。`--template` 在 `info` 和 `events` 中要求同时指定 `--demo`。应用通过选择器切换模板。

### 模板加载与覆盖

[TemplateRegistry](../Sources/KeyboardKit/TemplateRegistry.swift) 递归读取内置和用户目录下的 JSON，跳过隐藏项和符号链接。内置模板 ID 重复或内容无效会使加载失败。用户目录按相对路径排序，同一 ID 的首个有效文件覆盖内置版本，后续重复或无效文件进入 `TemplateSnapshot.issues`。删除覆盖文件再重新发现即可回到内置版本。贡献模板时放入 `Sources/KeyboardKit/Resources/Templates/`，可按厂商分子目录。

`kbctl templates` 先输出有效条目，存在用户模板错误时再以非零状态退出。这里的 `valid` 只代表 JSON 解码和通用校验通过。厂商的附加校验在插件发现与策略自检时执行。

## Schema 1 与 Schema 2

两个版本共用 [KeyboardTemplate](../Sources/KeyboardKit/KeyboardTemplate.swift) 和 `TemplateValidator`。旧模板可保留 `schema: 1`，新增模板建议用 `schema: 2`。版本号与驱动 ID 独立，`sim.v1` 同样可加载 Schema 2。

| 关注点 | 字段与约束 |
| --- | --- |
| 必填项 | 顶层必填 `schema`、`id`、`vendor`、`model`、`formFactor`、`driver`、`matches`、`layout`、`capabilities`。示例中从 `battery` 到 `saveToFlash` 的九个布尔值和 `profileCount` 必填，`deviceSettings`、`pollingRates` 可选 |
| 键位 | `layout.unit` 为 `u`，宽高为正，`keys` 非空。每键提供唯一 `id`、`label`、`x/y/w/h` 和 `fnReserved`。区分固件编码 `fwCode`、键盘页 `hidUsage`、macOS 虚拟键码 `macKeyCode`，其中键码 0 合法。可用 `matrix.row/col`（UInt8）描述矩阵，用 `group` 标识区域，`macLegend` 表示 Mac 键帽标注 |
| 几何 | 原始矩形须在布局内。可用 `rotation` 按顺时针角度旋转，`rx/ry` 默认取键中心。旋转后的键、旋钮矩形与 `oledRect` 不得重叠。`shape` 可选 `rect`、`isoEnter`、`steppedCaps`、`spacebar`，重叠检测仍按矩形计算 |
| LED 和旋钮 | `ledIds` 为 UInt16 数组，优先于旧 `ledId`（UInt8）。所有有效 LED 地址全局唯一，启用 `perKeyDirect` 至少需要一个。多旋钮用 `layout.knobs`，缺省回退到 `layout.knob`。显式空数组会覆盖旧字段。启用 `knob` 需至少一个描述符，旋钮 ID 唯一 |
| 旋钮描述符 | 每项必填 `id`，可提供 `rect`、`name`、`kind`、`directions`。`kind` 支持 `rotary3Way`、`encoderPress` 和 `roller`。多旋钮驱动应实现按 `knobID` 区分的选项与操作 |
| 屏幕 | 顶层仍用 `oled`，画布占位用 `layout.oledRect`。`kind` 可为 `oled`、`tft`、`dotMatrix`，`pixelFormat` 可为 `rgb565`、`rgb888`、`mono1Bit`，缺省分别为 `oled` 和 `rgb565`。宽高为正，`maxFrames` 为 1–600，`minFrameMs` 为 10–65535 |
| 屏幕槽位 | 开启任一 `oled*` 能力需提供 `oled`，开启 `oledSlots` 还需非空 `slots` 和唯一槽位 ID。槽位 `opcode`、`page` 缺省为 0，另可提供 `label` 和字符串到整数的映射 `protocolMeta` |
| 内置显示与频谱 | `nativePresets` 为 0–255，缺省为 0。`nativePresetInfo` 按 `id` 提供 `title`、`symbol` 和可选的 `subtitle`。可选的 `supportsNativePresets` 由驱动校验，界面用数量生成入口。若声明 `spectrum`，需正数 `barCount`、非空 `layouts` 和包含 `defaultStyle` 的 `styles` |
| 配置与固件层 | `capabilities.profileCount` 为 0–255。每个 Profile 可有多个固件层。顶层 `firmwareLayers` 中的 `id`、`index` 各自唯一，索引为 0–7，并填写 `name`、`isFnSemantic`。省略时沿用 Base 与 Fn 两层 |
| 高级键 | 顶层 `advancedKeys.supportedModes` 可列出 `modTap`、`rapidSelect`、`dks`、`toggle`、`socd`、`macro`，按硬件容量填写 `maxMacros`、`maxMacroSteps`、`maxSOCDPairs`。启用 `firmwareKeymap` 后仍须驱动提供相应能力 |

[动态参数模型](../Sources/KeyboardKit/DynamicCapabilities.swift) 使用 Swift Codable 枚举。顶层 `dynamicEffects` 的每项需要 `id`、`title`、`englishName`、`params`，可选 `protocolCode`。顶层 `dynamicSettings` 的每项包含 `id`、`group`、`title`、`control`、`defaultValue` 和 `requiresWired`，支持可选的 `subtitle` 和 `links`。该列表替换默认设置，省略时由 `capabilities.pollingRates` 和 `deviceSettings` 生成旧版控件。回报率项使用 `code`、`hz`，可用 `links` 与 `requiresAccessory` 表示限制。实际可用项还取决于驱动提供的描述符。

`params` 支持 `singleColor`、`colorMode`、`background`、`speed`、`direction`、`width`、`gradient`、`palette` 和 `slider`。设置的 `control` 支持 `picker`、`segmented`、`toggle` 和 `slider`。滑块描述符提供 `id`、`title`、`min`、`max`、`step` 和可选的 `unit`。

无关联值的枚举写作 `{"speed":{}}`，带未命名参数的控件保留 `_0`，如 `{"picker":{"_0":[{"value":"0","code":0,"label":"关闭"}]}}`。滑块须给出有效范围和正数步长。`defaultValue` 的裸整数 0–255 按 UInt8 解码，需区分 Int、Double 时用 `{"int":3}`、`{"double":3.0}`。自定义设置和灯效的读写需在驱动中实现。

可参考[旋转布局与双旋钮](../Sources/KeyboardKit/Resources/Templates/simulated/sim.alice-dual-knob.json)、[磁轴参数与滑块](../Sources/KeyboardKit/Resources/Templates/simulated/sim.hall-effect-65.json)、[八层与单色屏](../Sources/KeyboardKit/Resources/Templates/simulated/sim.qmk-8layer-mono.json)和[点阵与动态灯效](../Sources/KeyboardKit/Resources/Templates/vgn/v98pro-v4-8k.ansi.json)。

## 匹配真实 HID 接口

先用 [kbctl](../Sources/kbctl/CLI.swift) 读取注册表元数据。以下命令不打开设备、不发送报告，序列号已脱敏。

```bash
swift run --disable-sandbox kbctl probe
swift run --disable-sandbox kbctl probe --json
swift run --disable-sandbox kbctl probe --emit-match-json
swift run --disable-sandbox kbctl probe --json --emit-match-json
```

`--json` 返回接口数组，`--emit-match-json` 返回候选规则数组，两者合用返回含 `devices` 与 `matches` 的对象。探针会保留命中已知模板命令端点的规则。未知设备只生成候选命令端点，无法从报告最大长度推断报告编号、接收器配对关系或实际命令。先核对设备描述和协议证据，再填入 `matches`。

1. 每条规则填写非零 `vid`、`pid` 以及 `link`（`wired`、`receiver` 或 `bluetooth`）。JSON 用十进制整数。可用 `productNameContains` 数组匹配任一产品名子串，接口号优先使用端点的 `interfaceNumber`，再回退到规则值。`variantId` 用于区分规则，不能单独识别物理设备。
2. 每条规则需要 `command` 端点，按需增加 `events` 或 `receiver`。角色不可重复。端点提供 `role`、非零 `usagePage`、非零 `usage`、`reportSize`。显式填写 `reportType`（`output`、`feature`、`input`），缺省为 `output`。Schema 1 的 `events` 匹配时按输入处理，升级到 Schema 2 时显式写 `input`。
3. `reportSize` 为 2–4096 字节，含可选的 1 字节 `reportId`，净载荷至少 2 字节。无编号报告省略 `reportId` 或填 `null`，不能写 0。按实际端点填写 `inputReportSize`、`featureReportSize`（1–4096）及 `interfaceNumber`（0–255）。
4. `receiver` 链路缺省使用 `sharedMultiDevice`，需要非零 `pairedPid` 和 `receiver` 端点。专用接收器显式填写 `receiverTopology: "dedicatedSingleDevice"`，可只声明命令端点。有线和蓝牙规则省略接收器拓扑、配对 PID 及接收器端点。

**驱动限制可能更严。** [ROG 模板](../Sources/KeyboardKit/Resources/Templates/asus.rog.azoth-extreme.ansi.json)对应 `asus.rog.v1`。该驱动有自己的端点约束，最多六个 Profile，LED 地址须在 UInt8 范围内，屏幕使用 RGB565，槽位要求非零操作码和互异页码。固件改键仅支持 Base/Fn 和有限动作。详见 [RogFramePolicy](../Sources/DriverASUSRog/RogFramePolicy.swift) 与 [RogWirePolicy](../Sources/DriverASUSRog/RogWirePolicy.swift)。

**VGN 两个 V98Pro V4 版本仍处于 `pendingCapture`。** 模板中的 `65535` 和产品名标记用于隔离占位规则。[VgnFramePolicy](../Sources/DriverVgn/VgnFramePolicy.swift) 会拒绝改成真实 VID/PID 的覆盖模板。插件不打开实体接口，测试命令表只允许配合 `SimTransport` 使用。演示与拒写自检均不能证明已支持真机。

## 新增驱动插件

1. 在 [Package.swift](../Package.swift) 添加驱动 target，依赖 `KeyboardKit` 及实际使用的 `HIDTransport`、`StateStore`，再将其加入 `DriverRegistry` 和相关测试 target 的依赖。不要让驱动反向依赖注册表。
2. 实现 [KeyboardDevice](../Sources/KeyboardKit/Capabilities.swift) 的 `template`、`identity`、`readStatus()` 和 `capability(_:)`。`readBasicStatus()` 默认调用完整状态读取。只暴露模板声明且驱动可执行的协议，例如 `OnboardEffects`、`DeviceSettings`、`PerKeyLighting`、`FirmwareKeymap`、`AdvancedKeyControl`、`KnobControl` 和 `OledSlots`。具体的像素打包和字节序留在驱动。
3. 在 [DriverRegistry.swift](../Sources/DriverRegistry/DriverRegistry.swift) 所在 target 提供 `KeyboardDriverPlugin` 适配，设置唯一 `driverID`。实现 `discover(template:rule:store:)`、`verifyPolicy(for:)`，在 `validate(template:)` 中补充厂商约束并保留通用校验。默认两个 `makeSimulated` 重载复用 `SimulatedDevice`。在注册表初始化器的默认插件数组注册，或像 [DriverPluginTests](../Tests/SimulatorTests/DriverPluginTests.swift) 一样注入测试插件。
4. 在发现阶段检查端点，向 `IOKitTransport.discover` 提供 `validateEndpoints`、[FramePolicy](../Sources/KeyboardKit/FramePolicy.swift) 和响应分类器，握手成功后才返回设备。Output 与 Set Feature 写入均应先拒绝危险命令，再按端点、报告类型、长度和参数放行。协议尚未确认时让 `isProtocolVerificationPending` 返回 `true`，并在插件和策略中分别关闭物理发现、拒绝写入。该属性只用于状态展示。
5. 写入确认后按设备和 Profile 更新 [StateStore](../Sources/StateStore/StateStore.swift)。逐键直控先申请租约，恢复板载灯效并确认后再清理标记，提供 `DirectLightingRecovery` 处理异常中断。由 `FlashCommit` 响应显式保存。详见[架构与状态恢复](ARCHITECTURE.md)。

## 验证接入

```bash
swift run --disable-sandbox kbctl verify-policy --all
swift run --disable-sandbox kbctl verify-policy --template asus.rog.azoth-extreme.ansi
swift test --disable-sandbox -Xswiftc -warnings-as-errors
```

- 全量策略自检只统计返回检查数量的插件。单模板自检可确认目标 ID 确实有注册策略。示例 `local.two-key` 使用模拟驱动，没有厂商策略，单独自检会返回 `No registered policy`。
- 模板测试覆盖布局、边界值和覆盖文件。新驱动还应使用 [SimTransport](../Sources/HIDTransport/HIDTransport.swift) 覆盖正常应答、拒绝、超时、断开以及分包失败。可参考 [HIDTransportPolicyTests](../Tests/PolicyTests/HIDTransportPolicyTests.swift) 和 [RogDeviceTests](../Tests/ProtocolTests/RogDeviceTests.swift)。新增插件时同步核对 [ArchitectureGuardTests](../Tests/EngineTests/ArchitectureGuardTests.swift) 中的厂商标识、导入、适配器与默认注册列表范围。
- 对已有真机支持的驱动，再通过 `kbctl info --link wired` 和 `kbctl events --link wired --seconds 5` 检查握手和事件。可替换为 `receiver` 或 `bluetooth`。命令按链路选择首选设备，先核对输出的模板 ID。事件监听要求设备提供 `KeyEventSource`。`info` 可能输出完整序列号，分享前请脱敏。
