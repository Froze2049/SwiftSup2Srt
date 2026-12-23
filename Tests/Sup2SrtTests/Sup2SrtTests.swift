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

        let engine = VisionOCREngine()
        let ocr = engine.recognize(pngData: frames[0].pngData, language: .zhEnMixed)
        XCTAssertFalse(ocr.text.isEmpty, "Vision OCR 应能识别合成的双语 PGS 字幕")
        XCTAssertTrue(ocr.text.contains("Hello") || ocr.text.contains("World"), "应识别出英文字幕行，实际输出：\(ocr.text)")
    }

    // MARK: - Synthetic PGS Helpers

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
