import Foundation
import KeyboardKit

/// One HID interface. Probe results never contain the raw hardware serial.
public struct HIDProbeEntry: Codable, Sendable {
    public let vid: UInt16
    public let pid: UInt16
    public let productName: String?
    public let manufacturer: String?
    public let transport: String?
    public let maskedSerial: String?
    public let hasSerial: Bool
    public let locationID: UInt32?
    public let interfaceNumber: Int?
    public let primaryUsagePage: UInt16
    public let primaryUsage: UInt16
    public let maxInputReportSize: Int
    public let maxOutputReportSize: Int
    public let maxFeatureReportSize: Int

    /// The CLI and the app share a format that never includes a raw serial.
    package func probeLine(matchingTemplateIDs: [String]) -> String {
        let entry = self
        let ids = String(format: "%04X:%04X", entry.vid, entry.pid)
        let usage = String(format: "%04X:%04X", entry.primaryUsagePage, entry.primaryUsage)
        return "\(ids) \(entry.manufacturer ?? "—") · \(entry.productName ?? "—") [\(entry.transport ?? "—")] " +
              "serial=\(entry.maskedSerial ?? "—") location=\(entry.locationID.map(String.init) ?? "—") " +
              "interface=\(entry.interfaceNumber.map(String.init) ?? "—") usage=\(usage) " +
              "input=\(entry.maxInputReportSize) output=\(entry.maxOutputReportSize) feature=\(entry.maxFeatureReportSize) " +
              "templates=\(matchingTemplateIDs.isEmpty ? "—" : matchingTemplateIDs.joined(separator: ","))"
    }

    /// Candidate check using the primary usage visible to a noninvasive probe.
    public func matches(rule: DeviceMatchRule, endpoint: EndpointDescriptor, schema: Int) -> Bool {
        primaryUsagePage == endpoint.usagePage && primaryUsage == endpoint.usage &&
            supports(rule: rule, endpoint: endpoint, schema: schema)
    }

    fileprivate func supports(rule: DeviceMatchRule, endpoint: EndpointDescriptor, schema: Int) -> Bool {
        guard vid == rule.vid, pid == rule.pid else { return false }
        switch transport {
        case "USB": guard rule.link != .bluetooth else { return false }
        case "Bluetooth", "Bluetooth Low Energy": guard rule.link == .bluetooth else { return false }
        default: return false
        }
        if let names = rule.productNameContains, !names.isEmpty {
            guard let productName, names.contains(where: { productName.localizedCaseInsensitiveContains($0) }) else {
                return false
            }
        }
        if let number = endpoint.interfaceNumber ?? rule.interfaceNumber, interfaceNumber != number { return false }
        if let size = endpoint.inputReportSize, maxInputReportSize < size { return false }
        if let size = endpoint.featureReportSize, maxFeatureReportSize < size { return false }
        // Schema 1 event reports were input-only, before the reportType field existed.
        let type = schema == 1 && endpoint.role == .events ? .input : endpoint.reportType
        switch type {
        case .input: return maxInputReportSize >= endpoint.reportSize
        case .output: return maxOutputReportSize >= endpoint.reportSize
        case .feature: return maxFeatureReportSize >= endpoint.reportSize
        }
    }
}

#if os(macOS)
import IOKit.hid

public final class IOKitTransport: HIDTransport {
    public let usbSerial: String?
    public let locationID: UInt32?
    public let hasEvents: Bool

    private let connection: HIDConnection
    private let session: ReportSession
    private let receiveTask: Task<Void, Never>

    private init(connection: HIDConnection, policy: FramePolicy, classifier: any ResponseClassifier,
                 timeoutRecovery: TimeoutRecoveryPolicy, usbSerial: String?, locationID: UInt32?) {
        self.connection = connection
        self.usbSerial = usbSerial
        self.locationID = locationID
        hasEvents = connection.endpoints.contains { $0.role == .events }
        let session = ReportSession(endpoints: connection.endpoints, policy: policy, classifier: classifier,
                                    timeoutRecovery: timeoutRecovery, readFeature: connection.readFeature) { report in
            try connection.write(report)
            return []
        }
        self.session = session
        receiveTask = Task {
            for await report in connection.reports { await session.receive(report) }
            await session.close()
        }
    }

    /// Read registry metadata only. No device is opened, seized or sent a report.
    public static func probeAllDevices() -> [HIDProbeEntry] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        return devices.map(HIDProbeEntry.init(device:)).sorted { lhs, rhs in
            (lhs.vid, lhs.pid, lhs.locationID ?? 0, lhs.interfaceNumber ?? -1, lhs.primaryUsagePage, lhs.primaryUsage) <
                (rhs.vid, rhs.pid, rhs.locationID ?? 0, rhs.interfaceNumber ?? -1, rhs.primaryUsagePage, rhs.primaryUsage)
        }
    }

    public static func discover(template: KeyboardTemplate, rule: DeviceMatchRule, policy: FramePolicy,
                                classifier: any ResponseClassifier = PrefixResponseClassifier(),
                                timeoutRecovery: TimeoutRecoveryPolicy = .markUnsynchronized,
                                validateEndpoints: (DeviceMatchRule) -> Bool) throws -> [IOKitTransport] {
        try TemplateValidator.validate(template)
        guard template.matches.contains(rule), validateEndpoints(rule) else { throw TransportError.invalidTemplate }

        let controlDevices = enumerate(rule: rule, events: false)
        guard !controlDevices.isEmpty else { return [] }
        let eventDevices = enumerate(rule: rule, events: true)
        // A shared HID service can expose both command and event collections.
        // Independent managers create distinct clients for the same registry entry.
        var seen = Set<UInt64>()
        let devices = controlDevices.union(eventDevices).filter { device in
            let id = registryID(device)
            return id == 0 || seen.insert(id).inserted
        }
        let entries = Dictionary(uniqueKeysWithValues: devices.map { ($0, HIDProbeEntry(device: $0)) })

        let groups = Dictionary(grouping: devices) { device in
            let location = entries[device]?.locationID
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
                    guard let entry = entries[device],
                          IOHIDDeviceConformsTo(device, UInt32(endpoint.usagePage), UInt32(endpoint.usage)) else {
                        return false
                    }
                    // Events may live on a secondary collection.
                    if endpoint.role == .events {
                        return entry.supports(rule: rule, endpoint: endpoint, schema: template.schema)
                    }
                    return entry.matches(rule: rule, endpoint: endpoint, schema: template.schema)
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
                  rule.resolvedReceiverTopology != .sharedMultiDevice ||
                    bindings.keys.contains(where: { $0.role == .receiver }) else { continue }
            do {
                let connection = try HIDConnection(bindings: bindings)
                results.append(IOKitTransport(connection: connection, policy: policy, classifier: classifier,
                                             timeoutRecovery: timeoutRecovery,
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

    public func sendFeature(role: EndpointRole, payload: [UInt8]) async throws {
        try await session.send(role: role, payload: payload, feature: true)
    }

    public func getFeature(role: EndpointRole, reportID: UInt8?, length: Int) async throws -> [UInt8] {
        try await session.getFeature(role: role, reportID: reportID, length: length)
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

private extension HIDProbeEntry {
    init(device: IOHIDDevice) {
        func uint16(_ key: String) -> UInt16 { UInt16(exactly: property(device, key) as? Int ?? 0) ?? 0 }
        let serial = (property(device, kIOHIDSerialNumberKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        vid = uint16(kIOHIDVendorIDKey)
        pid = uint16(kIOHIDProductIDKey)
        productName = property(device, kIOHIDProductKey) as? String
        manufacturer = property(device, kIOHIDManufacturerKey) as? String
        transport = property(device, kIOHIDTransportKey) as? String
        hasSerial = !serial.isEmpty
        maskedSerial = hasSerial ? "****" + (serial.count > 4 ? String(serial.suffix(4)) : "") : nil
        locationID = (property(device, kIOHIDLocationIDKey) as? NSNumber)?.uint32Value
        interfaceNumber = Self.usbInterfaceNumber(device)
        primaryUsagePage = uint16(kIOHIDPrimaryUsagePageKey)
        primaryUsage = uint16(kIOHIDPrimaryUsageKey)
        maxInputReportSize = property(device, kIOHIDMaxInputReportSizeKey) as? Int ?? 0
        maxOutputReportSize = property(device, kIOHIDMaxOutputReportSizeKey) as? Int ?? 0
        maxFeatureReportSize = property(device, kIOHIDMaxFeatureReportSizeKey) as? Int ?? 0
    }

    static func usbInterfaceNumber(_ device: IOHIDDevice) -> Int? {
        if let number = property(device, "InterfaceNumber") as? Int { return number }
        // On USB the number is commonly available only on the parent USB interface.
        let options = IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)
        return IORegistryEntrySearchCFProperty(IOHIDDeviceGetService(device), kIOServicePlane,
                                               "bInterfaceNumber" as CFString, kCFAllocatorDefault,
                                               options) as? Int
    }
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
    private let bindings: [EndpointRole: IOHIDDevice]
    private let devices: Set<IOHIDDevice>
    private var closed = false

    let endpoints: [EndpointDescriptor]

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
        let active = bindings.filter { opened.contains($0.value) }
        self.bindings = Dictionary(uniqueKeysWithValues: active.map { ($0.key.role, $0.value) })
        endpoints = Array(active.keys)
        devices = opened
        (reports, continuation) = AsyncStream.makeStream()

        for device in devices {
            let endpoints = active.compactMap { $0.value == device ? $0.key : nil }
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

    func write(_ report: PreparedReport) throws {
        try queue.sync {
            guard !closed else { throw TransportError.disconnected }
            let endpoint = report.endpoint
            guard let device = bindings[endpoint.role] else { throw TransportError.missingEndpoint(endpoint.role) }
            let type = endpoint.reportType == .feature ? kIOHIDReportTypeFeature : kIOHIDReportTypeOutput
            let result = report.bytes.withUnsafeBufferPointer { buffer in
                IOHIDDeviceSetReport(device, type, CFIndex(endpoint.reportId ?? 0), buffer.baseAddress!, buffer.count)
            }
            guard result == kIOReturnSuccess else { throw TransportError.io(result) }
        }
    }

    func readFeature(_ endpoint: EndpointDescriptor, reportID: UInt8?, length: Int) throws -> [UInt8] {
        try queue.sync {
            guard !closed else { throw TransportError.disconnected }
            guard let device = bindings[endpoint.role] else { throw TransportError.missingEndpoint(endpoint.role) }
            var report = [UInt8](repeating: 0, count: length)
            var count = length
            let result = report.withUnsafeMutableBufferPointer { buffer in
                IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, CFIndex(reportID ?? 0),
                                     buffer.baseAddress!, &count)
            }
            guard result == kIOReturnSuccess else { throw TransportError.io(result) }
            guard (1...length).contains(count) else { throw TransportError.invalidReportSize }
            return Array(report.prefix(count))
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
