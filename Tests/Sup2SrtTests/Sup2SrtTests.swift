import XCTest
import Foundation
import CoreGraphics
import CoreText
@testable import Sup2Srt

final class Sup2SrtTests: XCTestCase {

    // MARK: - 1. 双语后处理与脚本识别测试

    func testBilingualPostProcessorZhEn() {
        let raw = "你 好 ， 世 界 ！\nWe don ' t know what happened ， right ？"
        let processed = BilingualPostProcessor.process(raw, language: .zhEnMixed)
        let lines = processed.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], "你好，世界！")
        XCTAssertEqual(lines[1], "We don't know what happened, right?")
    }

    func testBilingualPostProcessorPreservesChinesePauseSpaces() {
        let sample1 = "这才是年度专辑 贱人\nAlbum of the year, bitch!"
        XCTAssertEqual(
            BilingualPostProcessor.process(sample1, language: .zhEnMixed),
            "这才是年度专辑 贱人\nAlbum of the year, bitch!"
        )

        let sample2 = "快点  快点 快点 快来\nHurry, hurry, hurry. Come on."
        XCTAssertEqual(
            BilingualPostProcessor.process(sample2, language: .zhEnMixed),
            "快点 快点 快点 快来\nHurry, hurry, hurry. Come on."
        )

        let sample3 = "我也不是 因为那是心灵的翅膀"
        XCTAssertEqual(
            BilingualPostProcessor.process(sample3, language: .simplifiedChinese),
            "我也不是 因为那是心灵的翅膀"
        )
    }

    func testBilingualPostProcessorPreservesDialogueDashSpaces() {
        let samples = [
            "- 我们要什么 - 药",
            "- 去他的 - 他就是个混蛋",
            "- 嗨 是接彼得的吗 - 对"
        ]
        for sample in samples {
            XCTAssertEqual(BilingualPostProcessor.process(sample, language: .zhEnMixed), sample)
            XCTAssertEqual(BilingualPostProcessor.process(sample, language: .simplifiedChinese), sample)
        }

        let bilingual = "- 我们要什么 - 药\n- What do we want? - Drugs!"
        XCTAssertEqual(BilingualPostProcessor.process(bilingual, language: .zhEnMixed), bilingual)
    }

    func testEnglishPipeMisreadAsI() {
        let cleaned = BilingualPostProcessor.cleanEnglishLine("| think | ' m ready.")
        XCTAssertEqual(cleaned, "I think I'm ready.")
    }

    // MARK: - 2. SRT 工具箱去重与双语筛选测试

    func testPGSDeduplicationMergesFadeFrames() {
        let dummyPNG = Data([0x89, 0x50, 0x4E, 0x47])
        let items = [
            SubtitleItem(index: 1, startTime: 4.000, endTime: 4.195, text: "我也不是 因为那是心灵的翅膀\nNor am I, for those are the wings of the soul", confidence: 0.85, pngData: dummyPNG, imageWidth: 100, imageHeight: 40, bitmapHash: 111),
            SubtitleItem(index: 2, startTime: 4.195, endTime: 4.240, text: "我也不是 因为那是心灵的翅膀\nNor am I, for those are the wings of the soul", confidence: 0.92, pngData: dummyPNG, imageWidth: 100, imageHeight: 40, bitmapHash: 111),
            SubtitleItem(index: 3, startTime: 4.240, endTime: 5.950, text: "我也不是 因为那是心灵的翅膀\nNor am I, for those are the wings of the soul", confidence: 0.95, pngData: dummyPNG, imageWidth: 100, imageHeight: 40, bitmapHash: 111),
            SubtitleItem(index: 4, startTime: 7.000, endTime: 9.000, text: "下一句台词\nThe next line", confidence: 0.94, pngData: dummyPNG, imageWidth: 100, imageHeight: 40, bitmapHash: 222)
        ]

        let result = SRTToolbox.deduplicate(items)
        XCTAssertEqual(result.removedCount, 2)
        XCTAssertEqual(result.items.count, 2)
        XCTAssertEqual(result.items[0].startTime, 4.000, accuracy: 0.001)
        XCTAssertEqual(result.items[0].endTime, 5.950, accuracy: 0.001)
        XCTAssertEqual(result.items[0].index, 1)
        XCTAssertEqual(result.items[1].index, 2)
    }

    func testBilingualFilterModesAndEncodings() {
        let dummyPNG = Data([0x89, 0x50, 0x4E, 0x47])
        let items = [
            SubtitleItem(index: 1, startTime: 1.0, endTime: 3.5, text: "我们终将重逢\nWe will meet again.", confidence: 0.95, pngData: dummyPNG, imageWidth: 100, imageHeight: 40)
        ]

        let zhOnly = SRTToolbox.normalizeBilingual(items, mode: .chineseOnly)
        XCTAssertEqual(zhOnly[0].text, "我们终将重逢")

        let enOnly = SRTToolbox.normalizeBilingual(items, mode: .englishOnly)
        XCTAssertEqual(enOnly[0].text, "We will meet again.")

        let swapped = SRTToolbox.normalizeBilingual(items, mode: .swapOrder)
        XCTAssertEqual(swapped[0].text, "We will meet again.\n我们终将重逢")

        // 验证 UTF-8 / UTF-8 BOM / GBK 编码输出
        let srt = SRTToolbox.renderSRT(items)
        XCTAssertTrue(srt.contains("00:00:01,000 --> 00:00:03,500"))
        let bomData = SRTTextEncoding.utf8BOM.encode(srt)
        XCTAssertEqual(Array(bomData.prefix(3)), [0xEF, 0xBB, 0xBF])
        let gbkData = SRTTextEncoding.gbk.encode(srt)
        XCTAssertGreaterThan(gbkData.count, 0)
    }

    // MARK: - 3. 合成真实二进制 PGS (.sup) -> PGSParser -> VisionOCREngine 端到端测试

    func testSyntheticBilingualPGSEndToEnd() throws {
        // 渲染一张包含「中文上行 + 英文下行」的真实位图，编码为标准蓝光 PGS .sup 二进制流
        let (width, height, indices) = renderTestBilingualIndices(
            topLine: "你好世界",
            bottomLine: "Hello World"
        )
        let supData = buildSyntheticPGS(width: width, height: height, indices: indices, startPTS: 90000, endPTS: 360000)

        let parser = PGSParser()
        let frames = try parser.parse(data: supData)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].startTime, 1.0, accuracy: 0.01)
        XCTAssertEqual(frames[0].endTime, 4.0, accuracy: 0.01)
        XCTAssertFalse(frames[0].pngData.isEmpty)

        let engine = VisionOCREngine()
        let ocr = engine.recognize(pngData: frames[0].pngData, language: .zhEnMixed)
        if ProcessInfo.processInfo.environment["CI"] == "true" && ocr.text.isEmpty {
            throw XCTSkip("Vision neural OCR unavailable in headless CI VM; PGS parsing verified.")
        }
        XCTAssertFalse(ocr.text.isEmpty, "Vision OCR 应能识别合成的双语 PGS 字幕")
        XCTAssertTrue(ocr.text.contains("Hello") || ocr.text.contains("World"), "应识别出英文字幕行，实际输出：\(ocr.text)")
    }

    // MARK: - 4. CI 稳定回归测试

    func testPGSPaletteOnlyUpdateReusesActiveObjects() throws {
        var out = Data()

        func appendSegment(pts: UInt32, type: UInt8, payload: Data) {
            out.append(contentsOf: [0x50, 0x47]) // "PG"
            out.append(contentsOf: uint32BE(pts))
            out.append(contentsOf: uint32BE(0))
            out.append(type)
            out.append(contentsOf: uint16BE(UInt16(payload.count)))
            out.append(payload)
        }

        // Frame 1: Epoch Start displaying object 0 (white opaque) at PTS = 90000 (1.0s)
        var pcs1 = Data()
        pcs1.append(contentsOf: uint16BE(1920))
        pcs1.append(contentsOf: uint16BE(1080))
        pcs1.append(0x10)
        pcs1.append(contentsOf: uint16BE(0))
        pcs1.append(0x80) // Epoch Start
        pcs1.append(0x00) // paletteUpdateFlag = 0x00
        pcs1.append(0x00) // paletteId
        pcs1.append(0x01) // 1 object
        pcs1.append(contentsOf: uint16BE(0)) // objId
        pcs1.append(0x00) // winId
        pcs1.append(0x00) // not cropped
        pcs1.append(contentsOf: uint16BE(640))
        pcs1.append(contentsOf: uint16BE(850))
        appendSegment(pts: 90000, type: 0x16, payload: pcs1)

        var pds1 = Data([0x00, 0x00])
        pds1.append(contentsOf: [0x00, 16, 128, 128, 0])
        pds1.append(contentsOf: [0x01, 235, 128, 128, 255])
        appendSegment(pts: 90000, type: 0x14, payload: pds1)

        let objW = 24
        let objH = 12
        let indices = [UInt8](repeating: 1, count: objW * objH)
        let rle = encodeSimpleRLE(indices: indices, width: objW, height: objH)
        var ods = Data()
        ods.append(contentsOf: uint16BE(0)) // objId
        ods.append(0x00) // version
        ods.append(0xC0) // first & last
        let dataLen = rle.count + 4
        ods.append(UInt8((dataLen >> 16) & 0xFF))
        ods.append(UInt8((dataLen >> 8) & 0xFF))
        ods.append(UInt8(dataLen & 0xFF))
        ods.append(contentsOf: uint16BE(UInt16(objW)))
        ods.append(contentsOf: uint16BE(UInt16(objH)))
        ods.append(rle)
        appendSegment(pts: 90000, type: 0x15, payload: ods)
        appendSegment(pts: 90000, type: 0x80, payload: Data())

        // Frame 2: Palette Only Display Update (paletteUpdateFlag = 0x80, numObjects = 0) at PTS = 180000 (2.0s)
        var pcs2 = Data()
        pcs2.append(contentsOf: uint16BE(1920))
        pcs2.append(contentsOf: uint16BE(1080))
        pcs2.append(0x10)
        pcs2.append(contentsOf: uint16BE(1))
        pcs2.append(0x00) // Normal
        pcs2.append(0x80) // paletteUpdateFlag = 0x80
        pcs2.append(0x00) // paletteId
        pcs2.append(0x00) // 0 objects -> should reuse lastActiveObjects
        appendSegment(pts: 180000, type: 0x16, payload: pcs2)

        var pds2 = Data([0x00, 0x01])
        pds2.append(contentsOf: [0x00, 16, 128, 128, 0])
        pds2.append(contentsOf: [0x01, 200, 140, 120, 220])
        appendSegment(pts: 180000, type: 0x14, payload: pds2)
        appendSegment(pts: 180000, type: 0x80, payload: Data())

        // Frame 3: Normal clear (paletteUpdateFlag = 0x00, numObjects = 0) at PTS = 360000 (4.0s)
        var pcs3 = Data()
        pcs3.append(contentsOf: uint16BE(1920))
        pcs3.append(contentsOf: uint16BE(1080))
        pcs3.append(0x10)
        pcs3.append(contentsOf: uint16BE(2))
        pcs3.append(0x00) // Normal
        pcs3.append(0x00) // paletteUpdateFlag = 0x00
        pcs3.append(0x00) // paletteId
        pcs3.append(0x00) // 0 objects -> clear
        appendSegment(pts: 360000, type: 0x16, payload: pcs3)
        appendSegment(pts: 360000, type: 0x80, payload: Data())

        let parser = PGSParser()
        let frames = try parser.parse(data: out)
        XCTAssertEqual(frames.count, 2)
        XCTAssertFalse(frames[0].isPaletteUpdate)
        XCTAssertEqual(frames[0].startTime, 1.0, accuracy: 0.01)
        XCTAssertEqual(frames[0].endTime, 2.0, accuracy: 0.01)
        XCTAssertTrue(frames[1].isPaletteUpdate)
        XCTAssertEqual(frames[1].startTime, 2.0, accuracy: 0.01)
        XCTAssertEqual(frames[1].endTime, 4.0, accuracy: 0.01)
    }

    func testSRTToolboxReflowSortsAndFixesOverlaps() {
        let dummyPNG = Data([0x89, 0x50, 0x4E, 0x47])
        let items = [
            SubtitleItem(index: 1, startTime: 5.0, endTime: 7.0, text: "第三句", confidence: 0.9, pngData: dummyPNG, imageWidth: 100, imageHeight: 40),
            SubtitleItem(index: 2, startTime: 1.0, endTime: 3.5, text: "第一句", confidence: 0.9, pngData: dummyPNG, imageWidth: 100, imageHeight: 40),
            SubtitleItem(index: 3, startTime: 3.0, endTime: 4.0, text: "第二句", confidence: 0.9, pngData: dummyPNG, imageWidth: 100, imageHeight: 40),
            SubtitleItem(index: 4, startTime: 8.0, endTime: 8.01, text: "过短", confidence: 0.9, pngData: dummyPNG, imageWidth: 100, imageHeight: 40)
        ]

        let result = SRTToolbox.reflow(items)
        XCTAssertGreaterThan(result.adjustedCount, 0)
        XCTAssertEqual(result.items.count, 4)
        XCTAssertEqual(result.items.map(\.index), [1, 2, 3, 4])
        XCTAssertEqual(result.items.map(\.text), ["第一句", "第二句", "第三句", "过短"])

        for i in 0..<(result.items.count - 1) {
            XCTAssertLessThanOrEqual(result.items[i].endTime, result.items[i + 1].startTime)
        }
        for item in result.items {
            XCTAssertGreaterThanOrEqual(item.endTime - item.startTime, 0.04 - 1e-6)
        }
    }

    func testDeduplicatePrefersLongerTextOverPartialFadeIn() {
        let dummyPNG = Data([0x89, 0x50, 0x4E, 0x47])
        let items = [
            SubtitleItem(index: 1, startTime: 2.000, endTime: 2.150, text: "你", confidence: 0.95, pngData: dummyPNG, imageWidth: 100, imageHeight: 40, bitmapHash: 999),
            SubtitleItem(index: 2, startTime: 2.150, endTime: 4.200, text: "你好世界\nHello World", confidence: 0.90, pngData: dummyPNG, imageWidth: 100, imageHeight: 40, bitmapHash: 999)
        ]

        let result = SRTToolbox.deduplicate(items)
        XCTAssertEqual(result.removedCount, 1)
        XCTAssertEqual(result.items.count, 1)
        XCTAssertEqual(result.items[0].text, "你好世界\nHello World")
        XCTAssertEqual(result.items[0].startTime, 2.000, accuracy: 0.001)
        XCTAssertEqual(result.items[0].endTime, 4.200, accuracy: 0.001)
    }

    func testUniqueFileURLAvoidsBatchOverwrite() {
        let dir = URL(fileURLWithPath: "/tmp/sup2srt-export-test")
        var used = Set<String>()

        let first = SRTToolbox.uniqueFileURL(in: dir, preferredFileName: "Movie.srt", usedLowercasedNames: &used)
        let second = SRTToolbox.uniqueFileURL(in: dir, preferredFileName: "movie.srt", usedLowercasedNames: &used)
        let third = SRTToolbox.uniqueFileURL(in: dir, preferredFileName: "Movie.srt", usedLowercasedNames: &used)

        XCTAssertEqual(first.lastPathComponent, "Movie.srt")
        XCTAssertEqual(second.lastPathComponent, "movie (2).srt")
        XCTAssertEqual(third.lastPathComponent, "Movie (3).srt")
    }

    func testVisionFallbackPathDoesNotCrashOnDarkText() throws {
        let w = 200
        let h = 60
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for y in 15..<45 {
            for x in 20..<180 {
                let offset = (y * w + x) * 4
                rgba[offset] = 28
                rgba[offset + 1] = 28
                rgba[offset + 2] = 28
                rgba[offset + 3] = 255
            }
        }
        let pngData = try XCTUnwrap(PGSParser().encodePNG(rgba: Data(rgba), width: w, height: h))
        let result = VisionOCREngine().recognize(pngData: pngData, language: .zhEnMixed)
        XCTAssertGreaterThanOrEqual(result.confidence, 0)
        XCTAssertLessThanOrEqual(result.confidence, 1)
        if !result.text.isEmpty {
            XCTAssertFalse(hasExplodedSingleCharSpaces(result.text), "低对比度暗图不应每字插空格，实际输出：\(result.text)")
        }
    }

    func testVisionLowContrastTextDoesNotExplodeSpaces() throws {
        let cgImage = try XCTUnwrap(renderTestSingleLineCGImage(
            text: "你好世界我们测试低对比度",
            width: 960,
            height: 140,
            textWhite: 0.08,
            backgroundWhite: 0.04,
            backgroundAlpha: 1.0
        ))
        let ocr = VisionOCREngine().recognize(cgImage: cgImage, language: .zhEnMixed)
        if !ocr.text.isEmpty {
            XCTAssertFalse(
                hasExplodedSingleCharSpaces(ocr.text),
                "低对比度帧不应出现每字插空格损坏，实际输出：\(ocr.text)"
            )
        }
    }

    func testVisionOCRPreservesTightHyphensAndNegativeSign() throws {
        let cases: [(input: String, forbidden: [String], description: String)] = [
            ("SW-129 夜店小子", ["SW - 129", "SW- 129", "SW -129"], "编号连字符不应被拆开"),
            ("-5度", ["- 5度", "- 5 度"], "负号不应被拆成空格"),
            ("Wi-Fi热点", ["Wi - Fi", "Wi- Fi", "Wi -Fi"], "英文连字符不应被拆开")
        ]

        var ranAnyOCR = false
        for testCase in cases {
            let cgImage = try XCTUnwrap(renderTestSingleLineCGImage(
                text: testCase.input,
                width: 960,
                height: 140
            ))
            let ocr = VisionOCREngine().recognize(cgImage: cgImage, language: .zhEnMixed)
            if ocr.text.isEmpty {
                continue
            }
            ranAnyOCR = true
            let normalized = normalizeDashVariants(ocr.text)
            for bad in testCase.forbidden {
                XCTAssertFalse(
                    normalized.contains(bad),
                    "\(testCase.description)（输入：\(testCase.input)），实际输出：\(ocr.text)"
                )
            }
        }
        if ProcessInfo.processInfo.environment["CI"] == "true" && !ranAnyOCR {
            throw XCTSkip("Vision neural OCR unavailable in headless CI VM.")
        }
        XCTAssertTrue(ranAnyOCR, "Vision OCR 应至少识别出一条连字符/负号测试字幕")
    }

    func testVisionOCRRekeepsDialogueDashSpaces() throws {
        let cgImage = try XCTUnwrap(renderTestBilingualCGImage(
            topLine: "- 我们要什么 - 药",
            bottomLine: "- What do we want? - Drugs!",
            width: 960,
            height: 200
        ))
        let ocr = VisionOCREngine().recognize(cgImage: cgImage, language: .zhEnMixed)
        if ProcessInfo.processInfo.environment["CI"] == "true" && ocr.text.isEmpty {
            throw XCTSkip("Vision neural OCR unavailable in headless CI VM.")
        }
        XCTAssertFalse(ocr.text.isEmpty, "Vision OCR 应能识别合成的对白破折号双语字幕")

        let normalized = normalizeDashVariants(ocr.text)
        XCTAssertTrue(
            normalized.contains("- 我们要什么 - 药"),
            "中文对白应保留破折号前后空格，实际输出：\(ocr.text)"
        )
        XCTAssertTrue(
            normalized.contains("- What do we want? - Drugs"),
            "英文对白应保留破折号前后空格，实际输出：\(ocr.text)"
        )
    }

    func testVisionOCRMultipleDialoguesAndQuotedDialogue() throws {
        let samples: [String] = [
            "- 嗨 是接彼得的吗 - 对",
            "- 我们要什么 - 药",
            "- 去他的 - 他就是个混蛋",
            "- “我们要什么” - 药"
        ]

        var ranAnyOCR = false
        for sample in samples {
            let cgImage = try XCTUnwrap(renderTestSingleLineCGImage(
                text: sample,
                width: 960,
                height: 140
            ))
            let ocr = VisionOCREngine().recognize(cgImage: cgImage, language: .simplifiedChinese)
            if ocr.text.isEmpty {
                continue
            }
            ranAnyOCR = true
            let normalized = normalizeDashVariants(ocr.text)
                .replacingOccurrences(of: "\"", with: "“")
            if sample.contains("“") {
                XCTAssertTrue(
                    normalized.contains("- “我们要什么"),
                    "带引号对白应保留破折号后空格，实际输出：\(ocr.text)"
                )
            } else {
                XCTAssertTrue(
                    normalized.contains(sample),
                    "多段对白应保留破折号与停顿空格（期望：\(sample)），实际输出：\(ocr.text)"
                )
            }
        }
        if ProcessInfo.processInfo.environment["CI"] == "true" && !ranAnyOCR {
            throw XCTSkip("Vision neural OCR unavailable in headless CI VM.")
        }
        XCTAssertTrue(ranAnyOCR, "Vision OCR 应能识别合成的多段对白字幕")
    }

    func testVisionSkipsEmptyAndHollowBorderFramesQuickly() throws {
        let engine = VisionOCREngine()

        // 1. 782x71 透明底淡入空心矩形边框（无文字）
        let borderW = 782
        let borderH = 71
        var borderRGBA = [UInt8](repeating: 0, count: borderW * borderH * 4)
        let alphaByte: UInt8 = 64 // ~0.25 alpha premultiplied white
        let borderX0 = 8
        let borderX1 = borderW - 9
        let borderY0 = 6
        let borderY1 = borderH - 7
        let thickness = 2
        for y in borderY0...borderY1 {
            for x in borderX0...borderX1 {
                let onTopOrBottom = y < borderY0 + thickness || y > borderY1 - thickness
                let onLeftOrRight = x < borderX0 + thickness || x > borderX1 - thickness
                if onTopOrBottom || onLeftOrRight {
                    let off = (y * borderW + x) * 4
                    borderRGBA[off] = alphaByte
                    borderRGBA[off + 1] = alphaByte
                    borderRGBA[off + 2] = alphaByte
                    borderRGBA[off + 3] = alphaByte
                }
            }
        }
        let borderImage = try XCTUnwrap(makeRGBAImage(rgba: borderRGBA, width: borderW, height: borderH))
        let borderResult = engine.recognize(cgImage: borderImage, language: .zhEnMixed, frameDuration: 0.042)
        XCTAssertTrue(borderResult.text.isEmpty, "空心矩形边框帧应返回空文本，实际输出：\(borderResult.text)")
        XCTAssertEqual(borderResult.confidence, 0)

        // 2. 极少可见像素的空图（< 24 个可见像素）
        let sparseW = 200
        let sparseH = 60
        var sparseRGBA = [UInt8](repeating: 0, count: sparseW * sparseH * 4)
        for i in 0..<8 {
            let off = ((20 * sparseW) + 40 + i) * 4
            sparseRGBA[off] = 255
            sparseRGBA[off + 1] = 255
            sparseRGBA[off + 2] = 255
            sparseRGBA[off + 3] = 255
        }
        let sparseImage = try XCTUnwrap(makeRGBAImage(rgba: sparseRGBA, width: sparseW, height: sparseH))
        let sparseResult = engine.recognize(cgImage: sparseImage, language: .zhEnMixed, frameDuration: 0.042)
        XCTAssertTrue(sparseResult.text.isEmpty, "极少可见像素空图应返回空文本，实际输出：\(sparseResult.text)")
        XCTAssertEqual(sparseResult.confidence, 0)
    }

    func testVisionFastGatePreservesRealSubtitles() throws {
        let engine = VisionOCREngine()
        let cases: [(text: String, width: Int, height: Int, textAlpha: CGFloat, fontName: String, label: String)] = [
            ("守望翻译", 640, 120, 0.30, "PingFangSC-Semibold", "弱光淡入中文(0.30 alpha)"),
            ("药", 240, 120, 1.0, "PingFangSC-Semibold", "单字中文"),
            ("No.", 240, 120, 1.0, "Helvetica-Bold", "短英文")
        ]

        var results: [(label: String, text: String)] = []
        for testCase in cases {
            let cgImage = try XCTUnwrap(renderTestSingleLineCGImage(
                text: testCase.text,
                width: testCase.width,
                height: testCase.height,
                textAlpha: testCase.textAlpha,
                fontName: testCase.fontName
            ))
            let ocr = engine.recognize(cgImage: cgImage, language: .zhEnMixed, frameDuration: 0.042)
            results.append((label: testCase.label, text: ocr.text))
        }

        if ProcessInfo.processInfo.environment["CI"] == "true" && results.allSatisfy({ $0.text.isEmpty }) {
            throw XCTSkip("Vision neural OCR unavailable in headless CI VM.")
        }
        for item in results {
            XCTAssertFalse(item.text.isEmpty, "快检门控不应漏掉真实字幕（\(item.label)），实际输出为空")
        }
    }

    // MARK: - 5. 批量取消与快速重导竞态回归测试

    @MainActor
    func testCancelBatchDuringParsingDoesNotJumpToEmptyEditor() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sup2srt-cancel-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (width, height, indices) = renderTestBilingualIndices(
            topLine: "你好世界",
            bottomLine: "Hello World"
        )
        let supData = buildSyntheticPGS(width: width, height: height, indices: indices, startPTS: 90000, endPTS: 360000)
        let supURL = tempDir.appendingPathComponent("cancel_during_parse.sup")
        try supData.write(to: supURL)

        let appState = AppState()
        appState.startBatchConversion(urls: [supURL])
        appState.cancelBatchConversion()

        // 等待后台解析彻底完成，确认旧僵尸任务不会将界面拉进 0 条编辑器
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(appState.screen, .home)
    }

    @MainActor
    func testCancelThenReimportDoesNotClobberSecondBatch() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sup2srt-reimport-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (width, height, indices) = renderTestBilingualIndices(
            topLine: "你好世界",
            bottomLine: "Hello World"
        )
        let supData = buildSyntheticPGS(width: width, height: height, indices: indices, startPTS: 90000, endPTS: 360000)
        let firstURL = tempDir.appendingPathComponent("first.sup")
        let secondURL = tempDir.appendingPathComponent("second.sup")
        try supData.write(to: firstURL)
        try supData.write(to: secondURL)

        let appState = AppState()
        appState.startBatchConversion(urls: [firstURL])
        appState.cancelBatchConversion()
        appState.startBatchConversion(urls: [secondURL])

        let deadline = Date().addingTimeInterval(15)
        while appState.screen == .processing && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertEqual(appState.screen, .editor)
        XCTAssertEqual(appState.documents.count, 1)
        XCTAssertEqual(appState.documents[0].sourceURL.lastPathComponent, secondURL.lastPathComponent)
        XCTAssertEqual(appState.documents[0].status, .completed)
        XCTAssertGreaterThan(appState.documents[0].items.count, 0)
    }

    func testPGSParserAbortsImmediatelyWhenCancelled() {
        final class CancelProbe: @unchecked Sendable {
            private let lock = NSLock()
            private var callCount = 0
            private let cancelAfter: Int

            init(cancelAfter: Int) {
                self.cancelAfter = cancelAfter
            }

            func check() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                callCount += 1
                return callCount > cancelAfter
            }

            var calls: Int {
                lock.lock()
                defer { lock.unlock() }
                return callCount
            }
        }

        let (width, height, indices) = renderTestBilingualIndices(
            topLine: "你好世界",
            bottomLine: "Hello World"
        )
        var multiFrameSUP = Data()
        let frameCount = 10
        for i in 0..<frameCount {
            let startPTS = UInt32(90000 + i * 270000)
            let endPTS = startPTS + 180000
            multiFrameSUP.append(buildSyntheticPGS(
                width: width,
                height: height,
                indices: indices,
                startPTS: startPTS,
                endPTS: endPTS
            ))
        }

        let probe = CancelProbe(cancelAfter: 2)
        let parser = PGSParser()
        XCTAssertThrowsError(try parser.parse(data: multiFrameSUP, isCancelled: { probe.check() })) { error in
            XCTAssertTrue(error is CancellationError, "期望抛出 CancellationError，实际为：\(error)")
        }
        // 前 2 次返回 false，第 3 次返回 true 后应立即中止，绝不会扫描完整 10 帧
        XCTAssertEqual(probe.calls, 3)
    }

    // MARK: - Synthetic PGS Helpers

    private func makeRGBAImage(rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return nil }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private func normalizeDashVariants(_ text: String) -> String {
        text
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: "−", with: "-")
    }

    private func hasExplodedSingleCharSpaces(_ text: String) -> Bool {
        let tokens = text.split(separator: " ")
        guard tokens.count >= 4 else { return false }
        let singleCJKCount = tokens.filter { tok in
            tok.count == 1 && (tok.unicodeScalars.first.map(BilingualScriptHelper.isCJK) ?? false)
        }.count
        return singleCJKCount >= 3 && Double(singleCJKCount) / Double(tokens.count) >= 0.6
    }

    private func renderTestSingleLineCGImage(
        text: String,
        width w: Int,
        height h: Int,
        textWhite: CGFloat = 1.0,
        textAlpha: CGFloat = 1.0,
        backgroundWhite: CGFloat = 0.0,
        backgroundAlpha: CGFloat = 0.0,
        fontName: String = "PingFangSC-Semibold"
    ) -> CGImage? {
        let cs = CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 0, count: w * h * 4)

        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(red: backgroundWhite, green: backgroundWhite, blue: backgroundWhite, alpha: backgroundAlpha)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let font = CTFontCreateWithName(fontName as CFString, 42, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
                red: textWhite,
                green: textWhite,
                blue: textWhite,
                alpha: textAlpha
            )
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        ctx.textPosition = CGPoint(
            x: (CGFloat(w) - bounds.width) / 2.0,
            y: (CGFloat(h) - bounds.height) / 2.0 - bounds.origin.y
        )
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    private func renderTestBilingualCGImage(
        topLine: String,
        bottomLine: String,
        width w: Int,
        height h: Int
    ) -> CGImage? {
        let cs = CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 0, count: w * h * 4)

        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let drawLine: (String, CGFloat, String) -> Void = { text, y, fontName in
            let font = CTFontCreateWithName(fontName as CFString, 42, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            let bounds = CTLineGetBoundsWithOptions(line, [])
            ctx.textPosition = CGPoint(x: (CGFloat(w) - bounds.width) / 2.0, y: y)
            CTLineDraw(line, ctx)
        }

        // CoreGraphics 坐标系原点在左下角：中文在上，英文在下
        drawLine(topLine, CGFloat(h) * 0.58, "PingFangSC-Semibold")
        drawLine(bottomLine, CGFloat(h) * 0.18, "Helvetica-Bold")
        return ctx.makeImage()
    }

    private func renderTestBilingualIndices(topLine: String, bottomLine: String) -> (Int, Int, [UInt8]) {
        let w = 640
        let h = 160
        let cs = CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 0, count: w * h * 4)

        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (w, h, [UInt8](repeating: 0, count: w * h))
        }

        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let drawLine: (String, CGFloat, String) -> Void = { text, y, fontName in
            let font = CTFontCreateWithName(fontName as CFString, 42, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            let bounds = CTLineGetBoundsWithOptions(line, [])
            ctx.textPosition = CGPoint(x: (CGFloat(w) - bounds.width) / 2.0, y: y)
            CTLineDraw(line, ctx)
        }

        // CoreGraphics 坐标系原点在左下角：中文在上，英文在下
        drawLine(topLine, 96, "PingFangSC-Semibold")
        drawLine(bottomLine, 28, "Helvetica-Bold")

        var indices = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let alpha = rgba[i * 4 + 3]
            indices[i] = alpha > 80 ? 1 : 0
        }
        return (w, h, indices)
    }

    private func buildSyntheticPGS(width: Int, height: Int, indices: [UInt8], startPTS: UInt32, endPTS: UInt32) -> Data {
        var out = Data()

        func appendSegment(pts: UInt32, type: UInt8, payload: Data) {
            out.append(contentsOf: [0x50, 0x47]) // "PG"
            out.append(contentsOf: uint32BE(pts))
            out.append(contentsOf: uint32BE(0))
            out.append(type)
            out.append(contentsOf: uint16BE(UInt16(payload.count)))
            out.append(payload)
        }

        // 1. PCS (show object 0)
        var pcs = Data()
        pcs.append(contentsOf: uint16BE(1920))
        pcs.append(contentsOf: uint16BE(1080))
        pcs.append(0x10)
        pcs.append(contentsOf: uint16BE(0))
        pcs.append(0x80) // Epoch Start
        pcs.append(0x00)
        pcs.append(0x00) // paletteId
        pcs.append(0x01) // 1 object
        pcs.append(contentsOf: uint16BE(0)) // objId
        pcs.append(0x00) // winId
        pcs.append(0x00) // not cropped
        pcs.append(contentsOf: uint16BE(640))
        pcs.append(contentsOf: uint16BE(850))
        appendSegment(pts: startPTS, type: 0x16, payload: pcs)

        // 2. PDS (0 = transparent, 1 = white opaque)
        var pds = Data([0x00, 0x00])
        pds.append(contentsOf: [0x00, 16, 128, 128, 0])
        pds.append(contentsOf: [0x01, 235, 128, 128, 255])
        appendSegment(pts: startPTS, type: 0x14, payload: pds)

        // 3. ODS (RLE encoded)
        let rle = encodeSimpleRLE(indices: indices, width: width, height: height)
        var ods = Data()
        ods.append(contentsOf: uint16BE(0)) // objId
        ods.append(0x00) // version
        ods.append(0xC0) // first & last
        let dataLen = rle.count + 4
        ods.append(UInt8((dataLen >> 16) & 0xFF))
        ods.append(UInt8((dataLen >> 8) & 0xFF))
        ods.append(UInt8(dataLen & 0xFF))
        ods.append(contentsOf: uint16BE(UInt16(width)))
        ods.append(contentsOf: uint16BE(UInt16(height)))
        ods.append(rle)
        appendSegment(pts: startPTS, type: 0x15, payload: ods)

        // 4. END
        appendSegment(pts: startPTS, type: 0x80, payload: Data())

        // 5. Clear PCS at endPTS
        var clearPCS = Data()
        clearPCS.append(contentsOf: uint16BE(1920))
        clearPCS.append(contentsOf: uint16BE(1080))
        clearPCS.append(0x10)
        clearPCS.append(contentsOf: uint16BE(1))
        clearPCS.append(0x00)
        clearPCS.append(0x00)
        clearPCS.append(0x00)
        clearPCS.append(0x00) // 0 objects -> clear
        appendSegment(pts: endPTS, type: 0x16, payload: clearPCS)
        appendSegment(pts: endPTS, type: 0x80, payload: Data())

        return out
    }

    private func encodeSimpleRLE(indices: [UInt8], width: Int, height: Int) -> Data {
        var data = Data()
        for y in 0..<height {
            var x = 0
            while x < width {
                let color = indices[y * width + x]
                var run = 1
                while x + run < width && indices[y * width + x + run] == color && run < 16383 {
                    run += 1
                }
                if color == 0 {
                    if run < 64 {
                        data.append(contentsOf: [0x00, UInt8(run)])
                    } else {
                        data.append(contentsOf: [0x00, UInt8(0x40 | ((run >> 8) & 0x3F)), UInt8(run & 0xFF)])
                    }
                } else {
                    if run == 1 {
                        data.append(color)
                    } else if run < 64 {
                        data.append(contentsOf: [0x00, UInt8(0x80 | run), color])
                    } else {
                        data.append(contentsOf: [0x00, UInt8(0xC0 | ((run >> 8) & 0x3F)), UInt8(run & 0xFF), color])
                    }
                }
                x += run
            }
            data.append(contentsOf: [0x00, 0x00])
        }
        return data
    }

    private func uint16BE(_ v: UInt16) -> [UInt8] {
        [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private func uint32BE(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
}
