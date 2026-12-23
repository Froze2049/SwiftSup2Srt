import Foundation
import CoreGraphics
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
            var combined = ""
            for (idx, box) in sorted.enumerated() {
                let piece = box.text.trimmingCharacters(in: .whitespaces)
                guard !piece.isEmpty else { continue }
                if idx > 0 && !combined.isEmpty {
                    let prevLast = combined.unicodeScalars.last
                    let currFirst = piece.unicodeScalars.first
                    let bothCJK = (prevLast.map(BilingualScriptHelper.isCJK) ?? false)
                        && (currFirst.map(BilingualScriptHelper.isCJK) ?? false)
                    combined += bothCJK ? piece : " \(piece)"
                } else {
                    combined += piece
                }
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

    public init() {}

    /// 从 PNG 数据执行 OCR（用于二次识别与常规流程）
    public func recognize(pngData: Data, language: OCRLanguage) -> OCRResult {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return OCRResult(text: "", confidence: 0)
        }
        return recognize(cgImage: cgImage, language: language)
    }

    /// 从原始 PGS CGImage 执行 OCR
    public func recognize(cgImage: CGImage, language: OCRLanguage) -> OCRResult {
        // 通道 1：深色背景合成 + 留白 + 自动缩放（最适合带描边/彩色的蓝光 PGS 字幕）
        guard let darkPrepared = prepareImageForOCR(cgImage, invertedWhiteBackground: false) else {
            return OCRResult(text: "", confidence: 0)
        }

        let primary = runPipeline(on: darkPrepared, language: language)

        // 如果主通道识别为空或置信度极低（例如极暗字色/特殊浅色描边），启用通道 2（白底高对比度）兜底
        if primary.text.isEmpty || primary.confidence < 0.42 {
            if let lightPrepared = prepareImageForOCR(cgImage, invertedWhiteBackground: true) {
                let fallback = runPipeline(on: lightPrepared, language: language)
                if !fallback.text.isEmpty && (primary.text.isEmpty || fallback.confidence > primary.confidence + 0.08) {
                    return fallback
                }
            }
        }

        return primary
    }

    // MARK: - Core Bilingual OCR Pipeline

    private func runPipeline(on image: CGImage, language: OCRLanguage) -> OCRResult {
        let boxes = performVisionOCR(
            on: image,
            languages: language.visionLanguages,
            allowAutoDetect: language.isMixedLanguage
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
                let enBoxes = performVisionOCR(on: croppedStrip, languages: ["en-US"], allowAutoDetect: false)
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

    private func performVisionOCR(on image: CGImage, languages: [String], allowAutoDetect: Bool) -> [TextBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.015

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
            request.recognitionLanguages = filtered.isEmpty ? ["en-US"] : filtered
        } else {
            request.recognitionLanguages = languages
        }

        if #available(macOS 13.0, *) {
            request.automaticallyDetectsLanguage = allowAutoDetect
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            guard !request.usesCPUOnly else { return [] }
            request.usesCPUOnly = true
            let cpuHandler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try cpuHandler.perform([request])
            } catch {
                return []
            }
        }

        guard let observations = request.results else { return [] }
        var boxes: [TextBox] = []
        boxes.reserveCapacity(observations.count)

        for obs in observations {
            guard let candidate = obs.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            boxes.append(TextBox(
                text: text,
                confidence: candidate.confidence,
                boundingBox: obs.boundingBox
            ))
        }
        return boxes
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

    private func prepareImageForOCR(_ image: CGImage, invertedWhiteBackground: Bool) -> CGImage? {
        let srcW = image.width
        let srcH = image.height
        guard srcW > 0, srcH > 0 else { return nil }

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

        // 白底通道：把透明合成后的灰度做反相处理，确保亮色字幕在白底上呈深色高对比
        return makeHighContrastDarkOnWhite(from: image, scale: scale, pad: pad) ?? composited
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
