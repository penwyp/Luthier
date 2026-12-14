import ImageIO
import OledStudio
import SwiftUI
import UniformTypeIdentifiers

// Resume only after SwiftUI has finished dismissing the sheet. A folder selection
// can immediately require a second sheet for the video settings.
@MainActor @Observable
final class OledImportPrompt<Batch, Choice: Sendable> {
    var batch: Batch?
    private var choice: Choice?
    private var reply: AsyncStream<Choice>.Continuation?

    func ask(_ batch: Batch) async -> Choice? {
        let (stream, continuation) = AsyncStream<Choice>.makeStream()
        reply = continuation
        self.batch = batch
        defer {
            self.batch = nil
            choice = nil
            reply = nil
        }
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    }

    func confirm(_ choice: Choice) {
        self.choice = choice
        batch = nil
    }

    func dismissed() {
        if let choice { reply?.yield(choice) }
        reply?.finish()
    }
}

struct OledFolderImport: Identifiable, Sendable {
    struct File: Identifiable, Sendable {
        let url: URL
        let path: String
        let type: String
        var id: URL { url }
    }

    let id = UUID()
    let slot: String?
    let files: [File]
    let unreadable: Int

    func files(matching types: Set<String>) -> [File] {
        files.filter { types.contains($0.type) }
    }

    private static let imageExtensions: Set<String> = {
        let identifiers = CGImageSourceCopyTypeIdentifiers() as? [String] ?? []
        // Launch Services may return no extension tags, including for public.png.
        let common = ["png", "apng", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff"]
        return Set(identifiers.compactMap { UTType($0) }.filter { $0.conforms(to: .image) }
            .flatMap { $0.tags[.filenameExtension] ?? [] }.map { $0.lowercased() }).union(common)
    }()

    // The calling import task owns security access for all roots until the batch finishes.
    nonisolated static func scan(_ urls: [URL], slot: String?) async throws -> Self? {
        var folders = Set<URL>()
        for url in urls {
            try Task.checkCancellation()
            if url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                folders.insert(url)
            }
        }
        guard !folders.isEmpty else { return nil }

        var files: [File] = []
        var seen = Set<String>()
        var unreadable = 0
        func add(_ url: URL, root: URL?) {
            let type = url.pathExtension.lowercased()
            guard imageExtensions.contains(type) || OledMediaDecoder.isVideo(url)
                || type == OledAssetExchange.packageExtension else { return }
            let canonical = url.standardizedFileURL.path
            guard seen.insert(canonical).inserted else { return }
            let path = root.map { $0.lastPathComponent + canonical.dropFirst($0.path.count) } ?? url.lastPathComponent
            files.append(File(url: url, path: path, type: type))
        }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        for url in urls {
            try Task.checkCancellation()
            guard folders.contains(url) else { add(url, root: nil); continue }
            guard let entries = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in unreadable += 1; return true }
            ) else { unreadable += 1; continue }
            let root = url.standardizedFileURL
            let start = files.count
            while let item = entries.nextObject() as? URL {
                try Task.checkCancellation()
                guard let info = try? item.resourceValues(forKeys: keys) else { unreadable += 1; continue }
                if info.isRegularFile == true, info.isSymbolicLink != true { add(item, root: root) }
            }
            // Keep the input order for slot drops and sort only inside each directory.
            files[start...].sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        try Task.checkCancellation()
        return Self(slot: slot, files: files, unreadable: unreadable)
    }
}

struct OledFolderImportSheet: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let batch: OledFolderImport
    let confirm: ([URL]) -> Void
    private let counts: [String: Int]
    @State private var types: Set<String>
    @State private var excluded: Set<URL> = []

    init(batch: OledFolderImport, confirm: @escaping ([URL]) -> Void) {
        self.batch = batch
        self.confirm = confirm
        counts = batch.files.reduce(into: [:]) { $0[$1.type, default: 0] += 1 }
        _types = State(initialValue: Set(counts.keys))
    }

    var body: some View {
        let visible = batch.files(matching: types)
        let selected = visible.compactMap { excluded.contains($0.url) ? nil : $0.url }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                StudioSectionTitle(title: "批量导入", icon: "folder")
                Spacer()
                Text("找到 \(batch.files.count) 个文件").foregroundStyle(theme.muted)
            }
            if batch.unreadable > 0 {
                Text("有 \(batch.unreadable) 项无法读取，已跳过").foregroundStyle(theme.emphasisText)
            }
            if batch.files.isEmpty {
                ContentUnavailableView("未找到支持的素材", systemImage: "photo.on.rectangle",
                                       description: Text("请选择包含图片、视频或 .luthier-oled 素材包的文件夹。"))
            } else {
                HStack {
                    Text("文件类型").fontWeight(.semibold)
                    Spacer()
                    Button("全选") { types = Set(counts.keys); excluded.removeAll() }
                    Button("清空") { types.removeAll() }
                }.buttonStyle(.link)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), alignment: .leading)], spacing: 8) {
                        ForEach(counts.keys.sorted(), id: \.self) { type in
                            Toggle("\(type.uppercased()) · \(counts[type, default: 0])", isOn: Binding(
                                get: { types.contains(type) },
                                set: { if $0 { types.insert(type) } else { types.remove(type) } }
                            ))
                        }
                    }
                }
                .frame(height: CGFloat(min(3, (counts.count + 2) / 3)) * 26)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(visible) { file in
                            Toggle(isOn: Binding(get: { !excluded.contains(file.url) }, set: {
                                if $0 { excluded.remove(file.url) } else { excluded.insert(file.url) }
                            })) {
                                Text(file.path).lineLimit(1).truncationMode(.middle).help(file.url.path)
                            }
                        }
                    }
                }
                .overlay { if visible.isEmpty { Text("请勾选要导入的文件类型").foregroundStyle(theme.muted) } }
            }
            HStack {
                ThemedSecondaryButton("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if !selected.isEmpty, let slot = batch.slot { Text("首个文件放入槽位 \(slot)").foregroundStyle(theme.muted) }
                ThemedPrimaryButton("导入 \(selected.count) 个文件", icon: "square.and.arrow.down") {
                    confirm(selected)
                }.disabled(selected.isEmpty).keyboardShortcut(.defaultAction)
            }
        }
        .toggleStyle(.checkbox).font(.system(size: 12)).monospacedDigit().foregroundStyle(theme.text)
        .padding(20).frame(width: 540, height: 464).background(theme.surface)
    }
}
