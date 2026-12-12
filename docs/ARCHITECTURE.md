# Luthier 系统架构与硬件安全设计

本文档记录 **Luthier** 的整体技术架构、模块边界、硬件通信安全护栏与关键子系统设计。

---

## 1. 核心架构原则

1. **纯原生 macOS 技术栈**：采用 **Swift 6（严格并发检查）+ SwiftUI + AppKit + `IOKit.hid` + `CGEventTap`**，无 Electron/WebView 运行时包袱，无跨语言 FFI 桥接复杂度。
2. **模板驱动、UI 零硬编码**：`Sources/LuthierApp` 不允许出现任何品牌、型号、VID/PID 或协议字节字面量（由 `NoHardcodingTests` 自动化门禁强制守护）。所有键位布局、OLED 尺寸、槽位、回报率选项与能力声明均来自 JSON 模板与协议能力查询。
3. **单一安全写出口**：所有发往 HID 设备的输出报告必须经过驱动提供的 `FramePolicy`（先 Deny-List 拦截高危命令，再 Allow-List 严格校验命令前缀与参数范围）。
4. **净室 MIT 实现**：所有驱动与算法代码均为独立原创实现，无 GPL 代码依赖。

---

## 2. 模块依赖图

```text
                    ┌──────────────────────────┐
                    │   LuthierApp / kbctl     │
                    └────┬────────┬────────┬───┘
                         │        │        │
        ┌────────────────┘        │        └────────────────┐
        ▼                         ▼                         ▼
┌───────────────┐        ┌────────────────┐        ┌────────────────┐
│ LightingEngine│        │   OledStudio   │        │    MacRemap    │
│  Shader/Clips │        │ Repo/Cache/Sync│        │ Tap/hidutil/UI │
└───────┬───────┘        └────────┬───────┘        └────────┬───────┘
        │                         │                         │
        └────────────┬────────────┴────────────┬────────────┘
                     ▼                         ▼
             ┌──────────────┐          ┌──────────────┐
             │DriverRegistry│          │  StateStore  │
             └──────┬───────┘          └──────┬───────┘
                    │                         │
       ┌────────────┼────────────┐            │
       ▼            ▼            ▼            │
┌─────────────┐┌──────────┐┌──────────┐       │
│DriverASUSRog││GenericMac││Simulated │       │
└──────┬──────┘└────┬─────┘└────┬─────┘       │
       │            │           │             │
       ▼            │           │             │
┌──────────────┐    │           │             │
│ HIDTransport │    │           │             │
└──────┬───────┘    │           │             │
       └────────────┴─────┬─────┴─────────────┘
                          ▼
                  ┌──────────────┐
                  │ KeyboardKit  │
                  └──────────────┘
```

---

## 3. 硬件通信与安全护栏

### 3.1 非独占 `IOKit.hid` 传输与热插拔
- **非独占打开**：使用 `kIOHIDOptionsTypeNone` 仅打开厂商自定义 Usage Page 端点（例如有线 `0xFF00` 与 `0xFFC0`，无线接收器 `0xFF02` 与 `0xFFC0`），不抢占系统标准键盘 HID 输入接口。
- **报告帧对齐**：在 macOS `IOKit.hid` 下，无编号报告（`reportId == nil`）直接发送 64 字节净载荷（不前置 `0x00`），编号报告（`reportId != nil`）将 Report ID 置于第 0 字节。
- **热插拔与双模重绑**：`HIDDeviceMonitor` 基于 `IOHIDManagerRegisterDeviceMatchingCallback` / `RemovalCallback` 提供 250ms 防抖流，配合 `NSWorkspace.didWakeNotification` 自动触发重扫；`StudioModel` 按 `serial + templateID` 找回同一把物理键盘，并优先选择有线链路。

### 3.2 先拒后允 `FramePolicy`
- **Deny-List 优先**：永久拦截设备复位（`0xB0`）、配对（`0xA2`）、各类重置（`0x50 40/60/61`）、校准/磁轴配置、固件宏以及已知会导致接收器挂起的命令（如 `67 00` 音乐频谱 layout `3`）。
- **Allow-List 兜底**：未命中 Deny-List 的帧仍需通过白名单，对端点角色、命令子码、分块序号、LED ID 合法性与参数上下界逐字节校验。

### 3.3 Profile 隔离镜像与直控租约恢复
- **无猜测本地镜像（`StateStore`）**：部分固件无法回读灯效参数、键位绑定或 OLED 亮度，因此所有已确认（ACK）的板载 RAM 写入均按 `serial → profiles[P1..P6]` 持久化到本地 JSON，严格区分不同板载 Profile 的 `dirtyRAM` 脏状态。只有用户显式点击「保存到键盘（`⌘S`）」才下发闪存提交命令（`50 55`）。
- **逐键直控独占租约**：进入实时逐键播放前，驱动通过跨进程文件锁与磁盘标记（`direct-lease.lock`）声明租约；正常停止、休眠、切设备或收到 `SIGTERM / SIGINT` 退出时均等待释放并验证恢复板载灯效。若进程崩溃或断线导致残留标记，下次连接设备时由 `DirectLightingRecovery` 自动执行恢复。
- **统一硬件仲裁（`HardwareActivity`）**：将直控播放、OLED 同步、双槽互动、频谱与恢复过渡收口为单一状态机，避免跨工作区并发冲突与静默失败。

---

## 4. OLED 零卡顿渲染与同步管线

1. **元数据与大像素分离**：主界面状态仅持有轻量 `OledAssetSummary`（ID、名称、帧数、时长与修订号）；原始像素存放在 `OledAssetRepository` 管理的独立目录（`manifest.json`、`recipe.json`、`frames.bin`、`poster.png`，并自动兼容迁移旧版单文件 JSON）。修改裁剪或调色配方时仅原子写 `recipe.json`，避免反复重写多 MB 帧数据。
2. **首帧优先 + 48 MiB LRU 帧缓存**：`OledRenderCoordinator` 与 `PosterCache` 按 `(assetID, contentRevision, pixelRecipe, frameIndex, spec)` 缓存渲染结果；切换素材时立即渲染可见首帧，再后台预取后续帧。修改 FPS 或裁剪区间直接复用缓存帧。
3. **像素量化一致性**：`OledFrameProcessor` 拆分为无抖动 LUT 快速路径与复用双行缓冲的 Floyd–Steinberg RGB565 抖动路径，确保预览画面与写入键盘的 RGB565 字节流完全一致。
4. **最小刷新边界**：`KeycapCanvas` 中的 OLED 小屏独立为 `OledScreenSurface` 观察播放帧，避免 OLED 帧刷新带动整块 3D 键盘重绘；滑杆拖动采用局部草稿与 33ms 节流。
5. **顺序双槽同步队列**：`OledSyncJob` 在暂停轮询与归还直控后依次上传勾选的 Slot A / Slot B，按真实 ACK 包速率估算剩余时间；若任一槽位被取消或中断，保留已完成槽位并在 `DeviceMirror.interruptedOledSlots` 中阻断闪存提交直至重传完成。

---

## 5. 三层键位解析与 Mac 增强引擎

- **统一 `MappingResolver`**：串联解析 `物理键 → L0 固件输出 → L1 系统映射（使用 L0 输出后的 effectiveHIDUsage）→ L2 Mac 增强（使用 L1 输出后的 effectiveMacKeyCode）`，保证键帽显示、摘要卡、冲突检测、写入与组合键高亮共享同一套推导逻辑。
- **`CGEventTapEngine`**：在独立高优先级 RunLoop 线程运行会话级事件拦截，支持按键、媒体键、调度中心、聚焦搜索、异步启动 App 与运行快捷指令，绝不在回调线程执行阻塞 I/O。内置 `RecordingEvent` 流支持实时修饰键回显与录制防干扰，并通过异步健康回调将权限缺失、发送失败与动作错误反馈到 UI。
- **演示模式严格隔离**：演示模式下的所有改键仅在内存 `demoRemap` 中运行，不写入真实 `mac-remap.json` 也不影响宿主机键位。
