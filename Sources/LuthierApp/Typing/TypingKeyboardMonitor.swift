import ApplicationServices
import Foundation
import IOKit
@preconcurrency import IOKit.hid
import KeyboardKit

/// Resolve physical identity separately from the layout catalog. A receiver
/// shared by multiple models does not tell us which keyboard sent a key.
struct TypingKeyboardDevice: Equatable {
    let vendorID: UInt16
    let productID: UInt16
    let product: String
    let transport: String
    let builtIn: Bool

    private static func normalized(_ name: String) -> String {
        var value = name.lowercased().filter { $0.isLetter || $0.isNumber }
        if value.hasPrefix("asus") { value.removeFirst(4) }
        return value
    }

    func presentation(in catalog: [KeyboardTemplate]) -> TypingKeyboardPresentation? {
        let external = ["USB", "Bluetooth", "Bluetooth Low Energy"]
        let internalBus = ["SPI", "I2C", "FIFO", "Serial", "Apple Internal"]
        let internalKeyboard = builtIn || internalBus.contains(transport)
        guard internalKeyboard || external.contains(transport) else { return nil }
        let label = product.isEmpty ? "外接键盘" : String(product.prefix(120))
        if internalKeyboard {
            // Internal location alone does not establish laptop model or region.
            let laptop = (vendorID == 0x05ac || vendorID == 0) &&
                (product.localizedCaseInsensitiveContains("Apple Internal Keyboard") ||
                 product.localizedCaseInsensitiveContains("MacBook"))
            return .init(kind: laptop ? "macbook" : "unknown",
                         name: laptop ? "MacBook 内置键盘" : (product.isEmpty ? "内置键盘" : label),
                         detail: laptop ? "US ANSI 参考图" : "未收录此布局")
        }
        let name = Self.normalized(product)
        let candidates = catalog.filter { template in
            guard !template.matches.isEmpty else { return false }
            let exactName = !name.isEmpty && name == Self.normalized(template.model)
            return template.matches.contains { rule in
                guard rule.vid == vendorID else { return false }
                if let hints = rule.productNameContains, !hints.isEmpty,
                   !hints.contains(where: { product.localizedCaseInsensitiveContains($0) }) {
                    return false
                }
                if let paired = rule.pairedPid {
                    return paired == productID || (rule.pid == productID && exactName)
                }
                if rule.pid == productID {
                    return rule.link != .receiver || rule.resolvedReceiverTopology == .dedicatedSingleDevice || exactName
                }
                // A Bluetooth keyboard may report a different PID than USB.
                return transport.hasPrefix("Bluetooth") && exactName
            }
        }
        guard candidates.count == 1, let template = candidates.first else {
            return .init(kind: "unknown", name: label, detail: "未收录此布局")
        }
        return .init(kind: "template", name: template.model, detail: template.formFactor, layout: template.layout)
    }
}

struct TypingKeyboardPresentation: Encodable, Equatable {
    let kind: String
    let name: String
    let detail: String
    var layout: KeyboardLayout? = nil

    static let waiting = Self(kind: "waiting", name: "自动识别", detail: "敲任意练习键以识别设备")
    static let permission = Self(kind: "permission", name: "自动识别未授权", detail: "输入监控权限未开启，仍可练习")
    static let unavailable = Self(kind: "unavailable", name: "暂时无法识别键盘", detail: "可继续练习")
}

/// Non-exclusive and active only while the practice view is in the foreground.
/// No character, usage code, raw report, or identity serial leaves this monitor.
@MainActor
final class TypingKeyboardMonitor {
    // These are transferred only into a synchronous assumeIsolated callback
    // on the main run loop, never queued or retained across threads.
    private struct InputDelivery: @unchecked Sendable {
        let context: UnsafeMutableRawPointer
        let value: IOHIDValue
    }
    private struct RemovalDelivery: @unchecked Sendable {
        let context: UnsafeMutableRawPointer
        let device: IOHIDDevice
    }

    private var manager: IOHIDManager?
    private var selectedDevice: IOHIDDevice?
    private var presentation: TypingKeyboardPresentation?
    private var catalog: [KeyboardTemplate]?
    var onChange: ((TypingKeyboardPresentation) -> Void)?

    func start() {
        guard manager == nil else { return }
        guard CGPreflightListenEventAccess() else { publish(.permission); return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match = [kIOHIDDeviceUsagePageKey as String: 1, kIOHIDDeviceUsageKey as String: 6]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        let keys = [kIOHIDElementUsagePageKey as String: 7]
        IOHIDManagerSetInputValueMatching(manager, keys as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(manager, { context, result, _, value in
            let delivered: IOHIDValue? = value
            guard let context, let delivered, result == kIOReturnSuccess else { return }
            let input = InputDelivery(context: context, value: delivered)
            MainActor.assumeIsolated {
                let monitor = Unmanaged<TypingKeyboardMonitor>.fromOpaque(input.context).takeUnretainedValue()
                monitor.received(input.value)
            }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, result, _, device in
            let delivered: IOHIDDevice? = device
            guard let context, let delivered, result == kIOReturnSuccess else { return }
            let removal = RemovalDelivery(context: context, device: delivered)
            MainActor.assumeIsolated {
                let monitor = Unmanaged<TypingKeyboardMonitor>.fromOpaque(removal.context).takeUnretainedValue()
                if monitor.selectedDevice == removal.device {
                    monitor.selectedDevice = nil
                    monitor.publish(.waiting)
                }
            }
        }, context)
        let mode = CFRunLoopMode.commonModes.rawValue
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), mode)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), mode)
            publish(.unavailable)
            return
        }
        self.manager = manager
        // Leaving for a dialog or another app should not flash the board away.
        // The next genuine key press (or active disconnect) determines the source.
        if !["template", "macbook", "unknown"].contains(presentation?.kind ?? "") {
            publish(.waiting)
        }
    }

    func stop() {
        guard let manager else { return }
        self.manager = nil
        selectedDevice = nil
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    func requestPermission() {
        _ = CGRequestListenEventAccess()
        start()
    }

    private func publish(_ value: TypingKeyboardPresentation) {
        guard presentation != value else { return }
        presentation = value
        onChange?(value)
    }

    private func received(_ value: IOHIDValue) {
        guard manager != nil, IOHIDValueGetIntegerValue(value) == 1 else { return }
        let element = IOHIDValueGetElement(value)
        let source: IOHIDDevice? = IOHIDElementGetDevice(element)
        guard IOHIDElementGetUsagePage(element) == 7,
              (4...0xdf).contains(IOHIDElementGetUsage(element)),
              let device = source,
              selectedDevice != device else { return }
        func string(_ key: String) -> String { IOHIDDeviceGetProperty(device, key as CFString) as? String ?? "" }
        func number(_ key: String) -> NSNumber? { IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber }
        let deviceInfo = TypingKeyboardDevice(
            vendorID: number(kIOHIDVendorIDKey)?.uint16Value ?? 0,
            productID: number(kIOHIDProductIDKey)?.uint16Value ?? 0,
            product: string(kIOHIDProductKey), transport: string(kIOHIDTransportKey),
            builtIn: number(kIOHIDBuiltInKey)?.boolValue ?? false)
        if catalog == nil { catalog = (try? TemplateRegistry().load().templates) ?? [] }
        guard let next = deviceInfo.presentation(in: catalog ?? []) else { return }
        selectedDevice = device
        publish(next)
    }
}
