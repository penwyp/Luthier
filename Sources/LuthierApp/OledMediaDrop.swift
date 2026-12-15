import AppKit
import KeyboardKit
import OledStudio
import SwiftUI
import UniformTypeIdentifiers

/// The workspace, not an individual row or column, owns Finder drops on both tabs.
struct OledMediaDropTarget: ViewModifier {
    @Environment(\.studioTheme) private var theme
    @AppStorage("luthier.oledPixelImportCrop") private var pixelCrop = OledCropMode.cover
    @State private var targeted = false
    let studio: StudioModel
    var enabled = true
    var nested = false

    func body(content: Content) -> some View {
        if nested {
            content
        } else {
            let available = enabled && studio.importMediaTask == nil && studio.deletingAssetsTask == nil
            content
                .overlay {
                    if targeted && available {
                        RoundedRectangle(cornerRadius: 12).fill(theme.surface.opacity(0.9))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(theme.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                            }
                            .overlay { Label("松开后扫描，确认后导入", systemImage: "plus.circle.fill") }
                            .allowsHitTesting(false)
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                    guard available else { return false }
                    let crop = studio.template?.oled?.kind == .dotMatrix ? pixelCrop : .cover
                    return receiveMediaDrop(providers, studio: studio, crop: crop)
                }
        }
    }
}

@MainActor
func receiveMediaDrop(_ providers: [NSItemProvider], studio: StudioModel, crop: OledCropMode,
                      slot: String? = nil) -> Bool {
    guard !providers.isEmpty, studio.importMediaTask == nil, studio.deletingAssetsTask == nil else { return false }
    let device = studio.selection
    let batch = OledDroppedFiles(count: providers.count) { [weak studio] urls, unavailable in
        guard let studio, studio.selection == device else { return }
        studio.importMedia(urls, crop: crop, assigning: slot, reviewFiles: true, unavailable: unavailable)
    }
    // Start all provider loads before returning from onDrop. Finder may release
    // permission to start later loads after the drop session has ended.
    for (index, provider) in providers.enumerated() {
        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { @Sendable data, _ in
            Task { @MainActor in batch.receive(data, at: index) }
        }
    }
    return true
}

/// Preserve the user's order regardless of which provider completes first.
@MainActor
final class OledDroppedFiles {
    private var pending: Set<Int>
    private var files: [URL?]
    private let finish: ([URL], Int) -> Void

    init(count: Int, finish: @escaping ([URL], Int) -> Void) {
        pending = Set(0..<count)
        files = Array(repeating: nil, count: count)
        self.finish = finish
    }

    func receive(_ data: Data?, at index: Int) {
        guard pending.remove(index) != nil else { return }
        if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
            files[index] = url
        }
        if pending.isEmpty {
            let urls = files.compactMap { $0 }
            finish(urls, files.count - urls.count)
        }
    }
}
