import Foundation
import KeyboardKit

public actor DualSlotInteractionEngine {
    public enum Trigger: String, Sendable, CaseIterable {
        case any, screen, enter, knob
    }

    public enum Mode: Sendable, Equatable {
        case dualSlot(active: String, idle: String, duration: Duration, knobPress: UInt8 = 2, trigger: Trigger = .any)
        case spectrum(style: UInt8)
    }

    private let gate = AsyncGate()
    private var mode: Mode?
    private var pump: Task<Void, Never>?
    private var listener: Task<Void, Never>?
    private var slots: (any OledSlots)?
    private var spectrum: (any OledSpectrum)?
    private var activeUntil: ContinuousClock.Instant?
    private var active = false
    private var pressed = Set<String>()
    private var levels: [Double] = []
    private var keyColumns: [String: Int] = [:]
    private var enterKeys = Set<String>()
    private var restorePage: UInt8?
    private var runID: UUID?
    private var reportLevels: (@Sendable ([UInt8]) -> Void)?
    private var reportError: (@Sendable (String) -> Void)?

    public init() {}

    public func start(device: any KeyboardDevice, mode: Mode,
                      onLevels: (@Sendable ([UInt8]) -> Void)? = nil, onError: (@Sendable (String) -> Void)? = nil) async throws {
        try await gate.perform { try await self.begin(device: device, mode: mode, onLevels: onLevels, onError: onError) }
    }

    public func stop() async throws {
        try await Task { try await gate.perform { try await self.finish() } }.value
    }

    private func begin(device: any KeyboardDevice, mode: Mode,
                       onLevels: (@Sendable ([UInt8]) -> Void)?, onError: (@Sendable (String) -> Void)?) async throws {
        try await finish()
        guard let source = device.capability((any KeyEventSource).self) else {
            throw DeviceError.unsupported("OLED interaction requires keyboard events")
        }
        let slots = device.capability((any OledSlots).self)
        let spectrum = device.capability((any OledSpectrum).self)
        switch mode {
        case let .dualSlot(active, idle, duration, _, _):
            guard let slots, active != idle, duration > .zero else {
                throw DeviceError.invalidArgument("dual-slot configuration")
            }
            try await slots.showSlot(idle)
        case let .spectrum(style):
            // The firmware enters stream mode from the current screen. Remember it for exit.
            let spec = device.template.oled?.spectrum
            let barCount = spec?.barCount ?? 32
            guard let spectrum, barCount > 0, (spec?.styles ?? [1, 2, 3]).contains(style),
                  let layout = (spec?.layouts ?? [1]).first else {
                throw DeviceError.invalidArgument("spectrum configuration")
            }
            restorePage = try await device.readStatus().oledPage
            try await spectrum.configureSpectrum(layout: layout, style: style)
            levels = Array(repeating: 0, count: barCount)
        }
        self.mode = mode
        let id = UUID()
        runID = id
        self.slots = slots
        self.spectrum = spectrum
        reportError = onError
        reportLevels = onLevels
        let layout = device.template.layout
        let count = levels.count
        if count > 0 {
            keyColumns = Dictionary(uniqueKeysWithValues: layout.keys.map { key in
                let position = (key.x + key.w / 2) / layout.width
                return (key.id, min(count - 1, max(0, Int(position * Double(count)))))
            })
        }
        enterKeys = Set(layout.keys.filter { $0.hidUsage == 0x28 || $0.hidUsage == 0x58 }.map(\.id))
        let events = await source.events()
        listener = Task { [weak self] in
            for await event in events { await self?.record(event) }
        }
        pump = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let next = ContinuousClock.now + .milliseconds(50)
                    try await self?.tick()
                    try await Task.sleep(until: next, clock: .continuous)
                }
            } catch {
                if !Task.isCancelled { await self?.failed(error, runID: id) }
            }
        }
    }

    private func record(_ event: KeyboardEvent) {
        var trigger = false
        switch event {
        case .oledDoubleTap:
            if case let .dualSlot(_, _, _, _, source) = mode { trigger = source == .any || source == .screen }
        case let .knob(action):
            if case let .dualSlot(_, _, _, knobPress, source) = mode {
                trigger = action == knobPress && (source == .any || source == .knob)
            }
        case let .keys(_, keys):
            let current = Set(keys)
            let down = current.subtracting(pressed)
            pressed = current
            if case let .dualSlot(_, _, _, _, source) = mode {
                trigger = (source == .any || source == .enter) && !down.isDisjoint(with: enterKeys)
            }
            for key in down {
                guard let column = keyColumns[key] else { continue }
                for index in max(0, column - 3)...min(levels.count - 1, column + 3) {
                    levels[index] = max(levels[index], 95 - Double(abs(column - index)) * 23)
                }
            }
        default:
            break
        }
        if trigger, case let .dualSlot(_, _, duration, _, _) = mode {
            activeUntil = ContinuousClock.now + duration
        }
    }

    private func tick() async throws {
        switch mode {
        case let .dualSlot(activeSlot, idleSlot, _, _, _):
            let shouldBeActive = activeUntil.map { $0 > ContinuousClock.now } ?? false
            if shouldBeActive != active, let slots {
                let next = shouldBeActive ? activeSlot : idleSlot
                try await Task { try await slots.showSlot(next) }.value
                active = shouldBeActive
            }
        case .spectrum:
            guard let spectrum else { return }
            let frame = levels.map { UInt8($0.rounded()) }
            levels = levels.map { max(0, $0 * 0.73 - 0.6) }
            try await spectrum.sendSpectrum(frame)
            reportLevels?(frame)
        case nil:
            break
        }
    }

    private func failed(_ error: any Error, runID: UUID) {
        guard self.runID == runID else { return }
        let callback = reportError
        let reason = String(describing: error)
        pump = nil
        Task {
            try? await gate.perform {
                try await self.finishFailedRun(runID, report: callback, reason: reason)
            }
        }
    }

    private func finishFailedRun(_ id: UUID, report: (@Sendable (String) -> Void)?, reason: String) async throws {
        guard runID == id else { return }
        defer { report?(reason) }
        try await finish()
    }

    private func finish() async throws {
        runID = nil
        pump?.cancel()
        listener?.cancel()
        await pump?.value
        await listener?.value
        pump = nil
        listener = nil
        defer {
            mode = nil
            slots = nil
            spectrum = nil
            activeUntil = nil
            active = false
            pressed.removeAll()
            levels.removeAll()
            keyColumns.removeAll()
            restorePage = nil
            reportError = nil
            reportLevels = nil
        }
        switch mode {
        case let .dualSlot(_, idle, _, _, _) where active:
            try await slots?.showSlot(idle)
        case .spectrum:
            try await spectrum?.sendSpectrum(Array(repeating: 0, count: levels.count))
            if let restorePage { try await slots?.showOledPage(restorePage) }
        default:
            break
        }

    }
}
