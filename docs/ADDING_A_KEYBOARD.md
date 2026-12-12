# 添加新键盘或新协议

Luthier 通过 `KeyboardTemplate` 绘制键帽、旋钮和 OLED，通过 `KeyboardDevice.capability(_:)` 动态决定可用控件。使用现有协议的设备只需新增 JSON 模板；使用全新协议的设备则可新增驱动 target，UI 层无需按品牌或型号写任何分支代码。

## 使用现有驱动添加键盘

1. 从 [内置模板](../Sources/KeyboardKit/Resources/Templates) 复制一个使用同一驱动、布局接近的 JSON。设置唯一的 `id`，填写 `vendor`、`model`、`formFactor`，保持 `schema: 1`，并通过 `driver` 绑定已注册的协议 ID。
2. 按实际连接方式填写 `matches`：分别为有线、2.4GHz 接收器或蓝牙记录 VID、PID 与报告端点。接收器规则需提供 `pairedPid` 与 `receiver` 端点；每条规则必须包含 `command` 端点，若设备支持硬件事件报告则补充 `events` 端点。
3. 使用键宽单位 `u` 填写 `layout`，确保键帽、旋钮和 OLED 矩形均在布局边界内且互不重叠。保持每个按键的 `id` 与 `ledId` 唯一，并准确填写 `fwCode`、`hidUsage`、`macKeyCode`、`fnReserved` 与 `group`（用于区域填充与语义解析）。
4. 只启用经过验证的 `capabilities`：逐键灯效需 `ledId`，旋钮需 `layout.knob`，OLED 需尺寸/帧率/槽位声明，回报率写入需显式声明 `pollingRates`（避免在 UI 硬编码频率）。完整校验规则见 [KeyboardTemplate.swift](../Sources/KeyboardKit/KeyboardTemplate.swift) 与 [TemplateRegistry.swift](../Sources/KeyboardKit/TemplateRegistry.swift)。
5. 将自定义模板放入 `~/Library/Application Support/Luthier/Templates/`，在主窗口顶栏设备胶囊的「设备设置 → 诊断 → 重新发现设备」即可热加载。同一 `id` 的有效用户模板会覆盖内置模板；贡献到仓库时请放入内置模板目录并补充测试。

```bash
export CLANG_MODULE_CACHE_PATH="$PWD/.build/cache"
swift run --disable-sandbox kbctl templates
swift run --disable-sandbox kbctl info --demo --template YOUR_TEMPLATE_ID
swift run --disable-sandbox kbctl verify-policy
swift test --disable-sandbox
```

## 接入新协议驱动

1. 在 [Package.swift](../Package.swift) 新增驱动 target，依赖 `KeyboardKit` 与所需的传输/状态模块。驱动需实现 `KeyboardDevice` 及设备实际支持的能力协议（如 `OnboardEffects`、`FirmwareKeymap`、`PerKeyLighting`、`OledSlots`、`DeviceSettings`、`FlashCommit` 等）。
2. 在 [DriverRegistry.swift](../Sources/DriverRegistry/DriverRegistry.swift) 注册驱动 ID、发现工厂与策略自检 `verifyPolicy(for:)`，并将新 target 加入 `DriverRegistry` 依赖。
3. 为所有自定义 HID 写入提供严格的先拒后允 `FramePolicy`，对端点角色、命令前缀和参数边界做完整校验，并在 `ProtocolTests` / `PolicyTests` 中使用模拟传输补充协议向量与异常中断测试。
4. 若实现实时逐键播放，请在进入前通过 `StateStore` 写入跨进程租约标记，退出时确认板载灯效恢复，并实现 `DirectLightingRecovery` 兜底异常断线恢复；持久化写入闪存必须仅由 `FlashCommit` 显式触发。
