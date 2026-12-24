import SwiftUI
import AppKit

/// 批量识别进度视图（原生 macOS 克制视觉风格）
public struct BatchProgressView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    private var headerText: String {
        if appState.documents.count == 1, let first = appState.documents.first {
            return first.fileName
        } else if appState.documents.count > 1, let first = appState.documents.first {
            return "已选 \(appState.documents.count) 个文件：\(first.fileName) 等"
        }
        return "准备中…"
    }

    private var subtitleText: String {
        let trimmed = appState.currentStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if appState.totalFramesCount > 0 {
            return "正在识别字幕帧…"
        }
        return "正在解析字幕队列…"
    }

    private var progressFraction: Double {
        guard appState.totalFramesCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(appState.processedFramesCount) / Double(appState.totalFramesCount)))
    }

    private var progressPercent: Int {
        Int((progressFraction * 100.0).rounded())
    }

    private var etaFormatted: String {
        guard let eta = appState.estimatedRemainingSeconds, eta.isFinite, eta > 0 else {
            return "--:--"
        }
        let totalSec = Int(eta.rounded())
        let min = totalSec / 60
        let sec = totalSec % 60
        return String(format: "%02d:%02d", min, sec)
    }

    public var body: some View {
        ZStack {
            AppSurfaceColors.canvasBackground(for: colorScheme)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 16) {
                Spacer(minLength: 16)

                topStatusBar

                queueCard

                bottomControlBar

                Spacer(minLength: 16)
            }
            .frame(maxWidth: 680, maxHeight: .infinity)
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Top Status Bar

    private var topStatusBar: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle())
                    .controlSize(.small)

                VStack(alignment: .leading, spacing: 2) {
                    Text(headerText)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(subtitleText)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 12)

            Text("\(appState.processedFramesCount) / \(appState.totalFramesCount) 帧 · 剩余 \(etaFormatted)")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .compatMonospacedDigit()
        }
    }

    // MARK: - Queue Card

    private var queueCard: some View {
        let rowCount = max(1, appState.documents.count)
        let listHeight: CGFloat = min(340, CGFloat(rowCount) * 42 + CGFloat(rowCount - 1) + 8)

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("序号")
                    .frame(width: 52, alignment: .leading)
                Text("文件名")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("状态")
                    .frame(width: 108, alignment: .trailing)
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    let count = appState.documents.count
                    ForEach(Array(appState.documents.enumerated()), id: \.element.id) { idx, doc in
                        HStack(spacing: 12) {
                            Text(String(format: "%02d", idx + 1))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.secondary)
                                .compatMonospacedDigit()
                                .frame(width: 52, alignment: .leading)

                            Text(doc.fileName)
                                .font(.system(size: 13))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            statusBadge(for: doc.status)
                                .frame(width: 108, alignment: .trailing)
                        }
                        .frame(minHeight: 22)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        if idx < count - 1 {
                            Divider()
                                .padding(.leading, 16)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(height: listHeight)
        }
        .liquidConcentricCard(cornerRadius: 16)
    }

    // MARK: - Bottom Control Bar

    private var bottomControlBar: some View {
        HStack(spacing: 12) {
            ProgressView(value: progressFraction)
                .progressViewStyle(LinearProgressViewStyle())

            Text("\(progressPercent)%")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)
                .compatMonospacedDigit()
                .frame(minWidth: 36, alignment: .trailing)

            Button("取消") {
                appState.cancelBatchConversion()
            }
            .keyboardShortcut(.cancelAction)
            .compatBorderedButton()
            .controlSize(.regular)
        }
    }

    // MARK: - Semantic Status Labels

    @ViewBuilder
    private func statusBadge(for status: FileTaskStatus) -> some View {
        switch status {
        case .processing:
            HStack(spacing: 5) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle())
                    .controlSize(.small)
                Text(status.rawValue)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.accentColor)
                    .lineLimit(1)
            }

        case .completed:
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundColor(.green)
                Text(status.rawValue)
                    .font(.system(size: 11.5))
                    .foregroundColor(.green)
                    .lineLimit(1)
            }

        case .failed:
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundColor(.red)
                Text(status.rawValue)
                    .font(.system(size: 11.5))
                    .foregroundColor(.red)
                    .lineLimit(1)
            }

        case .waiting:
            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                Text(status.rawValue)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

        case .cancelled:
            HStack(spacing: 4) {
                Image(systemName: "minus.circle")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                Text(status.rawValue)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }
}
