import Foundation

public enum FileTaskStatus: String, Sendable {
    case waiting = "等待"
    case processing = "进行中"
    case completed = "已完成"
    case failed = "失败"
    case cancelled = "已取消"
}

/// 单个导入的 SUP 文件及其识别结果文档
public struct SubtitleDocument: Identifiable, Sendable {
    public let id: UUID
    public let sourceURL: URL
    public let fileName: String
    public var status: FileTaskStatus
    public var errorMessage: String?
    public var items: [SubtitleItem]
    public var undoStack: [[SubtitleItem]]
    public var hasUnsavedChanges: Bool

    public init(
        id: UUID = UUID(),
        sourceURL: URL,
        status: FileTaskStatus = .waiting,
        items: [SubtitleItem] = [],
        hasUnsavedChanges: Bool = false
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.fileName = sourceURL.lastPathComponent
        self.status = status
        self.items = items
        self.undoStack = []
        self.hasUnsavedChanges = hasUnsavedChanges
    }

    public var suggestedSRTFileName: String {
        let base = sourceURL.deletingPathExtension().lastPathComponent
        return "\(base).srt"
    }

    public var bilingualCount: Int {
        items.filter(\.isBilingual).count
    }

    public var lowConfidenceCount: Int {
        items.filter(\.isLowConfidence).count
    }

    public var checkedCount: Int {
        items.filter(\.isChecked).count
    }
}

public enum AppScreen: Equatable {
    case home
    case processing
    case editor
}

public enum SubtitleFilterMode: String, CaseIterable, Identifiable {
    case all = "全部"
    case lowConfidence = "待核对"
    case bilingual = "双语"
    case checked = "已勾选"

    public var id: String { rawValue }
}

public enum PendingDestructiveAction: Equatable, Sendable {
    case returnToHome
    case importFiles([URL])
}
