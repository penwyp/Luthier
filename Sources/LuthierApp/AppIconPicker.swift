import SwiftUI

struct AppIcon: Identifiable, Equatable {
    static let preference = "luthier.appIcon"
    static let standard = AppIcon(id: 23)
    static let original = AppIcon(id: 0)
    static let groups = [
        "键盘与调音", "霓虹幻想", "猫咪与键盘", "机器人工作室", "机械轴与键帽", "无限与几何",
        "奇幻生物", "乐器与声音", "魔法与炼金", "桌面小世界", "自然与光", "太空与未来"
    ]
    private static let names = [
        "原版声波",
        "字母键帽", "四键组合", "折叠字母", "透明机械轴", "迷你键盘", "里拉琴", "音叉", "旋钮", "星光键帽", "琴键波浪",
        "键盘猫", "纸鹤", "无限键环", "复古机器人", "蜂鸟", "回车", "火焰键帽", "键盘星球", "键帽蝴蝶", "魔法键盘",
        "月眠猫", "猫爪按键", "猫耳键帽", "猫咪传送门", "招财猫", "飞天猫", "四键猫脸", "猫尾键盘", "耳机猫", "伸懒腰",
        "方块机器人", "笑脸电脑", "抱轴宇航员", "打字机快跑", "键帽寄居蟹", "掌上街机", "独轮机器人", "机械轴耳机", "笑脸翻盖", "飞碟抓键",
        "弹簧轴", "爱心轴", "透明一角", "晶石裂隙", "拼图键帽", "齿轮轴", "闪电键帽", "拔键器", "霓虹弹簧", "键帽魔方",
        "三叶结", "奇异三角", "键环相扣", "螺旋星系", "双螺旋", "几何方块", "拉链键盘", "太极键阵", "丝带字母", "多米诺",
        "喷泉鲸", "守护龙", "机械水母", "折纸狐", "旋钮猫头鹰", "萤火虫", "章鱼琴手", "键帽锦鲤", "魔术兔", "小键龟",
        "键盘吉他", "三角钢琴", "键盘里拉琴", "黑胶键帽", "高音谱号", "月牙竖琴", "合成器", "小提琴", "轴体耳机", "双键音符",
        "魔术帽", "水晶球", "魔法药水", "键盘魔典", "点亮键帽", "小巫师", "键帽沙漏", "魔法钥匙", "火凤凰", "月光键盘",
        "迷你工作台", "心形打字机", "分体蝴蝶", "键盘滑板", "键鼠搭档", "频谱小屏", "旋钮键盘", "玻璃花园", "分体爱心", "复古街机",
        "机械莲花", "樱花键帽", "空格蜻蜓", "键浪", "山间倒影", "月下极光", "键帽孔雀", "三棱镜", "蘑菇屋", "琴键蝴蝶",
        "键盘火箭", "黑洞", "空间站", "宇航头盔", "键盘行星", "霓虹跑车", "悬浮滑板", "卫星天线", "流星轴", "星空阶梯"
    ]

    let id: Int
    var title: String { id == 0 ? Self.names[0] : String(format: "%02d", id) + " · " + Self.names[id] }
    var image: NSImage? {
        guard let url = Bundle.module.url(forResource: String(format: "%03d", id),
                                          withExtension: "png", subdirectory: "AppIcons") else { return nil }
        return NSImage(contentsOf: url)
    }

    static func sections(matching query: String) -> [(name: String, icons: [AppIcon])] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = Int(search)
        return groups.enumerated().compactMap { index, name in
            let icons = (1...10).map { AppIcon(id: index * 10 + $0) }.filter { icon in
                if let number { return number == icon.id }
                return search.isEmpty || name.contains(search) || icon.title.contains(search)
            }
            return icons.isEmpty ? nil : (name, icons)
        }
    }

    static func saved(in defaults: UserDefaults) -> AppIcon {
        guard let id = defaults.object(forKey: preference) as? Int, names.indices.contains(id) else { return standard }
        return AppIcon(id: id)
    }
}

struct AppIconThumbnail: View {
    let icon: AppIcon
    let size: CGFloat

    var body: some View {
        if let image = icon.image {
            Image(nsImage: image).resizable().interpolation(.high)
                .frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

struct AppIconPicker: View {
    let studio: StudioModel
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                AppIconThumbnail(icon: studio.appIcon, size: 60)
                VStack(alignment: .leading, spacing: 4) {
                    Text("应用图标").font(.title2.bold())
                    Text(studio.appIcon.title).foregroundStyle(theme.muted)
                }
                Spacer()
                TextField("搜索编号或名称", text: $query).textFieldStyle(.roundedBorder).frame(width: 170)
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            let sections = AppIcon.sections(matching: query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(sections, id: \.name) { section in
                        Text(section.name).font(.headline).foregroundStyle(theme.muted)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 8) {
                            ForEach(section.icons) { icon in tile(icon) }
                        }
                        .padding(.bottom, 8)
                    }
                }
                .padding(.trailing, 8)
            }
            .id(query)
            .overlay {
                if sections.isEmpty { ContentUnavailableView.search(text: query) }
            }
            Divider()
            HStack {
                Text("点击即切换运行时的 Dock 图标，重启后保留。").font(.caption).foregroundStyle(theme.muted)
                Spacer()
                StudioChip(title: "原版声波", selected: studio.appIcon == .original) { studio.selectAppIcon(.original) }
                StudioChip(title: "恢复默认", icon: "arrow.counterclockwise") { studio.selectAppIcon(.standard) }
            }
        }
        .padding(20)
        .frame(width: 660, height: 560)
        .background { theme.background }
        .foregroundStyle(theme.text)
    }

    private func tile(_ icon: AppIcon) -> some View {
        let current = icon == studio.appIcon
        return Button { studio.selectAppIcon(icon) } label: {
            VStack(spacing: 0) {
                AppIconThumbnail(icon: icon, size: 88)
                Text(icon.title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .inspectorCard(theme, selected: current, radius: 14)
            .overlay(alignment: .topTrailing) {
                if current {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accentText).padding(5)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
