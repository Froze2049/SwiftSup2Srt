import SwiftUI
import AppKit

/// 主页：macOS 26/27 Liquid Glass 浮动拖放舞台与语言选择界面
public struct HomeView: View {
    @ObservedObject var appState: AppState

    private let stageCornerRadius: CGFloat = 28

    public var body: some View {
        ZStack {
            LiquidGlassWindowBackdrop()

            VStack(spacing: 26) {
                Spacer(minLength: 16)

                brandHeader

                dropStage

                capabilityBadges

                Spacer(minLength: 16)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 顶部品牌标识区

    private var brandHeader: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .scaledToFit()
                .frame(width: 72, height: 72)
                .shadow(color: Color.black.opacity(0.18), radius: 14, x: 0, y: 6)

            VStack(spacing: 5) {
                Text("Sup2Srt")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundColor(.primary)

                Text("蓝光 PGS 图形字幕 · 本地离线高精度转 SRT")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - 核心浮动 Liquid Glass 拖放舞台

    private var dropStage: some View {
        let stageShape = RoundedRectangle(cornerRadius: stageCornerRadius, style: .continuous)

        return VStack(spacing: 20) {
            stageIconBadge

            Text("将 .sup 文件或文件夹拖入此处，或点击下方按钮批量导入")
                .font(.system(size: 14.5, weight: .medium))
                .foregroundColor(.primary)
                .multilineTextAlignment(.center)

            Button {
                appState.openFilePicker()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                    Text("选择 SUP 文件（可多选）...")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 5)
            }
            .liquidGlassButton(prominent: true, tint: .accentColor)
            .controlSize(.large)

            VStack(spacing: 10) {
                languagePickerBar

                if appState.selectedLanguage.isBilingualZhEn {
                    LiquidGlassBadgePill(
                        "中英双语增强 · 英文独立复核 · 停顿空格还原",
                        systemImage: "sparkles",
                        tint: .accentColor
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 34)
        .frame(maxWidth: 660, minHeight: 300)
        .liquidGlassSurface(
            in: stageShape,
            tint: appState.isDropTargeted ? Color.accentColor.opacity(0.22) : nil,
            interactive: true
        )
        .overlay(
            stageShape
                .strokeBorder(
                    appState.isDropTargeted ? Color.accentColor.opacity(0.85) : Color.clear,
                    lineWidth: appState.isDropTargeted ? 2 : 0
                )
                .shadow(
                    color: Color.accentColor.opacity(appState.isDropTargeted ? 0.38 : 0),
                    radius: appState.isDropTargeted ? 18 : 0,
                    x: 0,
                    y: 0
                )
                .allowsHitTesting(false)
        )
        .scaleEffect(appState.isDropTargeted ? 1.015 : 1.0)
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: appState.isDropTargeted)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: appState.selectedLanguage.isBilingualZhEn)
        .onDrop(of: [.fileURL], isTargeted: $appState.isDropTargeted) { providers in
            DropURLHelper.loadFileURLs(from: providers) { urls in
                appState.handleDroppedURLs(urls)
            }
        }
    }

    private var stageIconBadge: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        gradient: Gradient(colors: [
                            Color.accentColor.opacity(appState.isDropTargeted ? 0.30 : 0.16),
                            Color.accentColor.opacity(appState.isDropTargeted ? 0.10 : 0.04)
                        ]),
                        center: .center,
                        startRadius: 6,
                        endRadius: 36
                    )
                )
                .frame(width: 68, height: 68)
                .overlay(
                    Circle()
                        .strokeBorder(
                            Color.accentColor.opacity(appState.isDropTargeted ? 0.45 : 0.22),
                            lineWidth: 1
                        )
                )

            Image(systemName: appState.isDropTargeted ? "arrow.down.doc.fill" : "film.stack")
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(.accentColor)
        }
        .shadow(
            color: Color.accentColor.opacity(appState.isDropTargeted ? 0.28 : 0.10),
            radius: 10,
            x: 0,
            y: 4
        )
    }

    private var languagePickerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.secondary)

            Text("识别语言")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.primary)

            Rectangle()
                .fill(Color(NSColor.separatorColor).opacity(0.6))
                .frame(width: 1, height: 14)

            Picker("", selection: $appState.selectedLanguage) {
                ForEach(OCRLanguage.allCases) { lang in
                    Text(lang.displayName).tag(lang)
                }
            }
            .labelsHidden()
            .frame(width: 148)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .liquidConcentricCard(cornerRadius: 999)
    }

    // MARK: - 底部能力胶囊组

    private var capabilityBadges: some View {
        LiquidGlassContainer(spacing: 12) {
            HStack(spacing: 10) {
                LiquidGlassBadgePill("本地离线运行", systemImage: "lock.shield", tint: .accentColor)
                LiquidGlassBadgePill("蓝光 PGS 双语", systemImage: "film", tint: .accentColor)
                LiquidGlassBadgePill("UTF-8 / GBK 导出", systemImage: "doc.text", tint: .accentColor)
            }
        }
    }
}
