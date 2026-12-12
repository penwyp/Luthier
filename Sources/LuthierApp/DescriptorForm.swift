import KeyboardKit
import SwiftUI

extension NumericSettingSpec {
    // Snap relative to the declared minimum and trim floating point noise at the endpoints.
    func snapped(_ value: Double) -> Double {
        let ticks = ((Swift.max(min, Swift.min(max, value)) - min) / step).rounded()
        let result = Decimal(min) + Decimal(ticks) * Decimal(step)
        return Swift.min(max, Swift.max(min, NSDecimalNumber(decimal: result).doubleValue))
    }

    func formatted(_ value: Double) -> String {
        let precision = Swift.max(0, -Swift.min(Decimal(step).exponent, Decimal(min).exponent))
        let number = value.formatted(.number.precision(.fractionLength(precision)))
        guard let unit, !unit.isEmpty else { return number }
        return number + (unit == "%" ? "" : " ") + unit
    }
}

extension DeviceSettingDescriptor {
    func unavailableReason(on link: DeviceLink) -> String? {
        if requiresWired && link != .wired { return "需有线连接调节" }
        if links?.contains(link) == false { return "当前连接方式无法调节" }
        return nil
    }

    func optionValue(_ item: OptionItem) -> SettingValue {
        if let number = item.code ?? Int(item.value) {
            switch defaultValue {
            case .uint8: if let byte = UInt8(exactly: number) { return .uint8(byte) }
            case .int: return .int(number)
            default: break
            }
        }
        return .option(item.value)
    }

    func numericValue(_ value: Double) -> SettingValue {
        guard case let .slider(spec) = control else { return defaultValue }
        let number = spec.snapped(value)
        switch defaultValue {
        case .int: if let n = Int(exactly: number) { return .int(n) }
        case .uint8: if let n = UInt8(exactly: number) { return .uint8(n) }
        default: break
        }
        return .double(number)
    }

    func title(for value: SettingValue?) -> String {
        guard let value else { return "未读取" }
        switch control {
        case .toggle: return value == .bool(true) ? "开启" : "关闭"
        case let .slider(spec): return value.numeric.map(spec.formatted) ?? "未识别"
        case let .segmented(options), let .picker(options):
            return options.first { $0.matches(value) }?.label ?? "未识别"
        }
    }
}

extension SettingValue {
    var numeric: Double? {
        switch self {
        case let .uint8(n): Double(n)
        case let .int(n): Double(n)
        case let .double(n): n
        default: nil
        }
    }
}

struct DescriptorSlider: View {
    let spec: NumericSettingSpec
    @Binding var value: Double

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: Binding(get: { value }, set: { value = spec.snapped($0) }),
                   in: spec.min...spec.max, step: spec.step) { Text(spec.title) }
                .labelsHidden().controlSize(.small)
            Text(spec.formatted(value)).font(.caption.monospacedDigit()).fixedSize()
        }
    }
}

struct DescriptorForm: View {
    @Environment(\.studioTheme) private var theme
    let descriptors: [DeviceSettingDescriptor]
    let link: DeviceLink
    let confirmed: [String: SettingValue]
    let drafts: [String: SettingValue]
    let failures: [String: String]
    let edit: (String, SettingValue) -> Void

    var body: some View {
        let grouped = Dictionary(grouping: descriptors, by: \.group)
        var seen = Set<String>()
        let groups = descriptors.map(\.group).filter { seen.insert($0).inserted }
        VStack(alignment: .leading, spacing: 16) {
            ForEach(groups, id: \.self) { group in
                InspectorSection(group) {
                    InspectorFormGrid {
                        ForEach(grouped[group] ?? [], id: \.id) { descriptor in
                            row(descriptor)
                        }
                    }
                }
            }
        }
    }

    private func row(_ descriptor: DeviceSettingDescriptor) -> some View {
        let id = descriptor.id
        let reason = descriptor.unavailableReason(on: link)
        let current = confirmed[id]
        let value = drafts[id] ?? current
        return FormRow(descriptor.title) {
            VStack(alignment: .leading, spacing: 4) {
                control(descriptor, value: value)
                    .disabled(reason != nil)
                if let reason { hint(reason) }
                else if let error = failures[id] { hint(error, warning: true) }
                else if drafts[id] != nil { hint("待应用 · 当前值为「\(descriptor.title(for: current))」") }
                else if current == nil { hint("尚未读取键盘的设置") }
                if let subtitle = descriptor.subtitle { hint(subtitle) }
            }
        }
    }

    private func hint(_ text: String, warning: Bool = false) -> some View {
        Text(text).font(.caption).foregroundStyle(warning ? theme.emphasisText : theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func control(_ d: DeviceSettingDescriptor, value: SettingValue?) -> some View {
        switch d.control {
        case let .picker(options): optionsControl(d, options, value, segmented: options.count <= 4)
        case let .segmented(options): optionsControl(d, options, value, segmented: true)
        case .toggle:
            Toggle(d.title, isOn: Binding(get: { (value ?? d.defaultValue) == .bool(true) },
                                          set: { edit(d.id, .bool($0)) }))
                .toggleStyle(.switch).controlSize(.small)
        case let .slider(spec):
            DescriptorSlider(spec: spec, value: Binding(get: { (value ?? d.defaultValue).numeric ?? spec.min },
                                                         set: { edit(d.id, d.numericValue($0)) }))
        }
    }

    @ViewBuilder
    private func optionsControl(_ d: DeviceSettingDescriptor, _ options: [OptionItem], _ value: SettingValue?,
                                segmented: Bool) -> some View {
        let selection = Binding<Int>(get: {
            guard let value else { return -1 }
            return options.firstIndex { $0.matches(value) } ?? -1
        }, set: { index in
            if options.indices.contains(index) { edit(d.id, d.optionValue(options[index])) }
        })
        if segmented {
            SegmentedControlRow(options: Array(options.indices), selection: selection) { options[$0].label }
                .accessibilityLabel(d.title)
        } else {
            ThemedSelectMenu(d.title, options: Array(options.indices), selection: selection) { i in
                options.indices.contains(i) ? options[i].label : d.title(for: value)
            }
        }
    }
}
