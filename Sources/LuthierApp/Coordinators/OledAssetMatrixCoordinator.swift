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

    var hasRotationSlots: Bool {
        capability((any OledSlots).self) != nil && template?.oled?.slots.isEmpty == false
    }

    var canApplyRotation: Bool {
        hasRotationSlots && displayPreferenceKey != nil && canWriteHardware && deletingAssetsTask == nil
            && Self.switchable.contains(hardwareActivity) && !sleeping && !quitting
    }

    var canApplyMatrix: Bool { matrixSlots != nil && canApplyRotation }
    var pairRotationLocked: Bool { matrixSlots != nil && matrixRotationSettings?.scope == .pair }

    func effectiveRotationSlot(for plan: OledMatrixRotationSettings) -> String? {
        guard matrixSlots == nil, let slots = template?.oled?.slots, !slots.isEmpty else { return nil }
        if let slot = plan.slot, slots.contains(where: { $0.id == slot }) { return slot }
        return selectedPlaylistSlot
    }

    func pairDefinitionLocked(_ id: UUID) -> Bool {
        guard pairRotationLocked, let key = displayPreferenceKey else { return false }
        return oledPairQueues[key]?.contains(id) == true
    }

    func playlistLockedForRotation(_ slot: String) -> Bool {
        guard let running = matrixRotationSettings else { return false }
        guard let roles = matrixSlots else { return slot == effectiveRotationSlot(for: running) }
        return (running.scope == .a && slot == roles.a) || (running.scope == .b && slot == roles.b)
    }

    var matrixRotationDraft: OledMatrixRotationSettings {
        get { (displayPreferenceKey.flatMap { matrixRotationDrafts[$0] } ?? .init()).normalized }
        set {
            guard !matrixRotating, let key = displayPreferenceKey, hasRotationSlots else { return }
            let draft = newValue.normalized
            if matrixRotationDrafts[key] != draft { matrixRotationDrafts[key] = draft }
        }
    }

    var visibleMatrixRotationPlan: OledMatrixRotationSettings {
        .visible(draft: matrixRotationDraft, running: matrixRotationSettings)
    }

    func runVisibleMatrixRotationPlan(timed: Bool) {
        guard !matrixRotating, canApplyRotation else { return }
        let draft = matrixRotationDraft
        let count = rotationCandidateCount(for: draft)
        guard count >= (timed ? 2 : 1) else { return }
        changeMatrix(scope: draft.scope, random: draft.random, every: timed ? draft.minutes : nil)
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

    var pairRotationQueue: [OledAssetPair] {
        guard matrixSlots != nil, let key = displayPreferenceKey, let ids = oledPairQueues[key], !ids.isEmpty else { return [] }
        return OledPairQueue.resolve(ids, in: oledAssetPairs)
    }

    @discardableResult
    func addToPairRotationQueue(_ rowIDs: [UUID]) -> Int {
        guard matrixSlots != nil, displayPreferenceKey != nil, !pairRotationLocked, !isUploading else { return 0 }
        let current = pairRotationQueue.map(\.id)
        let updated = OledPairQueue.validIDs(current + rowIDs, known: Set(oledAssetPairs.map(\.id)))
        if updated != current { savePairRotationQueue(updated) }
        return updated.count - current.count
    }

    func removeFromPairRotationQueue(_ rowIDs: [UUID]) {
        guard !pairRotationLocked, !isUploading else { return }
        let removing = Set(rowIDs)
        let current = pairRotationQueue.map(\.id)
        let updated = current.filter { !removing.contains($0) }
        if updated != current { savePairRotationQueue(updated) }
    }

    func movePairRotationQueueItem(at index: Int, by offset: Int) {
        guard !pairRotationLocked, !isUploading else { return }
        var ids = pairRotationQueue.map(\.id)
        if OledQueueOrder.move(&ids, at: index, by: offset) { savePairRotationQueue(ids) }
    }

    func movePairRotationQueue(fromOffsets indexes: IndexSet, toOffset destination: Int) {
        guard !pairRotationLocked, !isUploading else { return }
        let current = pairRotationQueue.map(\.id)
        guard !indexes.isEmpty, let last = indexes.last, last < current.count,
              (0...current.count).contains(destination) else { return }
        let moved = indexes.map { current[$0] }
        var updated = current.enumerated().compactMap { indexes.contains($0.offset) ? nil : $0.element }
        let insertion = destination - indexes.prefix { $0 < destination }.count
        updated.insert(contentsOf: moved, at: insertion)
        if updated != current { savePairRotationQueue(updated) }
    }

    private func savePairRotationQueue(_ ids: [UUID]) {
        guard matrixSlots != nil, let key = displayPreferenceKey else { return }
        oledPairQueues[key] = ids.isEmpty ? nil : ids
    }

    func suggestedMatrixPairs(in scope: Set<String>? = nil) -> [OledAssetPair] {
        guard matrixSlots != nil else { return [] }
        return OledMatrixSelection.librarySuggestions(displayAssets.map { ($0.name, $0.id) },
                                                     existing: oledAssetPairs, scope: scope)
    }

    private func matrixAssetIsEligible(_ asset: OledAssetSummary, spec: DisplaySpec) -> Bool {
        guard asset.assetKind == (spec.kind == .dotMatrix ? .pixelMatrix : .rasterMedia),
              unsavedPixels[asset.id] == nil, recipeSaveTasks[asset.id] == nil else { return false }
        let plan = OledPlaybackPlan([asset], spec: spec)
        return plan.receipt != nil && plan.excess == 0
    }

    /// Evaluate each distinct referenced asset once, rather than building a playback plan for
    /// every row and every button. A write still revalidates its exact targets at execution.
    func matrixEligibleAssets(_ ids: Set<String>) -> Set<String> {
        guard !ids.isEmpty, hasRotationSlots, let spec = template?.oled else { return [] }
        return Set(assets.lazy.filter { ids.contains($0.id) && self.matrixAssetIsEligible($0, spec: spec) }.map(\.id))
    }

    private func matrixItems(_ choice: OledRotationChoice) -> [(slot: String, asset: OledAssetSummary)]? {
        let targets = choice.targets(matrixSlots: matrixSlots)
        guard !targets.isEmpty, let spec = template?.oled else { return nil }
        var result: [(slot: String, asset: OledAssetSummary)] = []
        for (slot, id) in targets {
            guard let asset = assets.first(where: { $0.id == id }),
                  matrixAssetIsEligible(asset, spec: spec) else { return nil }
            result.append((slot, asset))
        }
        return result
    }

    func matrixEligible(_ row: OledAssetPair, scope: OledMatrixScope) -> Bool {
        matrixItems(.init(row, scope: scope)) != nil
    }

    func rotationAssetIDs(for plan: OledMatrixRotationSettings) -> [String] {
        if let slot = effectiveRotationSlot(for: plan) { return playlist(for: slot).assetIDs }
        return rotationAssetIDs(for: plan.scope)
    }

    func rotationChoices(for plan: OledMatrixRotationSettings) -> [OledRotationChoice] {
        guard let slot = effectiveRotationSlot(for: plan) else { return rotationChoices(for: plan.scope) }
        let ids = playlist(for: slot).assetIDs
        return OledRotationChoice.slotClips(ids, slot: slot, eligible: matrixEligibleAssets(Set(ids)))
    }

    func rotationCandidateCount(for plan: OledMatrixRotationSettings) -> Int {
        rotationChoices(for: plan).count
    }

    func rotationAssetIDs(for scope: OledMatrixScope) -> [String] {
        guard let slots = matrixSlots else { return [] }
        switch scope {
        case .a: return playlist(for: slots.a).assetIDs
        case .b: return playlist(for: slots.b).assetIDs
        case .pair: return pairRotationQueue.flatMap { [$0.a, $0.b] }
        }
    }

    func rotationChoices(for scope: OledMatrixScope) -> [OledRotationChoice] {
        if scope == .pair {
            let rows = pairRotationQueue
            let eligible = matrixEligibleAssets(Set(rows.flatMap { [$0.a, $0.b] }))
            return OledRotationChoice.pairs(rows, eligible: eligible)
        }
        let ids = rotationAssetIDs(for: scope)
        return OledRotationChoice.clips(ids, scope: scope, eligible: matrixEligibleAssets(Set(ids)))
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
        guard canApplyRotation, let items = matrixItems(target) else {
            message = "无法应用：键盘不可写，或素材缺失、正在保存、超出帧上限"
            return false
        }
        let key = displayPreferenceKey
        let choice = selection
        var staged = slotAssignments
        for item in items { staged[item.slot] = item.asset.id }
        // Both local intentions can change at once. Hardware receipts remain independent.
        slotAssignments = staged
        // Preserve any failure or recovery detail reported by this transfer, not an older action.
        message = nil
        if !items.allSatisfy({ isOledSynced($0.slot) }) {
            syncOledSlots(items, showAfterSync: showAfterSync)
            await uploadTask?.value
        } else {
            currentOledSyncSlotIDs.removeAll()
            if showAfterSync, case let .single(slot, _) = target, activeOledSlot != slot {
                showSlot(slot)
                await operationTask?.value
            }
        }
        guard !Task.isCancelled, choice == selection, key == displayPreferenceKey,
              !sleeping, !quitting else { return false }
        guard items.allSatisfy({ slotAssignments[$0.slot] == $0.asset.id && isOledSynced($0.slot) }) else {
            if message == nil {
                message = matrixSlots == nil ? "换片未完成 · 请检查同步结果" : "换片未完成 · 请检查\(scope.title)的同步结果"
            }
            return false
        }
        if case let .pair(row) = target {
            matrixLastRow[.pair] = row.id
            if message == nil { message = "已应用「\(row.name)」" }
        } else if message == nil, let item = items.first {
            message = "已更新\(playbackRoleTitle(item.slot)) · \(item.asset.name)"
        }
        return true
    }

    func changeMatrix(scope: OledMatrixScope, random: Bool, every minutes: Int? = nil) {
        stopMatrixRotation()
        guard canApplyRotation, let key = displayPreferenceKey else { return }
        let choice = selection
        let slot = effectiveRotationSlot(for: matrixRotationDraft)
        let plan = OledMatrixRotationSettings(scope: scope, random: random, minutes: minutes ?? 5, slot: slot).normalized
        let interval = minutes == nil ? nil : plan.minutes
        if interval != nil {
            matrixRotationDraft = plan
            matrixRotationSettings = plan
        }
        matrixRotationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, key == displayPreferenceKey, choice == selection, !sleeping, !quitting else { break }
                nextMatrixRotationDate = nil
                if canApplyRotation {
                    let choices = rotationChoices(for: plan)
                    if interval != nil && choices.count < 2 {
                        message = "定时换片至少需要两个不同的可用候选"
                        break
                    }
                    // Read actual receipts, never the staged assignment left by a failed write.
                    let current = (mirror?.oledReceipts ?? [:]).filter { !interruptedSlots.contains($0.key) }
                        .mapValues(\.assetID)
                    var generator = SystemRandomNumberGenerator()
                    guard let target = OledRotationChoice.choose(choices, slots: matrixSlots, current: current,
                                                                 random: random, avoidCurrent: interval == nil,
                                                                 using: &generator) else {
                        message = slot == nil && scope == .pair ? "两边一起的队列没有可用配对" : "所选队列没有可用动画"
                        break
                    }
                    let show = slot != nil && !isInteractionActive && !isRotating
                    guard await applyMatrix(target, scope: scope, showAfterSync: show) else { break }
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
