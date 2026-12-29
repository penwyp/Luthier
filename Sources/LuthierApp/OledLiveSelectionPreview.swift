import KeyboardKit
import OledStudio
import SwiftUI

/// Shared artwork for the gallery and the rotation picker.
struct OledGalleryArtwork: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    let asset: OledAssetSummary?
    var animating = false

    var body: some View {
        if let asset {
            OledAssetCover(studio: studio, asset: asset, spec: spec, animating: animating && asset.frameCount > 1)
                .id(asset.id)
        } else {
            Rectangle().fill(theme.surface)
                .aspectRatio(Double(spec.width) / Double(spec.height), contentMode: .fit)
                .overlay { Image(systemName: "photo").foregroundStyle(theme.muted) }
                .clipShape(.rect(cornerRadius: 7))
        }
    }
}


enum OledGalleryLayout {
    static var columns: [GridItem] { [GridItem(.adaptive(minimum: 172), spacing: 12)] }
    static let rowSpacing: CGFloat = 10
    static let workspaceSpacing: CGFloat = 10
    static let markerWidth: CGFloat = 22
}

struct OledGallerySearch: View {
    @Environment(\.studioTheme) private var theme
    let title: String
    @Binding var query: String
    @FocusState.Binding var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(theme.muted).accessibilityHidden(true)
            TextField(title, text: $query).textFieldStyle(.plain).focused($focused)
            if !query.isEmpty {
                Button("清空搜索", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10).frame(height: 28)
        .inspectorCard(theme, radius: 7).frame(maxWidth: 410)
    }
}

/// Shared cover, title baseline, marker slot, and hit target. Enrollment is a separate control.
struct OledGalleryTile<Marker: View>: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    let asset: OledAssetSummary?
    let title: String
    var badge: String? = nil
    let focused: Bool
    // In rotation, a preview can be open without enrolling that card.
    var selected: Bool? = nil
    let animating: Bool
    let open: () -> Void
    @ViewBuilder let marker: () -> Marker

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                OledGalleryArtwork(studio: studio, spec: spec, asset: asset, animating: animating)
                HStack(spacing: 4) {
                    Color.clear.frame(width: OledGalleryLayout.markerWidth, height: 22)
                        .accessibilityHidden(true)
                    Text(title).font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(theme.text).help(title)
                    Spacer(minLength: 3)
                    if let badge { Text(badge).font(.caption2).foregroundStyle(theme.muted).fixedSize() }
                }.frame(height: 22)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(focused ? .isSelected : [])
        .accessibilityHint("打开底部预览")
        .overlay(alignment: .bottomLeading) {
            marker().frame(width: OledGalleryLayout.markerWidth, height: 22)
        }
        .padding(7)
        .inspectorCard(theme, selected: selected ?? focused)
        .overlay {
            if selected ?? focused {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(theme.accentText, lineWidth: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct OledGalleryFocusMarker: View {
    @Environment(\.studioTheme) private var theme
    let selected: Bool
    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(selected ? theme.accentText : theme.muted)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Keep the same control and visual footprint as the library marker; only this action enrolls the card.
struct OledGallerySelectionStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            OledGalleryFocusMarker(selected: configuration.isOn)
                .frame(width: OledGalleryLayout.markerWidth, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("加入轮播")
        .accessibilityValue(configuration.isOn ? "已选择" : "未选择")
    }
}

/// The drawer floats over the scroll view; selecting a card cannot resize or re-create that view.
/// Keep the same end clearance in both states so even the last row can scroll above the drawer.
struct OledGalleryViewport<Content: View, Drawer: View>: View {
    @Environment(\.studioTheme) private var theme
    let keys: [String]
    let autoplay: Bool
    var supportsDrawer = true
    let showsDrawer: Bool
    @ViewBuilder let content: (UUID, CGFloat, Set<String>) -> Content
    @ViewBuilder let drawer: () -> Drawer

    var body: some View {
        GeometryReader { viewport in
            let limit = min(210, max(0, viewport.size.height * 0.6))
            OledPreviewViewport(keys: keys, autoplay: autoplay) { space, height, ids in
                content(space, height, ids)
                    .padding(.bottom, supportsDrawer ? limit + OledGalleryLayout.workspaceSpacing : 0)
            }
            .overlay(alignment: .bottom) {
                if supportsDrawer && showsDrawer && limit > 0 {
                    ViewThatFits(in: .vertical) {
                        drawer().fixedSize(horizontal: false, vertical: true)
                        ScrollView { drawer() }
                            .frame(height: limit)
                            .background(theme.surface, in: .rect(cornerRadius: 9))
                            .clipShape(.rect(cornerRadius: 9))
                    }
                    .frame(maxHeight: limit, alignment: .bottom)
                }
            }
        }
    }
}

struct OledGalleryDrawer<Actions: View>: View {
    @Environment(\.studioTheme) private var theme
    let title: String
    let studio: StudioModel
    let spec: OledSpec
    let assets: [OledAssetSummary?]
    var roles: [String] = []
    let close: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(.headline).lineLimit(1).help(title)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                actions()
                Button("关闭预览", systemImage: "xmark") { close() }
                    .labelStyle(.iconOnly).oledToolButton(.icon)
                    .accessibilityLabel("关闭预览")
            }.frame(minHeight: 28)
            OledLiveSelectionPreview(studio: studio, spec: spec, assets: assets, roles: roles, compact: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .inspectorCard(theme, radius: 9)
        .background(theme.surface, in: .rect(cornerRadius: 9))
        .accessibilityIdentifier("oled-gallery-preview-drawer")
    }
}

/// Each pane plays its own timeline. Selection opens both at once; it does not send anything to the keyboard.
struct OledLiveSelectionPreview: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let studio: StudioModel
    let spec: OledSpec
    let assets: [OledAssetSummary?]
    let roles: [String]
    var compact = false
    @State private var playWithReducedMotion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(assets.indices, id: \.self) { index in
                    let asset = assets[index]
                    VStack(alignment: .leading, spacing: 4) {
                        if roles.indices.contains(index) { Text(roles[index]).font(.caption.weight(.semibold)) }
                        OledGalleryArtwork(studio: studio, spec: spec, asset: asset,
                                          animating: (asset?.frameCount ?? 0) > 1 &&
                                              (!reduceMotion || playWithReducedMotion))
                            .accessibilityIdentifier("oled-selection-preview-\(index)")
                        Text(asset?.name ?? "素材缺失").font(.caption2).foregroundStyle(theme.muted)
                            .lineLimit(1).help(asset?.name ?? "素材缺失")
                    }.frame(maxWidth: compact ? 184 : .infinity, alignment: .topLeading)
                }
            }
            if reduceMotion && assets.contains(where: { ($0?.frameCount ?? 0) > 1 }) {
                Button(playWithReducedMotion ? "暂停预览" : "播放预览") { playWithReducedMotion.toggle() }
                    .oledToolButton()
            }
        }
        .onChange(of: assets.map { $0?.id }) { playWithReducedMotion = false }
        .accessibilityIdentifier("oled-live-selection-preview")
    }
}
