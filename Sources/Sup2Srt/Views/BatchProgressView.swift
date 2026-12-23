import SwiftUI
import AppKit

/// 批量识别进度视图（遵循 macOS 26/27 Liquid Glass HIG 两层视觉层级）
public struct BatchProgressView: View {
    @ObservedObject var appState: AppState

    private var headerText: String {
        if appState.documents.count == 1, let first = appState.documents.first {
            return first.fileName
        } else if appState.documents.count > 1, let first = appState.documents.first {
            return "已选 \(appState.documents.count) 个文件：\(first.fileName) 等"
        }
        return "准备中..."
    }

    private var subtitleText: String {
        let trimmed = appState.currentStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if appState.totalFramesCount > 0 {
            return "正在识别字幕帧..."
        }
        return "正在解析字幕队列..."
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
            LiquidGlassWindowBackdrop()

            VStack(alignment: .leading, spacing: 18) {
                topStatusBar

                queueCard

                bottomControlBar
            }
            .frame(maxWidth: 740, maxHeight: .infinity)
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Top Status Bar

    private var topStatusBar: some View {
        HStack(alignment: .center, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: 38, height: 38)

                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.accentColor)
                        .opacity(0.32)

                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                        .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(headerText)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(subtitleText)
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 12)

            metricsPill
        }
    }

    private var metricsPill: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                Image(systemName: "film")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.accentColor)
                Text("\(appState.processedFramesCount) / \(appState.totalFramesCount)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.primary)
                    .compatMonospacedDigit()
            }

            Rectangle()
                .fill(Color(NSColor.separatorColor).opacity(0.45))
                .frame(width: 1, height: 14)

            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                Text("预计剩余 \(etaFormatted)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.primary)
                    .compatMonospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .liquidGlassSurface(
            in: Capsule(),
            tint: Color.accentColor.opacity(0.12)
        )
    }

    // MARK: - Content Layer Queue Card

    private var queueCard: some View {
        VStack(spacing: 0) {
            HStack {
                Text("序号")
                    .frame(width: 52, alignment: .leading)
                Text("文件名")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("状态")
                    .frame(width: 108, alignment: .trailing)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)

            hairlineDivider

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
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)

                        if idx < count - 1 {
                            hairlineDivider
                                .padding(.leading, 18)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .liquidScrollEdgeSoft(.top)
        }
        .liquidConcentricCard(cornerRadius: 20)
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Color(NSColor.separatorColor).opacity(0.28))
            .frame(height: 0.75)
    }

    // MARK: - Bottom Floating Liquid Glass Control Bar

    private var bottomControlBar: some View {
        LiquidGlassContainer(spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    ProgressView(value: progressFraction)
                        .progressViewStyle(LinearProgressViewStyle())

                    Text("\(progressPercent)%")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)
                        .compatMonospacedDigit()
                        .frame(minWidth: 38, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .liquidGlassSurface(in: Capsule())

                Button("取消") {
                    appState.cancelBatchConversion()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.large)
                .liquidGlassButton(prominent: false)
            }
        }
    }

    // MARK: - Semantic Status Capsules (Content Layer)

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
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.accentColor.opacity(0.12)))

        case .completed:
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.green)
                Text(status.rawValue)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.green)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.green.opacity(0.12)))

        case .failed:
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.red)
                Text(status.rawValue)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.red)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.red.opacity(0.12)))

        case .waiting:
            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
                Text(status.rawValue)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.secondary.opacity(0.12)))

        case .cancelled:
            HStack(spacing: 4) {
                Image(systemName: "minus.circle")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
                Text(status.rawValue)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.secondary.opacity(0.10)))
        }
    }
}
