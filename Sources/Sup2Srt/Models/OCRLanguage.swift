import Foundation

/// 识别语言选项（与 Sup2Srt 菜单保持 1:1 一致）
public enum OCRLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case zhEnMixed = "中英混合"
    case zhJaMixed = "中日混合"
    case english = "英语"
    case simplifiedChinese = "简体中文"
    case traditionalChinese = "繁体中文"
    case japanese = "日语"
    case korean = "韩语"
    case french = "法语"
    case german = "德语"
    case spanish = "西班牙语"
    case italian = "意大利语"
    case portuguese = "葡萄牙语"

    public var id: String { rawValue }
    public var displayName: String { rawValue }

    /// 传给 Apple Vision VNRecognizeTextRequest 的语言优先级列表
    public var visionLanguages: [String] {
        switch self {
        case .zhEnMixed:
            return ["zh-Hans", "zh-Hant", "en-US"]
        case .zhJaMixed:
            return ["zh-Hans", "zh-Hant", "ja-JP", "en-US"]
        case .english:
            return ["en-US"]
        case .simplifiedChinese:
            return ["zh-Hans"]
        case .traditionalChinese:
            return ["zh-Hant"]
        case .japanese:
            return ["ja-JP"]
        case .korean:
            return ["ko-KR"]
        case .french:
            return ["fr-FR"]
        case .german:
            return ["de-DE"]
        case .spanish:
            return ["es-ES"]
        case .italian:
            return ["it-IT"]
        case .portuguese:
            return ["pt-BR", "pt-PT"]
        }
    }

    public var isBilingualZhEn: Bool {
        self == .zhEnMixed
    }

    public var isBilingualZhJa: Bool {
        self == .zhJaMixed
    }

    public var isMixedLanguage: Bool {
        self == .zhEnMixed || self == .zhJaMixed
    }
}

/// 导出文本编码选项（支持 macOS UTF-8 与 Windows GBK）
public enum SRTTextEncoding: String, CaseIterable, Identifiable, Sendable {
    case utf8 = "UTF-8 (macOS 默认)"
    case utf8BOM = "UTF-8 with BOM"
    case gbk = "GBK / GB18030 (Windows 兼容)"

    public var id: String { rawValue }

    public func encode(_ text: String) -> Data {
        switch self {
        case .utf8:
            return Data(text.utf8)
        case .utf8BOM:
            var data = Data([0xEF, 0xBB, 0xBF])
            data.append(Data(text.utf8))
            return data
        case .gbk:
            let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            let nsEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
            if let encoded = text.data(using: nsEncoding, allowLossyConversion: true) {
                return encoded
            }
            return Data(text.utf8)
        }
    }
}
