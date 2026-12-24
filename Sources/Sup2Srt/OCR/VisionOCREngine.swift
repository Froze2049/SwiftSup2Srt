import Foundation
import CoreGraphics
import CoreML
import ImageIO
import Vision

public struct OCRResult: Sendable {
    public let text: String
    public let confidence: Float
}

/// 基于 Apple Vision 的本地离线 OCR 引擎
/// 针对蓝光 PGS 双语字幕（中+英）做了深度优化：
/// 1. 深底高对比度合成 + 安全留白 + 低分辨率自动 2x 放大，解决透明底/彩字/黑描边漏识问题
/// 2. 按视觉行（Y 轴重叠聚类）精确重组每行文本，严格保留双语上下行结构
/// 3. 中英混合模式下自动检测英文行/疑似误识行，切片触发纯英文二次验证，显著降低英文行被误识为汉字的概率
/// 4. 空结果或极低置信度时自动切换「白底黑字反相高对比度」重试通道
public final class VisionOCREngine: Sendable {
    private struct TextBox {
        let text: String
        let confidence: Float
        let boundingBox: CGRect // Vision normalized coords: origin bottom-left
    }

    private struct VisualLine {
        var boxes: [TextBox]
        var minY: CGFloat
        var maxY: CGFloat
        var minX: CGFloat
        var maxX: CGFloat

        var text: String {
            let sorted = boxes.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            let noSpaceAfterChars: Set<Character> = ["（", "【", "《", "「", "『", "“", "‘", "(", "["]
            let noSpaceBeforeChars: Set<Character> = ["）", "】", "》", "」", "』", "”", "’", ")", "]", "，", "。", "？", "！", "、", "；", "："]
            var combined = ""
            var prevBox: TextBox?
            for box in sorted {
                let piece = box.text.trimmingCharacters(in: .whitespaces)
                guard !piece.isEmpty else { continue }
                if let prev = prevBox, !combined.isEmpty {
                    let prevLast = combined.unicodeScalars.last
                    let currFirst = piece.unicodeScalars.first
                    let prevLastChar = combined.last
                    let currFirstChar = piece.first
                    let skipSpaceForPunct = (prevLastChar.map(noSpaceAfterChars.contains) ?? false)
                        || (currFirstChar.map(noSpaceBeforeChars.contains) ?? false)
                    let bothCJK = (prevLast.map(BilingualScriptHelper.isCJK) ?? false)
                        && (currFirst.map(BilingualScriptHelper.isCJK) ?? false)
                    if skipSpaceForPunct {
                        combined += piece
                    } else if bothCJK {
                        // 两个相邻中文识别框之间若存在明显水平空白间距，保留字幕停顿空格
                        let gap = box.boundingBox.minX - prev.boundingBox.maxX
                        let prevCharW = prev.boundingBox.width / CGFloat(max(1, prev.text.count))
                        let currCharW = box.boundingBox.width / CGFloat(max(1, piece.count))
                        let refCharW = max(0.001, min(prevCharW, currCharW))
                        combined += (gap >= refCharW * 0.28) ? " \(piece)" : piece
                    } else {
                        combined += " \(piece)"
                    }
                } else {
                    combined += piece
                }
                prevBox = box
            }
            return combined
        }

        var averageConfidence: Float {
            guard !boxes.isEmpty else { return 0 }
            let sum = boxes.reduce(Float(0)) { $0 + $1.confidence }
            return sum / Float(boxes.count)
        }

        var unionRect: CGRect {
            CGRect(x: minX, y: minY, width: max(0.001, maxX - minX), height: max(0.001, maxY - minY))
        }
    }

    private struct FramePixelSignal {
        let hasTransparentBackground: Bool
        let visibleCount: Int
        let brightInkCount: Int
        let darkOpaqueInkCount: Int
        let maxAlpha: UInt8
        let maxLuma: Double
        let minLuma: Double
        let isHollowBorderLike: Bool
    }

    public init() {}

    /// 从 PNG 数据执行 OCR（用于二次识别与常规流程）
    public func recognize(
        pngData: Data,
        language: OCRLanguage,
        frameDuration: TimeInterval? = nil
    ) -> OCRResult {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return OCRResult(text: "", confidence: 0)
        }
        return recognize(cgImage: cgImage, language: language, frameDuration: frameDuration)
    }

    /// 从原始 PGS CGImage 执行 OCR
    public func recognize(
        cgImage: CGImage,
        language: OCRLanguage,
        frameDuration: TimeInterval? = nil
    ) -> OCRResult {
        // 第 1 层：原始像素信号分析与明显空白短路（0ms，不调用 Vision）
        guard let signal = analyzeFrameSignal(cgImage) else {
            return OCRResult(text: "", confidence: 0)
        }

        if signal.hasTransparentBackground {
            if signal.visibleCount < 24 || signal.maxAlpha < 24 {
                return OCRResult(text: "", confidence: 0)
            }
        } else if signal.maxLuma - signal.minLuma < 8.0 {
            return OCRResult(text: "", confidence: 0)
        }

        // 通道 1：深色背景合成 + 留白 + 自动缩放（最适合带描边/彩色的蓝光 PGS 字幕）
        guard let darkPrepared = prepareImageForOCR(cgImage, invertedWhiteBackground: false, signal: signal) else {
            return OCRResult(text: "", confidence: 0)
        }

        var cachedLightPrepared: CGImage?
        var didPrepareLight = false
        func lightPreparedImage() -> CGImage? {
            if !didPrepareLight {
                didPrepareLight = true
                cachedLightPrepared = prepareImageForOCR(cgImage, invertedWhiteBackground: true, signal: signal)
            }
            return cachedLightPrepared
        }

        // 第 2 层：疑似空框 / 弱信号 / 超短动画帧的快速文本存在性门控
        let needsFastGate: Bool
        if signal.hasTransparentBackground {
            let isLowSignal = signal.maxAlpha < 95
                || (signal.brightInkCount < 24 && signal.darkOpaqueInkCount < 24)
                || (signal.maxLuma < 65 && signal.darkOpaqueInkCount < 48)
            let isShortLowInkAnimation = (frameDuration.map { $0 <= 0.085 } ?? false)
                && signal.brightInkCount < 140
            needsFastGate = signal.isHollowBorderLike || isLowSignal || isShortLowInkAnimation
        } else {
            needsFastGate = false
        }

        if needsFastGate {
            let isDarkOpaqueOnly = signal.darkOpaqueInkCount >= 24 && signal.brightInkCount < 24
            let probeTarget = isDarkOpaqueOnly ? (lightPreparedImage() ?? darkPrepared) : darkPrepared
            if !hasTextCandidateFastProbe(on: probeTarget, language: language) {
                return OCRResult(text: "", confidence: 0)
            }
        }

        let primary = runPipeline(on: darkPrepared, language: language, darkBackground: true)

        // 如果主通道识别为空或置信度极低（例如极暗字色/特殊浅色描边），启用通道 2（白底高对比度）兜底
        if primary.text.isEmpty || primary.confidence < 0.42 {
            let skipFallbackForShortHollowBorder = (frameDuration.map { $0 <= 0.085 } ?? false)
                && signal.isHollowBorderLike
                && primary.text.isEmpty
            if !skipFallbackForShortHollowBorder, let lightPrepared = lightPreparedImage() {
                let fallback = runPipeline(on: lightPrepared, language: language, darkBackground: false)
                if !fallback.text.isEmpty && (primary.text.isEmpty || fallback.confidence > primary.confidence + 0.08) {
                    return fallback
                }
            }
        }

        return primary
    }

    // MARK: - Pixel Signal Analysis & Fast Text Gate

    /// 单次扫描原始 premultiplied RGBA 像素，统计背景透明度、墨迹分布与空心边框特征
    private func analyzeFrameSignal(_ image: CGImage) -> FramePixelSignal? {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0, let rgba = extractPremultipliedRGBA(from: image) else {
            return nil
        }

        let totalPixels = w * h
        let trackRuns = w >= 160
        let innerStart = w / 12
        let innerEnd = w - w / 12
        let maxShortRun = w / 3

        var transparentCount = 0
        var visibleCount = 0
        var brightInkCount = 0
        var darkOpaqueInkCount = 0
        var maxAlpha: UInt8 = 0
        var maxLuma: Double = 0
        var minLuma: Double = 255
        var strokeRichRows = 0

        for y in 0..<h {
            let rowBase = y * w
            var inRun = false
            var runStart = 0
            var innerShortRuns = 0
            var anyShortRuns = 0

            for x in 0..<w {
                let off = (rowBase + x) * 4
                let r = Double(rgba[off])
                let g = Double(rgba[off + 1])
                let b = Double(rgba[off + 2])
                let a = rgba[off + 3]
                let luma = 0.299 * r + 0.587 * g + 0.114 * b

                if a < 20 { transparentCount += 1 }
                if a >= 28 {
                    visibleCount += 1
                    if luma > 85 {
                        brightInkCount += 1
                    }
                }
                if a >= 128 && luma <= 85 {
                    darkOpaqueInkCount += 1
                }
                if a > maxAlpha { maxAlpha = a }
                if luma > maxLuma { maxLuma = luma }
                if luma < minLuma { minLuma = luma }

                if trackRuns {
                    if a >= 28 {
                        if !inRun {
                            inRun = true
                            runStart = x
                        }
                    } else if inRun {
                        let runLen = x - runStart
                        if runLen >= 1 && runLen <= maxShortRun {
                            anyShortRuns += 1
                            if runStart >= innerStart && x <= innerEnd {
                                innerShortRuns += 1
                            }
                        }
                        inRun = false
                    }
                }
            }

            if trackRuns {
                if inRun {
                    let runLen = w - runStart
                    if runLen >= 1 && runLen <= maxShortRun {
                        anyShortRuns += 1
                        if runStart >= innerStart && w <= innerEnd {
                            innerShortRuns += 1
                        }
                    }
                }
                if innerShortRuns >= 2 || anyShortRuns >= 3 {
                    strokeRichRows += 1
                }
            }
        }

        let hasTransparentBackground = transparentCount * 10 > totalPixels
        let isHollowBorderLike = hasTransparentBackground && trackRuns && strokeRichRows < 3
        return FramePixelSignal(
            hasTransparentBackground: hasTransparentBackground,
            visibleCount: visibleCount,
            brightInkCount: brightInkCount,
            darkOpaqueInkCount: darkOpaqueInkCount,
            maxAlpha: maxAlpha,
            maxLuma: maxLuma,
            minLuma: minLuma,
            isHollowBorderLike: isHollowBorderLike
        )
    }

    /// 轻量级文本存在性快检探针：先跑 .fast（无语言纠错），为空时补跑 VNDetectTextRectanglesRequest
    private func hasTextCandidateFastProbe(on image: CGImage, language: OCRLanguage) -> Bool {
        let fastRequest = VNRecognizeTextRequest()
        fastRequest.recognitionLevel = .fast
        fastRequest.usesLanguageCorrection = false
        fastRequest.minimumTextHeight = 0.015
        fastRequest.recognitionLanguages = resolveRecognitionLanguages(
            for: fastRequest,
            preferred: language.visionLanguages
        )

        let fastSucceeded = performRequestWithCPUFallback(fastRequest, on: image)
        if fastSucceeded {
            let hasFastText = (fastRequest.results ?? []).contains { obs in
                guard let candidate = obs.topCandidates(1).first else { return false }
                return !candidate.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if hasFastText {
                return true
            }
        }

        let rectRequest = VNDetectTextRectanglesRequest()
        let rectSucceeded = performRequestWithCPUFallback(rectRequest, on: image)
        if rectSucceeded {
            return !(rectRequest.results ?? []).isEmpty
        }

        // 若两个探针均因执行异常失败而非返回空结果，放行给完整流程兜底
        return !fastSucceeded
    }

    // MARK: - Core Bilingual OCR Pipeline

    private func runPipeline(on image: CGImage, language: OCRLanguage, darkBackground: Bool) -> OCRResult {
        let boxes = performVisionOCR(
            on: image,
            languages: language.visionLanguages,
            allowAutoDetect: language.isMixedLanguage,
            darkBackground: darkBackground
        )
        guard !boxes.isEmpty else {
            return OCRResult(text: "", confidence: 0)
        }

        var lines = clusterIntoVisualLines(boxes)
        var finalLineTexts: [String] = []
        var confidences: [Float] = []

        for i in 0..<lines.count {
            let line = lines[i]
            var lineText = line.text
            var lineConf = line.averageConfidence

            // 中英双语核心优化：对疑似英文行或混入乱码汉字的英文行，单独切片做纯英文高精度复核
            if language.isBilingualZhEn,
               BilingualPostProcessor.shouldVerifyWithEnglishOnly(text: lineText, confidence: lineConf),
               let croppedStrip = cropLineStrip(from: image, normalizedRect: line.unionRect) {
                let enBoxes = performVisionOCR(
                    on: croppedStrip,
                    languages: ["en-US"],
                    allowAutoDetect: false,
                    darkBackground: darkBackground
                )
                if !enBoxes.isEmpty {
                    let enLines = clusterIntoVisualLines(enBoxes)
                    let enText = enLines.map(\.text).joined(separator: " ")
                    let enConf = enBoxes.reduce(Float(0)) { $0 + $1.confidence } / Float(enBoxes.count)

                    if shouldPreferEnglishCandidate(originalText: lineText, originalConf: lineConf, enText: enText, enConf: enConf) {
                        lineText = enText
                        lineConf = enConf
                    }
                }
            }

            let cleaned = BilingualPostProcessor.process(lineText, language: language)
            if !cleaned.isEmpty {
                finalLineTexts.append(cleaned)
                confidences.append(lineConf)
            }
            lines[i] = line
        }

        guard !finalLineTexts.isEmpty else {
            return OCRResult(text: "", confidence: 0)
        }

        let avgConf = confidences.reduce(Float(0), +) / Float(confidences.count)
        return OCRResult(text: finalLineTexts.joined(separator: "\n"), confidence: avgConf)
    }

    private func shouldPreferEnglishCandidate(
        originalText: String,
        originalConf: Float,
        enText: String,
        enConf: Float
    ) -> Bool {
        let trimmedEn = enText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEn.isEmpty else { return false }

        let origStats = BilingualScriptHelper.scriptStats(for: originalText)
        let enStats = BilingualScriptHelper.scriptStats(for: trimmedEn)

        // 如果原结果英文占比高且夹带 1~3 个疑似误识汉字，而纯英文结果更干净且置信度合理，优先采用纯英文
        if origStats.cjk > 0 && origStats.latin >= 5 && enStats.latin >= origStats.latin && enConf >= originalConf - 0.05 {
            return true
        }
        // 纯英文行置信度明显提升
        if origStats.cjk == 0 && enConf > originalConf + 0.03 {
            return true
        }
        return false
    }

    private func resolveRecognitionLanguages(
        for request: VNRecognizeTextRequest,
        preferred languages: [String]
    ) -> [String] {
        let supportedLanguages: [String]?
        if #available(macOS 12.0, *) {
            supportedLanguages = try? request.supportedRecognitionLanguages()
        } else {
            supportedLanguages = try? VNRecognizeTextRequest.supportedRecognitionLanguages(
                for: request.recognitionLevel,
                revision: request.revision
            )
        }
        if let supported = supportedLanguages, !supported.isEmpty {
            let supportedSet = Set(supported)
            let filtered = languages.filter { supportedSet.contains($0) }
            return filtered.isEmpty ? ["en-US"] : filtered
        }
        return languages
    }

    private func performRequestWithCPUFallback(_ request: VNImageBasedRequest, on image: CGImage) -> Bool {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            return true
        } catch {
            if #available(macOS 14.0, *) {
                if let current = request.computeDevice(for: .main), case .cpu = current {
                    return false
                }
                guard let cpu = MLComputeDevice.allComputeDevices.first(where: {
                    if case .cpu = $0 { return true }
                    return false
                }) else {
                    return false
                }
                request.setComputeDevice(cpu, for: .main)
            } else {
                guard !request.usesCPUOnly else { return false }
                request.usesCPUOnly = true
            }
            let cpuHandler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try cpuHandler.perform([request])
                return true
            } catch {
                return false
            }
        }
    }

    private func performVisionOCR(
        on image: CGImage,
        languages: [String],
        allowAutoDetect: Bool,
        darkBackground: Bool
    ) -> [TextBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.015
        request.recognitionLanguages = resolveRecognitionLanguages(for: request, preferred: languages)

        if #available(macOS 13.0, *) {
            request.automaticallyDetectsLanguage = allowAutoDetect
        }

        guard performRequestWithCPUFallback(request, on: image) else {
            return []
        }

        guard let observations = request.results else { return [] }
        var boxes: [TextBox] = []
        boxes.reserveCapacity(observations.count)
        var cachedPixels: [UInt8]? = nil

        for obs in observations {
            guard let candidate = obs.topCandidates(1).first else { continue }
            var text = candidate.string
            if shouldAttemptCJKSpaceRestore(text) {
                if cachedPixels == nil {
                    cachedPixels = extractPremultipliedRGBA(from: image)
                }
                if let pixels = cachedPixels {
                    text = restoreMissingCJKSpaces(
                        candidate: candidate,
                        observationBox: obs.boundingBox,
                        rgba: pixels,
                        imageWidth: image.width,
                        imageHeight: image.height,
                        darkBackground: darkBackground
                    )
                }
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            boxes.append(TextBox(
                text: trimmed,
                confidence: candidate.confidence,
                boundingBox: obs.boundingBox
            ))
        }
        return boxes
    }

    private func shouldAttemptCJKSpaceRestore(_ text: String) -> Bool {
        guard text.count >= 2 else { return false }
        return text.unicodeScalars.contains(where: BilingualScriptHelper.isCJK)
    }

    private func extractPremultipliedRGBA(from image: CGImage) -> [UInt8]? {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return rgba
    }

    /// 针对 Apple Vision 中文模型有时吞掉字幕词组间停顿空格的问题（例如「这才是年度专辑 贱人」被合并为无空格），
    /// 结合逐字符 boundingBox 与行内前景像素垂直投影，还原真实存在的视觉空格。
    private func restoreMissingCJKSpaces(
        candidate: VNRecognizedText,
        observationBox: CGRect,
        rgba: [UInt8],
        imageWidth: Int,
        imageHeight: Int,
        darkBackground: Bool
    ) -> String {
        let raw = candidate.string
        guard raw.count >= 2 else { return raw }

        let x0 = max(0, Int(floor(observationBox.minX * CGFloat(imageWidth))))
        let x1 = min(imageWidth, Int(ceil(observationBox.maxX * CGFloat(imageWidth))))
        let yTop = max(0, Int(floor((1.0 - observationBox.maxY) * CGFloat(imageHeight))))
        let yBot = min(imageHeight, Int(ceil((1.0 - observationBox.minY) * CGFloat(imageHeight))))
        let boxW = x1 - x0
        let boxH = yBot - yTop
        guard boxW >= 8, boxH >= 8 else { return raw }

        // 估算该行文字的前景亮度极值，自动抑制暗色描边/投影干扰
        var peakLuma = 0.0
        var minLuma = 255.0
        for y in yTop..<yBot {
            let rowBase = y * imageWidth
            for x in x0..<x1 {
                let off = (rowBase + x) * 4
                let luma = 0.299 * Double(rgba[off]) + 0.587 * Double(rgba[off + 1]) + 0.114 * Double(rgba[off + 2])
                if luma > peakLuma { peakLuma = luma }
                if luma < minLuma { minLuma = luma }
            }
        }

        guard peakLuma - minLuma >= 12.0 else { return raw }

        let inkThreshold: Double = darkBackground
            ? minLuma + (peakLuma - minLuma) * 0.42
            : minLuma + (peakLuma - minLuma) * 0.58
        let minInkPixelsPerCol = max(1, boxH / 24)

        var colHasInk = [Bool](repeating: false, count: boxW)
        for x in x0..<x1 {
            var count = 0
            for y in yTop..<yBot {
                let off = (y * imageWidth + x) * 4
                let luma = 0.299 * Double(rgba[off]) + 0.587 * Double(rgba[off + 1]) + 0.114 * Double(rgba[off + 2])
                let isInk = darkBackground ? (luma >= inkThreshold) : (luma <= inkThreshold)
                if isInk {
                    count += 1
                    if count >= minInkPixelsPerCol {
                        colHasInk[x - x0] = true
                        break
                    }
                }
            }
        }

        let inkedCols = colHasInk.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard inkedCols >= max(4, boxW / 8) else { return raw }

        // 获取逐字符像素 X 范围
        struct CharSpan {
            let char: Character
            let minX: Int
            let maxX: Int
            let hasBox: Bool
            var midX: Int { (minX + maxX) / 2 }
            var width: Int { max(0, maxX - minX) }
        }

        var spans: [CharSpan] = []
        spans.reserveCapacity(raw.count)
        var idx = raw.startIndex
        while idx < raw.endIndex {
            let nextIdx = raw.index(after: idx)
            let ch = raw[idx]
            if let rectObs = try? candidate.boundingBox(for: idx..<nextIdx) {
                let cx0 = max(x0, Int(floor(rectObs.boundingBox.minX * CGFloat(imageWidth))))
                let cx1 = min(x1, Int(ceil(rectObs.boundingBox.maxX * CGFloat(imageWidth))))
                spans.append(CharSpan(char: ch, minX: cx0, maxX: cx1, hasBox: true))
            } else {
                spans.append(CharSpan(char: ch, minX: x0, maxX: x0, hasBox: false))
            }
            idx = nextIdx
        }
        guard spans.count == raw.count else { return raw }

        let cjkWidths = spans
            .filter { $0.hasBox && $0.char.unicodeScalars.contains(where: BilingualScriptHelper.isCJK) && $0.width > 0 }
            .map(\.width)
            .sorted()
        let refCharW = cjkWidths.isEmpty ? boxH : cjkWidths[cjkWidths.count / 2]
        guard refCharW > 0 else { return raw }

        let dialogueDashChars: Set<Character> = ["-", "–", "—", "－", "−"]
        let fullwidthCJKPunctChars: Set<Character> = ["，", "。", "？", "！", "、", "；", "："]
        let openingPunctChars: Set<Character> = ["(", "[", "{", "（", "【", "《", "「", "『", "“", "‘"]
        let closingPunctChars: Set<Character> = [")", "]", "}", "）", "】", "》", "」", "』", "”", "’"]
        let halfwidthStopPunctChars: Set<Character> = ["?", "!", ",", ".", ";", ":"]
        let symbolTokenChars: Set<Character> = ["@", "#", "♪", "♫"]

        func isDialogueDash(_ ch: Character) -> Bool { dialogueDashChars.contains(ch) }
        func isFullwidthCJKPunct(_ ch: Character) -> Bool { fullwidthCJKPunctChars.contains(ch) }
        func isOpeningPunct(_ ch: Character) -> Bool { openingPunctChars.contains(ch) }
        func isClosingPunct(_ ch: Character) -> Bool { closingPunctChars.contains(ch) }
        func isHalfwidthStopPunct(_ ch: Character) -> Bool { halfwidthStopPunctChars.contains(ch) }
        func isSymbolToken(_ ch: Character) -> Bool { symbolTokenChars.contains(ch) }

        func isASCIIAlphaNum(_ ch: Character) -> Bool {
            guard ch.unicodeScalars.count == 1, let s = ch.unicodeScalars.first else { return false }
            let v = s.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
        }

        func isDigit(_ ch: Character) -> Bool {
            guard ch.unicodeScalars.count == 1, let s = ch.unicodeScalars.first else { return false }
            let v = s.value
            return (v >= 0x30 && v <= 0x39) || (v >= 0xFF10 && v <= 0xFF19)
        }

        func hasCJK(_ ch: Character) -> Bool {
            ch.unicodeScalars.contains(where: BilingualScriptHelper.isCJK)
        }

        func isWordLike(_ ch: Character) -> Bool {
            ch.unicodeScalars.contains { s in
                BilingualScriptHelper.isCJK(s)
                    || BilingualScriptHelper.isJapaneseKana(s)
                    || BilingualScriptHelper.isLatinLetter(s)
                    || (s.value >= 0x30 && s.value <= 0x39)
                    || (s.value >= 0xFF10 && s.value <= 0xFF19)
                    || (s.value >= 0xFF21 && s.value <= 0xFF3A)
                    || (s.value >= 0xFF41 && s.value <= 0xFF5A)
                    || (s.value >= 0xAC00 && s.value <= 0xD7AF)
            }
        }

        enum GapKind {
            case word
            case dash(afterFullwidthPunct: Bool)
            case dashTightAlnum
            case dashBeforeDigit
            case afterHalfwidthPunct
        }

        // 计算每对相邻候选字符中心之间最宽的连续无前景空白列宽度
        var pairGaps: [Int: (emptyPx: Int, kind: GapKind)] = [:]
        var cjkGapSamples: [Int] = []

        for i in 0..<(spans.count - 1) {
            let c1 = spans[i]
            let c2 = spans[i + 1]
            guard c1.hasBox && c2.hasBox else { continue }
            let ch1 = c1.char
            let ch2 = c2.char

            if ch1.isWhitespace || ch2.isWhitespace { continue }
            if isOpeningPunct(ch1) || isClosingPunct(ch2) { continue }
            if isFullwidthCJKPunct(ch2) || isHalfwidthStopPunct(ch2) { continue }
            if isDialogueDash(ch1) && isDialogueDash(ch2) { continue }

            let kind: GapKind
            if isDialogueDash(ch1) || isDialogueDash(ch2) {
                let isTightAlnumBeforeDash = isDialogueDash(ch2)
                    && isASCIIAlphaNum(ch1)
                    && i + 2 < spans.count
                    && isASCIIAlphaNum(spans[i + 2].char)
                let isTightAlnumAfterDash = isDialogueDash(ch1)
                    && isASCIIAlphaNum(ch2)
                    && i - 1 >= 0
                    && isASCIIAlphaNum(spans[i - 1].char)
                if isTightAlnumBeforeDash || isTightAlnumAfterDash {
                    kind = .dashTightAlnum
                } else if isDialogueDash(ch1)
                    && isDigit(ch2)
                    && (i == 0 || !spans[i - 1].char.isWhitespace) {
                    kind = .dashBeforeDigit
                } else if isDialogueDash(ch1)
                    && (isWordLike(ch2) || isOpeningPunct(ch2) || ch2 == "\"" || ch2 == "'") {
                    kind = .dash(afterFullwidthPunct: false)
                } else if isDialogueDash(ch2)
                    && (isWordLike(ch1) || isClosingPunct(ch1) || isFullwidthCJKPunct(ch1) || isHalfwidthStopPunct(ch1) || ch1 == "…") {
                    kind = .dash(afterFullwidthPunct: isFullwidthCJKPunct(ch1))
                } else {
                    continue
                }
            } else if (isWordLike(ch1) || isSymbolToken(ch1)) && (isWordLike(ch2) || isSymbolToken(ch2)) {
                guard hasCJK(ch1) || hasCJK(ch2) else { continue }
                kind = .word
            } else if isHalfwidthStopPunct(ch1) && hasCJK(ch2) {
                kind = .afterHalfwidthPunct
            } else {
                continue
            }

            let searchStart = max(x0, c1.midX)
            let searchEnd = min(x1, c2.midX)
            var maxRun = 0
            var curRun = 0
            if searchStart < searchEnd {
                for x in searchStart..<searchEnd {
                    if !colHasInk[x - x0] {
                        curRun += 1
                        if curRun > maxRun { maxRun = curRun }
                    } else {
                        curRun = 0
                    }
                }
            }
            pairGaps[i] = (emptyPx: maxRun, kind: kind)
            if hasCJK(ch1) && hasCJK(ch2) {
                cjkGapSamples.append(maxRun)
            }
        }

        let sortedGaps = cjkGapSamples.sorted()
        let medianGap = sortedGaps.isEmpty ? 0 : sortedGaps[sortedGaps.count / 2]
        let minGap = sortedGaps.first ?? 0
        let deltaSmall = max(3.0, Double(refCharW) * 0.10)
        let deltaMed = max(4.0, Double(refCharW) * 0.14)
        let minFallbackPx = max(4, Int((Double(refCharW) * 0.22).rounded()))
        let minHalfwidthFallbackPx = max(5, Int((Double(refCharW) * 0.26).rounded()))

        var rebuilt = ""
        rebuilt.reserveCapacity(raw.count + 4)
        for i in 0..<spans.count {
            rebuilt.append(spans[i].char)
            if let gap = pairGaps[i] {
                let emptyPx = gap.emptyPx
                let ratio = Double(emptyPx) / Double(refCharW)
                let shouldInsertSpace: Bool
                switch gap.kind {
                case .dashTightAlnum:
                    shouldInsertSpace = ratio >= 0.45
                case .dashBeforeDigit:
                    shouldInsertSpace = ratio >= 0.32 && (sortedGaps.isEmpty
                        ? (emptyPx >= minFallbackPx)
                        : (Double(emptyPx) >= max(Double(medianGap) * 2.0, Double(medianGap) + deltaMed)))
                case .dash(let afterFullwidthPunct):
                    if afterFullwidthPunct {
                        shouldInsertSpace = ratio >= 0.65
                    } else if ratio >= 0.30 {
                        shouldInsertSpace = true
                    } else if ratio >= 0.22 {
                        shouldInsertSpace = sortedGaps.isEmpty
                            ? (emptyPx >= minFallbackPx)
                            : (Double(emptyPx) >= max(Double(medianGap) * 1.9, Double(medianGap) + deltaSmall))
                    } else {
                        shouldInsertSpace = false
                    }
                case .word:
                    if ratio >= 0.40 {
                        shouldInsertSpace = true
                    } else if sortedGaps.count >= 3 && ratio >= 0.28 {
                        shouldInsertSpace = Double(emptyPx) >= max(Double(medianGap) * 2.0, Double(medianGap) + deltaSmall)
                    } else if sortedGaps.count == 2 && ratio >= 0.28 {
                        shouldInsertSpace = Double(emptyPx) >= max(Double(minGap) * 2.2, Double(minGap) + deltaMed)
                    } else {
                        shouldInsertSpace = false
                    }
                case .afterHalfwidthPunct:
                    shouldInsertSpace = ratio >= 0.30 && (sortedGaps.isEmpty
                        ? (emptyPx >= minHalfwidthFallbackPx)
                        : (Double(emptyPx) >= max(Double(medianGap) * 2.0, Double(medianGap) + deltaSmall)))
                }
                if shouldInsertSpace {
                    rebuilt.append(" ")
                }
            }
        }
        return rebuilt
    }

    /// 按垂直重叠度将识别框聚类为视觉行（从上到下排序，行内从左到右排序）
    private func clusterIntoVisualLines(_ boxes: [TextBox]) -> [VisualLine] {
        // Vision 坐标系原点在左下角，因此 Y 越大越靠上
        let sortedByTop = boxes.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var lines: [VisualLine] = []

        for box in sortedByTop {
            let b = box.boundingBox
            var matchedIndex: Int?

            for idx in 0..<lines.count {
                let line = lines[idx]
                let overlap = min(b.maxY, line.maxY) - max(b.minY, line.minY)
                let minHeight = max(0.001, min(b.height, line.maxY - line.minY))
                if overlap / minHeight >= 0.42 {
                    matchedIndex = idx
                    break
                }
            }

            if let idx = matchedIndex {
                lines[idx].boxes.append(box)
                lines[idx].minY = min(lines[idx].minY, b.minY)
                lines[idx].maxY = max(lines[idx].maxY, b.maxY)
                lines[idx].minX = min(lines[idx].minX, b.minX)
                lines[idx].maxX = max(lines[idx].maxX, b.maxX)
            } else {
                lines.append(VisualLine(
                    boxes: [box],
                    minY: b.minY,
                    maxY: b.maxY,
                    minX: b.minX,
                    maxX: b.maxX
                ))
            }
        }

        // 严格按视觉从上到下排序（中文字幕通常在上，英文字幕在下）
        lines.sort { ($0.minY + $0.maxY) > ($1.minY + $1.maxY) }
        return lines
    }

    // MARK: - Image Preprocessing

    private func prepareImageForOCR(
        _ image: CGImage,
        invertedWhiteBackground: Bool,
        signal: FramePixelSignal
    ) -> CGImage? {
        let srcW = image.width
        let srcH = image.height
        guard srcW > 0, srcH > 0 else { return nil }

        // 通道 2 有效性守卫：透明底且既无亮字也无深色实字（如极暗半透明空框）时直接跳过，避免把纯白纸送进 .accurate
        if invertedWhiteBackground && signal.hasTransparentBackground
            && signal.brightInkCount < 24 && signal.darkOpaqueInkCount < 24 {
            return nil
        }

        // 小字号字幕自动 2x 放大，大幅提升英文细体和小号中文的识别率
        let scale: CGFloat = srcH < 130 ? 2.0 : 1.0
        let scaledW = Int((CGFloat(srcW) * scale).rounded())
        let scaledH = Int((CGFloat(srcH) * scale).rounded())
        let pad = 40
        let outW = scaledW + pad * 2
        let outH = scaledH + pad * 2

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        if invertedWhiteBackground {
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        } else {
            ctx.setFillColor(red: 0.04, green: 0.04, blue: 0.04, alpha: 1)
        }
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))

        let targetRect = CGRect(x: pad, y: pad, width: scaledW, height: scaledH)
        ctx.draw(image, in: targetRect)

        guard let composited = ctx.makeImage() else { return nil }
        if !invertedWhiteBackground {
            return composited
        }

        // 白底通道：有足够亮色前景时做反相黑字处理；否则保留白底原图合成（保护真正的深色不透明字幕）
        if signal.brightInkCount >= 24 {
            return makeHighContrastDarkOnWhite(from: image, scale: scale, pad: pad) ?? composited
        }
        return composited
    }

    /// 将原始透明 PGS 图形根据像素亮度与透明度转换为高对比度「白底黑字」图像
    private func makeHighContrastDarkOnWhite(from image: CGImage, scale: CGFloat, pad: Int) -> CGImage? {
        let srcW = image.width
        let srcH = image.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        var raw = [UInt8](repeating: 0, count: srcW * srcH * 4)

        guard let readCtx = CGContext(
            data: &raw,
            width: srcW,
            height: srcH,
            bitsPerComponent: 8,
            bytesPerRow: srcW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else { return nil }

        readCtx.draw(image, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))

        // 把高亮度有效前景像素映射为黑色，背景与暗色阴影映射为白色
        var outPixels = [UInt8](repeating: 255, count: srcW * srcH * 4)
        for i in stride(from: 0, to: raw.count, by: 4) {
            let r = Double(raw[i])
            let g = Double(raw[i + 1])
            let b = Double(raw[i + 2])
            // raw 为 premultipliedLast 格式，RGB 已预乘 alpha，直接计算有效前景亮度
            let luma = 0.299 * r + 0.587 * g + 0.114 * b
            // 字幕本体通常亮度较高，暗色描边/阴影会被抑制成浅灰或白，避免粘连
            let ink = luma > 85 ? UInt8(max(0, min(255, 255.0 - luma))) : 255
            outPixels[i] = ink
            outPixels[i + 1] = ink
            outPixels[i + 2] = ink
            outPixels[i + 3] = 255
        }

        guard let provider = CGDataProvider(data: Data(outPixels) as CFData),
              let binaryImg = CGImage(
                width: srcW,
                height: srcH,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: srcW * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else { return nil }

        let scaledW = Int((CGFloat(srcW) * scale).rounded())
        let scaledH = Int((CGFloat(srcH) * scale).rounded())
        let outW = scaledW + pad * 2
        let outH = scaledH + pad * 2

        guard let finalCtx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        finalCtx.interpolationQuality = .high
        finalCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        finalCtx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        finalCtx.draw(binaryImg, in: CGRect(x: pad, y: pad, width: scaledW, height: scaledH))
        return finalCtx.makeImage()
    }

    private func cropLineStrip(from image: CGImage, normalizedRect: CGRect) -> CGImage? {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let marginX: CGFloat = 0.03
        let marginY: CGFloat = 0.05

        let x = max(0, (normalizedRect.minX - marginX) * w)
        let yBottom = max(0, (normalizedRect.minY - marginY) * h)
        let maxX = min(w, (normalizedRect.maxX + marginX) * w)
        let maxYBottom = min(h, (normalizedRect.maxY + marginY) * h)

        // CGImage.cropping 原点在左上角，需要翻转 Y 轴
        let cropY = max(0, h - maxYBottom)
        let cropW = max(1, maxX - x)
        let cropH = max(1, maxYBottom - yBottom)
        let rect = CGRect(x: x.rounded(.down), y: cropY.rounded(.down), width: cropW.rounded(.up), height: cropH.rounded(.up))
        return image.cropping(to: rect)
    }
}
