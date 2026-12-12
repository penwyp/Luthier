import Foundation
import KeyboardKit

#if os(macOS)
import IOKit.hid

public final class IOKitTransport: HIDTransport {
    public let usbSerial: String?
    public let locationID: UInt32?
    public let hasEvents: Bool

    private let connection: HIDConnection
    private let session: ReportSession
    private let receiveTask: Task<Void, Never>

    private init(endpoints: [EndpointDescriptor], connection: HIDConnection, policy: FramePolicy,
                 usbSerial: String?, locationID: UInt32?) {
        self.connection = connection
        self.usbSerial = usbSerial
        self.locationID = locationID
        hasEvents = endpoints.contains { $0.role == .events }
        let session = ReportSession(endpoints: endpoints, policy: policy) { endpoint, payload, report in
            try connection.write(endpoint, payload: payload, report: report, policy: policy)
            return []
        }
        self.session = session
        receiveTask = Task {
            for await report in connection.reports { await session.receive(report) }
            await session.close()
        }
    }

    public static func discover(template: KeyboardTemplate, rule: DeviceMatchRule, policy: FramePolicy,
                                validateEndpoints: (DeviceMatchRule) -> Bool) throws -> [IOKitTransport] {
        try TemplateValidator.validate(template)
        guard template.matches.contains(rule), validateEndpoints(rule) else { throw TransportError.invalidTemplate }

        let controlDevices = enumerate(rule: rule, events: false)
        guard !controlDevices.isEmpty else { return [] }
        let eventDevices = enumerate(rule: rule, events: true)
        let devices = controlDevices.union(eventDevices).filter { device in
            switch property(device, kIOHIDTransportKey) as? String {
            case "USB": rule.link != .bluetooth
            case "Bluetooth", "Bluetooth Low Energy": rule.link == .bluetooth
            default: false
            }
        }

        let groups = Dictionary(grouping: devices) { device in
            let location = (property(device, kIOHIDLocationIDKey) as? NSNumber)?.uint32Value
            let serial = property(device, kIOHIDSerialNumberKey) as? String
            // Without a USB location or serial, never join sibling interfaces by VID/PID alone.
            return PhysicalDevice(locationID: location == 0 ? nil : location,
                                  serial: location == nil || location == 0 ? serial : nil,
                                  isolatedID: (location == nil || location == 0) && serial?.isEmpty != false
                                    ? registryID(device) : nil)
        }

        var results: [IOKitTransport] = []
        var lastError: Error?
        for (physical, devices) in groups.sorted(by: { ($0.key.locationID ?? 0) < ($1.key.locationID ?? 0) }) {
            var bindings: [EndpointDescriptor: IOHIDDevice] = [:]
            for endpoint in rule.endpoints {
                let candidates = devices.filter { device in
                    guard IOHIDDeviceConformsTo(device, UInt32(endpoint.usagePage), UInt32(endpoint.usage)) else {
                        return false
                    }
                    if endpoint.role == .events { return true }
                    return property(device, kIOHIDPrimaryUsagePageKey) as? Int == Int(endpoint.usagePage) &&
                        property(device, kIOHIDMaxOutputReportSizeKey) as? Int == endpoint.reportSize
                }
                if candidates.count > 1 {
                    if endpoint.role == .events { continue }
                    lastError = TransportError.ambiguousEndpoint
                    bindings.removeAll()
                    break
                }
                bindings[endpoint] = candidates.first
            }
            guard let command = bindings.first(where: { $0.key.role == .command })?.value,
                  rule.link != .receiver || bindings.keys.contains(where: { $0.role == .receiver }) else { continue }
            do {
                let connection = try HIDConnection(bindings: bindings)
                results.append(IOKitTransport(endpoints: connection.endpoints, connection: connection,
                                             policy: policy,
                                             usbSerial: property(command, kIOHIDSerialNumberKey) as? String,
                                             locationID: physical.locationID))
            } catch {
                lastError = error
            }
        }
        if results.isEmpty, let lastError { throw lastError }
        return results
    }

    public func send(role: EndpointRole, payload: [UInt8]) async throws {
        try await session.send(role: role, payload: payload)
    }

    public func request(role: EndpointRole, payload: [UInt8], expectPrefix: [UInt8],
                        timeout: Duration) async throws -> [UInt8] {
        try await requestBatch(role: role, payloads: [payload], expectPrefix: expectPrefix, timeout: timeout)
    }

    public func requestBatch(role: EndpointRole, payloads: [[UInt8]], expectPrefix: [UInt8],
                             timeout: Duration) async throws -> [UInt8] {
        try await session.request(role: role, payloads: payloads, expectPrefix: expectPrefix, timeout: timeout)
    }

    public func inputs(role: EndpointRole) async -> AsyncStream<[UInt8]> { await session.inputs(role: role) }

    deinit {
        connection.close()
        receiveTask.cancel()
    }

    private static func enumerate(rule: DeviceMatchRule, events: Bool) -> Set<IOHIDDevice> {
        let endpoints = rule.endpoints.filter { ($0.role == .events) == events }
        guard !endpoints.isEmpty else { return [] }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matchers = endpoints.map { endpoint in
            [
                kIOHIDVendorIDKey as String: Int(rule.vid),
                kIOHIDProductIDKey as String: Int(rule.pid),
                (events ? kIOHIDDeviceUsagePageKey : kIOHIDPrimaryUsagePageKey) as String: Int(endpoint.usagePage),
                (events ? kIOHIDDeviceUsageKey : kIOHIDPrimaryUsageKey) as String: Int(endpoint.usage),
            ]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matchers as CFArray)
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        // The connection owns its HID clients independently of the enumeration manager.
        return Set(devices.compactMap { IOHIDDeviceCreate(kCFAllocatorDefault, IOHIDDeviceGetService($0)) })
    }

    private struct PhysicalDevice: Hashable {
        let locationID: UInt32?
        let serial: String?
        let isolatedID: UInt64?
    }
}

private func property(_ device: IOHIDDevice, _ key: String) -> CFTypeRef? {
    IOHIDDeviceGetProperty(device, key as CFString)
}

private func registryID(_ device: IOHIDDevice) -> UInt64 {
    var id: UInt64 = 0
    IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &id)
    return id
}

/// IOKit objects, output calls and shutdown are confined to one serial dispatch queue.
private final class HIDConnection: @unchecked Sendable {
    private final class CallbackContext {
        let endpoints: [EndpointDescriptor]
        let buffer: UnsafeMutablePointer<UInt8>
        let continuation: AsyncStream<InputReport>.Continuation

        init(endpoints: [EndpointDescriptor], size: Int, continuation: AsyncStream<InputReport>.Continuation) {
            self.endpoints = endpoints
            self.buffer = .allocate(capacity: size)
            self.continuation = continuation
        }

        deinit { buffer.deallocate() }
    }

    let reports: AsyncStream<InputReport>
    private let continuation: AsyncStream<InputReport>.Continuation
    private let queue = DispatchQueue(label: "app.luthier.hid")
    private let bindings: [EndpointDescriptor: IOHIDDevice]
    private let devices: Set<IOHIDDevice>
    private var closed = false

    var endpoints: [EndpointDescriptor] { Array(bindings.keys) }

    init(bindings: [EndpointDescriptor: IOHIDDevice]) throws {
        var opened = Set<IOHIDDevice>()
        for device in Set(bindings.values) {
            let roles = bindings.compactMap { $0.value == device ? $0.key.role : nil }
            let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            guard result == kIOReturnSuccess else {
                if roles.allSatisfy({ $0 == .events }) { continue }
                for previous in opened { IOHIDDeviceClose(previous, IOOptionBits(kIOHIDOptionsTypeNone)) }
                throw TransportError.opening(roles.contains(.command) ? .command : .receiver, result)
            }
            opened.insert(device)
        }
        self.bindings = bindings.filter { opened.contains($0.value) }
        devices = opened
        (reports, continuation) = AsyncStream.makeStream()

        for device in devices {
            let endpoints = self.bindings.compactMap { $0.value == device ? $0.key : nil }
            let size = max(1, property(device, kIOHIDMaxInputReportSizeKey) as? Int ?? 64)
            let context = CallbackContext(endpoints: endpoints, size: size, continuation: continuation)
            let retained = Unmanaged.passRetained(context)
            IOHIDDeviceSetDispatchQueue(device, queue)
            IOHIDDeviceRegisterInputReportCallback(device, context.buffer, size, { pointer, result, _, _, id, data, length in
                guard let pointer, result == kIOReturnSuccess, length > 0 else { return }
                let context = Unmanaged<CallbackContext>.fromOpaque(pointer).takeUnretainedValue()
                let report = Array(UnsafeBufferPointer(start: data, count: length))
                for endpoint in context.endpoints {
                    if let payload = ReportFraming.input(report, reportID: id, endpoint: endpoint) {
                        context.continuation.yield(InputReport(role: endpoint.role, payload: payload))
                    }
                }
            }, retained.toOpaque())
            IOHIDDeviceRegisterRemovalCallback(device, { pointer, _, _ in
                guard let pointer else { return }
                let context = Unmanaged<CallbackContext>.fromOpaque(pointer).takeUnretainedValue()
                context.continuation.finish()
            }, retained.toOpaque())
            // This block runs after all callbacks referencing the input buffer have drained.
            IOHIDDeviceSetCancelHandler(device) { retained.release() }
            IOHIDDeviceActivate(device)
        }
    }

    func write(_ endpoint: EndpointDescriptor, payload: [UInt8], report: [UInt8], policy: FramePolicy) throws {
        try queue.sync {
            guard !closed else { throw TransportError.disconnected }
            guard let device = bindings[endpoint] else { throw TransportError.missingEndpoint(endpoint.role) }
            try policy.check(endpoint: endpoint, frame: payload)
            let result = report.withUnsafeBufferPointer { buffer in
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(endpoint.reportId ?? 0),
                                     buffer.baseAddress!, buffer.count)
            }
            guard result == kIOReturnSuccess else { throw TransportError.io(result) }
        }
    }

    func close() {
        queue.sync {
            guard !closed else { return }
            closed = true
            for device in devices {
                IOHIDDeviceCancel(device)
                IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            }
            continuation.finish()
        }
    }
}
#endif
