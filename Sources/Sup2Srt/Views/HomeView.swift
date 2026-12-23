import SwiftUI
import UniformTypeIdentifiers

/// 主页：1:1 复刻 Sup2Srt v1.0 拖拽导入与语言选择界面
public struct HomeView: View {
    @ObservedObject var appState: AppState

    public var body: some View {
        VStack(spacing: 24) {
            Spacer()

            // 虚线拖拽区域
            VStack(spacing: 18) {
                Text("将 sup 文件拖入或点击下方按钮选择（可多选批量转换）")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)

                Button {
                    appState.openFilePicker()
                } label: {
                    Text("选择 SUP 文件（可多选）...")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                HStack(spacing: 8) {
                    Text("识别语言：")
                        .font(.system(size: 13))
                        .foregroundColor(.primary)

                    Picker("", selection: $appState.selectedLanguage) {
                        ForEach(OCRLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
                .padding(.top, 4)

                if appState.selectedLanguage.isBilingualZhEn {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11))
                            .foregroundColor(.accentColor)
                        Text("已启用中英双语增强：按行脚本识别 + 英文行独立复核 + 中英标点规范")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: 680, minHeight: 280)
            .padding(28)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(appState.isDropTargeted ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor).opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        appState.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: appState.isDropTargeted ? 2 : 1.5, dash: [7, 5])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $appState.isDropTargeted) { providers in
                handleDrop(providers: providers)
            }

            HStack(spacing: 16) {
                Label("本地离线运行", systemImage: "lock.shield")
                Label("蓝光 PGS 图形字幕", systemImage: "film")
                Label("UTF-8 / GBK 导出", systemImage: "doc.text")
            }
            .font(.system(size: 12))
            .foregroundColor(.secondary)

            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    if let data = item as? Data,
                       let url = URL(dataRepresentation: data, relativeTo: nil) {
                        urls.append(url)
                    } else if let url = item as? URL {
                        urls.append(url)
                    }
                }
            }
        }

        group.notify(queue: .main) {
            if !urls.isEmpty {
                appState.handleDroppedURLs(urls)
            }
        }
        return true
    }
}
