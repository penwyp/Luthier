import Foundation
import KeyboardKit
import OledStudio

@MainActor
extension StudioModel {
    var matrixSlots: (a: String, b: String)? {
        guard let spec = template?.oled, spec.kind != .dotMatrix,
              let roles = spec.dualSlotRoles(swapped: dualSlotSwapped),
              Set([roles.idle.uppercased(), roles.active.uppercased()]) == ["A", "B"] else { return nil }
        return (roles.idle, roles.active)
    }

    var canApplyMatrix: Bool {
        matrixSlots != nil && displayPreferenceKey != nil && canWriteHardware && deletingAssetsTask == nil
            && capability((any OledSlots).self) != nil && Self.switchable.contains(hardwareActivity)
            && !sleeping && !quitting
    }

    func addMatrixPairs(_ rows: [OledAssetPair]) -> Int {
        var updated = oledAssetPairs
        var count = 0
        for row in rows where !updated.contains(where: { $0.a == row.a && $0.b == row.b }) {
            updated.append(row)
            count += 1
        }
        if count > 0 { oledAssetPairs = updated }
        return count
    }

    func suggestedMatrixPairs(in scope: Set<String>? = nil) -> [OledAssetPair] {
        guard matrixSlots != nil else { return [] }
        return OledMatrixSelection.librarySuggestions(displayAssets.map { ($0.name, $0.id) },
                                                     existing: oledAssetPairs, scope: scope)
    }

    private func matrixAssetIsEligible(_ asset: OledAssetSummary, spec: DisplaySpec) -> Bool {
        guard asset.assetKind == .rasterMedia,
              unsavedPixels[asset.id] == nil, recipeSaveTasks[asset.id] == nil else { return false }
        let plan = OledPlaybackPlan([asset], spec: spec)
        return plan.receipt != nil && plan.excess == 0
    }

    /// Evaluate each distinct referenced asset once, rather than building a playback plan for
    /// every row and every button. A write still revalidates its exact targets at execution.
    func matrixEligibleAssets(_ ids: Set<String>) -> Set<String> {
        guard !ids.isEmpty, matrixSlots != nil, let spec = template?.oled else { return [] }
        return Set(assets.lazy.filter { ids.contains($0.id) && self.matrixAssetIsEligible($0, spec: spec) }.map(\.id))
    }

    private func matrixItems(_ choice: OledRotationChoice) -> [(slot: String, asset: OledAssetSummary)]? {
        guard let slots = matrixSlots, let spec = template?.oled else { return nil }
        var result: [(slot: String, asset: OledAssetSummary)] = []
        for (slot, id) in choice.targets(slots) {
            guard let asset = assets.first(where: { $0.id == id }),
                  matrixAssetIsEligible(asset, spec: spec) else { return nil }
            result.append((slot, asset))
        }
        return result
    }

    func matrixEligible(_ row: OledAssetPair, scope: OledMatrixScope) -> Bool {
        matrixItems(.init(row, scope: scope)) != nil
    }

    func rotationAssetIDs(for scope: OledMatrixScope) -> [String] {
        guard let slots = matrixSlots else { return [] }
        switch scope {
        case .a: return playlist(for: slots.a).assetIDs
        case .b: return playlist(for: slots.b).assetIDs
        case .pair: return oledAssetPairs.flatMap { [$0.a, $0.b] }
        }
    }

    private func rotationChoices(for scope: OledMatrixScope) -> [OledRotationChoice] {
        let ids = rotationAssetIDs(for: scope)
        let eligible = matrixEligibleAssets(Set(ids))
        if scope == .pair { return OledRotationChoice.pairs(oledAssetPairs, eligible: eligible) }
        return OledRotationChoice.clips(ids, scope: scope, eligible: eligible)
    }

    func rotationCandidateCount(for scope: OledMatrixScope) -> Int {
        rotationChoices(for: scope).count
    }

    func applyMatrixPair(_ row: OledAssetPair, scope: OledMatrixScope) {
        stopMatrixRotation()
        let key = displayPreferenceKey
        matrixRotationTask = Task { [weak self] in
            guard let self, !Task.isCancelled, key == displayPreferenceKey else { return }
            let show = !isInteractionActive && !isRotating
            _ = await applyMatrix(.init(row, scope: scope), scope: scope, showAfterSync: show)
            if !Task.isCancelled { matrixRotationTask = nil }
        }
    }

    private func applyMatrix(_ target: OledRotationChoice, scope: OledMatrixScope, showAfterSync: Bool) async -> Bool {
        guard canApplyMatrix, let items = matrixItems(target) else {
            message = "无法应用：键盘不可写，或素材缺失、正在保存、超出帧上限"
            return false
        }
        let key = displayPreferenceKey
        let choice = selection
        var staged = slotAssignments
        for item in items { staged[item.slot] = item.asset.id }
        // Both local intentions can change at once. Hardware receipts remain independent.
        slotAssignments = staged
        if !items.allSatisfy({ isOledSynced($0.slot) }) {
            syncOledSlots(items, showAfterSync: showAfterSync)
            await uploadTask?.value
        } else {
            currentOledSyncSlotIDs.removeAll()
        }
        guard !Task.isCancelled, choice == selection, key == displayPreferenceKey,
              !sleeping, !quitting else { return false }
        guard items.allSatisfy({ slotAssignments[$0.slot] == $0.asset.id && isOledSynced($0.slot) }) else {
            message = "换片未完成 · 请检查\(scope.title)的同步结果"
            return false
        }
        if case let .pair(row) = target {
            matrixLastRow[.pair] = row.id
            message = "已应用「\(row.name)」"
        } else if let item = items.first {
            message = "已更新\(playbackRoleTitle(item.slot)) · \(item.asset.name)"
        }
        return true
    }

    func changeMatrix(scope: OledMatrixScope, random: Bool, every minutes: Int? = nil) {
        stopMatrixRotation()
        guard canApplyMatrix, let key = displayPreferenceKey else { return }
        let choice = selection
        let interval = minutes.map { max(2, min(60, $0)) }
        matrixRotationSettings = interval.map {
            OledMatrixRotationSettings(scope: scope, random: random, minutes: $0)
        }
        matrixRotationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, key == displayPreferenceKey, choice == selection, !sleeping, !quitting else { break }
                nextMatrixRotationDate = nil
                if canApplyMatrix, let slots = matrixSlots {
                    let choices = rotationChoices(for: scope)
                    if interval != nil && choices.count < 2 {
                        message = "定时换片至少需要两个不同的可用候选"
                        break
                    }
                    // Read actual receipts, never the staged assignment left by a failed write.
                    let current = (mirror?.oledReceipts ?? [:]).filter { !interruptedSlots.contains($0.key) }
                        .mapValues(\.assetID)
                    var generator = SystemRandomNumberGenerator()
                    guard let target = OledRotationChoice.choose(choices, slots: slots, current: current,
                                                                 random: random, using: &generator) else {
                        message = scope == .pair ? "没有可用配对" : "所选队列没有可用动画"
                        break
                    }
                    guard await applyMatrix(target, scope: scope, showAfterSync: false) else { break }
                } else if device == nil || interval == nil {
                    break
                }
                guard let interval else { break }
                nextMatrixRotationDate = Date().addingTimeInterval(Double(interval * 60))
                do { try await Task.sleep(for: .seconds(interval * 60)) } catch { break }
            }
            if !Task.isCancelled {
                self?.nextMatrixRotationDate = nil
                self?.matrixRotationSettings = nil
                self?.matrixRotationTask = nil
            }
        }
    }

    func stopMatrixRotation() {
        nextMatrixRotationDate = nil
        matrixRotationTask?.cancel()
        matrixRotationTask = nil
        matrixRotationSettings = nil
    }
}
