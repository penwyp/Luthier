import Foundation
import KeyboardKit

public actor LightingScheduler {
    public struct Settings: Sendable {
        public var mode: PerKeyShaderMode
        public var primary: RGB
        public var secondary: RGB
        public var speed: Double
        public var paint: [String: RGB]
        public var clip: KeyframeClip?
        public var brightness: Double

        public init(mode: PerKeyShaderMode, primary: RGB, secondary: RGB, speed: Double,
                    paint: [String: RGB] = [:], clip: KeyframeClip? = nil, brightness: Double = 1) {
            self.mode = mode
            self.primary = primary
            self.secondary = secondary
            self.speed = speed
            self.paint = paint
            self.clip = clip
            self.brightness = brightness
        }
    }

    public enum Status: Sendable, Equatable {
        case running, restoring, stopped, failed(String)
    }

    private let gate = AsyncGate()
    private let epoch = ContinuousClock.now
    private var settings: Settings?
    private var clipStart = 0.0
    private var events: [KeyRipple] = []
    private var lease: DirectLightingLease?
    private var restoreDelay: Duration = .zero
    private var pump: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var status: (@Sendable (Status) -> Void)?
    private var activeLayout: KeyboardLayout?
    private var runID: UUID?

    public init() {}

    public func start(device: any KeyboardDevice, settings: Settings, fps: Int? = nil,
                      onFrame: (@Sendable ([String: RGB]) -> Void)? = nil,
                      onStatus: (@Sendable (Status) -> Void)? = nil) async throws {
        try await gate.perform {
            try await self.begin(device: device, settings: settings, fps: fps, onFrame: onFrame, onStatus: onStatus)
        }
    }

    public func update(_ settings: Settings, preservingBrightness: Bool = false) {
        var settings = settings
        if preservingBrightness, let brightness = self.settings?.brightness { settings.brightness = brightness }
        if self.settings?.mode != settings.mode || self.settings?.clip?.id != settings.clip?.id {
            clipStart = seconds
        }
        self.settings = settings
    }

    public func setBrightness(_ brightness: Double) {
        settings?.brightness = brightness
    }

    public static func frameRate(for link: DeviceLink) -> Int { DirectLightingProfile().maxFPS(for: link) }

    public func ripple(keyID: String) {
        guard let key = activeLayout?.keys.first(where: { $0.id == keyID }) else { return }
        events.append(KeyRipple(x: key.x + key.w / 2, y: key.y + key.h / 2, time: seconds))
        if events.count > 128 { events.removeFirst(events.count - 128) }
    }

    public func stopAndRelease() async throws {
        // A caller cancelling its UI task still has to return lighting control to the keyboard.
        try await Task {
            try await gate.perform { try await self.finish() }
        }.value
    }

    /// The device disappeared or the former session could not confirm restoration.
    /// The driver retains its recovery marker until a later connection verifies release.
    public func disconnect() {
        runID = nil
        pump?.cancel()
        eventTask?.cancel()
        pump = nil
        eventTask = nil
        lease = nil
        activeLayout = nil
        settings = nil
        events.removeAll()
        status = nil
    }

    private func begin(device: any KeyboardDevice, settings: Settings, fps: Int?,
                       onFrame: (@Sendable ([String: RGB]) -> Void)?,
                       onStatus: (@Sendable (Status) -> Void)?) async throws {
        guard lease == nil else { throw DeviceError.busy }
        guard let lighting = device.capability((any PerKeyLighting).self) else {
            throw DeviceError.unsupported("direct lighting")
        }
        try Task.checkCancellation()
        let acquired = try await Task { try await lighting.acquireDirectLighting() }.value
        lease = acquired
        let profile = lighting.directLightingProfile
        restoreDelay = profile.restoreDelay
        update(settings)
        status = onStatus
        if Task.isCancelled {
            try await finish()
            throw CancellationError()
        }
        let layout = device.template.layout
        activeLayout = layout
        let ledIDs = Set(layout.keys.filter { !$0.resolvedLedIds.isEmpty }.map(\.id))
        let limit = profile.maxFPS(for: device.identity.link)
        let rate = min(limit, max(1, fps ?? limit))
        let interval = Duration.seconds(1.0 / Double(rate))
        let id = UUID()
        runID = id
        if let source = device.capability((any KeyEventSource).self) {
            let stream = await source.events()
            eventTask = Task { [weak self] in
                var pressed = Set<String>()
                for await event in stream {
                    guard case let .keys(_, keys) = event else { continue }
                    let current = Set(keys)
                    for key in current.subtracting(pressed).sorted() { await self?.ripple(keyID: key) }
                    pressed = current
                }
            }
        }
        onStatus?(.running)
        pump = Task { [weak self] in
            var previous: [String: RGB]?
            var deadline = ContinuousClock.now
            do {
                while !Task.isCancelled {
                    deadline = ContinuousClock.now + interval
                    guard let colors = await self?.frame(layout: layout) else { return }
                    let output = colors.filter { ledIDs.contains($0.key) }
                    if output != previous {
                        try Task.checkCancellation()
                        try await Task { try await acquired.send(output) }.value
                        onFrame?(colors)
                        previous = output
                    }
                    try await Task.sleep(until: deadline, clock: .continuous)
                }
            } catch {
                if !Task.isCancelled { await self?.sendFailed(error, runID: id) }
            }
        }
    }

    private func frame(layout: KeyboardLayout) -> [String: RGB]? {
        guard let settings else { return nil }
        let now = seconds
        events.removeAll { now - $0.time > 14 }
        return PerKeyShader.render(time: settings.mode == .keyframeClip ? now - clipStart : now, layout: layout, events: events, mode: settings.mode,
                                   primary: settings.primary, secondary: settings.secondary, speed: settings.speed,
                                   paint: settings.paint, clip: settings.clip, brightness: settings.brightness)
    }

    private func sendFailed(_ error: any Error, runID: UUID) {
        guard self.runID == runID else { return }
        let report = status
        let message = String(describing: error)
        pump = nil
        Task {
            guard self.runID == runID else { return }
            try? await stopAndRelease()
            report?(.failed(message))
        }
    }

    private func finish() async throws {
        guard let lease else { return }
        runID = nil
        pump?.cancel()
        eventTask?.cancel()
        let eventTask = self.eventTask
        self.eventTask = nil
        let restoreBy = restoreDelay > .zero ? ContinuousClock.now + restoreDelay : nil
        status?(.restoring)
        await pump?.value
        await eventTask?.value
        pump = nil
        do {
            try await lease.release()
            if let restoreBy { try await Task.sleep(until: restoreBy, clock: .continuous) }
            self.lease = nil
            activeLayout = nil
            settings = nil
            events.removeAll()
            status?(.stopped)
            status = nil
        } catch {
            status?(.failed(String(describing: error)))
            throw error
        }
    }

    private var seconds: Double {
        let duration = epoch.duration(to: .now).components
        return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
    }
}
