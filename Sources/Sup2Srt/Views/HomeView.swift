import SwiftUI
import AppKit

/// 主页：克制的苹果原生 macOS 拖放导入与语言选择界面
public struct HomeView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    public var body: some View {
        ZStack {
            Color(NSColor.windowBackgroundColor)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                Spacer()

                brandHeader

                dropZone

                languagePickerRow

                Spacer()
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 品牌标识

    private var brandHeader: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .scaledToFit()
                .frame(width: 88, height: 88)

            Text("Sup2Srt")
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(.primary)
        }
    }

    // MARK: - 拖放区

    private var dropZone: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return VStack(spacing: 14) {
            Image(systemName: appState.isDropTargeted ? "arrow.down.doc.fill" : "arrow.down.doc")
                .font(.system(size: 24, weight: .regular))
                .foregroundColor(appState.isDropTargeted ? .accentColor : .secondary)

            Text("拖入 .sup 文件或文件夹")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(.primary)

            Button("打开文件…") {
                appState.openFilePicker()
            }
            .compatProminentButton()
            .controlSize(.large)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
        .background(
            shape
                .fill(AppSurfaceColors.dropZoneBackground(for: colorScheme, targeted: appState.isDropTargeted))
                .overlay(
                    shape
                        .fill(Color.accentColor.opacity(appState.isDropTargeted ? 0.06 : 0))
                )
        )
        .overlay(
            shape
                .strokeBorder(
                    appState.isDropTargeted ? Color.accentColor : Color(NSColor.tertiaryLabelColor),
                    style: StrokeStyle(lineWidth: appState.isDropTargeted ? 1.5 : 1, dash: [6, 5])
                )
                .allowsHitTesting(false)
        )
        .contentShape(shape)
        .animation(.easeInOut(duration: 0.15), value: appState.isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $appState.isDropTargeted) { providers in
            DropURLHelper.loadFileURLs(from: providers) { urls in
                appState.handleDroppedURLs(urls)
            }
        }
    }

    // MARK: - 语言选择

    private var languagePickerRow: some View {
        HStack(spacing: 8) {
            Text("识别语言")
                .font(.system(size: 13))
                .foregroundColor(.secondary)

            Picker("识别语言", selection: $appState.selectedLanguage) {
                ForEach(OCRLanguage.allCases) { lang in
                    Text(lang.displayName).tag(lang)
                }
            }
            .labelsHidden()
            .frame(width: 148)
        }
    }
}
