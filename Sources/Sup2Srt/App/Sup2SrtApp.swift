import SwiftUI
import AppKit

@main
public struct Sup2SrtApp: App {
    @StateObject private var appState = AppState()

    public init() {
        // 确保作为命令行或 .app 启动时都能正常激活前台窗口
        NSApplication.shared.setActivationPolicy(.regular)
    }

    public var body: some Scene {
        WindowGroup("Sup2Srt v1.0") {
            MainContentView(appState: appState)
                .frame(minWidth: 960, minHeight: 620)
                .onAppear {
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 1180, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入 SUP 文件...") {
                    appState.openFilePicker()
                }
                .keyboardShortcut("o", modifiers: [.command])
            }

            CommandMenu("Srt字幕工具箱") {
                Button("去重（合并 PGS 连续重复字幕）") {
                    appState.deduplicateActiveDocument()
                }
                .disabled(appState.screen != .editor)

                Button("清理空白字幕条") {
                    appState.removeEmptyFromActiveDocument()
                }
                .disabled(appState.screen != .editor)

                Divider()

                Button("规范化中英双语格式") {
                    appState.applyBilingualTool(.keepBoth)
                }
                .disabled(appState.screen != .editor)

                Button("仅保留中文行") {
                    appState.applyBilingualTool(.chineseOnly)
                }
                .disabled(appState.screen != .editor)

                Button("仅保留英文行") {
                    appState.applyBilingualTool(.englishOnly)
                }
                .disabled(appState.screen != .editor)

                Button("对调双语上下行顺序") {
                    appState.applyBilingualTool(.swapOrder)
                }
                .disabled(appState.screen != .editor)

                Divider()

                Button("导出当前 SRT...") {
                    appState.exportCurrentDocument()
                }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(appState.screen != .editor)

                Button("批量导出全部 SRT...") {
                    appState.exportAllDocuments()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(appState.screen != .editor || appState.documents.count <= 1)
            }
        }
    }
}

public struct MainContentView: View {
    @ObservedObject var appState: AppState

    public var body: some View {
        Group {
            switch appState.screen {
            case .home:
                HomeView(appState: appState)
            case .processing:
                BatchProgressView(appState: appState)
            case .editor:
                EditorWorkspaceView(appState: appState)
            }
        }
        .alert("提示", isPresented: Binding(
            get: { appState.errorAlertMessage != nil },
            set: { if !$0 { appState.errorAlertMessage = nil } }
        )) {
            Button("确定", role: .cancel) {
                appState.errorAlertMessage = nil
            }
        } message: {
            Text(appState.errorAlertMessage ?? "")
        }
    }
}
