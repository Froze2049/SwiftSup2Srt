import SwiftUI
import AppKit

@MainActor
public final class Sup2SrtAppDelegate: NSObject, NSApplicationDelegate {
    private weak var appState: AppState?
    private var pendingURLs: [URL] = []
    private var recentlyHandledURLs: [String: Date] = [:]

    public func bind(appState: AppState) {
        self.appState = appState
        guard !pendingURLs.isEmpty else { return }
        let urls = pendingURLs
        pendingURLs.removeAll()
        appState.handleIncomingURLs(urls)
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        let now = Date()
        pruneRecentURLs(now: now)
        for url in urls {
            recentlyHandledURLs[url.standardizedFileURL.path] = now
        }
        if let appState {
            appState.handleIncomingURLs(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }

    public func handleOpenURL(_ url: URL) {
        let now = Date()
        pruneRecentURLs(now: now)
        let key = url.standardizedFileURL.path
        if let last = recentlyHandledURLs[key], now.timeIntervalSince(last) < 1.0 {
            return
        }
        recentlyHandledURLs[key] = now
        if let appState {
            appState.handleIncomingURLs([url])
        } else {
            pendingURLs.append(url)
        }
    }

    private func pruneRecentURLs(now: Date) {
        recentlyHandledURLs = recentlyHandledURLs.filter { now.timeIntervalSince($0.value) < 1.0 }
    }
}

@main
public struct Sup2SrtApp: App {
    @NSApplicationDelegateAdaptor(Sup2SrtAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    public init() {
        // 确保作为命令行或 .app 启动时都能正常激活前台窗口
        NSApplication.shared.setActivationPolicy(.regular)
    }

    public var body: some Scene {
        WindowGroup("Sup2Srt") {
            MainContentView(appState: appState, appDelegate: appDelegate)
                .frame(minWidth: 1000, idealWidth: 1240, minHeight: 640, idealHeight: 780)
        }
        .windowToolbarStyle(UnifiedWindowToolbarStyle(showsTitle: false))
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
                .disabled(!appState.canMutateDocument)

                Button("批量去重（全部已导入文件）") {
                    appState.deduplicateAllDocuments()
                }
                .disabled(!appState.canMutateDocument || appState.documents.count <= 1)

                Button("重排（按时间排序并修复重叠）") {
                    appState.reflowActiveDocument()
                }
                .disabled(!appState.canMutateDocument)

                Button("清理空白字幕条") {
                    appState.removeEmptyFromActiveDocument()
                }
                .disabled(!appState.canMutateDocument)

                Divider()

                Button("规范化中英双语格式") {
                    appState.applyBilingualTool(.keepBoth)
                }
                .disabled(!appState.canMutateDocument)

                Button("仅保留中文行") {
                    appState.applyBilingualTool(.chineseOnly)
                }
                .disabled(!appState.canMutateDocument)

                Button("仅保留英文行") {
                    appState.applyBilingualTool(.englishOnly)
                }
                .disabled(!appState.canMutateDocument)

                Button("对调双语上下行顺序") {
                    appState.applyBilingualTool(.swapOrder)
                }
                .disabled(!appState.canMutateDocument)

                Divider()

                Button("撤销上一步工具箱操作") {
                    appState.undoLastToolboxAction()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!appState.canMutateDocument || !appState.canUndoToolboxAction)

                Divider()

                Button("导出当前 SRT...") {
                    appState.exportCurrentDocument()
                }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(appState.screen != .editor || (appState.activeDocument?.items.isEmpty ?? true))

                Button("批量导出全部 SRT...") {
                    appState.exportAllDocuments()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(appState.screen != .editor || appState.documents.count <= 1)
            }
        }
    }
}

private enum ActiveAlert: Identifiable {
    case error(String)
    case confirmDestructive(PendingDestructiveAction)

    var id: String {
        switch self {
        case .error(let message):
            return "error:\(message)"
        case .confirmDestructive(let action):
            switch action {
            case .returnToHome:
                return "confirm:returnToHome"
            case .importFiles(let urls):
                return "confirm:importFiles:\(urls.map(\.path).joined(separator: "|"))"
            }
        }
    }
}

public struct MainContentView: View {
    @ObservedObject var appState: AppState
    let appDelegate: Sup2SrtAppDelegate

    private var activeAlertBinding: Binding<ActiveAlert?> {
        Binding(
            get: {
                if let action = appState.pendingDestructiveAction {
                    return .confirmDestructive(action)
                }
                if let message = appState.errorAlertMessage {
                    return .error(message)
                }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if let currentAction = appState.pendingDestructiveAction {
                    // Defer so destructive button actions run before fallback cancellation.
                    DispatchQueue.main.async {
                        if appState.pendingDestructiveAction == currentAction {
                            appState.cancelPendingDestructiveAction()
                        }
                    }
                } else {
                    appState.errorAlertMessage = nil
                }
            }
        )
    }

    public var body: some View {
        Group {
            switch appState.screen {
            case .home:
                HomeView(appState: appState)
                    .transition(.opacity)
            case .processing:
                BatchProgressView(appState: appState)
                    .transition(.opacity)
            case .editor:
                EditorWorkspaceView(appState: appState)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: appState.screen)
        .onAppear {
            appDelegate.bind(appState: appState)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        .onOpenURL { url in
            appDelegate.handleOpenURL(url)
        }
        .alert(item: activeAlertBinding) { alert in
            switch alert {
            case .error(let message):
                return Alert(
                    title: Text("提示"),
                    message: Text(message),
                    dismissButton: .default(Text("确定")) {
                        appState.errorAlertMessage = nil
                    }
                )
            case .confirmDestructive(let action):
                switch action {
                case .returnToHome:
                    return Alert(
                        title: Text("放弃未保存的修改？"),
                        message: Text("当前有未导出的字幕修改，确定要返回主页并放弃修改吗？"),
                        primaryButton: .destructive(Text("放弃修改并返回")) {
                            appState.confirmPendingDestructiveAction()
                        },
                        secondaryButton: .cancel(Text("取消")) {
                            appState.cancelPendingDestructiveAction()
                        }
                    )
                case .importFiles:
                    return Alert(
                        title: Text("替换当前内容？"),
                        message: Text("当前有未导出的字幕修改，导入新文件将替换当前内容，确定继续吗？"),
                        primaryButton: .destructive(Text("继续导入")) {
                            appState.confirmPendingDestructiveAction()
                        },
                        secondaryButton: .cancel(Text("取消")) {
                            appState.cancelPendingDestructiveAction()
                        }
                    )
                }
            }
        }
    }
}
