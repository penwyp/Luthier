import Foundation
import KeyboardKit
import OledStudio

@MainActor
extension StudioModel {
    var matrixSlots: (a: String, b: String)? {
        guard let spec = template?.oled, spec.kind != .dotMatrix,
              let a = spec.slots.first(where: { $0.id.uppercased() == "A" }),
              let b = spec.slots.first(where: { $0.id.uppercased() == "B" }) else { return nil }
        return (a.id, b.id)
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

    private func matrixItems(_ row: OledAssetPair, scope: OledMatrixScope) -> [(slot: String, asset: OledAssetSummary)]? {
        guard let slots = matrixSlots, let spec = template?.oled else { return nil }
        let refs: [(String, String)]
        switch scope {
        case .pair: refs = [(slots.a, row.a), (slots.b, row.b)]
        case .a: refs = [(slots.a, row.a)]
        case .b: refs = [(slots.b, row.b)]
        }
        var result: [(slot: String, asset: OledAssetSummary)] = []
        for (slot, id) in refs {
            guard let asset = assets.first(where: { $0.id == id }),
                  matrixAssetIsEligible(asset, spec: spec) else { return nil }
            result.append((slot, asset))
        }
        return result
    }

    func matrixEligible(_ row: OledAssetPair, scope: OledMatrixScope) -> Bool {
        matrixItems(row, scope: scope) != nil
    }

    func applyMatrixPair(_ row: OledAssetPair, scope: OledMatrixScope) {
        stopMatrixRotation()
        let key = displayPreferenceKey
        matrixRotationTask = Task { [weak self] in
            guard let self, !Task.isCancelled, key == displayPreferenceKey else { return }
            _ = await applyMatrix(row, scope: scope)
            if !Task.isCancelled { matrixRotationTask = nil }
        }
    }

    private func applyMatrix(_ row: OledAssetPair, scope: OledMatrixScope) async -> Bool {
        guard canApplyMatrix, let items = matrixItems(row, scope: scope) else {
            message = "无法应用：键盘不可写，或素材缺失、正在保存、超出帧上限"
            return false
        }
        let key = displayPreferenceKey
        let choice = selection
        var staged = slotAssignments
        for item in items { staged[item.slot] = item.asset.id }
        // Stage both local intentions together; the driver still writes and acknowledges slots separately.
        slotAssignments = staged
        if !items.allSatisfy({ isOledSynced($0.slot) }) {
            syncOledSlots(items, showAfterSync: !isInteractionActive && !isRotating)
            await uploadTask?.value
        }
        guard !Task.isCancelled, choice == selection, key == displayPreferenceKey,
              !sleeping, !quitting else { return false }
        guard items.allSatisfy({ slotAssignments[$0.slot] == $0.asset.id && isOledSynced($0.slot) }) else {
            message = "未完成 \(row.name) · \(scope.title)；请查看各槽位的同步结果"
            return false
        }
        matrixLastRow[scope] = row.id
        message = "已应用 \(row.name) · \(scope.title)"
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
                if canApplyMatrix {
                    let available = matrixEligibleAssets(Set(oledAssetPairs.flatMap { [$0.a, $0.b] }))
                    let rows = OledMatrixSelection.candidates(
                        oledAssetPairs.filter { scope.includes($0, in: available) }, for: scope)
                    if interval != nil && rows.count < 2 {
                        message = "定时更新至少需要两个不同的可用候选"
                        break
                    }
                    let ids = rows.map(\.id)
                    var generator = SystemRandomNumberGenerator()
                    let target = random
                        ? OledMatrixSelection.random(ids, using: &generator)
                        : OledMatrixSelection.next(ids, after: matrixLastRow[scope])
                    guard let row = rows.first(where: { $0.id == target }) else {
                        message = "当前范围没有可同步的配对素材"
                        break
                    }
                    guard await applyMatrix(row, scope: scope) else { break }
                } else if device == nil || interval == nil {
                    break
                }
                guard let interval else { break }
                do { try await Task.sleep(for: .seconds(interval * 60)) } catch { break }
            }
            if !Task.isCancelled {
                self?.matrixRotationSettings = nil
                self?.matrixRotationTask = nil
            }
        }
    }

    func stopMatrixRotation() {
        matrixRotationTask?.cancel()
        matrixRotationTask = nil
        matrixRotationSettings = nil
    }
}
