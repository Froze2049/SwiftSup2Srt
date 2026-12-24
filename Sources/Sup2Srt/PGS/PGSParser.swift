import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 单个解析出的 PGS 字幕帧（未 OCR 前）
public struct PGSFrame: Sendable {
    public let index: Int
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let width: Int
    public let height: Int
    /// RGBA8888 原始像素数据
    public let rgbaData: Data
    public let pngData: Data
    public let bitmapHash: UInt64
    public let isPaletteUpdate: Bool
}

public enum PGSParserError: LocalizedError {
    case fileReadFailed(String)
    case invalidFormat(String)
    case emptySubtitle

    public var errorDescription: String? {
        switch self {
        case .fileReadFailed(let msg): return "无法读取 SUP 文件：\(msg)"
        case .invalidFormat(let msg): return "无效的蓝光 PGS (.sup) 格式：\(msg)"
        case .emptySubtitle: return "该 SUP 文件中未包含有效的字幕图像"
        }
    }
}

/// 蓝光 PGS (.sup) 完整二进制解析器与位图渲染器
/// 支持多对象合成（双语上下分离对象）、多段 ODS 拼接、裁剪区域、BT.709/BT.601 调色板转换、RLE 解码
public final class PGSParser: Sendable {
    private struct PaletteEntry {
        var r: UInt8 = 0
        var g: UInt8 = 0
        var b: UInt8 = 0
        var a: UInt8 = 0
    }

    private struct CompositionObject {
        let objectId: UInt16
        let windowId: UInt8
        let cropped: Bool
        let x: Int
        let y: Int
        let cropX: Int
        let cropY: Int
        let cropW: Int
        let cropH: Int
    }

    private struct PCS {
        let pts: TimeInterval
        let videoWidth: Int
        let videoHeight: Int
        let compositionState: UInt8
        let paletteUpdateFlag: UInt8
        let paletteId: UInt8
        let objects: [CompositionObject]
    }

    private struct ODSBuffer {
        var width: Int = 0
        var height: Int = 0
        var rleData: Data = Data()
    }

    private struct PendingFrame {
        let startTime: TimeInterval
        let width: Int
        let height: Int
        let rgbaData: Data
        let pngData: Data
        let bitmapHash: UInt64
        let isPaletteUpdate: Bool
    }

    public init() {}

    public func parse(url: URL, isCancelled: (@Sendable () -> Bool)? = nil) throws -> [PGSFrame] {
        if isCancelled?() == true {
            throw CancellationError()
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw PGSParserError.fileReadFailed(error.localizedDescription)
        }
        return try parse(data: data, isCancelled: isCancelled)
    }

    public func parse(data: Data, isCancelled: (@Sendable () -> Bool)? = nil) throws -> [PGSFrame] {
        if isCancelled?() == true {
            throw CancellationError()
        }
        guard data.count >= 13 else {
            throw PGSParserError.invalidFormat("文件长度不足 13 字节")
        }

        let bytes = [UInt8](data)
        var offset = 0

        var palettes: [UInt8: [PaletteEntry]] = [:]
        var objects: [UInt16: ODSBuffer] = [:]
        var decodedObjects: [UInt16: (width: Int, height: Int, indices: [UInt8])] = [:]
        var lastActiveObjects: [CompositionObject] = []
        var currentPCS: PCS?

        var pending: PendingFrame?
        var results: [PGSFrame] = []
        var frameCounter = 1
        var sawPGMagic = false
        var loopIterations = 0

        while offset + 13 <= bytes.count {
            loopIterations &+= 1
            if loopIterations & 63 == 0, isCancelled?() == true {
                throw CancellationError()
            }

            // 寻找 PG 魔数 0x50 0x47
            if bytes[offset] != 0x50 || bytes[offset + 1] != 0x47 {
                offset += 1
                continue
            }
            sawPGMagic = true

            let ptsRaw = readUInt32BE(bytes, offset + 2)
            let pts = TimeInterval(ptsRaw) / 90000.0
            let segType = bytes[offset + 10]
            let segSize = Int(readUInt16BE(bytes, offset + 11))
            offset += 13

            guard offset + segSize <= bytes.count else {
                break
            }

            let payloadStart = offset
            let payloadEnd = offset + segSize
            offset = payloadEnd

            switch segType {
            case 0x16: // PCS - Presentation Composition Segment
                guard segSize >= 11 else { continue }
                let videoW = Int(readUInt16BE(bytes, payloadStart))
                let videoH = Int(readUInt16BE(bytes, payloadStart + 2))
                let compState = bytes[payloadStart + 7]
                let paletteUpdate = bytes[payloadStart + 8]
                let paletteId = bytes[payloadStart + 9]
                let numObjects = Int(bytes[payloadStart + 10])

                // Epoch Start (0x80) 清空上一周期的缓存
                if compState == 0x80 {
                    palettes.removeAll()
                    objects.removeAll()
                    decodedObjects.removeAll()
                    lastActiveObjects.removeAll()
                }

                var compObjects: [CompositionObject] = []
                var pos = payloadStart + 11
                for _ in 0..<numObjects {
                    guard pos + 8 <= payloadEnd else { break }
                    let objId = readUInt16BE(bytes, pos)
                    let winId = bytes[pos + 2]
                    let cropFlag = bytes[pos + 3]
                    let x = Int(readUInt16BE(bytes, pos + 4))
                    let y = Int(readUInt16BE(bytes, pos + 6))
                    pos += 8

                    var cropX = 0, cropY = 0, cropW = 0, cropH = 0
                    let isCropped = (cropFlag & 0x80) != 0
                    if isCropped && pos + 8 <= payloadEnd {
                        cropX = Int(readUInt16BE(bytes, pos))
                        cropY = Int(readUInt16BE(bytes, pos + 2))
                        cropW = Int(readUInt16BE(bytes, pos + 4))
                        cropH = Int(readUInt16BE(bytes, pos + 6))
                        pos += 8
                    }
                    compObjects.append(CompositionObject(
                        objectId: objId,
                        windowId: winId,
                        cropped: isCropped,
                        x: x,
                        y: y,
                        cropX: cropX,
                        cropY: cropY,
                        cropW: cropW,
                        cropH: cropH
                    ))
                }

                currentPCS = PCS(
                    pts: pts,
                    videoWidth: videoW,
                    videoHeight: videoH,
                    compositionState: compState,
                    paletteUpdateFlag: paletteUpdate,
                    paletteId: paletteId,
                    objects: compObjects
                )

            case 0x14: // PDS - Palette Definition Segment
                guard segSize >= 2 else { continue }
                let paletteId = bytes[payloadStart]
                var palette = palettes[paletteId] ?? Array(repeating: PaletteEntry(), count: 256)
                let useBT709 = (currentPCS?.videoHeight ?? 1080) >= 720

                var pos = payloadStart + 2
                while pos + 5 <= payloadEnd {
                    let entryId = Int(bytes[pos])
                    let y = Double(bytes[pos + 1])
                    let cr = Double(bytes[pos + 2])
                    let cb = Double(bytes[pos + 3])
                    let alpha = bytes[pos + 4]
                    pos += 5

                    let (r, g, b) = yCrCbToRGB(y: y, cr: cr, cb: cb, bt709: useBT709)
                    palette[entryId] = PaletteEntry(r: r, g: g, b: b, a: alpha)
                }
                palettes[paletteId] = palette

            case 0x15: // ODS - Object Definition Segment
                if isCancelled?() == true {
                    throw CancellationError()
                }
                guard segSize >= 4 else { continue }
                let objId = readUInt16BE(bytes, payloadStart)
                let seqFlag = bytes[payloadStart + 3]
                let isFirst = (seqFlag & 0x80) != 0
                let isLast = (seqFlag & 0x40) != 0

                if isFirst {
                    guard segSize >= 11 else { continue }
                    let width = Int(readUInt16BE(bytes, payloadStart + 7))
                    let height = Int(readUInt16BE(bytes, payloadStart + 9))
                    var buf = ODSBuffer(width: width, height: height, rleData: Data())
                    if payloadStart + 11 < payloadEnd {
                        buf.rleData.append(contentsOf: bytes[(payloadStart + 11)..<payloadEnd])
                    }
                    objects[objId] = buf
                } else {
                    if var existing = objects[objId] {
                        if payloadStart + 4 < payloadEnd {
                            existing.rleData.append(contentsOf: bytes[(payloadStart + 4)..<payloadEnd])
                        }
                        objects[objId] = existing
                    }
                }

                if isLast, let buf = objects[objId], buf.width > 0, buf.height > 0 {
                    let indices = decodeRLE(buf.rleData, width: buf.width, height: buf.height)
                    decodedObjects[objId] = (buf.width, buf.height, indices)
                }

            case 0x80: // END - End of Display Set
                if isCancelled?() == true {
                    throw CancellationError()
                }
                guard let pcs = currentPCS else { continue }
                currentPCS = nil

                // 结束上一条活跃字幕
                if let prev = pending {
                    let end = max(prev.startTime + 0.04, pcs.pts)
                    results.append(PGSFrame(
                        index: frameCounter,
                        startTime: prev.startTime,
                        endTime: end,
                        width: prev.width,
                        height: prev.height,
                        rgbaData: prev.rgbaData,
                        pngData: prev.pngData,
                        bitmapHash: prev.bitmapHash,
                        isPaletteUpdate: prev.isPaletteUpdate
                    ))
                    frameCounter += 1
                    pending = nil
                }

                let effectiveObjects: [CompositionObject]
                if !pcs.objects.isEmpty {
                    effectiveObjects = pcs.objects
                    lastActiveObjects = pcs.objects
                } else if pcs.paletteUpdateFlag == 0x80 && !lastActiveObjects.isEmpty {
                    effectiveObjects = lastActiveObjects
                } else {
                    effectiveObjects = []
                    lastActiveObjects.removeAll()
                }

                // 如果当前 Display Set 包含有效字幕对象，渲染并设为 pending
                if !effectiveObjects.isEmpty, let palette = palettes[pcs.paletteId] {
                    if let rendered = renderComposition(
                        objects: effectiveObjects,
                        palette: palette,
                        decodedObjects: decodedObjects
                    ) {
                        pending = PendingFrame(
                            startTime: pcs.pts,
                            width: rendered.width,
                            height: rendered.height,
                            rgbaData: rendered.rgbaData,
                            pngData: rendered.pngData,
                            bitmapHash: rendered.hash,
                            isPaletteUpdate: pcs.paletteUpdateFlag == 0x80
                        )
                    }
                }

            default:
                // 0x17 WDS 或其他段
                continue
            }
        }

        // 收尾最后一条没有清屏帧的字幕
        if let prev = pending {
            results.append(PGSFrame(
                index: frameCounter,
                startTime: prev.startTime,
                endTime: prev.startTime + 3.0,
                width: prev.width,
                height: prev.height,
                rgbaData: prev.rgbaData,
                pngData: prev.pngData,
                bitmapHash: prev.bitmapHash,
                isPaletteUpdate: prev.isPaletteUpdate
            ))
        }

        if !sawPGMagic {
            throw PGSParserError.invalidFormat("未找到 PGS (PG) 标识头")
        }
        if results.isEmpty {
            throw PGSParserError.emptySubtitle
        }

        return results
    }

    // MARK: - Composition & Rendering

    private func renderComposition(
        objects: [CompositionObject],
        palette: [PaletteEntry],
        decodedObjects: [UInt16: (width: Int, height: Int, indices: [UInt8])]
    ) -> (width: Int, height: Int, rgbaData: Data, pngData: Data, hash: UInt64)? {
        struct DrawItem {
            let x: Int
            let y: Int
            let w: Int
            let h: Int
            let srcX: Int
            let srcY: Int
            let srcW: Int
            let srcH: Int
            let indices: [UInt8]
        }

        var drawItems: [DrawItem] = []
        var minX = Int.max
        var minY = Int.max
        var maxX = Int.min
        var maxY = Int.min

        for compObj in objects {
            guard let obj = decodedObjects[compObj.objectId], obj.width > 0, obj.height > 0 else {
                continue
            }
            let srcX = compObj.cropped ? min(compObj.cropX, obj.width) : 0
            let srcY = compObj.cropped ? min(compObj.cropY, obj.height) : 0
            let drawW = compObj.cropped ? min(compObj.cropW, obj.width - srcX) : obj.width
            let drawH = compObj.cropped ? min(compObj.cropH, obj.height - srcY) : obj.height
            guard drawW > 0, drawH > 0 else { continue }

            minX = min(minX, compObj.x)
            minY = min(minY, compObj.y)
            maxX = max(maxX, compObj.x + drawW)
            maxY = max(maxY, compObj.y + drawH)

            drawItems.append(DrawItem(
                x: compObj.x,
                y: compObj.y,
                w: drawW,
                h: drawH,
                srcX: srcX,
                srcY: srcY,
                srcW: obj.width,
                srcH: obj.height,
                indices: obj.indices
            ))
        }

        guard !drawItems.isEmpty, maxX > minX, maxY > minY else { return nil }

        let canvasW = min(maxX - minX, 4096)
        let canvasH = min(maxY - minY, 2160)
        var rgba = [UInt8](repeating: 0, count: canvasW * canvasH * 4)

        var maxAlpha: UInt8 = 0
        var visiblePixels = 0

        for item in drawItems {
            let dstBaseX = item.x - minX
            let dstBaseY = item.y - minY

            for row in 0..<item.h {
                let dstY = dstBaseY + row
                guard dstY >= 0, dstY < canvasH else { continue }
                let srcRowOffset = (item.srcY + row) * item.srcW + item.srcX

                for col in 0..<item.w {
                    let dstX = dstBaseX + col
                    guard dstX >= 0, dstX < canvasW else { continue }
                    let srcIdx = srcRowOffset + col
                    guard srcIdx < item.indices.count else { continue }

                    let colorIndex = Int(item.indices[srcIdx])
                    let entry = palette[colorIndex]
                    if entry.a == 0 { continue }

                    if entry.a > maxAlpha { maxAlpha = entry.a }
                    if entry.a >= 24 { visiblePixels += 1 }

                    let dstOffset = (dstY * canvasW + dstX) * 4
                    let dstA = rgba[dstOffset + 3]
                    if dstA > 0 && entry.a < 255 {
                        // 标准 srcOver Alpha 混合（非预乘 RGBA）
                        let srcAF = Double(entry.a) / 255.0
                        let dstAF = Double(dstA) / 255.0
                        let outAF = srcAF + dstAF * (1.0 - srcAF)
                        if outAF > 0 {
                            let invOut = 1.0 / outAF
                            let outR = (Double(entry.r) * srcAF + Double(rgba[dstOffset]) * dstAF * (1.0 - srcAF)) * invOut
                            let outG = (Double(entry.g) * srcAF + Double(rgba[dstOffset + 1]) * dstAF * (1.0 - srcAF)) * invOut
                            let outB = (Double(entry.b) * srcAF + Double(rgba[dstOffset + 2]) * dstAF * (1.0 - srcAF)) * invOut
                            rgba[dstOffset] = clampByte(outR)
                            rgba[dstOffset + 1] = clampByte(outG)
                            rgba[dstOffset + 2] = clampByte(outB)
                            rgba[dstOffset + 3] = clampByte(outAF * 255.0)
                        }
                    } else {
                        rgba[dstOffset] = entry.r
                        rgba[dstOffset + 1] = entry.g
                        rgba[dstOffset + 2] = entry.b
                        rgba[dstOffset + 3] = entry.a
                    }
                }
            }
        }

        // 过滤完全不可见的淡入/空白帧
        guard maxAlpha >= 24, visiblePixels >= 6 else { return nil }

        // 计算紧凑边界并适当留白，确保预览与 OCR 聚焦字幕区域
        var cropMinX = canvasW
        var cropMinY = canvasH
        var cropMaxX = 0
        var cropMaxY = 0

        for y in 0..<canvasH {
            for x in 0..<canvasW {
                if rgba[(y * canvasW + x) * 4 + 3] >= 20 {
                    if x < cropMinX { cropMinX = x }
                    if x > cropMaxX { cropMaxX = x }
                    if y < cropMinY { cropMinY = y }
                    if y > cropMaxY { cropMaxY = y }
                }
            }
        }

        guard cropMaxX >= cropMinX, cropMaxY >= cropMinY else { return nil }

        let pad = 8
        let outW = (cropMaxX - cropMinX + 1) + pad * 2
        let outH = (cropMaxY - cropMinY + 1) + pad * 2
        var croppedRGBA = [UInt8](repeating: 0, count: outW * outH * 4)

        for y in cropMinY...cropMaxY {
            let srcStart = (y * canvasW + cropMinX) * 4
            let rowBytes = (cropMaxX - cropMinX + 1) * 4
            let dstStart = ((y - cropMinY + pad) * outW + pad) * 4
            croppedRGBA.replaceSubrange(dstStart..<(dstStart + rowBytes), with: rgba[srcStart..<(srcStart + rowBytes)])
        }

        let rgbaData = Data(croppedRGBA)
        let hash = computeBitmapHash(croppedRGBA, width: outW, height: outH)
        guard let pngData = encodePNG(rgba: rgbaData, width: outW, height: outH) else {
            return nil
        }

        return (outW, outH, rgbaData, pngData, hash)
    }

    private func decodeRLE(_ data: Data, width: Int, height: Int) -> [UInt8] {
        let total = width * height
        var output = [UInt8](repeating: 0, count: total)
        let bytes = [UInt8](data)

        var pos = 0
        var x = 0
        var y = 0

        rleLoop: while pos < bytes.count && y < height {
            let byte = bytes[pos]
            pos += 1

            if byte != 0 {
                if x < width {
                    output[y * width + x] = byte
                }
                x += 1
            } else {
                guard pos < bytes.count else { break rleLoop }
                let b2 = bytes[pos]
                pos += 1

                if b2 == 0 {
                    // 行结束
                    x = 0
                    y += 1
                    continue
                }

                let flag = b2 & 0xC0
                var length = 0
                var color: UInt8 = 0

                switch flag {
                case 0x00:
                    length = Int(b2 & 0x3F)
                    color = 0
                case 0x40:
                    guard pos < bytes.count else { break rleLoop }
                    length = (Int(b2 & 0x3F) << 8) | Int(bytes[pos])
                    pos += 1
                    color = 0
                case 0x80:
                    guard pos < bytes.count else { break rleLoop }
                    length = Int(b2 & 0x3F)
                    color = bytes[pos]
                    pos += 1
                case 0xC0:
                    guard pos + 1 < bytes.count else { break rleLoop }
                    length = (Int(b2 & 0x3F) << 8) | Int(bytes[pos])
                    color = bytes[pos + 1]
                    pos += 2
                default:
                    length = 0
                    color = 0
                }

                if color != 0 {
                    let endX = min(width, x + length)
                    if x < endX {
                        let rowBase = y * width
                        for px in x..<endX {
                            output[rowBase + px] = color
                        }
                    }
                }
                x += length
            }
        }

        return output
    }

    private func yCrCbToRGB(y: Double, cr: Double, cb: Double, bt709: Bool) -> (UInt8, UInt8, UInt8) {
        let yAdj = y - 16.0
        let cbAdj = cb - 128.0
        let crAdj = cr - 128.0

        let r: Double
        let g: Double
        let b: Double

        if bt709 {
            r = 1.164383 * yAdj + 1.792741 * crAdj
            g = 1.164383 * yAdj - 0.213249 * cbAdj - 0.532909 * crAdj
            b = 1.164383 * yAdj + 2.112402 * cbAdj
        } else {
            r = 1.164383 * yAdj + 1.596027 * crAdj
            g = 1.164383 * yAdj - 0.391762 * cbAdj - 0.812968 * crAdj
            b = 1.164383 * yAdj + 2.017232 * cbAdj
        }

        return (clampByte(r), clampByte(g), clampByte(b))
    }

    private func clampByte(_ val: Double) -> UInt8 {
        if val <= 0 { return 0 }
        if val >= 255 { return 255 }
        return UInt8(val.rounded())
    }

    private func readUInt16BE(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private func readUInt32BE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private func computeBitmapHash(_ rgba: [UInt8], width: Int, height: Int) -> UInt64 {
        // 对透明通道二值化采样做 FNV-1a 哈希，能忽略调色板渐入渐出的轻微亮度差异
        var hash: UInt64 = 14695981039346656037
        let stepX = max(1, width / 64)
        let stepY = max(1, height / 32)
        for y in stride(from: 0, to: height, by: stepY) {
            for x in stride(from: 0, to: width, by: stepX) {
                let alpha = rgba[(y * width + x) * 4 + 3]
                let bit: UInt8 = alpha >= 64 ? 1 : 0
                hash ^= UInt64(bit)
                hash &*= 1099511628211
            }
        }
        return hash
    }

    public func encodePNG(rgba: Data, width: Int, height: Int) -> Data? {
        guard let provider = CGDataProvider(data: rgba as CFData) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
        guard let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else {
            return nil
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            outData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return outData as Data
    }
}
