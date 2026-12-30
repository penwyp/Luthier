import SwiftUI

extension AppUpdater {
    var statusText: String {
        switch state {
        case .idle: lastCheckedAt.map { "上次检查 · \($0.formatted())" } ?? "尚未检查更新"
        case .checking: "正在检查更新…"
        case .upToDate: "已是最新版本"
        case .available(let update): "发现新版本 \(update.tagName)"
        case .downloading(_, let progress): "正在下载 · \(progress.formatted(.percent))"
        case .verifying: "正在校验更新包和应用签名…"
        case .installing: "即将退出并安装更新…"
        case .failed(let message): message
        }
    }
}

struct UpdateSheet: View {
    let updater: AppUpdater
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Luthier 更新", systemImage: "arrow.down.circle.fill").font(.title2.bold())
            HStack {
                Text("当前 \(updater.buildInfo.displayVersion)")
                if let update = updater.availableUpdate {
                    Image(systemName: "arrow.right").foregroundStyle(theme.muted)
                    Text("新版本 \(update.tagName)").fontWeight(.semibold)
                    if update.isPrerelease {
                        Text("测试版").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                            .foregroundStyle(theme.emphasisText).background(theme.pink.opacity(0.13), in: Capsule())
                    }
                }
            }.foregroundStyle(theme.accentText).lineLimit(1).truncationMode(.middle)
            if let update = updater.availableUpdate {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(update.title).font(.headline)
                        Text(update.releaseNotes.isEmpty ? "此版本没有发布说明。" : update.releaseNotes)
                            .textSelection(.enabled).lineSpacing(3)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }.frame(height: 174).inspectorCard(theme)
                Text("开源版采用临时签名。应用内更新通常无需再次确认安全提示。重启后若 macOS 需要重新授权，初始化向导会自动引导你完成。")
                    .font(.callout).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            if case .failed = updater.state { Text(updater.statusText).foregroundStyle(theme.emphasisText) }
            else { Text(updater.statusText).foregroundStyle(theme.muted) }
            if case .downloading(_, let value) = updater.state { ProgressView(value: value) }
            else if updater.isBusy { ProgressView().progressViewStyle(.linear) }
            HStack(spacing: 10) {
                if let update = updater.availableUpdate {
                    Link("前往 GitHub", destination: update.htmlURL)
                    Spacer()
                    if updater.isBusy {
                        ThemedSecondaryButton("取消", action: updater.cancelDownload)
                            .disabled(updater.state == .installing(update) || updater.state == .checking)
                    } else {
                        Button("跳过此版本") { updater.skipUpdate(update); dismiss() }.buttonStyle(.plain)
                        ThemedSecondaryButton("稍后提醒") { dismiss() }
                        if let url = updater.stagedAppURL {
                            ThemedPrimaryButton("在 Finder 中显示新版本") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        } else {
                            ThemedPrimaryButton("下载并安装更新", icon: "arrow.down.circle") {
                                Task { await updater.downloadAndInstall(update) }
                            }
                        }
                    }
                } else {
                    Spacer()
                    if case .failed = updater.state {
                        ThemedSecondaryButton("重试") { Task { await updater.checkForUpdates(manual: true) } }
                    }
                    ThemedPrimaryButton("关闭") { dismiss() }
                }
            }
        }
        .padding(24).frame(width: 560, alignment: .leading)
        .foregroundStyle(theme.text).background { theme.background }.tint(theme.accentText)
        .interactiveDismissDisabled(updater.isBusy && updater.state != .checking)
    }
}
