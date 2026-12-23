import Foundation

/// Srt 字幕工具箱：去重、双语格式整理、空白清理、时间轴偏移与多编码导出
public enum SRTToolbox {
    public struct DedupeResult: Sendable {
        public let items: [SubtitleItem]
        public let removedCount: Int
    }

    public struct ReflowResult: Sendable {
        public let items: [SubtitleItem]
        public let adjustedCount: Int
    }

    public enum BilingualFilterMode: String, CaseIterable, Identifiable, Sendable {
        case keepBoth = "保留双语（中 + 英）"
        case chineseOnly = "仅保留中文行"
        case englishOnly = "仅保留英文行"
        case swapOrder = "对调上下行顺序"

        public var id: String { rawValue }
    }

    /// PGS 字幕智能去重（对应「Srt字幕工具箱 -> 去重」）
    /// 合并连续重复的字幕条目（常见于蓝光 PGS 淡入/淡出、逐帧特效或重复描边帧），自动延续结束时间并重新编号
    public static func deduplicate(
        _ items: [SubtitleItem],
        maxGapSeconds: TimeInterval = 0.35,
        similarityThreshold: Double = 0.90
    ) -> DedupeResult {
        guard !items.isEmpty else {
            return DedupeResult(items: [], removedCount: 0)
        }

        var merged: [SubtitleItem] = []
        var removed = 0

        for item in items {
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard var prev = merged.last else {
                merged.append(item)
                continue
            }

            let prevTrimmed = prev.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let gap = item.startTime - prev.endTime
            let isAdjacent = gap <= maxGapSeconds

            let sameText = normalizeForCompare(trimmed) == normalizeForCompare(prevTrimmed) && !trimmed.isEmpty
            let sameBitmap = item.bitmapHash != 0 && item.bitmapHash == prev.bitmapHash
            let fuzzySame = isAdjacent && !trimmed.isEmpty && !prevTrimmed.isEmpty
                && similarity(normalizeForCompare(trimmed), normalizeForCompare(prevTrimmed)) >= similarityThreshold

            if (sameText && isAdjacent) || (sameBitmap && isAdjacent) || fuzzySame {
                // 延续时间轴到后一条的结束时间
                prev.endTime = max(prev.endTime, item.endTime)
                // 保留更完整或置信度更高的版本（避免渐入残缺帧覆盖完整字幕）
                let shouldReplaceText = (prevTrimmed.isEmpty && !trimmed.isEmpty)
                    || (trimmed.count > prevTrimmed.count + 2 && item.confidence >= prev.confidence - 0.15)
                    || (item.confidence > prev.confidence + 0.05 && trimmed.count >= prevTrimmed.count)
                if shouldReplaceText {
                    prev.text = item.text
                    prev.confidence = item.confidence
                }
                merged[merged.count - 1] = prev
                removed += 1
            } else {
                merged.append(item)
            }
        }

        let reindexed = reindex(merged)
        return DedupeResult(items: reindexed, removedCount: removed)
    }

    /// 移除空白识别条目并重新编号
    public static func removeEmpty(_ items: [SubtitleItem]) -> DedupeResult {
        let filtered = items.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let removed = items.count - filtered.count
        return DedupeResult(items: reindex(filtered), removedCount: removed)
    }

    /// 批量规范化中英双语格式（标点、空格、或按需筛选单语/对调顺序）
    public static func normalizeBilingual(
        _ items: [SubtitleItem],
        mode: BilingualFilterMode = .keepBoth
    ) -> [SubtitleItem] {
        let updated = items.map { item -> SubtitleItem in
            var copy = item
            let cleaned = BilingualPostProcessor.process(item.text, language: .zhEnMixed)
            let lines = cleaned.components(separatedBy: "\n").filter { !$0.isEmpty }

            switch mode {
            case .keepBoth:
                copy.text = lines.joined(separator: "\n")
            case .chineseOnly:
                let zhLines = lines.filter { BilingualScriptHelper.classifyLine($0) != .english }
                copy.text = zhLines.joined(separator: "\n")
            case .englishOnly:
                let enLines = lines.filter { BilingualScriptHelper.classifyLine($0) == .english }
                copy.text = enLines.joined(separator: "\n")
            case .swapOrder:
                if lines.count >= 2 {
                    let zhLines = lines.filter { BilingualScriptHelper.classifyLine($0) != .english }
                    let enLines = lines.filter { BilingualScriptHelper.classifyLine($0) == .english }
                    if !zhLines.isEmpty && !enLines.isEmpty {
                        // 如果原来中文在上则变为英文在上，反之亦然
                        let firstIsEnglish = BilingualScriptHelper.classifyLine(lines[0]) == .english
                        copy.text = firstIsEnglish
                            ? (zhLines + enLines).joined(separator: "\n")
                            : (enLines + zhLines).joined(separator: "\n")
                    } else {
                        copy.text = lines.reversed().joined(separator: "\n")
                    }
                } else {
                    copy.text = cleaned
                }
            }
            return copy
        }
        return reindex(updated)
    }

    /// 整体时间轴偏移（毫秒）
    public static func shiftTimestamps(_ items: [SubtitleItem], offsetMilliseconds: Int) -> [SubtitleItem] {
        let delta = TimeInterval(offsetMilliseconds) / 1000.0
        return items.map { item in
            var copy = item
            copy.startTime = max(0, item.startTime + delta)
            copy.endTime = max(copy.startTime + 0.04, item.endTime + delta)
            return copy
        }
    }

    /// 重排：按 (startTime, index) 升序排序、修复时间轴重叠、确保每条时长至少 0.04s 并重新编号
    public static func reflow(_ items: [SubtitleItem]) -> ReflowResult {
        guard !items.isEmpty else {
            return ReflowResult(items: [], adjustedCount: 0)
        }

        let minDuration: TimeInterval = 0.04
        var result = items.sorted { lhs, rhs in
            if lhs.startTime != rhs.startTime {
                return lhs.startTime < rhs.startTime
            }
            return lhs.index < rhs.index
        }

        var adjustedCount = 0
        for i in items.indices where result[i].id != items[i].id {
            adjustedCount += 1
        }

        if result.count >= 2 {
            for i in 0..<(result.count - 1) {
                let currStart = result[i + 1].startTime
                if result[i].endTime > currStart {
                    let clamped = max(result[i].startTime + minDuration, currStart - 0.001)
                    if clamped != result[i].endTime {
                        result[i].endTime = clamped
                        adjustedCount += 1
                    }
                }
            }
        }

        for i in result.indices {
            let minimumEnd = result[i].startTime + minDuration
            if result[i].endTime < minimumEnd {
                result[i].endTime = minimumEnd
                adjustedCount += 1
            }
        }

        return ReflowResult(items: reindex(result), adjustedCount: adjustedCount)
    }

    /// 批量导出防重名覆盖：若小写文件名已存在，自动追加 (2)、(3)... 直到不冲突
    public static func uniqueFileURL(
        in directory: URL,
        preferredFileName: String,
        usedLowercasedNames: inout Set<String>
    ) -> URL {
        let nsName = preferredFileName as NSString
        let ext = nsName.pathExtension
        let base = ext.isEmpty ? preferredFileName : nsName.deletingPathExtension

        var candidate = preferredFileName
        var suffix = 2
        while usedLowercasedNames.contains(candidate.lowercased()) {
            if ext.isEmpty {
                candidate = "\(base) (\(suffix))"
            } else {
                candidate = "\(base) (\(suffix)).\(ext)"
            }
            suffix += 1
        }
        usedLowercasedNames.insert(candidate.lowercased())
        return directory.appendingPathComponent(candidate)
    }

    /// 重新从 1 开始顺序编号
    public static func reindex(_ items: [SubtitleItem]) -> [SubtitleItem] {
        items.enumerated().map { idx, item in
            var copy = item
            copy.index = idx + 1
            return copy
        }
    }

    /// 生成标准 SRT 文本内容
    public static func renderSRT(_ items: [SubtitleItem], useCRLF: Bool = false) -> String {
        let nl = useCRLF ? "\r\n" : "\n"
        let validItems = items.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var blocks: [String] = []
        blocks.reserveCapacity(validItems.count)

        for (idx, item) in validItems.enumerated() {
            let body = item.text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\n", with: nl)
            let block = "\(idx + 1)\(nl)\(item.startTimeString) --> \(item.endTimeString)\(nl)\(body)"
            blocks.append(block)
        }
        return blocks.joined(separator: "\(nl)\(nl)") + (blocks.isEmpty ? "" : nl)
    }

    /// 导出 SRT 文件到指定路径（支持 UTF-8 / UTF-8 BOM / GBK）
    public static func exportSRT(
        items: [SubtitleItem],
        to url: URL,
        encoding: SRTTextEncoding
    ) throws {
        let useCRLF = (encoding == .gbk)
        let srtText = renderSRT(items, useCRLF: useCRLF)
        let data = encoding.encode(srtText)
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Comparison Helpers

    private static func normalizeForCompare(_ text: String) -> String {
        let lowered = text.lowercased()
        let filtered = lowered.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
        }
        return String(String.UnicodeScalarView(filtered))
    }

    private static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1.0 }
        let arrA = Array(a)
        let arrB = Array(b)
        let maxLen = max(arrA.count, arrB.count)
        guard maxLen > 0 else { return 1.0 }
        // 长度差异过大直接快速剪枝
        if abs(arrA.count - arrB.count) > max(3, maxLen / 3) {
            return 0.0
        }

        var prev = Array(0...arrB.count)
        var curr = Array(repeating: 0, count: arrB.count + 1)

        for i in 1...arrA.count {
            curr[0] = i
            for j in 1...arrB.count {
                let cost = arrA[i - 1] == arrB[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        let dist = prev[arrB.count]
        return 1.0 - (Double(dist) / Double(maxLen))
    }
}
