import SwiftUI
import AppKit

/// 批量识别进度视图（1:1 复刻 Sup2Srt 队列与剩余时间显示）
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

    private var progressFraction: Double {
        guard appState.totalFramesCount > 0 else { return 0 }
        return min(1.0, Double(appState.processedFramesCount) / Double(appState.totalFramesCount))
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
        VStack(alignment: .leading, spacing: 16) {
            Text(headerText)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            // 文件状态表格
            VStack(spacing: 0) {
                HStack {
                    Text("序号")
                        .frame(width: 56, alignment: .leading)
                    Text("文件名")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("状态")
                        .frame(width: 90, alignment: .trailing)
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(NSColor.controlBackgroundColor))

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(appState.documents.enumerated()), id: \.element.id) { idx, doc in
                            HStack {
                                Text("\(idx + 1)")
                                    .compatMonospacedDigit()
                                    .frame(width: 56, alignment: .leading)
                                Text(doc.fileName)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                statusBadge(for: doc.status)
                                    .frame(width: 90, alignment: .trailing)
                            }
                            .font(.system(size: 13))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(idx % 2 == 1 ? Color(NSColor.alternatingContentBackgroundColors[1]) : Color.clear)
                            Divider()
                        }
                    }
                }
            }
            .background(Color(NSColor.textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
            )

            // 底部总进度条与 ETA
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: progressFraction)
                    .progressViewStyle(LinearProgressViewStyle())

                HStack {
                    if appState.totalFramesCount > 0 {
                        Text("识别字幕 \(appState.processedFramesCount)/\(appState.totalFramesCount) (预计剩余时间 \(etaFormatted))")
                            .font(.system(size: 12.5))
                            .compatMonospacedDigit()
                            .foregroundColor(.secondary)
                    } else {
                        Text(appState.currentStatusText)
                            .font(.system(size: 12.5))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
            }

            HStack {
                Spacer()
                Button("取消") {
                    appState.cancelBatchConversion()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
    }

    @ViewBuilder
    private func statusBadge(for status: FileTaskStatus) -> some View {
        switch status {
        case .processing:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.small)
                Text(status.rawValue)
                    .foregroundColor(.accentColor)
            }
        case .completed:
            Text(status.rawValue)
                .foregroundColor(.green)
        case .failed:
            Text(status.rawValue)
                .foregroundColor(.red)
        case .waiting, .cancelled:
            Text(status.rawValue)
                .foregroundColor(.secondary)
        }
    }
}
