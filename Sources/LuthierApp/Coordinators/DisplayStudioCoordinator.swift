import AppKit
import DriverSimulated
import HIDTransport
import KeyboardKit
import OledStudio
import StateStore
import UniformTypeIdentifiers

struct SlotRotationSettings: Codable, Equatable {
    static let intervals = [10, 30, 60, 120, 300, 600, 900, 1800, 3600]
    var selected = false
    var random = false
    var seconds = 60
}

@MainActor
extension StudioModel {
    // The first custom slot can share its page with the factory presets.
    var activeNativePreset: Int? {
        guard oledMode == nil, let spec = template?.oled, let slots = capability((any OledSlots).self),
              status.oledPage == slots.nativePage, let index = status.oledSlot,
              Int(index) < spec.nativePresets else { return nil }
        return Int(index)
    }
    var activeOledSlot: String? {
        guard !isSpectrumActive, activeNativePreset == nil, let page = status.oledPage else { return nil }
        return template?.oled?.slots.first { $0.page == page }?.id
    }

    var previewNativePreset: OledPresetDescriptor? {
        guard oledPreviewSlot == nil, selectedOledAssetID == nil, let index = activeNativePreset else { return nil }
        return template?.oled?.presetDescriptor(at: index)
    }
    var selectedOledAsset: OledAssetSummary? {
        guard previewNativePreset == nil else { return nil }
        return displayAssets.first { $0.id == selectedOledAssetID } ?? displayAssets.first
    }
    var previewSlotLabel: String? {
        previewNativePreset.map { "内置 #\($0.id)" } ?? oledPreviewSlot.map { playbackRoleTitle($0) }
    }
    var isSpectrumActive: Bool { if case .spectrum = oledMode { true } else { false } }
    var isInteractionActive: Bool { if case .dualSlot = oledMode { true } else { false } }
    var isRotating: Bool { if case .rotation = oledMode { true } else { false } }

    var displayAssets: [OledAssetSummary] {
        let kind: DisplayAssetKind = template?.oled?.kind == .dotMatrix ? .pixelMatrix : .rasterMedia
        return assets.filter { $0.assetKind == kind }
    }

    func showingNative(_ index: Int) -> Bool {
        activeNativePreset == index
    }

    func showNative(_ index: UInt8) {
        guard let slots = capability((any OledSlots).self) else { return }
        perform(allowed: Self.switchable) {
            try await self.stopLiveModesForBoardWrite()
            try await slots.showNativePreset(index)
            self.status.oledPage = slots.nativePage
            self.status.oledSlot = index
            self.endPixelEditing()
            self.selectedOledAssetID = nil
            self.oledPreviewSlot = nil
            await self.refreshStatus()
        }
    }

    func showSlot(_ slot: String) {
        showSlot(slot, playlist: nil)
    }

    private func showSlot(_ slot: String, playlist: OledPlaybackPlan?) {
        guard !interruptedSlots.contains(slot), let slots = capability((any OledSlots).self) else { return }
        perform(allowed: Self.switchable) {
            try await self.stopLiveModesForBoardWrite()
            try await slots.showSlot(slot)
            self.didDisplaySlot(slot)
            if let playlist { self.recordPlaylist(playlist, slot: slot) }
            else if self.assignedAsset(slot) != nil, self.isOledSynced(slot) { self.previewOledSlot(slot) }
            await self.refreshStatus()
        }
    }

    private func didDisplaySlot(_ slot: String) {
        status.oledPage = template?.oled?.slots.first { $0.id == slot }?.page
        status.oledSlot = nil
    }

    private var calibrationStorageID: String? {
        if let key = storageKey, !key.canonicalID.isEmpty { return key.canonicalID }
        return template?.id
    }

    var slotCalibrations: [String: DisplaySlotCalibration] {
        let saved = mirror?.oledSlotCalibrations ?? [:]
        guard demo || storageKey == nil || storageKey?.confidence == .readOnlyUnidentified,
              let id = calibrationStorageID, let local = localSlotCalibrations[id] else { return saved }
        return saved.merging(local) { current, _ in current }
    }

    func setSlotCalibration(_ value: DisplaySlotCalibration?, for slot: String) async throws {
        guard let id = calibrationStorageID, let spec = template?.oled, spec.kind != .dotMatrix,
              spec.slots.contains(where: { $0.id == slot }) else { return }
        if !demo, let key = storageKey, key.confidence != .readOnlyUnidentified {
            let selected = selection
            let saved = try await store.update(key: key) { $0.oledSlotCalibrations[slot] = value }
            guard selection == selected, storageKey == key else { return }
            if mirror == nil { mirror = saved }
            else { mirror?.oledSlotCalibrations = saved.oledSlotCalibrations }
        } else {
            localSlotCalibrations[id, default: [:]][slot] = value
            mirror?.oledSlotCalibrations[slot] = value
        }
    }

    func uploadedTiming(_ slot: String) -> OledSlotUploadTiming? {
        guard !interruptedSlots.contains(slot) else { return nil }
        if let timing = mirror?.oledSlotTimings[slot] { return timing }
        // Older mirrors only recorded a receipt. Reconstruct timing only while it still matches.
        guard isOledSynced(slot), let asset = assignedAsset(slot), let spec = template?.oled else { return nil }
        return OledSlotUploadTiming(delays: asset.timeline(for: spec).map(\.delayMs))
    }

    func uploadedCycleMs(_ slot: String) -> Int? {
        guard let timing = uploadedTiming(slot), timing.frameCount > 1 else { return nil }
        let ms = timing.playbackMs(calibration: slotCalibrations[slot])
        return ms > 0 ? ms : nil
    }

    func calibratedSlot(for asset: OledAssetSummary) -> String? {
        guard let spec = template?.oled, spec.kind != .dotMatrix else { return nil }
        let matches = spec.slots.map(\.id).filter { assignedAsset($0)?.id == asset.id }
        let slot = oledPreviewSlot.flatMap { matches.contains($0) ? $0 : nil } ?? (matches.count == 1 ? matches.first : nil)
        return slot.flatMap { slotCalibrations[$0] == nil ? nil : $0 }
    }

    var displayPreferenceKey: String? {
        guard let id = template?.id else { return nil }
        if demo || (storageKey == nil && device is SimulatedDevice) { return "demo." + id }
        guard let key = storageKey, !key.canonicalID.isEmpty else { return nil }
        return id + "." + key.canonicalID
    }

    var dualSlotEnabled: Bool {
        guard let key = displayPreferenceKey else { return false }
        return dualSlotPreferences[key] ?? true
    }

    var rotation: SlotRotationSettings {
        get {
            guard let key = displayPreferenceKey, let saved = rotationPreferences[key],
                  SlotRotationSettings.intervals.contains(saved.seconds) else { return .init() }
            return saved
        }
        set {
            guard let key = displayPreferenceKey, !busy, !isUploading else { return }
            rotationPreferences[key] = newValue
            dualSlotRecoveryPending = false
            if dualSlotEnabled, let mode = configuredDualSlotMode { setInteraction(mode) }
            else if isInteractionActive || isRotating { setInteraction(nil) }
        }
    }

    var availableDualSlotTriggers: [DualSlotInteractionEngine.Trigger] {
        template?.layout.resolvedKnobs.isEmpty != false ? [.typing, .enter, .screen] : [.typing, .enter, .screen, .knob]
    }

    var effectiveDualSlotTrigger: DualSlotInteractionEngine.Trigger {
        availableDualSlotTriggers.contains(dualSlotTrigger) ? dualSlotTrigger : .typing
    }

    var configuredDualSlotMode: DualSlotInteractionEngine.Mode? {
        guard let spec = template?.oled, capability((any OledSlots).self) != nil else { return nil }
        if rotation.selected {
            guard let pair = spec.dualSlotRoles(swapped: false),
                  isOledSynced(pair.idle), isOledSynced(pair.active) else { return nil }
            return .rotation(first: pair.idle, second: pair.active,
                             interval: .seconds(rotation.seconds), random: rotation.random)
        }
        guard let roles = spec.dualSlotRoles(swapped: dualSlotSwapped),
              capability((any KeyEventSource).self) != nil else { return nil }
        let options = DualSlotOptions(playbackMode: dualSlotPlaybackMode,
                                      cycleDuration: uploadedCycleMs(roles.active).map { .milliseconds($0) },
                                      finishCycleBeforeReturn: dualSlotFinishCycle, oneShotRetrigger: dualSlotOneShotRetrigger)
        return spec.dualSlotMode(durationSeconds: dualSlotDurationSeconds, trigger: effectiveDualSlotTrigger,
                                 swapped: dualSlotSwapped, options: options, synced: isOledSynced)
    }

    func setDualSlotEnabled(_ enabled: Bool) {
        guard let key = displayPreferenceKey, !busy, !isUploading else { return }
        dualSlotPreferences[key] = enabled
        if !enabled { dualSlotRecoveryPending = false }
        if enabled, let mode = configuredDualSlotMode { setInteraction(mode) }
        if !enabled, isInteractionActive || isRotating { setInteraction(nil) }
    }

    // Called inside activation or upload, which already owns the device operation.
    func restoreDualSlotIfReady() async {
        guard dualSlotEnabled, oledMode == nil, !isDirect, !sleeping, !quitting, !Task.isCancelled,
              interruptedSlots.isEmpty,
              let mode = configuredDualSlotMode, let device else { return }
        do { try await startInteraction(mode, on: device) }
        catch {
            if !scheduleDualSlotRecovery(after: error) { present(error) }
        }
    }

    // A sleeping keyboard can leave its USB receiver attached. No hotplug event
    // is guaranteed when the radio comes back.
    func scheduleDualSlotRecovery(after error: any Error) -> Bool {
        guard dualSlotEnabled, let failure = error as? TransportError else { return false }
        switch failure {
        case .nak, .disconnected, .timeout, .io:
            dualSlotRecoveryPending = true
            if !demo { startStatusPolling(choice: selection) }
            return true
        default: return false
        }
    }

    func retryDualSlotIfNeeded() {
        guard dualSlotRecoveryPending, dualSlotEnabled, !busy, hardwareActivity == .idle,
              let device, configuredDualSlotMode != nil else { return }
        perform {
            do {
                _ = try await device.readBasicStatus()
            } catch TransportError.nak {
                return
            } catch {
                // After a timeout the transport rejects further commands until reopened.
                if !self.demo { self.requestRescan() }
                return
            }
            self.dualSlotRecoveryPending = false
            await self.restoreDualSlotIfReady()
        }
    }

    func setInteraction(_ mode: DualSlotInteractionEngine.Mode?) {
        if case .rotation = mode, mode != configuredDualSlotMode {
            message = "请先同步两个槽位再开启轮播"
            return
        }
        if case let .dualSlot(active, idle, _, _, _, _) = mode,
           active == idle || !isOledSynced(active) || !isOledSynced(idle) {
            message = "请先为待机和触发画面分配并同步素材"
            return
        }
        perform(allowed: Self.switchable) { [self] in
            try await stopLiveModesForBoardWrite()
            guard let mode, let device = self.device else { return }
            try await flushPendingLiveEffect()
            guard !sleeping, !quitting else { return }
            do { try await startInteraction(mode, on: device) }
            catch {
                if case .spectrum = mode { throw error }
                if scheduleDualSlotRecovery(after: error) { return }
                throw error
            }
        }
    }

    private func startInteraction(_ mode: DualSlotInteractionEngine.Mode, on device: any KeyboardDevice) async throws {
        let token = UUID()
        self.interactionToken = token
        dualSlotRecoveryPending = false
        try await self.interaction.startReportingFailure(device: device, mode: mode, onLevels: { [weak self] values in
            Task { @MainActor [weak self] in
                if self?.interactionToken == token { self?.oledSpectrumLevels = values }
            }
        }, onSlot: { [weak self] slot in
            Task { @MainActor [weak self] in
                guard let self, interactionToken == token else { return }
                didDisplaySlot(slot)
            }
        }) { [weak self] error in
            Task { @MainActor in
                guard self?.interactionToken == token else { return }
                let reason = String(describing: error)
                StudioLogger.shared.log("oled.interactionFailed", ["error": reason])
                self?.oledMode = nil
                if case .spectrum = mode { self?.errorMessage = reason; return }
                if self?.scheduleDualSlotRecovery(after: error) == true { return }
                self?.errorMessage = reason
            }
        }
        self.oledMode = mode
        if case let .dualSlot(active, idle, duration, _, trigger, options) = mode {
            didDisplaySlot(idle)
            dualSlotTrigger = trigger
            let parts = duration.components
            dualSlotDurationSeconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
            dualSlotSwapped = active == template?.oled?.slots.first?.id
            dualSlotPlaybackMode = options.playbackMode
            dualSlotFinishCycle = options.finishCycleBeforeReturn
            dualSlotOneShotRetrigger = options.oneShotRetrigger
        }
        StudioLogger.shared.log("oled.interactionStarted", ["mode": isRotating ? "rotation" : isInteractionActive ? "dualSlot" : "spectrum"])
    }

    func stopInteraction() async throws {
        defer {
            dualSlotRecoveryPending = false
            oledMode = nil
            oledSpectrumLevels = []
            interactionToken = UUID()
        }
        try await interaction.stop()
    }

    func importMedia(_ url: URL, crop: OledCropMode) {
        importMedia([url], crop: crop)
    }

    func importMedia(_ urls: [URL], crop: OledCropMode, assigning slot: String? = nil,
                     reviewFiles: Bool = false, unavailable: Int = 0) {
        guard deletingAssetsTask == nil else { message = "请等删除完成后再导入"; return }
        guard importMediaTask == nil else { message = "正在导入屏幕素材"; return }
        guard !urls.isEmpty || unavailable > 0, let spec = template?.oled else { return }
        let selected = selection
        importMediaTask = Task { [weak self] in
            guard let self else { return }
            let access = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer {
                access.forEach { $0.stopAccessingSecurityScopedResource() }
                importMediaTask = nil
                importProgress = nil
            }
            var inputs = urls
            importProgress = "正在扫描素材…"
            do {
                let names = Set(displayAssets.map { $0.name.lowercased() })
                if let batch = try await OledFolderImport.scan(urls, slot: slot, reviewFiles: reviewFiles,
                                                              unavailable: unavailable, libraryNames: names) {
                    guard !Task.isCancelled, selection == selected,
                          let chosen = await folderImport.ask(batch),
                          !Task.isCancelled, selection == selected else { return }
                    let accepted = Set(chosen)
                    inputs = batch.files.compactMap { accepted.contains($0.url) ? $0.url : nil }
                    guard !inputs.isEmpty else { return }
                }
            } catch {
                if !Task.isCancelled { present(error) }
                return
            }

            let decoder = OledMediaDecoder()
            var failures: [URL: String] = [:]
            var videos = [OledVideoImportBatch.Video]()
            let candidates = inputs.filter(OledMediaDecoder.isVideo)
            for (index, url) in candidates.enumerated() {
                guard !Task.isCancelled, selection == selected else { return }
                importProgress = "正在读取视频 \(index + 1)/\(candidates.count)"
                do {
                    let metadata = try await decoder.probeVideo(url)
                    videos.append(.init(url: url, metadata: metadata))
                } catch { failures[url] = error.localizedDescription }
            }
            var fps = OledImportFPSChoice.auto
            var calibration: DisplaySlotCalibration?
            if !videos.isEmpty {
                let batch = OledVideoImportBatch(videos: videos, spec: spec, slot: slot,
                                                 calibrations: slotCalibrations, otherFiles: inputs.count - candidates.count)
                guard !Task.isCancelled, selection == selected, let settings = await videoImport.ask(batch) else { return }
                (fps, calibration) = settings
            }

            // Compare against the latest edits even when import starts during the save debounce.
            for task in recipeSaveTasks.values { await task.value }
            for task in pixelSaveTasks.values { await task.value }

            // Publish the new summaries together. Until then only this task owns their fresh IDs.
            let kind: DisplayAssetKind = spec.kind == .dotMatrix ? .pixelMatrix : .rasterMedia
            var saved = [OledAssetSummary]()
            var reused = 0
            var importedPairs = [OledAssetPair]()
            var namedMedia = [(name: String, id: String, directory: String)]()
            var preview: OledAssetSummary?
            for (index, url) in inputs.enumerated() {
                guard !Task.isCancelled, selection == selected else { break }
                if failures[url] != nil { continue }
                importProgress = "正在导入 \(index + 1)/\(inputs.count)"
                do {
                    let imported: [OledImportItem]
                    if url.pathExtension.lowercased() == OledAssetExchange.packageExtension {
                        let package = try await library.importMatrixPackage(from: url)
                        imported = package.items
                        importedPairs.append(contentsOf: package.pairs.map { row in
                            OledAssetPair(name: row.name, a: package.items[row.a].asset.id, b: package.items[row.b].asset.id)
                        })
                    } else {
                        let asset = try await decoder.decode(url, targetSpec: spec, crop: crop, videoFPS: fps,
                                                             calibration: calibration)
                        try Task.checkCancellation()
                        let item = try await library.importAsset(asset)
                        imported = [item]
                        if slot == nil, asset.assetKind == .rasterMedia {
                            namedMedia.append((url.deletingPathExtension().lastPathComponent, item.asset.id,
                                               url.deletingLastPathComponent().standardizedFileURL.path))
                        }
                    }
                    for item in imported {
                        if item.inserted { saved.append(item.asset) } else { reused += 1 }
                    }
                    if slot == nil || index == 0, let item = imported.first(where: { $0.asset.assetKind == kind }) {
                        preview = item.asset
                    }
                } catch { failures[url] = error.localizedDescription }
            }
            guard !Task.isCancelled, selection == selected else {
                var remaining = 0
                for item in saved {
                    do { try await library.delete(id: item.id) }
                    catch { remaining += 1 }
                }
                if remaining > 0 { errorMessage = "已取消导入，有 \(remaining) 个新素材未能清理" }
                return
            }
            if !saved.isEmpty {
                assets.append(contentsOf: saved)
                Task(priority: .utility) { [posters = self.posters, saved] in
                    await posters.prewarm(saved, spec: spec)
                }
            }
            let pairsAdded = addMatrixPairs(importedPairs + OledMatrixSelection.suggestions(namedMedia))
            if let preview, let slot {
                assignAsset(preview.id, to: slot)
                if oledPreviewSlot != slot, assignedAsset(slot)?.id == preview.id { previewOledSlot(slot) }
            } else if let preview {
                previewOledAsset(preview.id)
            }
            let summary = "已导入 \(saved.count) 个素材" + (reused > 0 ? "，复用 \(reused) 个重复素材" : "")
                + (pairsAdded > 0 ? "，建立 \(pairsAdded) 组配对" : "")
            if !failures.isEmpty {
                let details = inputs.lazy.compactMap { url in failures[url].map { "\(url.lastPathComponent) · \($0)" } }
                errorMessage = (["\(summary)，\(failures.count) 个文件失败"] + details.prefix(5)).joined(separator: "\n")
            } else if preview == nil && !saved.contains(where: { $0.assetKind == kind }) {
                message = summary + "，请切换到对应屏幕类型查看"
            } else {
                message = saved.count == 1 && reused == 0 && pairsAdded == 0 ? "已导入 \(saved[0].name)" : summary
            }
        }
    }

    func exportOledMedia(_ asset: OledAssetSummary, spec: OledSpec, scale: Int = 1) {
        let type: UTType = asset.timeline(for: spec).count > 1 ? .gif : .png
        exportOled(name: asset.name, type: type, items: [asset]) { items, url in
            try await self.library.exportMedia(items[0], spec: spec, scale: scale, to: url)
        }
    }

    func exportOledPackage(_ asset: OledAssetSummary? = nil) {
        if let asset {
            exportOled(name: asset.name, type: .oledPackage, items: [asset]) { items, url in
                try await self.library.exportPackage(items, to: url)
            }
        } else {
            exportMatrixPackage(oledAssetPairs, includeUnpaired: true)
        }
    }

    func exportSelectedAssets(_ ids: Set<String>) {
        let complete = oledAssetPairs.filter { ids.contains($0.a) && ids.contains($0.b) }
        exportMatrixPackage(complete, selectedIDs: ids)
    }

    func exportMatrixPackage(_ rows: [OledAssetPair], includeUnpaired: Bool = false, selectedIDs: Set<String>? = nil) {
        let selected = selectedIDs ?? Set(rows.flatMap { [$0.a, $0.b] })
        let items = includeUnpaired ? assets : assets.filter { selected.contains($0.id) }
        let index = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
        let pairs = rows.compactMap { row -> OledAssetExchange.Pair? in
            guard let a = index[row.a], let b = index[row.b] else { return nil }
            return .init(name: row.name, a: a, b: b)
        }
        guard pairs.count == rows.count else {
            message = "有配对缺少素材，请先修复或删除空行，再导出"
            return
        }
        exportOled(name: rows.count == 1 && !includeUnpaired && selectedIDs == nil ? rows[0].name : "Luthier 素材库",
                   type: .oledPackage, items: items) { items, url in
            try await self.library.exportPackage(items, pairs: pairs, to: url)
        }
    }

    private func exportOled(name: String, type: UTType, items: [OledAssetSummary],
                            write: @escaping ([OledAssetSummary], URL) async throws -> Void) {
        guard let window = NSApp.keyWindow, !items.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-") + "." + (type.preferredFilenameExtension ?? "")
        panel.prompt = "导出"
        Task {
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
            do {
                for item in items { await pixelSaveTasks[item.id]?.value }
                let current = try items.map { item in
                    guard unsavedPixels[item.id] == nil, let latest = assets.first(where: { $0.id == item.id }) else {
                        throw OledMediaError.invalidAsset
                    }
                    return latest
                }
                try await write(current, url)
                message = "已导出 \(url.lastPathComponent)"
            } catch { present(error) }
        }
    }

    func syncOledSlots(_ items: [(slot: String, asset: OledAssetSummary)], showAfterSync: Bool = true) {
        guard let spec = template?.oled else { return }
        startOledSync(items.map { ($0.slot, OledPlaybackPlan([$0.asset], spec: spec)) }, showAfterSync: showAfterSync)
    }

    // Only the ROG OLED path currently has the combination of upload, display readback,
    // and explicit flash commit that this operation needs. Those ACKs do not prove cold boot.
    var boardDefaultOledSlot: String? {
        guard let spec = template?.oled, spec.kind == .oled, template?.driver == "asus.rog.v1",
              capability((any OledSlots).self) != nil, capability((any FlashCommit).self) != nil else { return nil }
        return spec.dualSlotRoles(swapped: dualSlotSwapped)?.idle ?? spec.slots.first?.id
    }

    var oledCurrentDisplayDescription: String {
        if isSpectrumActive { return "频谱" }
        if let preset = activeNativePreset { return "内置 #\(preset)" }
        guard let slot = activeOledSlot else { return "未确认" }
        let role = playbackRoleTitle(slot)
        guard !interruptedSlots.contains(slot) else { return "\(role) · 同步中断" }
        guard let receipt = mirror?.oledReceipts[slot] else { return "\(role) · 内容未确认" }
        if receipt.assetID.hasPrefix(OledPlaybackPlan.receiptPrefix) { return "\(role) · 最近同步为播放队列" }
        guard let asset = displayAssets.first(where: { $0.id == receipt.assetID }) else { return "\(role) · 素材名未确认" }
        return "\(role) · 最近同步 \(asset.name)"
    }

    var oledBoardStartupDescription: String {
        guard let last = lastOledBoardDefault, !demo, last.device == selection,
              last.profile == status.activeProfile, last.slot == boardDefaultOledSlot,
              !interruptedSlots.contains(last.slot) else { return "板载默认：未确认" }
        return "板载默认：\(last.name)（已提交，开机未验证）"
    }

    /// "Use now" is a volatile slot synchronization. It never commits a Profile to flash.
    func useOledAssetNow(_ asset: OledAssetSummary, slot: String) {
        guard canApplyMatrix, !matrixRotating, matrixRotationTask == nil,
              !interruptedSlots.contains(slot),
              let roles = matrixSlots, [roles.a, roles.b].contains(slot),
              let live = displayAssets.first(where: { $0.id == asset.id && $0.receipt.matches(asset.receipt) }),
              matrixEligibleAssets([live.id]).contains(live.id) else {
            message = "暂时无法换片，请检查设备连接、轮播或中断状态"
            return
        }
        slotAssignments[slot] = live.id
        syncOledSlots([(slot, live)])
    }

    func boardDefaultBlocker(_ asset: OledAssetSummary) -> String? {
        guard boardDefaultOledSlot != nil, displayPreferenceKey != nil else { return "当前键盘不支持此操作" }
        guard interruptedSlots.isEmpty else { return "请先恢复中断的 OLED 槽位" }
        guard canWriteHardware, !sleeping, !quitting else { return "请等待当前设备操作完成" }
        guard !matrixRotating, matrixRotationTask == nil, !isInteractionActive, !isRotating,
              !isSpectrumActive else { return "请先停止正在运行的定时换片、双槽播放或频谱" }
        guard !isBoardDirty else { return "当前 Profile 有未保存的改动，请先单独保存或放弃" }
        guard activeProfile != nil else { return "请先等键盘读取当前 Profile" }
        guard let spec = template?.oled, let current = displayAssets.first(where: { $0.id == asset.id }),
              current.receipt.matches(asset.receipt), unsavedPixels[asset.id] == nil,
              recipeSaveTasks[asset.id] == nil else { return "请先完成素材保存" }
        let plan = OledPlaybackPlan([current], spec: spec)
        guard plan.receipt != nil, plan.excess == 0 else { return "素材无法同步或超出帧上限" }
        return nil
    }

    func setBoardDefaultOled(_ asset: OledAssetSummary, slot: String, for deviceChoice: UUID?) {
        guard deviceChoice == selection, slot == boardDefaultOledSlot else {
            message = "键盘或待机槽已变更，请重新确认"
            return
        }
        if let reason = boardDefaultBlocker(asset) { message = reason; return }
        guard let spec = template?.oled else { return }
        lastOledBoardDefault = nil
        startOledSync([(slot, OledPlaybackPlan([asset], spec: spec))],
                     showAfterSync: true, settingBoardDefault: true)
    }

    func syncOledPlaylist() {
        guard let spec = template?.oled, canApplyRotation else { return }
        let basePlan = playbackPlan(for: spec)
        guard basePlan.excess == 0 else { message = "播放列表超出 \(basePlan.excess) 帧，请缩短动画或移除素材"; return }
        guard basePlan.receipt != nil else { message = "请先加入播放素材"; return }
        stopMatrixRotation()
        var list = oledPlaylist
        let plan: OledPlaybackPlan
        if list.random, basePlan.assets.count > 1 {
            var rng = SystemRandomNumberGenerator()
            let drawn = basePlan.assets.shuffled(using: &rng)
            list.lastSyncedAssetIDs = drawn.map(\.id)
            plan = OledPlaybackPlan(drawn, spec: spec, stillSeconds: list.stillSeconds)
        } else {
            list.lastSyncedAssetIDs = nil
            plan = basePlan
        }
        if list != oledPlaylist { oledPlaylist = list }
        startOledSync([(list.slot, plan)], showAfterSync: true, playingPlaylist: true)
    }

    func canResetInterruptedSlot(_ slot: String) -> Bool {
        interruptedSlots.contains(slot) && canWriteHardware && deletingAssetsTask == nil &&
            Self.switchable.contains(hardwareActivity) && capability((any OledSlots).self) != nil
    }

    private func interruptedRetryPlan(_ slot: String) -> (plan: OledPlaybackPlan, playlist: Bool)? {
        guard interruptedSlots.contains(slot), let spec = template?.oled,
              let attempt = mirror?.interruptedOledReceipts[slot] else { return nil }
        let playlist = attempt.assetID.hasPrefix(OledPlaybackPlan.receiptPrefix)
        let plan: OledPlaybackPlan
        if playlist {
            plan = syncedPlaybackPlan(for: spec, slot: slot)
        } else {
            guard let asset = displayAssets.first(where: { $0.id == attempt.assetID }) else { return nil }
            plan = OledPlaybackPlan([asset], spec: spec)
        }
        // This is a retry of the exact transfer, not authorization to apply newly edited content.
        // Older interrupted uploads without a journaled intent cannot safely use this action.
        guard let receipt = plan.receipt, receipt.matches(attempt),
              receipt.recipeRevision == attempt.recipeRevision else { return nil }
        return (plan, playlist)
    }

    func interruptedOledRetryName(_ slot: String) -> String? {
        guard let retry = interruptedRetryPlan(slot) else { return nil }
        if retry.playlist { return "\(playbackRoleTitle(slot))播放队列" }
        return retry.plan.assets.first?.name
    }

    func canRetryInterruptedSlot(_ slot: String) -> Bool {
        guard canResetInterruptedSlot(slot), let retry = interruptedRetryPlan(slot) else { return false }
        return !retry.plan.assets.contains { unsavedPixels[$0.id] != nil || recipeSaveTasks[$0.id] != nil }
    }

    func retryInterruptedSlot(_ slot: String) {
        guard canRetryInterruptedSlot(slot), let retry = interruptedRetryPlan(slot) else { return }
        stopMatrixRotation()
        startOledSync([(slot, retry.plan)], showAfterSync: false, playingPlaylist: retry.playlist, recovering: true)
    }

    func resetInterruptedSlot(_ slot: String) {
        guard canResetInterruptedSlot(slot) else { return }
        // A full one-frame transfer lets the driver clear its marker only after the final ACK.
        stopMatrixRotation()
        startOledSync([(slot, nil)], showAfterSync: false, recovering: true)
    }

    private func startOledSync(_ items: [(slot: String, plan: OledPlaybackPlan?)], showAfterSync: Bool,
                               playingPlaylist: Bool = false, recovering: Bool = false, settingBoardDefault: Bool = false) {
        guard deletingAssetsTask == nil else { message = "请等删除完成后再同步"; return }
        guard uploadTask == nil else { message = "正在同步，请先取消"; return }
        guard !items.isEmpty, admit(Self.switchable),
              let spec = template?.oled, let slots = capability((any OledSlots).self) else { return }
        let ordered = spec.slots.compactMap { slot in items.first { $0.slot == slot.id } }
        guard !ordered.isEmpty else { return }
        let requested = ordered.filter { item in
            // A local receipt cannot prove the payload survived a previous hardware power cycle.
            guard !settingBoardDefault, let plan = item.plan else { return true }
            return !hasUploadReceipt(for: plan, in: item.slot)
        }
        guard !requested.isEmpty else {
            currentOledSyncSlotIDs.removeAll()
            message = "画面与上次同步一致，已跳过上传"
            if showAfterSync, let last = ordered.last { showSlot(last.slot, playlist: playingPlaylist ? last.plan : nil) }
            return
        }
        guard !requested.flatMap({ $0.plan?.assets ?? [] }).contains(where: { unsavedPixels[$0.id] != nil }) else {
            message = "请等画板保存完成后再同步"
            return
        }
        let resumeInteraction = !settingBoardDefault && !recovering && !playingPlaylist &&
            (isInteractionActive || isRotating || showAfterSync)
        let originalProfile = activeProfile
        let targetDevice = device
        let flash = settingBoardDefault ? capability((any FlashCommit).self) : nil
        let previousPreset = activeNativePreset
        let previousSlot = activeOledSlot
        let previousPage = status.oledPage
        let selected = selection
        let token = UUID()
        uploadToken = token
        let requestedIDs = Set(requested.map(\.slot))
        if settingBoardDefault { message = nil }
        currentOledSyncSlotIDs = ordered.map(\.slot)
        let previous = syncJob?.items ?? []
        let next = ordered.map {
            OledSlotSyncItem(slotID: $0.slot, assetID: $0.plan?.receipt?.assetID ?? "",
                             assetName: ($0.plan?.assets.count ?? 0) > 1 ? "播放队列" : $0.plan?.assets.first?.name ?? "黑屏",
                             state: requestedIDs.contains($0.slot) ? .pending : .succeeded)
        }
        syncJob = OledSyncJob(id: token, items: previous.filter { prior in !next.contains { $0.id == prior.id } } + next)
        let poll = statusTask
        statusTask = nil
        poll?.cancel()
        uploadProgress = nil
        uploadTask = Task { [self] in
            await poll?.value
            var needsReopen = false
            do {
                try Task.checkCancellation()
                try await returnLighting()
                try await stopInteraction()
                var lastSynced: String?
                for (slot, plan) in requested {
                    try Task.checkCancellation()
                    updateSyncItem(slot, .uploading(.init(completedPackets: 0, totalPackets: 0, packetsPerSecond: 0), etaSeconds: nil))
                    do {
                        let animation: OledAnimation
                        if let plan {
                            for asset in plan.assets { await recipeSaveTasks[asset.id]?.value }
                            try Task.checkCancellation()
                            // A coalesced save may replace the provisional recipe revision.
                            let current = try plan.assets.map { asset in
                                let saved = assets.first { $0.id == asset.id } ?? asset
                                guard saved.receipt.matches(asset.receipt), unsavedPixels[asset.id] == nil,
                                      recipeSaveTasks[asset.id] == nil else { throw OledMediaError.invalidAsset }
                                return saved
                            }
                            let upload = current.count == 1 ? OledPlaybackPlan(current, spec: spec) : plan
                            if !settingBoardDefault, hasUploadReceipt(for: upload, in: slot) {
                                updateSyncItem(slot, .succeeded)
                                if playingPlaylist { lastSynced = slot; recordPlaylist(upload, slot: slot) }
                                continue
                            }
                            animation = try await library.animationForUpload(upload)
                        } else {
                            var black = [UInt8](repeating: 0, count: spec.width * spec.height * 4)
                            for i in stride(from: 3, to: black.count, by: 4) { black[i] = 255 }
                            animation = OledAnimation(frames: [OledFrame(rgba: black)])
                        }
                        try Task.checkCancellation()
                        guard uploadToken == token, selection == selected, !quitting, !sleeping else { throw CancellationError() }
                        try await slots.upload(animation, to: slot) { [weak self] progress in
                            Task { @MainActor [weak self] in
                                guard let self, uploadToken == token, case let .uploading(old, _) = syncState(slot),
                                      progress.completedPackets >= old.completedPackets else { return }
                                let eta = progress.packetsPerSecond > 0
                                    ? Double(progress.totalPackets - progress.completedPackets) / progress.packetsPerSecond : nil
                                uploadProgress = progress
                                updateSyncItem(slot, .uploading(progress, etaSeconds: eta))
                            }
                        }
                        // Keep each acknowledged side independent of the next side and of readback.
                        // The entire transfer is successful only after the driver has committed its journal.
                        guard uploadToken == token, selection == selected else { throw CancellationError() }
                        await refreshMirror()
                        guard uploadToken == token, selection == selected else { throw CancellationError() }
                        if let plan {
                            if playingPlaylist {
                                recordPlaylist(plan, slot: slot)
                            } else if recovering, let assetID = animation.receipt?.assetID {
                                slotAssignments[slot] = assetID
                                if oledPreviewSlot == slot { previewOledSlot(slot) }
                            }
                        }
                        lastSynced = slot
                        updateSyncItem(slot, .succeeded)
                        if plan == nil { message = "\(playbackRoleTitle(slot))已重置为黑屏，本地素材已保留" }
                    } catch is CancellationError {
                        updateSyncItem(slot, .cancelled)
                        throw CancellationError()
                    } catch {
                        needsReopen = Self.oledTransportMustReopen(after: error)
                        StudioLogger.shared.log("oled.uploadFailed", ["slot": slot, "error": String(describing: error)])
                        updateSyncItem(slot, .failed(error.localizedDescription))
                        message = "\(playbackRoleTitle(slot))同步失败 · \(error.localizedDescription)"
                        // A failed transfer can leave the device in an unknown state.
                        // Do not risk the other copy or issue a playback command.
                        for item in next where syncState(item.id) == .pending { updateSyncItem(item.id, .cancelled) }
                        lastSynced = nil
                        break
                    }
                }
                try Task.checkCancellation()
                if let lastSynced, selected == selection, !quitting, !sleeping,
                   !recovering, interruptedSlots.isEmpty {
                    // Upload itself can start playback. Restore a known prior display when opted out.
                    do {
                        if showAfterSync {
                            try await slots.showSlot(lastSynced)
                            didDisplaySlot(lastSynced)
                            if settingBoardDefault {
                                try Task.checkCancellation()
                                guard let asset = ordered.first?.plan?.assets.first,
                                      let slot = spec.slots.first(where: { $0.id == lastSynced }),
                                      let targetDevice, let flash, let originalProfile else {
                                    throw DeviceError.invalidArgument("无法核对当前板载 Profile")
                                }
                                let reported = try await targetDevice.readStatus()
                                try Task.checkCancellation()
                                guard uploadToken == token, selected == selection, !sleeping, !quitting,
                                      interruptedSlots.isEmpty,
                                      reported.activeProfile == originalProfile,
                                      reported.oledPage == slot.page,
                                      slot.page != slots.nativePage || spec.nativePresets == 0 ||
                                        reported.oledSlot.map({ Int($0) >= spec.nativePresets }) == true else {
                                    throw DeviceError.invalidArgument("设备未确认待机画面或 Profile 已变更")
                                }
                                // The slot currently on the board is known, even if the flash ACK is lost.
                                slotAssignments[lastSynced] = asset.id
                                previewOledSlot(lastSynced)
                                do {
                                    try await flash.commitToFlash()
                                    guard uploadToken == token, selected == selection else { return }
                                    if let key = displayPreferenceKey { dualSlotPreferences[key] = false }
                                    dualSlotRecoveryPending = false
                                    if let selected, !demo {
                                        lastOledBoardDefault = (selected, originalProfile, lastSynced, asset.name)
                                    }
                                    message = demo ? "演示已保存「\(asset.name)」" :
                                        "键盘已确认保存「\(asset.name)」· 请断电重开验证默认画面"
                                } catch {
                                    needsReopen = Self.oledTransportMustReopen(after: error)
                                    message = "画面已显示，板载保存未确认 · \(error.localizedDescription)"
                                }
                            } else if !playingPlaylist { previewOledSlot(lastSynced) }
                        } else if let previousPreset {
                            try await slots.showNativePreset(UInt8(previousPreset))
                        } else if let previousSlot, previousSlot != lastSynced {
                            try await slots.showSlot(previousSlot)
                        } else if let previousPage, previousSlot == nil {
                            try await slots.showOledPage(previousPage)
                        }
                    } catch is CancellationError {
                        // Acknowledged transfers remain successful even if subsequent display is cancelled.
                        if settingBoardDefault { message = "板载默认设置已取消，未提交闪存" }
                    } catch {
                        needsReopen = Self.oledTransportMustReopen(after: error)
                        StudioLogger.shared.log("oled.displayAfterSyncFailed", ["error": String(describing: error)])
                        message = settingBoardDefault ? "未写入闪存 · \(error.localizedDescription)" :
                            "画面已同步，但切换显示失败 · \(error.localizedDescription)"
                    }
                }
            } catch is CancellationError {
                for item in next where syncState(item.id) == .pending { updateSyncItem(item.id, .cancelled) }
                message = "OLED 同步已取消"
            } catch {
                needsReopen = Self.oledTransportMustReopen(after: error)
                StudioLogger.shared.log("oled.syncFailed", ["error": String(describing: error)])
                for item in next where syncState(item.id) == .pending {
                    updateSyncItem(item.id, .failed(error.localizedDescription))
                }
                showBusy(error.localizedDescription)
            }
            guard uploadToken == token, selected == selection else { return }
            await refreshMirror()
            guard uploadToken == token, selected == selection else { return }
            if playingPlaylist, !recovering, selected == selection,
               let item = next.first, interruptedSlots.contains(item.id) {
                slotAssignments[item.id] = item.assetID
                if oledPreviewSlot == item.id { oledPreviewSlot = nil }
            }
            let finished = requested.allSatisfy { syncState($0.slot) == .succeeded }
            // No additional HID traffic after partial transfer or in a cancelled/replaced session.
            if !recovering, finished, !needsReopen, interruptedSlots.isEmpty,
               !Task.isCancelled, !sleeping, !quitting {
                await refreshStatus()
                if resumeInteraction { await restoreDualSlotIfReady() }
            }
            guard uploadToken == token else { return }
            uploadToken = UUID()
            uploadTask = nil
            if selected == selection, !quitting, !sleeping {
                if needsReopen, !demo {
                    // HID deliberately rejects commands on an unsynchronized endpoint. Rebind; do not replay a write.
                    message = (message ?? "同步未完成") + "。正在重连，请在连接恢复后手动操作。"
                    requestRescan()
                } else {
                    startStatusPolling(choice: selected)
                }
            }
        }
    }

    private static func oledTransportMustReopen(after error: any Error) -> Bool {
        guard let error = error as? TransportError else { return false }
        switch error {
        case .timeout, .disconnected, .io: return true
        default: return false
        }
    }

    private func syncState(_ slot: String) -> OledSlotSyncItem.State? {
        syncJob?.items.first { $0.slotID == slot }?.state
    }

    private func updateSyncItem(_ slot: String, _ state: OledSlotSyncItem.State) {
        if let index = syncJob?.items.firstIndex(where: { $0.slotID == slot }) { syncJob?.items[index].state = state }
    }

    func cancelUpload() { uploadTask?.cancel() }

    func changeOledSettings(_ action: @escaping @Sendable (any OledOverlays) async throws -> Void) {
        guard let overlays = capability((any OledOverlays).self) else { return }
        changeRAM { _ in try await action(overlays) }
    }

    func syncClock() {
        perform(allowed: Self.switchable) {
            try await self.stopLiveModesForBoardWrite()
            await self.syncClock(on: self.device, manual: true)
        }
    }

    func syncClock(on device: (any KeyboardDevice)?, manual: Bool = false) async {
        guard let clock = device?.capability((any OledOverlays).self) else { return }
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second],
                                                                            from: .now)
        guard let year = components.year, let month = components.month, let day = components.day,
              let hour = components.hour, let minute = components.minute, let second = components.second else { return }
        do {
            try await clock.setOledClock(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
            if manual { message = "OLED 时间已同步" }
        } catch is CancellationError {
            return
        } catch {
            StudioLogger.shared.log("oled.clockFailed", ["error": String(describing: error)])
            if manual { present(error) }
            else { appendEvent("OLED 自动对时：\(error.localizedDescription)") }
        }
    }

    func previewOledAsset(_ id: String) {
        guard let asset = displayAssets.first(where: { $0.id == id }) else { return }
        selectedOledAssetID = id
        loadPixelAsset(asset)
        oledPreviewSlot = nil
    }

    func previewOledSlot(_ slot: String) {
        guard let asset = assignedAsset(slot) else { message = "请先为该槽位分配素材"; return }
        oledPreviewSlot = slot
        selectedOledAssetID = asset.id
        loadPixelAsset(asset)
    }

    func cycleOledSlot() {
        guard let slots = template?.oled?.slots.filter({ assignedAsset($0.id) != nil }), !slots.isEmpty else { return }
        let current = oledPreviewSlot ?? activeOledSlot
        let index = slots.firstIndex { $0.id == current }.map { ($0 + 1) % slots.count } ?? 0
        let slot = slots[index].id
        previewOledSlot(slot)
    }

    func assignAsset(_ id: String, to slot: String) {
        guard !isUploading, let template, template.oled?.slots.contains(where: { $0.id == slot }) == true,
              assets.contains(where: { $0.id == id }) else { return }
        stopMatrixRotation()
        slotAssignments[slot] = id
        if isRotating, !isOledSynced(slot) { setInteraction(nil) }
        if oledPreviewSlot == slot { previewOledSlot(slot) }
    }

    func unassignOledSlot(_ slot: String) {
        guard !isUploading, slotAssignments[slot] != nil else { return }
        var stop = activeOledSlot == slot || isRotating
        if case let .dualSlot(active, idle, _, _, _, _) = oledMode {
            stop = stop || slot == active || slot == idle
        }
        if stop && oledMode != nil {
            guard !busy else { showBusy(); return }
            setInteraction(nil)
        }
        stopMatrixRotation()
        slotAssignments[slot] = nil
        if stop || oledPreviewSlot == slot { oledPreviewSlot = nil }
    }

    var actionableOledSlots: [String] {
        guard let spec = template?.oled else { return [] }
        return spec.slots.map(\.id).filter { id in
            guard assignedAsset(id) != nil else { return false }
            if case .uploading = syncState(id) { return false }
            if isUploading, syncState(id) == .succeeded { return false }
            return !isOledSynced(id)
        }
    }

    func assignedAsset(_ slot: String) -> OledAssetSummary? {
        guard let id = slotAssignments[slot] else { return nil }
        return assets.first { $0.id == id }
    }

    func isOledSynced(_ slot: String) -> Bool {
        if let asset = assignedAsset(slot) { return hasUploadReceipt(for: asset, in: slot) }
        guard isPlaylistSlot(slot), slotAssignments[slot] == mirror?.oledReceipts[slot]?.assetID,
              let spec = template?.oled else { return false }
        return hasUploadReceipt(for: syncedPlaybackPlan(for: spec, slot: slot), in: slot)
    }

    private func hasUploadReceipt(for asset: OledAssetSummary, in slot: String) -> Bool {
        guard !interruptedSlots.contains(slot), unsavedPixels[asset.id] == nil,
              recipeSaveTasks[asset.id] == nil else { return false }
        return mirror?.oledReceipts[slot]?.matches(asset.receipt) == true
    }

    func editRecipe(_ recipe: OledRecipe, for id: String) {
        guard let index = assets.firstIndex(where: { $0.id == id }), assets[index].recipe != recipe else { return }
        guard assets[index].recipeRevision < .max else { present(OledMediaError.invalidAsset); return }
        pauseRotationIfAssigned(id)
        assets[index].recipe = recipe
        // Until the first pixel save creates the manifest there is no recipe file to update.
        if assets[index].contentRevision == 0, let draft = unsavedPixels[id] {
            schedulePixelSave(draft)
            return
        }
        assets[index].recipeRevision += 1
        let requested = assets[index].recipeRevision
        let previous = recipeSaveTasks[id]
        let raster = assets[index].assetKind == .rasterMedia
        if raster { previous?.cancel() }
        let token = UUID()
        recipeSaveTokens[id] = token
        recipeSaveTasks[id] = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                if recipeSaveTokens[id] == token {
                    recipeSaveTasks[id] = nil
                    recipeSaveTokens[id] = nil
                }
            }
            guard !Task.isCancelled else { return }
            do {
                if raster { try await Task.sleep(for: .milliseconds(120)) }
                let saved = try await library.saveRecipe(recipe, for: id)
                if recipeSaveTokens[id] == token,
                   let index = assets.firstIndex(where: { $0.id == id && $0.recipeRevision == requested }) {
                    assets[index].recipeRevision = saved.recipeRevision
                }
            } catch {
                guard !Task.isCancelled, recipeSaveTokens[id] == token else { return }
                if let saved = try? await library.summaries().first(where: { $0.id == id }),
                   let index = assets.firstIndex(where: { $0.id == id && $0.recipeRevision == requested }) {
                    assets[index].recipe = saved.recipe
                    assets[index].recipeRevision = saved.recipeRevision
                }
                present(error)
            }
        }
    }

    func renameAsset(_ id: String, to name: String) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                await pixelSaveTasks[id]?.value
                try await library.rename(id, to: title)
                if pixelEditor?.id == id { pixelEditor?.name = title }
                unsavedPixels[id]?.name = title
                if let index = assets.firstIndex(where: { $0.id == id }) { assets[index].name = title }
            } catch { present(error) }
        }
    }

    private func pauseRotationIfAssigned(_ id: String) {
        guard isRotating else { return }
        let inPlaylist = slotAssignments.keys.contains { isPlaylistSlot($0) && playlist(for: $0).assetIDs.contains(id) }
        if slotAssignments.values.contains(id) || inPlaylist { setInteraction(nil) }
    }

    var canDeleteAssets: Bool {
        deletingAssetsTask == nil && importMediaTask == nil && !isUploading && !busy
            && pixelSaveTasks.isEmpty && recipeSaveTasks.isEmpty
    }

    func deleteAsset(_ id: String) {
        deleteAssets([id])
    }

    /// Serialize repository changes. Publish one cleanup for the successful subset only.
    func deleteAssets(_ ids: Set<String>) {
        guard canDeleteAssets else { message = "请等保存、导入或同步完成后再删除"; return }
        let targets = assets.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        if let plan = matrixRotationSettings, !ids.isDisjoint(with: rotationAssetIDs(for: plan)) {
            stopMatrixRotation()
        }
        deletingAssetsTask = Task {
            defer { deletingAssetsTask = nil }
            var removed = Set<String>()
            var failures: [String] = []
            for asset in targets {
                do {
                    if asset.contentRevision != 0 { try await library.delete(id: asset.id) }
                    removed.insert(asset.id)
                } catch {
                    failures.append("\(asset.name)：\(error.localizedDescription)")
                }
            }
            if !removed.isEmpty { removeDeletedReferences(removed) }
            let summary = "已删除 \(removed.count) 个本地素材"
            if failures.isEmpty {
                message = summary
            } else {
                errorMessage = (["\(summary)，\(failures.count) 个删除失败"] + failures.prefix(3)).joined(separator: "\n")
            }
        }
    }

    private func removeDeletedReferences(_ removed: Set<String>) {
        if isRotating {
            let inPlaylist = slotAssignments.keys.contains {
                isPlaylistSlot($0) && !removed.isDisjoint(with: playlist(for: $0).assetIDs)
            }
            if inPlaylist || !removed.isDisjoint(with: slotAssignments.values) { setInteraction(nil) }
        }
        if let editor = pixelEditor, removed.contains(editor.id) { endPixelEditing() }
        for id in removed { unsavedPixels[id] = nil }
        if let selectedOledAssetID, removed.contains(selectedOledAssetID) {
            self.selectedOledAssetID = nil
            oledPreviewSlot = nil
        }
        // Keep groups repairable and leave actual device receipts untouched.
        assets.removeAll { removed.contains($0.id) }
        oledPlaylists = oledPlaylists.mapValues { playlist in
            var updated = playlist
            updated.assetIDs.removeAll { removed.contains($0) }
            if updated.assetIDs != playlist.assetIDs { updated.lastSyncedAssetIDs = nil }
            return updated
        }
        oledAssignments = oledAssignments.mapValues { $0.filter { !removed.contains($0.value) } }
        if template?.oled?.kind == .dotMatrix, selectedOledAssetID == nil, let next = displayAssets.first {
            previewOledAsset(next.id)
        }
    }
}

extension UTType {
    static let oledPackage = UTType(filenameExtension: OledAssetExchange.packageExtension, conformingTo: .data) ?? .data
    static let oledMedia: [UTType] = [.image, .movie, .oledPackage]
        + ["apng", "webm"].compactMap { UTType(filenameExtension: $0) }
}

extension DisplayKind {
    var title: String {
        switch self {
        case .dotMatrix: "点阵屏"
        case .oled: "OLED 屏幕"
        case .tft: "屏幕"
        }
    }
}

enum PixelTool: String, CaseIterable {
    case brush = "画笔", eraser = "橡皮", fill = "油漆桶", picker = "吸管"
}

struct PixelEditor {
    var id: String
    var name: String
    let width: Int
    let height: Int
    var frames: [OledFrame]
    var index = 0
    var frame: OledFrame { frames[index] }
    var isPreset: Bool { OledAssetRepository.dotMatrixBuiltIns.contains { $0.id == id } }
    var revision = UUID()

    // Array snapshots share unchanged frames and pixel buffers. Identity, asset
    // name and save revisions must never roll back (especially on a preset copy).
    private struct Snapshot {
        let frames: [OledFrame]
        let index: Int
    }
    private struct Edit {
        let stroke: UUID?
        let before: Snapshot
        var after: Snapshot
    }
    private var history: [Edit] = []
    private var future: [Edit] = []
    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    private var snapshot: Snapshot { Snapshot(frames: frames, index: index) }

    init(id: String, name: String, width: Int, height: Int, frames: [OledFrame]) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.frames = frames
    }

    fileprivate mutating func record(before: PixelEditor, stroke: UUID?) {
        if let stroke, history.last?.stroke == stroke {
            history[history.count - 1].after = snapshot
        } else {
            if history.count >= 100 { history.removeFirst() }
            history.append(Edit(stroke: stroke, before: before.snapshot, after: snapshot))
        }
        future.removeAll()
    }

    fileprivate mutating func restore(redo: Bool) -> Bool {
        guard let edit = redo ? future.popLast() : history.popLast() else { return false }
        if redo { history.append(edit) } else { future.append(edit) }
        // Browsing or playback between edits must not change the redo selection.
        let target = redo ? edit.after : edit.before
        frames = target.frames
        index = target.index
        return true
    }

    func pixelOffset(x: Int, y: Int) -> Int? {
        guard (0..<width).contains(x), (0..<height).contains(y) else { return nil }
        return (y * width + x) * 4
    }

    fileprivate mutating func replacePixels(_ pixels: [UInt8]) {
        frames[index] = OledFrame(rgba: pixels, delayMs: frame.delayMs)
    }

    fileprivate mutating func fill(from start: Int, color: RGB) -> Bool {
        var pixels = frame.rgba
        let target = pixels[start..<(start + 4)]
        let replacement = [color.red, color.green, color.blue, UInt8.max]
        guard !target.elementsEqual(replacement) else { return false }
        // Mark cells when enqueuing so each connected pixel is visited once.
        var pending = [Int]()
        func visit(_ offset: Int) {
            let range = offset..<(offset + 4)
            guard pixels[range].elementsEqual(target) else { return }
            pixels.replaceSubrange(range, with: replacement)
            pending.append(offset)
        }
        visit(start)
        let row = width * 4
        while let offset = pending.popLast() {
            if offset % row > 0 { visit(offset - 4) }
            if offset % row < row - 4 { visit(offset + 4) }
            if offset >= row { visit(offset - row) }
            if offset < pixels.count - row { visit(offset + row) }
        }
        replacePixels(pixels)
        return true
    }
}

@MainActor
extension StudioModel {
    var displayTitle: String { template?.oled?.kind.title ?? "屏幕" }

    func endPixelEditing() {
        pixelLoadTask?.cancel()
        pixelLoadTask = nil
        pixelEditor = nil
        oledPreview.matrixFrame = nil
    }
}

@MainActor
extension StudioModel {
    var pixelSaveFailed: Bool {
        guard let id = pixelEditor?.id else { return false }
        return unsavedPixels[id] != nil && pixelSaveTasks[id] == nil
    }

    var pixelSaveStatus: String {
        if pixelSaveFailed { return "本地保存失败，画板仍保留更改" }
        if let id = pixelEditor?.id, pixelSaveTasks[id] != nil { return "正在保存画板…" }
        return "已保存到本机"
    }

    func retryPixelSave() {
        guard let editor = pixelEditor, pixelSaveFailed else { return }
        schedulePixelSave(editor)
    }

    private func loadPixelAsset(_ asset: OledAssetSummary) {
        guard let spec = template?.oled, spec.kind == .dotMatrix, asset.assetKind == .pixelMatrix else { return }
        // Previewing the slot after a sync should keep this editing session.
        if let editor = pixelEditor, editor.id == asset.id {
            selectPixelFrame(editor.index)
            return
        }
        endPixelEditing()
        oledPreview.error = nil
        oledPreview.playing = false
        if let draft = unsavedPixels[asset.id] {
            pixelEditor = draft
            oledPreview.matrixFrame = draft.frame
            return
        }
        let session = selection
        pixelLoadTask = Task { [weak self, library] in
            do {
                let frames = try await library.frames(assetID: asset.id, revision: asset.contentRevision, spec: spec)
                guard let self, !Task.isCancelled, selection == session, selectedOledAssetID == asset.id else { return }
                guard let first = frames.first else { throw OledMediaError.invalidAsset }
                pixelEditor = PixelEditor(id: asset.id, name: asset.name, width: spec.width,
                                          height: spec.height, frames: frames)
                oledPreview.matrixFrame = first
            } catch {
                if !Task.isCancelled { self?.oledPreview.error = "载入画板失败，请重新选择素材" }
            }
        }
    }

    func createPixelAsset() {
        guard let spec = template?.oled, spec.kind == .dotMatrix, spec.width <= Int.max / spec.height / 4 else { return }
        let blank = OledFrame(rgba: Self.blankPixels(width: spec.width, height: spec.height),
                              delayMs: max(spec.minFrameMs, 100))
        let editor = PixelEditor(id: UUID().uuidString, name: "新建点阵画", width: spec.width,
                                 height: spec.height, frames: [blank])
        endPixelEditing()
        updatePixels(editor)
    }

    private static func blankPixels(width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for alpha in stride(from: 3, to: pixels.count, by: 4) { pixels[alpha] = .max }
        return pixels
    }

    func selectPixelFrame(_ index: Int) {
        guard let editor = pixelEditor, editor.frames.indices.contains(index) else { return }
        oledPreview.playing = false
        pixelEditor?.index = index
        oledPreview.matrixFrame = editor.frames[index]
    }

    func playPixelFrames() async {
        guard let spec = template?.oled, spec.kind == .dotMatrix else { return }
        while oledPreview.playing, let editor = pixelEditor, editor.frames.count > 1 {
            do { try await Task.sleep(for: .milliseconds(max(spec.minFrameMs, editor.frame.delayMs))) }
            catch { return }
            guard !Task.isCancelled, oledPreview.playing, editor.revision == pixelEditor?.revision else { return }
            let next = (editor.index + 1) % editor.frames.count
            pixelEditor?.index = next
            oledPreview.matrixFrame = editor.frames[next]
        }
    }

    func applyPixelTool(x: Int, y: Int, stroke: UUID? = nil) {
        guard var editor = pixelEditor, let offset = editor.pixelOffset(x: x, y: y) else { return }
        // Even a matching pixel or a non-mutating sample freezes playback.
        oledPreview.playing = false
        switch pixelTool {
        case .brush, .eraser:
            paintPixel(x: x, y: y, color: pixelTool == .eraser ? RGB(0, 0, 0) : pixelColor, stroke: stroke)
        case .fill:
            guard editor.fill(from: offset, color: pixelColor) else { return }
            commitPixelEdit(editor)
        case .picker:
            let pixels = editor.frame.rgba
            pixelColor = RGB(pixels[offset], pixels[offset + 1], pixels[offset + 2])
            pixelTool = .brush
        }
    }

    func paintPixel(x: Int, y: Int, color: RGB, stroke: UUID? = nil) {
        guard var editor = pixelEditor, let offset = editor.pixelOffset(x: x, y: y) else { return }
        var pixels = editor.frame.rgba
        let rgba = [color.red, color.green, color.blue, UInt8.max]
        guard !pixels[offset..<(offset + 4)].elementsEqual(rgba) else { return }
        pixels.replaceSubrange(offset..<(offset + 4), with: rgba)
        editor.replacePixels(pixels)
        commitPixelEdit(editor, stroke: stroke)
    }

    func mirrorPixelFrame() {
        guard var editor = pixelEditor else { return }
        var pixels = editor.frame.rgba
        for y in 0..<editor.height {
            for x in 0..<(editor.width / 2) {
                let left = (y * editor.width + x) * 4
                let right = (y * editor.width + editor.width - 1 - x) * 4
                for channel in 0..<4 { pixels.swapAt(left + channel, right + channel) }
            }
        }
        guard pixels != editor.frame.rgba else { return }
        editor.replacePixels(pixels)
        commitPixelEdit(editor)
    }

    func clearPixelFrame() {
        guard var editor = pixelEditor else { return }
        let blank = Self.blankPixels(width: editor.width, height: editor.height)
        guard editor.frame.rgba != blank else { return }
        editor.replacePixels(blank)
        commitPixelEdit(editor)
    }

    func addPixelFrame(duplicate: Bool = false) {
        guard var editor = pixelEditor, let spec = template?.oled, editor.frames.count < spec.maxFrames else { return }
        let next = duplicate ? editor.frame : OledFrame(rgba: Self.blankPixels(width: editor.width, height: editor.height),
                                                        delayMs: editor.frame.delayMs)
        editor.frames.insert(next, at: editor.index + 1)
        editor.index += 1
        commitPixelEdit(editor)
    }

    func duplicatePixelFrame() { addPixelFrame(duplicate: true) }

    func movePixelFrame(to index: Int) {
        guard var editor = pixelEditor, editor.frames.indices.contains(index), editor.index != index else { return }
        let frame = editor.frames.remove(at: editor.index)
        editor.frames.insert(frame, at: index)
        editor.index = index
        commitPixelEdit(editor)
    }

    func deletePixelFrame() {
        guard var editor = pixelEditor, editor.frames.count > 1 else { return }
        editor.frames.remove(at: editor.index)
        editor.index = min(editor.index, editor.frames.count - 1)
        commitPixelEdit(editor)
    }

    func setPixelDuration(_ ms: Int) {
        guard var editor = pixelEditor, let spec = template?.oled, ms != editor.frame.delayMs,
              (spec.minFrameMs...Int(UInt16.max)).contains(ms) else { return }
        editor.frames[editor.index] = OledFrame(rgba: editor.frame.rgba, delayMs: ms)
        commitPixelEdit(editor)
    }

    private func commitPixelEdit(_ value: PixelEditor, stroke: UUID? = nil) {
        guard let before = pixelEditor else { return }
        var editor = value
        editor.record(before: before, stroke: stroke)
        updatePixels(editor)
    }

    func undoPixelEdit() { restorePixelEdit(redo: false) }
    func redoPixelEdit() { restorePixelEdit(redo: true) }

    private func restorePixelEdit(redo: Bool) {
        guard var editor = pixelEditor, editor.restore(redo: redo) else { return }
        updatePixels(editor)
    }

    private func updatePixels(_ value: PixelEditor) {
        var editor = value
        if editor.isPreset {
            editor.id = UUID().uuidString
            editor.name += " 副本"
            oledPreviewSlot = nil
        }
        editor.revision = UUID()
        if !assets.contains(where: { $0.id == editor.id }) {
            // Revision zero belongs only to a new, unsaved local draft.
            assets.insert(.init(id: editor.id, name: editor.name, frameCount: editor.frames.count,
                                durationMs: editor.frames.reduce(0) { $0 + $1.delayMs }, contentRevision: 0,
                                width: editor.width, height: editor.height, assetKind: .pixelMatrix,
                                frameDelays: editor.frames.map(\.delayMs)), at: 0)
            oledPreviewSlot = nil
        }
        selectedOledAssetID = editor.id
        pixelEditor = editor
        oledPreview.playing = false
        oledPreview.error = nil
        oledPreview.matrixFrame = editor.frame
        schedulePixelSave(editor)
    }

    private func schedulePixelSave(_ editor: PixelEditor) {
        let id = editor.id
        unsavedPixels[id] = editor
        pixelSaveTasks[id]?.cancel()
        pixelSaveTasks[id] = Task { [weak self, library] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                await self?.recipeSaveTasks[id]?.value
                guard let self, !Task.isCancelled, let asset = assets.first(where: { $0.id == id }) else { return }
                var saved = try await library.savePixelFrames(id: id, name: editor.name, width: editor.width,
                                                             height: editor.height, frames: editor.frames, recipe: asset.recipe)
                guard !Task.isCancelled, unsavedPixels[id]?.revision == editor.revision,
                      let index = assets.firstIndex(where: { $0.id == id }) else { return }
                if assets[index].recipeRevision > saved.recipeRevision {
                    saved.recipe = assets[index].recipe
                    saved.recipeRevision = assets[index].recipeRevision
                }
                assets[index] = saved
                unsavedPixels[id] = nil
                pixelSaveTasks[id] = nil
            } catch {
                guard let self, !Task.isCancelled, unsavedPixels[id]?.revision == editor.revision else { return }
                pixelSaveTasks[id] = nil
                message = "「\(editor.name)」未能保存，请在画板中重试"
            }
        }
    }
}
