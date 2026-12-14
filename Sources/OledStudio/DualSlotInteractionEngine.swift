import Foundation
import KeyboardKit

public enum DualSlotPlaybackMode: String, Sendable, CaseIterable, Codable {
    case continuous, oneShot
}

public enum OneShotRetriggerPolicy: String, Sendable, CaseIterable, Codable {
    case ignore, queueOne
}

public struct DualSlotOptions: Sendable, Equatable {
    public var playbackMode: DualSlotPlaybackMode
    public var cycleDuration: Duration?
    public var finishCycleBeforeReturn: Bool
    public var oneShotRetrigger: OneShotRetriggerPolicy
    public var maxCycleWait: Duration

    public init(playbackMode: DualSlotPlaybackMode = .continuous, cycleDuration: Duration? = nil,
                finishCycleBeforeReturn: Bool = false, oneShotRetrigger: OneShotRetriggerPolicy = .ignore,
                maxCycleWait: Duration = .seconds(30)) {
        self.playbackMode = playbackMode
        self.cycleDuration = cycleDuration
        self.finishCycleBeforeReturn = finishCycleBeforeReturn
        self.oneShotRetrigger = oneShotRetrigger
        self.maxCycleWait = maxCycleWait
    }
}

// Input and display acknowledgements use different instants. Only the latter start a cycle.
struct DualSlotSchedule {
    typealias Instant = ContinuousClock.Instant
    let duration: Duration
    let options: DualSlotOptions
    private(set) var activeStartedAt: Instant?
    private(set) var activeUntil: Instant?
    private(set) var scheduledReturnAt: Instant?
    private(set) var oneShotTargetCycles = 0
    private(set) var pendingActivation = false

    private func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private func interval(_ seconds: Double) -> Duration {
        // Leave headroom for the clock epoch even for extreme public Duration arguments.
        .seconds(min(Double(Int64.max / 32), max(0, seconds)))
    }

    private var cycle: Double {
        seconds(options.cycleDuration.flatMap { $0 > .zero ? $0 : nil } ?? duration)
    }

    mutating func trigger(at now: Instant) {
        switch options.playbackMode {
        case .continuous:
            pendingActivation = activeStartedAt == nil
            activeUntil = now + interval(seconds(duration))
            scheduledReturnAt = nil
        case .oneShot:
            guard !pendingActivation else { return }
            guard let started = activeStartedAt else {
                pendingActivation = true
                oneShotTargetCycles = 1
                return
            }
            guard options.oneShotRetrigger == .queueOne else { return }
            let elapsed = max(0, seconds(started.duration(to: now)))
            let currentCycle = Int(min(9, floor(elapsed / cycle))) + 1
            oneShotTargetCycles = min(10, currentCycle + 1)
            activeUntil = started + interval(Double(oneShotTargetCycles) * cycle)
        }
    }

    mutating func didActivate(at now: Instant) {
        pendingActivation = false
        activeStartedAt = now
        if options.playbackMode == .oneShot { activeUntil = now + interval(cycle) }
    }

    mutating func shouldReturn(at now: Instant) -> Bool {
        guard let started = activeStartedAt, let until = activeUntil, now >= until else { return false }
        guard options.playbackMode == .continuous, options.finishCycleBeforeReturn,
              let period = options.cycleDuration, period > .zero else { return true }
        if let scheduledReturnAt { return now >= scheduledReturnAt }
        let elapsed = max(0, seconds(started.duration(to: until)))
        let length = seconds(period)
        let remainder = elapsed.truncatingRemainder(dividingBy: length)
        let remaining = length - remainder
        // Compare at nanosecond precision so an exact 50 ms boundary survives floating-point conversion.
        guard (min(remainder, remaining) * 1e9).rounded() > 50_000_000 else { return true }
        let deadline = until + interval(min(seconds(options.maxCycleWait), remaining))
        scheduledReturnAt = deadline
        return now >= deadline
    }

    mutating func reset() { self = Self(duration: duration, options: options) }
}

public actor DualSlotInteractionEngine {
    public enum Trigger: String, Sendable, CaseIterable {
        case any, typing, screen, enter, knob
    }

    public enum Mode: Sendable, Equatable {
        case dualSlot(active: String, idle: String, duration: Duration, knobPress: UInt8 = 2, trigger: Trigger = .any,
                      options: DualSlotOptions = .init())
        case rotation(first: String, second: String, interval: Duration, random: Bool)
        case spectrum(style: UInt8)
    }

    private let gate = AsyncGate()
    private var mode: Mode?
    private var pump: Task<Void, Never>?
    private var listener: Task<Void, Never>?
    private var slots: (any OledSlots)?
    private var spectrum: (any OledSpectrum)?
    private var schedule: DualSlotSchedule?
    private var pressed = Set<String>()
    private var levels: [Double] = []
    private var keyColumns: [String: Int] = [:]
    private var enterKeys = Set<String>()
    private var restorePage: UInt8?
    private var runID: UUID?
    private var reportLevels: (@Sendable ([UInt8]) -> Void)?
    private var reportError: (@Sendable (any Error) -> Void)?

    public init() {}

    public func start(device: any KeyboardDevice, mode: Mode,
                      onLevels: (@Sendable ([UInt8]) -> Void)? = nil, onError: (@Sendable (String) -> Void)? = nil) async throws {
        try await startReportingFailure(device: device, mode: mode, onLevels: onLevels) { error in
            onError?(String(describing: error))
        }
    }

    package func startReportingFailure(device: any KeyboardDevice, mode: Mode,
                                       onLevels: (@Sendable ([UInt8]) -> Void)?,
                                       onSlot: (@Sendable (String) -> Void)? = nil,
                                       onError: @escaping @Sendable (any Error) -> Void) async throws {
        try await gate.perform {
            try await self.begin(device: device, mode: mode, onLevels: onLevels, onSlot: onSlot, onError: onError)
        }
    }

    public func stop() async throws {
        try await Task { try await gate.perform { try await self.finish() } }.value
    }

    private func begin(device: any KeyboardDevice, mode: Mode,
                       onLevels: (@Sendable ([UInt8]) -> Void)?, onSlot: (@Sendable (String) -> Void)?,
                       onError: (@Sendable (any Error) -> Void)?) async throws {
        try await finish()
        let slots = device.capability((any OledSlots).self)
        let id = UUID()
        let source: any KeyEventSource
        let spectrum = device.capability((any OledSpectrum).self)
        switch mode {
        case let .rotation(first, second, interval, random):
            try await beginRotation(device: device, first: first, second: second, interval: interval,
                                    random: random, id: id, onSlot: onSlot)
            self.mode = mode
            runID = id
            reportError = onError
            return
        case let .dualSlot(active, idle, duration, _, _, options):
            source = try eventSource(for: device)
            guard let slots, active != idle, duration > .zero else {
                throw DeviceError.invalidArgument("dual-slot configuration")
            }
            try await slots.showSlot(idle)
            schedule = .init(duration: duration, options: options)
        case let .spectrum(style):
            // The firmware enters stream mode from the current screen. Remember it for exit.
            let spec = device.template.oled?.spectrum
            let barCount = spec?.barCount ?? 32
            source = try eventSource(for: device)
            guard let spectrum, barCount > 0, (spec?.styles ?? [1, 2, 3]).contains(style),
                  let layout = (spec?.layouts ?? [1]).first else {
                throw DeviceError.invalidArgument("spectrum configuration")
            }
            restorePage = try await device.readStatus().oledPage
            try await spectrum.configureSpectrum(layout: layout, style: style)
            levels = Array(repeating: 0, count: barCount)
        }
        self.mode = mode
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
                    let deadline = try await self?.tick() ?? next
                    try await Task.sleep(until: min(next, deadline), clock: .continuous)
                }
            } catch {
                if !Task.isCancelled { await self?.failed(error, runID: id) }
            }
        }
    }

    private func eventSource(for device: any KeyboardDevice) throws -> any KeyEventSource {
        guard let source = device.capability((any KeyEventSource).self) else {
            throw DeviceError.unsupported("OLED interaction requires keyboard events")
        }
        return source
    }

    private func beginRotation(device: any KeyboardDevice, first: String, second: String,
                               interval: Duration, random: Bool, id: UUID,
                               onSlot: (@Sendable (String) -> Void)?) async throws {
        guard let slots = device.capability((any OledSlots).self),
              let spec = device.template.oled, first != second, interval > .zero,
              let a = spec.slots.first(where: { $0.id == first }),
              let b = spec.slots.first(where: { $0.id == second }), a.page != b.page else {
            throw DeviceError.invalidArgument("OLED rotation configuration")
        }
        let initial = random && Bool.random() ? b : a
        @Sendable func display(_ name: String, page: UInt8) async throws {
            try await slots.showSlot(name)
            let status = try await device.readStatus()
            guard status.oledPage == page,
                  page != slots.nativePage || spec.nativePresets == 0 ||
                  status.oledSlot.map({ Int($0) >= spec.nativePresets }) == true else {
                throw DeviceError.invalidArgument("未能确认 OLED 槽位 \(name)，轮播已暂停")
            }
            onSlot?(name)
        }
        try await display(initial.id, page: initial.page)
        // Only switch complete resident slots. No key listener, uploads or periodic polling.
        pump = Task { [weak self] in
            var current = initial
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: interval)
                    // Random selection with replacement. Keep playing on a repeat.
                    if random && Bool.random() { continue }
                    let next = current.id == a.id ? b : a
                    try Task.checkCancellation()
                    try await Task { try await display(next.id, page: next.page) }.value
                    current = next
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
            if case let .dualSlot(_, _, _, _, source, _) = mode { trigger = source == .any || source == .screen }
        case let .knob(action):
            if case let .dualSlot(_, _, _, knobPress, source, _) = mode {
                trigger = action == knobPress && (source == .any || source == .knob)
            }
        case let .keys(_, keys):
            let current = Set(keys)
            let down = current.subtracting(pressed)
            pressed = current
            if case let .dualSlot(_, _, _, _, source, _) = mode {
                trigger = ((source == .typing || source == .any) && !down.isEmpty)
                    || (source == .enter && !down.isDisjoint(with: enterKeys))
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
        if trigger { schedule?.trigger(at: .now) }
    }

    private func tick() async throws -> ContinuousClock.Instant? {
        switch mode {
        case let .dualSlot(activeSlot, idleSlot, _, _, _, _):
            guard let slots else { return nil }
            if schedule?.pendingActivation == true {
                try await Task { try await slots.showSlot(activeSlot) }.value
                schedule?.didActivate(at: .now)
            } else if schedule?.shouldReturn(at: .now) == true {
                // A key pressed while the idle command is in flight starts a fresh activation.
                schedule?.reset()
                try await Task { try await slots.showSlot(idleSlot) }.value
            }
            return schedule?.scheduledReturnAt ?? schedule?.activeUntil
        case .spectrum:
            guard let spectrum else { return nil }
            let frame = levels.map { UInt8($0.rounded()) }
            levels = levels.map { max(0, $0 * 0.73 - 0.6) }
            try await spectrum.sendSpectrum(frame)
            reportLevels?(frame)
        case .rotation, nil:
            break
        }
        return nil
    }

    private func failed(_ error: any Error, runID: UUID) {
        guard self.runID == runID else { return }
        let callback = reportError
        pump = nil
        Task {
            try? await gate.perform {
                try await self.finishFailedRun(runID, report: callback, reason: error)
            }
        }
    }

    private func finishFailedRun(_ id: UUID, report: (@Sendable (any Error) -> Void)?, reason: any Error) async throws {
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
            schedule = nil
            pressed.removeAll()
            levels.removeAll()
            keyColumns.removeAll()
            restorePage = nil
            reportError = nil
            reportLevels = nil
        }
        switch mode {
        case let .dualSlot(_, idle, _, _, _, _) where schedule?.activeStartedAt != nil:
            try await slots?.showSlot(idle)
        case .spectrum:
            try await spectrum?.sendSpectrum(Array(repeating: 0, count: levels.count))
            if let restorePage { try await slots?.showOledPage(restorePage) }
        default:
            break
        }

    }
}
