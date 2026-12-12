import Foundation
import KeyboardKit
import StateStore
import Testing

struct StateStoreV2Tests {
    @Test func localBindingsSurviveReopeningAndNeverMergeByModel() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = StateStore(directory: dir)
        let a = try await writer.assignLocalProfile(templateID: "board", vid: 1, pid: 2, locationID: 11)
        #expect(try await writer.assignLocalProfile(templateID: "board", vid: 1, pid: 2, locationID: 11) == a)
        let b = try await writer.assignLocalProfile(templateID: "board", vid: 1, pid: 2, locationID: 12)
        #expect(a.confidence == .userAssigned && a != b)
        try await writer.update(key: a) {
            $0.dynamicSettings["travel"] = .double(0.5)
            $0.macros = [.init(id: "1", name: "A", steps: [.init(usage: 4, isDown: true, delayMs: 8)])]
            $0.socdPairs = [.init(id: "ad", keyA: "A", keyB: "D", resolution: .neutral, layer: .layer(3))]
        }
        let reader = StateStore(directory: dir)
        #expect(try await reader.localProfiles(templateID: "board", vid: 1, pid: 2) == [a, b])
        await #expect(throws: StateError.profileConflict) {
            try await reader.assignLocalProfile(templateID: "board", vid: 1, pid: 2, locationID: 11)
        }
        #expect(try await reader.load(key: b).dynamicSettings.isEmpty)
        let moved = try await reader.assignLocalProfile(templateID: "board", vid: 1, pid: 2, locationID: 13, reusing: a)
        #expect(moved == a && moved.locationHint == 13)
        let mirror = try await reader.load(key: moved)
        #expect(mirror.dynamicSettings["travel"] == .double(0.5))
        #expect(mirror.macros.first?.steps.first?.usage == 4)
        #expect(mirror.socdPairs.first?.layer == .layer(3))
        await #expect(throws: StateError.profileConflict) {
            try await reader.assignLocalProfile(templateID: "board", vid: 1, pid: 2, locationID: 12, reusing: a)
        }
        let replacement = try await reader.assignLocalProfile(templateID: "board", vid: 1, pid: 2, locationID: 13, createNew: true)
        #expect(replacement != moved)
        #expect(try await reader.load(key: replacement).macros.isEmpty)
        #expect(try await reader.load(key: a) == mirror)
        let noHint = try await reader.assignLocalProfile(templateID: "board", vid: 1, pid: 2, locationID: nil)
        #expect(try await writer.assignLocalProfile(templateID: "board", vid: 1, pid: 2, locationID: 0) != noHint)
    }

    @Test func leasesAndMirrorsShareAnIdentityButNotOtherNamespaces() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(directory: dir)
        let other = StateStore(directory: dir)
        let key = DeviceStorageKey.driverHardwareID(driver: "board", id: "a/b")
        try await store.update(key: key) { $0.dirtyRAM = true }
        #expect(try await other.load(key: key).dirtyRAM)
        #expect(try await other.load(serial: key.canonicalID).dirtyRAM == false)
        try await store.update(serial: "legacy") { $0.dirtyRAM = true }
        #expect(try await other.load(key: .hardwareSerial("legacy")).dirtyRAM)
        let assigned = DeviceStorageKey.userAssigned(UUID())
        do {
            let lease = try #require(try await store.claimDirectLease(key: assigned))
            await #expect(throws: StateError.leaseInUse) { try await other.claimDirectLease(key: assigned) }
            withExtendedLifetime(lease) {}
        }
        let stale = try #require(try await other.claimDirectLease(key: assigned, onlyIfStale: true))
        #expect(stale.recovering)
        try await other.confirmDirectRelease(stale)
        let unknown = DeviceStorageKey(canonicalID: "legacy", confidence: .readOnlyUnidentified, displayLabel: "Unknown")
        #expect(try await store.load(key: unknown).dirtyRAM == false)
        await #expect(throws: StateError.unidentifiedDevice) { try await store.update(key: unknown) { $0.dirtyRAM = true } }
        await #expect(throws: StateError.unidentifiedDevice) { try await store.claimDirectLease(key: unknown) }
    }

    @Test func legacyBytesAndNewSettingsKeepTheirTypes() throws {
        let legacy = #"{"serial":"old","settings":{"idleSleep":255},"profiles":[1,{"settings":{"brightness":50}}]}"#
        var mirror = try JSONDecoder().decode(DeviceMirror.self, from: Data(legacy.utf8))
        #expect(mirror.dynamicSettings.isEmpty && mirror.macros.isEmpty && mirror.socdPairs.isEmpty)
        #expect(mirror.resolvedSettings()["idleSleep"] == .uint8(255))
        #expect(mirror.resolvedSettings(for: 1)["brightness"] == .uint8(50))
        let values: [String: SettingValue] = ["byte": .uint8(255), "int": .int(1), "double": .double(1),
                                               "option": .option("1"), "flag": .bool(true), "keys": .keyPair("a", "b")]
        mirror.dynamicSettings = values
        mirror.profiles[1]?.dynamicSettings = values
        let encoded = try JSONEncoder().encode(mirror)
        let reopened = try JSONDecoder().decode(DeviceMirror.self, from: encoded)
        #expect(reopened == mirror)
        #expect(reopened.settings == ["idleSleep": 255])
        #expect(reopened.profiles[1]?.settings == ["brightness": 50])
        let migrated = try JSONDecoder().decode([String: SettingValue].self, from: JSONEncoder().encode(mirror.settings))
        #expect(migrated == ["idleSleep": .uint8(255)])
    }
}
