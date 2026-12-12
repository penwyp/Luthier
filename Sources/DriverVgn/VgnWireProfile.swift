import Foundation
import HIDTransport
import KeyboardKit

public enum VgnProtocolVerificationState: Sendable, Equatable {
    case pendingCapture(note: String)
    case verified(captureRef: String)
}

public enum VgnCommand: CaseIterable, Hashable, Sendable {
    case status, battery, readSettings, readEffect
    case setting, effect, directMode, directColors, mapping, socdPairs, macros
    case upload, slot, preset, pageEnabled, page, profile, commit
    case reset, dfu, firmwareUpdate

    var forbidden: Bool {
        switch self {
        case .reset, .dfu, .firmwareUpdate: true
        case .status, .battery, .readSettings, .readEffect, .setting, .effect, .directMode, .directColors,
             .mapping, .socdPairs, .macros, .upload, .slot, .preset, .pageEnabled, .page, .profile, .commit: false
        }
    }

    var hasBody: Bool {
        switch self {
        case .status, .battery, .readSettings, .readEffect, .commit: false
        default: true
        }
    }
}

/// No opcode, report number or response marker is inferred from a template.
/// Only tests supply the synthetic command table used by the simulator.
public struct VgnCommandTable: Sendable, Equatable {
    public let verificationState: VgnProtocolVerificationState
    public let reportType: HIDReportType?
    public let reportID: UInt8?
    public let featureSize: Int?
    public let opcodes: [VgnCommand: UInt8]
    public let ack: UInt8?
    public let nak: UInt8?
    public let event: UInt8?

    public init(verificationState: VgnProtocolVerificationState, reportType: HIDReportType? = nil,
                reportID: UInt8? = nil, featureSize: Int? = nil, opcodes: [VgnCommand: UInt8] = [:],
                ack: UInt8? = nil, nak: UInt8? = nil, event: UInt8? = nil) {
        self.verificationState = verificationState
        self.reportType = reportType
        self.reportID = reportID
        self.featureSize = featureSize
        self.opcodes = opcodes
        self.ack = ack
        self.nak = nak
        self.event = event
    }

    /// The fixture uses equal report lengths for Set/Get Feature and Output/Input.
    public func endpoint(for rule: DeviceMatchRule) throws -> EndpointDescriptor {
        guard let command = rule.endpoints.first(where: { $0.role == .command }) else {
            throw TransportError.missingEndpoint(.command)
        }
        guard case let .verified(ref) = verificationState else { return command }
        let minimumSize = VgnPacket.headerSize + 2 + (reportID == nil ? 0 : 1)
        guard !ref.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let type = reportType, type != .input, reportID != 0,
              let size = featureSize, (minimumSize...4096).contains(size),
              let ack, let nak, let event, Set([ack, nak, event]).count == 3,
              opcodes.count == VgnCommand.allCases.count, Set(opcodes.values).count == opcodes.count else {
            throw TemplateError.invalid("VGN 命令表不完整或存在冲突")
        }
        return EndpointDescriptor(role: .command, usagePage: command.usagePage, usage: command.usage,
                                  reportId: reportID, reportSize: size, reportType: type,
                                  inputReportSize: size, featureReportSize: size, interfaceNumber: command.interfaceNumber)
    }
}

public enum VgnWireProfile {
    public static let v98ProV4 = VgnCommandTable(
        verificationState: .pendingCapture(note: "待完成 V98Pro V4 实机 USB/2.4G 协议抓包标定")
    )
    static let pendingMessage = "已识别 VGN V98Pro V4，需完成实机协议抓包标定后开启硬件写入"
}

/// Simulator envelope, independent of the as-yet unknown VHUB wire format.
/// Request: one-byte opcode, then transaction, fragment index, fragment count and body length (LE16).
/// Reply: response marker, echoed opcode/transaction/index, body length, body.
enum VgnPacket {
    static let headerSize = 9
    static let correlationSize = 5

    static func accepts(_ bytes: [UInt8], command: VgnCommand, capacity: Int, template: KeyboardTemplate) -> Bool {
        guard bytes.count >= headerSize, bytes.count <= capacity else { return false }
        let index = readUInt16(bytes, at: 3)
        let count = readUInt16(bytes, at: 5)
        let length = readUInt16(bytes, at: 7)
        guard index < count, bytes.count == headerSize + length else { return false }
        if !command.hasBody { return count == 1 && length == 0 }
        guard length > 0, index + 1 == count || bytes.count == capacity else { return false }
        let first = bytes[headerSize]
        switch command {
        case .slot: return count == 1 && length == 1 && Int(first) < (template.oled?.slots.count ?? 0)
        case .preset: return count == 1 && length == 1 && Int(first) < (template.oled?.nativePresets ?? 0)
        case .page, .pageEnabled:
            let known = first == 0 || template.oled?.slots.contains { $0.page == first } == true
            let shape = command == .page ? length == 1 : length == 2 && bytes[headerSize + 1] <= 1
            return count == 1 && known && shape
        case .profile: return count == 1 && length == 1 && first > 0 && Int(first) <= template.capabilities.profileCount
        case .upload: return index != 0 || Int(first) < (template.oled?.slots.count ?? 0)
        default: return true
        }
    }

    static func reply(_ bytes: [UInt8], prefix: [UInt8], classifier: VgnResponseClassifier) throws -> [UInt8] {
        switch classifier.classify(payload: bytes, expectedPrefix: prefix) {
        case .nak: throw TransportError.nak
        case .unrelated, .unsolicited: throw TransportError.invalidRequest
        case .matched: break
        }
        let start = prefix.count + 2
        guard bytes.count >= start else { throw TransportError.invalidReportSize }
        let length = readUInt16(bytes, at: prefix.count)
        guard bytes.count >= start + length, bytes.dropFirst(start + length).allSatisfy({ $0 == 0 }) else {
            throw TransportError.invalidReportSize
        }
        return Array(bytes[start..<start + length])
    }
}
