import Foundation
import CoreGraphics

/// 单条字幕记录
public struct SubtitleItem: Identifiable, Sendable {
    public let id: UUID
    public var index: Int
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var text: String
    public var confidence: Float
    public var isChecked: Bool
    public var languageUsed: OCRLanguage
    /// 渲染后的原始 PGS 字幕图形（PNG 压缩数据，内存占用远低于原始位图且 Sendable）
    public var pngData: Data
    public var imageWidth: Int
    public var imageHeight: Int
    /// 用于去重的图像指纹（FVN-1a 64-bit）
    public var bitmapHash: UInt64
    /// 是否为 PGS 调色板渐入/渐出更新帧
    public var isPaletteUpdate: Bool

    public init(
        id: UUID = UUID(),
        index: Int,
        startTime: TimeInterval,
        endTime: TimeInterval,
        text: String = "",
        confidence: Float = 1.0,
        isChecked: Bool = false,
        languageUsed: OCRLanguage = .zhEnMixed,
        pngData: Data,
        imageWidth: Int,
        imageHeight: Int,
        bitmapHash: UInt64 = 0,
        isPaletteUpdate: Bool = false
    ) {
        self.id = id
        self.index = index
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.confidence = confidence
        self.isChecked = isChecked
        self.languageUsed = languageUsed
        self.pngData = pngData
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.bitmapHash = bitmapHash
        self.isPaletteUpdate = isPaletteUpdate
    }

    public var startTimeString: String {
        SRTTimeFormatter.format(startTime)
    }

    public var endTimeString: String {
        SRTTimeFormatter.format(endTime)
    }

    public var timeRangeString: String {
        "\(startTimeString) --> \(endTimeString)"
    }

    public var isLowConfidence: Bool {
        confidence < 0.72 || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var lineCount: Int {
        text.split(separator: "\n", omittingEmptySubsequences: true).count
    }

    public var isBilingual: Bool {
        let hasCJK = text.unicodeScalars.contains { BilingualScriptHelper.isCJK($0) }
        let hasLatin = text.unicodeScalars.contains { BilingualScriptHelper.isLatinLetter($0) }
        return hasCJK && hasLatin
    }
}

/// SRT 时间戳格式化与解析工具（HH:MM:SS,mmm）
public enum SRTTimeFormatter {
    public static func format(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        let totalMs = Int((clamped * 1000.0).rounded())
        let ms = totalMs % 1000
        let totalSec = totalMs / 1000
        let sec = totalSec % 60
        let totalMin = totalSec / 60
        let min = totalMin % 60
        let hours = totalMin / 60
        return String(format: "%02d:%02d:%02d,%03d", hours, min, sec, ms)
    }

    public static func parse(_ string: String) -> TimeInterval? {
        let cleaned = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ".", with: ",")
        let parts = cleaned.split(separator: ":")
        guard parts.count == 3 else { return nil }
        guard let hours = Int(parts[0]), let minutes = Int(parts[1]) else { return nil }
        let secParts = parts[2].split(separator: ",")
        guard let seconds = Int(secParts[0]) else { return nil }
        let ms: Int
        if secParts.count > 1 {
            let msStr = String(secParts[1]).padding(toLength: 3, withPad: "0", startingAt: 0)
            ms = Int(msStr.prefix(3)) ?? 0
        } else {
            ms = 0
        }
        return TimeInterval(hours * 3600 + minutes * 60 + seconds) + TimeInterval(ms) / 1000.0
    }
}
