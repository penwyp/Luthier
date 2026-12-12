import DriverRegistry
import KeyboardKit
import StateStore
import SwiftUI

struct DevicePickerFilter: Sendable {
    enum Feature: String, CaseIterable, Sendable {
        case matrix = "点阵屏", oled = "OLED", multipleKnobs = "多旋钮", advanced = "高级键"
    }

    struct Entry: Identifiable, Sendable {
        let template: KeyboardTemplate
        let features: Set<Feature>
        let search: String
        var id: String { template.id }

        init(_ template: KeyboardTemplate) {
            self.template = template
            var features = Set<Feature>()
            if template.oled?.kind == .dotMatrix { features.insert(.matrix) }
            if template.oled?.kind == .oled { features.insert(.oled) }
            if template.layout.resolvedKnobs.count > 1 { features.insert(.multipleKnobs) }
            if template.advancedKeys?.supportedModes.isEmpty == false { features.insert(.advanced) }
            self.features = features
            search = [template.vendor, template.model, template.formFactor, template.id,
                      "\(template.layout.keys.count)键", features.map(\.rawValue).joined(separator: " ")]
                .map(DevicePickerFilter.normalize).joined(separator: " ")
        }
    }

    let vendors: [String]
    let entries: [Entry]

    init(templates: [KeyboardTemplate]) {
        vendors = Set(templates.map(\.vendor)).sorted()
        entries = templates.map(Entry.init)
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber || $0 == "%" }
    }

    func matches(query: String = "", vendor: String? = nil, features: Set<Feature> = []) -> [Entry] {
        let terms = query.split(whereSeparator: \.isWhitespace).map { Self.normalize(String($0)) }.filter { !$0.isEmpty }
        return entries.filter { item in
            (vendor == nil || vendor == item.template.vendor) && features.isSubset(of: item.features)
                && terms.allSatisfy { item.search.contains($0) }
        }
    }
}

struct DevicePickerPopover: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let studio: StudioModel
    @State private var query = ""
    @State private var vendor: String?
    @State private var features: Set<DevicePickerFilter.Feature> = []
    @State private var hardware: [StudioModel.HardwareCandidate] = []
    @State private var scanning = true
    @FocusState private var searching: Bool

    var body: some View {
        let matches = studio.demoLibrary.matches(query: query, vendor: vendor, features: features)
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionTitle(title: "已连接硬件", icon: "cable.connector")
            hardwareRows
            Divider()
            HStack {
                StudioSectionTitle(title: "演示键盘库", icon: "keyboard")
                Spacer()
                Text("\(matches.count) 款").font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
            }
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.muted)
                TextField("搜索品牌、型号、配列或 ID", text: $query)
                    .textFieldStyle(.plain).focused($searching)
                if !query.isEmpty {
                    Button("清空搜索", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).frame(height: 32).inspectorCard(theme, selected: searching)
            filters
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(matches) { entry in
                        demoRow(entry)
                    }
                }
            }
            .id(matches.map(\.id))
            .overlay {
                if matches.isEmpty {
                    VStack {
                        Text("没有匹配的键盘").foregroundStyle(theme.muted)
                        StudioChip(title: "清除筛选") { query = ""; vendor = nil; features = [] }
                    }
                }
            }
            Divider()
            HStack {
                ThemedSecondaryButton("重新发现", icon: "arrow.clockwise") { studio.reload() }
                Spacer()
                ThemedPrimaryButton(studio.demo ? "使用真实键盘" : "打开演示模式",
                                    icon: studio.demo ? "keyboard" : "play.circle") {
                    studio.setDemo(!studio.demo)
                    dismiss()
                }
            }
        }
        .padding(16).frame(width: 440, height: 548)
        .font(.system(size: 12)).foregroundStyle(theme.text)
        .background(theme.surface)
        .disabled(studio.busy || studio.isUploading)
        .onAppear { searching = true }
        .task(id: studio.choices.map(\.id)) {
            scanning = true
            let rows = await studio.hardwareCandidates()
            guard !Task.isCancelled else { return }
            hardware = rows
            scanning = false
        }
    }

    @ViewBuilder private var hardwareRows: some View {
        if scanning || hardware.isEmpty {
            Text(scanning ? "正在查找键盘…" : "尚未发现键盘").foregroundStyle(theme.muted)
        } else {
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(hardware) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                studio.chooseHardware(row)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(row.template.model).fontWeight(.semibold).lineLimit(1)
                                    badge(row.identity.link.connectionTitle)
                                    Spacer(minLength: 0)
                                    BatteryLabel(battery: row.choiceID == studio.selection && !studio.demo
                                                 ? studio.status.battery : row.battery)
                                    Text(row.verification).font(.caption).foregroundStyle(theme.muted)
                                    if !studio.demo, let id = row.choiceID, id == studio.selection {
                                        Image(systemName: "checkmark").foregroundStyle(theme.accentText)
                                    }
                                }
                                .frame(minHeight: 25).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            if row.ambiguous {
                                Text("检测到多个匹配版本，请点选实际使用的型号。")
                                    .font(.caption).foregroundStyle(theme.emphasisText)
                            }
                            if !row.profiles.isEmpty {
                                ScrollView(.horizontal) {
                                    HStack {
                                        Text("选用档案").foregroundStyle(theme.muted)
                                        ForEach(row.profiles, id: \.self) { profile in
                                            StudioChip(title: profile.displayLabel, selected: studio.storageKey == profile, compact: true) {
                                                studio.chooseHardware(row, profile: profile)
                                                dismiss()
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(8).inspectorCard(theme)
                    }
                }
            }
            .frame(maxHeight: 122).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 7) {
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    StudioChip(title: "全部", selected: vendor == nil && features.isEmpty, compact: true) {
                        vendor = nil
                        features = []
                    }
                    ForEach(studio.demoLibrary.vendors, id: \.self) { brand in
                        StudioChip(title: brand, selected: vendor == brand, compact: true) {
                            vendor = vendor == brand ? nil : brand
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            HStack(spacing: 5) {
                ForEach(DevicePickerFilter.Feature.allCases, id: \.self) { feature in
                    StudioChip(title: feature.rawValue, selected: features.contains(feature), compact: true) {
                        features.formSymmetricDifference([feature])
                    }
                }
            }
        }
    }

    private func demoRow(_ item: DevicePickerFilter.Entry) -> some View {
        let board = item.template
        let selected = studio.demo && board.id == studio.template?.id
        return Button {
            studio.chooseDemoTemplate(board.id)
            dismiss()
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(board.model).fontWeight(.semibold).lineLimit(1)
                    Text("\(board.vendor) · \(board.formFactor) · \(board.layout.keys.count) 键")
                        .font(.caption).lineLimit(1).foregroundStyle(theme.muted)
                }
                Spacer(minLength: 0)
                if let display = board.oled { badge(display.kind == .oled ? "OLED" : display.kind.title) }
                let count = board.layout.resolvedKnobs.count
                if count > 0 { badge(count == 1 ? "旋钮" : "\(count) 旋钮") }
                if item.features.contains(.advanced) { badge("高级键") }
                if selected { Image(systemName: "checkmark").foregroundStyle(theme.accentText) }
            }
            .padding(9).inspectorCard(theme, selected: selected)
        }
        .buttonStyle(.plain)
        .help("\(board.model) · \(board.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func badge(_ title: String) -> some View {
        Text(title).font(.system(size: 10, weight: .medium)).fixedSize().foregroundStyle(theme.accentText)
            .padding(.vertical, 3).padding(.horizontal, 6).background(theme.accent.opacity(0.1), in: Capsule())
    }
}
