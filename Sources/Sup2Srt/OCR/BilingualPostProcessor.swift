import Foundation

/// 字符集与双语脚本分析辅助工具
public enum BilingualScriptHelper {
    public static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF,   // CJK Unified Ideographs
             0x3400...0x4DBF,   // CJK Extension A
             0xF900...0xFAFF,   // CJK Compatibility Ideographs
             0x20000...0x2A6DF: // CJK Extension B
            return true
        default:
            return false
        }
    }

    public static func isJapaneseKana(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x309F, // Hiragana
             0x30A0...0x30FF: // Katakana
            return true
        default:
            return false
        }
    }

    public static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 0x41 && scalar.value <= 0x5A)
            || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            || (scalar.value >= 0xC0 && scalar.value <= 0x024F)
    }

    public static func scriptStats(for text: String) -> (cjk: Int, latin: Int, digits: Int, kana: Int) {
        var cjk = 0
        var latin = 0
        var digits = 0
        var kana = 0
        for s in text.unicodeScalars {
            if isCJK(s) {
                cjk += 1
            } else if isJapaneseKana(s) {
                kana += 1
            } else if isLatinLetter(s) {
                latin += 1
            } else if s.value >= 0x30 && s.value <= 0x39 {
                digits += 1
            }
        }
        return (cjk, latin, digits, kana)
    }

    public enum LineScript: Sendable {
        case chinese
        case english
        case mixed
        case neutral
    }

    public static func classifyLine(_ line: String) -> LineScript {
        let stats = scriptStats(for: line)
        if stats.cjk == 0 && stats.latin == 0 {
            return .neutral
        }
        if stats.cjk > 0 && stats.latin == 0 {
            return .chinese
        }
        if stats.latin > 0 && stats.cjk == 0 {
            return .english
        }
        // 中英混排时，根据占比判断主语言
        let total = Double(stats.cjk + stats.latin)
        let latinRatio = Double(stats.latin) / total
        let cjkRatio = Double(stats.cjk) / total
        if latinRatio >= 0.82 && stats.cjk <= 2 {
            return .english
        }
        if cjkRatio >= 0.70 {
            return .chinese
        }
        return .mixed
    }
}

/// 专为中英双语蓝光字幕优化的后处理器
public enum BilingualPostProcessor {
    /// 对识别结果执行按行脚本感知的清洗与标点规范化
    public static func process(_ rawText: String, language: OCRLanguage) -> String {
        let rawLines = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard !rawLines.isEmpty else { return "" }

        let cleanedLines = rawLines.map { line -> String in
            switch language {
            case .zhEnMixed:
                return cleanZhEnLine(line)
            case .english, .french, .german, .spanish, .italian, .portuguese:
                return cleanEnglishLine(line)
            case .simplifiedChinese, .traditionalChinese:
                return cleanChineseLine(line)
            case .zhJaMixed, .japanese:
                return collapseExtraSpacesInCJK(line)
            case .korean:
                return collapseMultipleSpaces(line)
            }
        }.filter { !$0.isEmpty }

        return cleanedLines.joined(separator: "\n")
    }

    /// 中英双语单行智能清洗：自动区分该行是中文字幕行、英文字幕行还是句内中英混排
    public static func cleanZhEnLine(_ line: String) -> String {
        let script = BilingualScriptHelper.classifyLine(line)
        switch script {
        case .english:
            return cleanEnglishLine(line)
        case .chinese:
            return cleanChineseLine(line)
        case .mixed:
            // 句内中英混排（例如：他在 NASA 工作，获得了 3 个 Award）
            var s = collapseMultipleSpaces(line)
            s = removeUniformSingleCharCJKSpaces(s)
            s = normalizeEnglishApostrophes(s)
            return s.trimmingCharacters(in: .whitespaces)
        case .neutral:
            return collapseMultipleSpaces(line)
        }
    }

    /// 英文字幕行清洗：修正 OCR 常见的全角标点、撇号空格、竖线误识为 I 等问题
    public static func cleanEnglishLine(_ line: String) -> String {
        var s = line
        let fullWidthMap: [(String, String)] = [
            ("，", ", "),
            ("。", "."),
            ("？", "?"),
            ("！", "!"),
            ("：", ": "),
            ("；", "; "),
            ("（", "("),
            ("）", ")"),
            ("“", "\""),
            ("”", "\""),
            ("‘", "'"),
            ("’", "'"),
            ("…", "..."),
            ("—", " - ")
        ]
        for (src, dst) in fullWidthMap {
            s = s.replacingOccurrences(of: src, with: dst)
        }

        // 常见 OCR 误识：单独的 "|" 在英文句首或句中通常是 "I"
        s = replaceRegex(s, pattern: #"(?<=^|\s)\|(?=\s|'|$)"#, with: "I")
        // 修正撇号前后多余空格：don ' t -> don't, I ' m -> I'm
        s = normalizeEnglishApostrophes(s)
        // 修正标点前多余空格：hello , world -> hello, world
        s = replaceRegex(s, pattern: #"\s+([,\.\?!:;])"#, with: "$1")
        // 修正句号/逗号后紧跟字母漏空格（跳过小数和常见缩写）
        s = replaceRegex(s, pattern: #"([,\?!;])([A-Za-z])"#, with: "$1 $2")
        s = collapseMultipleSpaces(s)
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// 中文字幕行清洗：保留中文字幕常见的词组/停顿空格（如「快点 快点」「这才是年度专辑 贱人」），
    /// 仅在整行呈均匀单字拆分噪声（如「你 好 ， 世 界 ！」）时收紧汉字间空格，并规范中文标点两侧空格
    public static func cleanChineseLine(_ line: String) -> String {
        var s = collapseMultipleSpaces(line)
        s = removeUniformSingleCharCJKSpaces(s)
        // 整理中文全角标点两侧多余空格
        s = replaceRegex(s, pattern: #"([\p{Han}])\s+([，。？！、；：])"#, with: "$1$2")
        s = replaceRegex(s, pattern: #"([，。？！、；：])\s+([\p{Han}])"#, with: "$1$2")
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// 判断一行是否在「中英混合」模式下疑似把英文误识别成夹杂少数汉字的乱码
    /// 用于触发英文单语二次验证
    public static func shouldVerifyWithEnglishOnly(text: String, confidence: Float) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let stats = BilingualScriptHelper.scriptStats(for: trimmed)

        // 纯英文行且置信度偏低，用纯英文语言模型重识通常更准
        if stats.cjk == 0 && stats.latin >= 3 && confidence < 0.85 {
            return true
        }
        // 大部分是英文，但夹杂了 1-2 个疑似误识的孤立汉字
        if stats.latin >= 6 && stats.cjk >= 1 && stats.cjk <= 3 {
            let latinRatio = Double(stats.latin) / Double(stats.latin + stats.cjk)
            if latinRatio >= 0.72 {
                return true
            }
        }
        // 极低置信度的短行，尝试英文复核
        if confidence < 0.45 && stats.latin >= 2 {
            return true
        }
        return false
    }

    // MARK: - Helpers

    /// 仅当整行所有连续汉字段均为单字且至少 3 个（典型 OCR 单字拆散噪声，如 "你 好 ， 世 界 ！"）时，
    /// 才移除汉字间空格；对正常含多字词组的字幕停顿空格（如 "快点 快点 快点 快来"）完整保留。
    private static func removeUniformSingleCharCJKSpaces(_ text: String) -> String {
        guard let runRegex = try? NSRegularExpression(pattern: #"[\p{Han}]+"#, options: []) else {
            return text
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = runRegex.matches(in: text, options: [], range: fullRange)
        guard matches.count >= 3 else {
            return text
        }
        let allSingleChar = matches.allSatisfy { match in
            guard let swiftRange = Range(match.range, in: text) else { return false }
            return text[swiftRange].count == 1
        }
        guard allSingleChar else {
            return text
        }

        var result = text
        for _ in 0..<2 {
            result = replaceRegex(result, pattern: #"([\p{Han}])\s+([\p{Han}])"#, with: "$1$2")
        }
        return result
    }

    private static func collapseExtraSpacesInCJK(_ text: String) -> String {
        var s = collapseMultipleSpaces(text)
        s = removeUniformSingleCharCJKSpaces(s)
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static func normalizeEnglishApostrophes(_ text: String) -> String {
        var s = text
        s = replaceRegex(s, pattern: #"(?<=[A-Za-z])\s*'\s*(?=(?:t|s|m|re|ve|ll|d)\b)"#, with: "'")
        return s
    }

    private static func collapseMultipleSpaces(_ text: String) -> String {
        replaceRegex(text, pattern: #"[ \t]{2,}"#, with: " ")
    }

    private static func replaceRegex(_ text: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
