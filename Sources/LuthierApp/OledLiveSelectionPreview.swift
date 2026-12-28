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
        }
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
                    }.frame(maxWidth: .infinity, alignment: .topLeading)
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
