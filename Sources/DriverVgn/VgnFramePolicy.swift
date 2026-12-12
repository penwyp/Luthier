import KeyboardKit

public enum VgnFramePolicy {
    public static func validate(template: KeyboardTemplate) throws {
        try TemplateValidator.validate(template)
        let variant: String
        switch template.id {
        case "vgn.v98pro-v4-1k.ansi": variant = "1k"
        case "vgn.v98pro-v4-8k.ansi": variant = "dual8k"
        default: throw TemplateError.invalid("未知的 VGN 模板")
        }
        guard template.schema == 2, template.vendor == "VGN", template.driver == VgnDevice.driverID,
              template.matches.count == 2, Set(template.matches.map(\.link)) == [.wired, .receiver],
              template.matches.allSatisfy({ isPlaceholder($0, variant: variant) }) else {
            throw TemplateError.invalid("VGN 未标定模板必须使用隔离的有线与单设备接收器占位规则")
        }
        guard template.layout.oledRect != nil, template.capabilities.oledSlots, let spec = template.oled,
              spec.kind == .dotMatrix, spec.pixelFormat == .rgb888, spec.width == 7, spec.height == 7,
              spec.minFrameMs == 50, spec.maxFrames == 60, spec.nativePresets == 7, spec.supportsNativePresets == true,
              spec.slots.allSatisfy({ $0.opcode == 0 && $0.page != 0 }),
              Set(spec.slots.map(\.page)).count == spec.slots.count else {
            throw TemplateError.invalid("VGN V98Pro V4 需要 7×7 RGB888 点阵屏及有效的情绪槽")
        }
    }

    // Both USB IDs and the product sentinel are mandatory. An override cannot
    // turn this pending profile into a match for an unrelated USB keyboard.
    private static func isPlaceholder(_ rule: DeviceMatchRule, variant: String) -> Bool {
        let marker = "__LUTHIER_PENDING_CAPTURE_VGN_V98PRO_V4_\(variant.uppercased())_\(rule.link.rawValue.uppercased())__"
        let placeholder = EndpointDescriptor(role: .command, usagePage: .max, usage: .max, reportId: nil, reportSize: 2)
        return rule.vid == .max && rule.pid == .max && rule.productNameContains == [marker] &&
            rule.variantId == variant && rule.pairedPid == nil && rule.interfaceNumber == nil &&
            rule.endpoints == [placeholder] && (rule.link == .wired || rule.resolvedReceiverTopology == .dedicatedSingleDevice)
    }

    public static func make(template: KeyboardTemplate, commandTable table: VgnCommandTable = VgnWireProfile.v98ProV4) -> FramePolicy {
        let endpoints = (try? validate(template: template)) == nil ? [] :
            template.matches.compactMap { try? table.endpoint(for: $0) }
        let blocked = Set(table.opcodes.filter { $0.key.forbidden }.values)
        return FramePolicy(denyReason: { _, frame in
            guard case .verified = table.verificationState else { return VgnWireProfile.pendingMessage }
            guard let opcode = frame.first else { return "拒绝空命令" }
            return blocked.contains(opcode) ? "禁止复位、DFU 和固件更新" : nil
        }, allowRejection: { endpoint, frame in
            guard endpoints.contains(endpoint), let opcode = frame.first,
                  let command = table.opcodes.first(where: { $0.value == opcode })?.key,
                  VgnPacket.accepts(frame, command: command, capacity: endpoint.payloadSize, template: template) else {
                return "VGN 端点、命令或帧格式不在白名单内"
            }
            return nil
        })
    }

    /// Exercise the deny path offline, including both ways of issuing a HID write.
    public static func verify(template: KeyboardTemplate,
                              commandTable table: VgnCommandTable = VgnWireProfile.v98ProV4) throws -> Int {
        try validate(template: template)
        let policy = make(template: template, commandTable: table)
        var checks = 0
        for rule in template.matches {
            var endpoint = try table.endpoint(for: rule)
            switch table.verificationState {
            case .pendingCapture:
                for type in [HIDReportType.output, .feature] {
                    endpoint.reportType = type
                    for opcode in UInt8.min...UInt8.max {
                        do {
                            try policy.check(endpoint: endpoint, frame: [opcode, 0])
                            throw TemplateError.invalid("未标定 VGN 模板意外放行了 HID 写入")
                        } catch let PolicyError.forbidden(_, _, reason) where reason == VgnWireProfile.pendingMessage {
                            checks += 1
                        }
                    }
                }
            case .verified:
                // Empty single-packet requests are valid only for queries and explicit commit.
                for opcode in UInt8.min...UInt8.max {
                    let frame: [UInt8] = [opcode, 1, 0, 0, 0, 1, 0, 0, 0]
                    let allowed = table.opcodes.contains { $0.value == opcode && !$0.key.forbidden && !$0.key.hasBody }
                    do {
                        try policy.check(endpoint: endpoint, frame: frame)
                        guard allowed else { throw TemplateError.invalid("VGN 写入策略放行了非法命令") }
                    } catch PolicyError.forbidden where !allowed {}
                    checks += 1
                }
            }
        }
        return checks
    }
}
