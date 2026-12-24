import Foundation
import SwiftUI
import AppKit

private final class AtomicCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

@MainActor
public final class AppState: ObservableObject {
    @Published public var screen: AppScreen = .home
    @Published public var selectedLanguage: OCRLanguage = .zhEnMixed
    @Published public var exportEncoding: SRTTextEncoding = .utf8

    // 批量文档与进度状态
    @Published public var documents: [SubtitleDocument] = []
    @Published public var activeDocumentId: UUID?
    @Published public var selectedItemId: UUID?

    @Published public var processedFramesCount: Int = 0
    @Published public var totalFramesCount: Int = 0
    @Published public var estimatedRemainingSeconds: TimeInterval?
    @Published public var currentStatusText: String = ""

    // 编辑页状态
    @Published public var searchText: String = ""
    @Published public var filterMode: SubtitleFilterMode = .all
    @Published public var previewDarkBackground: Bool = true
    @Published public var isReOCRing: Bool = false
    @Published public var reOCRProgressText: String = ""

    // 提示消息（Toast / Alert）与界面交互状态
    @Published public var bannerMessage: String?
    @Published public var errorAlertMessage: String?
    @Published public var showTimeShiftSheet: Bool = false
    @Published public var isDropTargeted: Bool = false
    @Published public var timeShiftMsInput: String = "0"
    @Published public var pendingDestructiveAction: PendingDestructiveAction? = nil

    private var batchTask: Task<Void, Never>?
    private var reOCRTask: Task<Void, Never>?
    private var batchRunGeneration: UInt64 = 0
    private var reOCRRunGeneration: UInt64 = 0
    private let parser = PGSParser()
    private let ocrEngine = VisionOCREngine()

    private func isCurrentBatchRun(_ generation: UInt64) -> Bool {
        !Task.isCancelled && batchRunGeneration == generation
    }

    private func isCurrentReOCRRun(_ generation: UInt64) -> Bool {
        !Task.isCancelled && reOCRRunGeneration == generation
    }

    public init() {}

    public var activeDocumentIndex: Int? {
        guard let activeDocumentId else { return nil }
        return documents.firstIndex(where: { $0.id == activeDocumentId })
    }

    public var activeDocument: SubtitleDocument? {
        guard let idx = activeDocumentIndex else { return nil }
        return documents[idx]
    }

    public var selectedItemIndex: Int? {
        guard let doc = activeDocument, let selectedItemId else { return nil }
        return doc.items.firstIndex(where: { $0.id == selectedItemId })
    }

    public var hasAnyUnsavedChanges: Bool {
        documents.contains(where: \.hasUnsavedChanges)
    }

    public var canMutateDocument: Bool {
        screen == .editor && !isReOCRing && activeDocument != nil
    }

    public var filteredItems: [SubtitleItem] {
        guard let doc = activeDocument else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return doc.items.filter { item in
            switch filterMode {
            case .all:
                break
            case .lowConfidence:
                if !item.isLowConfidence { return false }
            case .bilingual:
                if !item.isBilingual { return false }
            case .checked:
                if !item.isChecked { return false }
            }
            if !query.isEmpty {
                let matchText = item.text.lowercased().contains(query)
                let matchIdx = String(item.index).contains(query)
                let matchTime = item.timeRangeString.contains(query)
                return matchText || matchIdx || matchTime
            }
            return true
        }
    }

    // MARK: - File Import & Batch OCR

    public func openFilePicker() {
        let panel = NSOpenPanel()
        panel.title = "选择 SUP 蓝光字幕文件（可多选）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.init(filenameExtension: "sup") ?? .data]

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            requestImport(urls: panel.urls)
        }
    }

    public func extractSupURLs(from urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        var seenPaths: Set<String> = []

        func appendIfValid(_ url: URL) {
            let standardized = url.standardizedFileURL
            guard standardized.pathExtension.lowercased() == "sup" else { return }
            let path = standardized.path
            if seenPaths.insert(path).inserted {
                found.append(standardized)
            }
        }

        for url in urls {
            var isDirectory: ObjCBool = false
            let exists = fm.fileExists(atPath: url.path, isDirectory: &isDirectory)
            if exists && isDirectory.boolValue {
                guard let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for case let childURL as URL in enumerator {
                    var childIsDir: ObjCBool = false
                    if fm.fileExists(atPath: childURL.path, isDirectory: &childIsDir), !childIsDir.boolValue {
                        appendIfValid(childURL)
                    }
                }
            } else {
                appendIfValid(url)
            }
        }

        return found.sorted { $0.path < $1.path }
    }

    public func requestImport(urls: [URL]) {
        let supURLs = extractSupURLs(from: urls)
        guard !supURLs.isEmpty else {
            errorAlertMessage = "仅支持导入 .sup 格式的蓝光 PGS 字幕文件。"
            return
        }
        if screen == .editor && hasAnyUnsavedChanges {
            pendingDestructiveAction = .importFiles(supURLs)
        } else {
            startBatchConversion(urls: supURLs)
        }
    }

    public func handleIncomingURLs(_ urls: [URL]) {
        requestImport(urls: urls)
    }

    public func handleDroppedURLs(_ urls: [URL]) {
        requestImport(urls: urls)
    }

    public func requestReturnToHome() {
        if screen == .editor && hasAnyUnsavedChanges {
            pendingDestructiveAction = .returnToHome
        } else {
            returnToHome()
        }
    }

    public func confirmPendingDestructiveAction() {
        guard let action = pendingDestructiveAction else { return }
        pendingDestructiveAction = nil
        switch action {
        case .returnToHome:
            returnToHome()
        case .importFiles(let urls):
            startBatchConversion(urls: urls)
        }
    }

    public func cancelPendingDestructiveAction() {
        pendingDestructiveAction = nil
    }

    public func startBatchConversion(urls: [URL]) {
        batchTask?.cancel()
        reOCRTask?.cancel()
        batchRunGeneration &+= 1
        reOCRRunGeneration &+= 1
        let runGeneration = batchRunGeneration

        isReOCRing = false
        reOCRProgressText = ""
        documents = urls.map { SubtitleDocument(sourceURL: $0, status: .waiting) }
        activeDocumentId = documents.first?.id
        selectedItemId = nil
        processedFramesCount = 0
        totalFramesCount = 0
        estimatedRemainingSeconds = nil
        currentStatusText = "正在解析 SUP 字幕帧…"
        screen = .processing

        let language = selectedLanguage
        let parser = self.parser
        let engine = self.ocrEngine
        let initialDocs = self.documents

        batchTask = Task { [weak self] in
            guard let self else { return }
            let startClock = Date()
            var parsedBuckets: [(docId: UUID, frames: [PGSFrame])] = []
            var totalFrames = 0

            // 阶段 1：先在后台线程解析所有 SUP 文件以获得准确总帧数与剩余时间估算
            for doc in initialDocs {
                guard self.isCurrentBatchRun(runGeneration) else { return }
                let parseCancelFlag = AtomicCancellationFlag()
                let parseTask = Task.detached(priority: .userInitiated) {
                    Result {
                        try parser.parse(url: doc.sourceURL, isCancelled: { parseCancelFlag.isCancelled })
                    }
                }
                let parseResult: Result<[PGSFrame], Error> = await withTaskCancellationHandler {
                    await parseTask.value
                } onCancel: {
                    parseCancelFlag.cancel()
                    parseTask.cancel()
                }

                guard self.isCurrentBatchRun(runGeneration) else { return }

                switch parseResult {
                case .success(let frames):
                    parsedBuckets.append((docId: doc.id, frames: frames))
                    totalFrames += frames.count
                case .failure(let error):
                    if error is CancellationError { return }
                    if let docIdx = self.documents.firstIndex(where: { $0.id == doc.id }) {
                        self.documents[docIdx].status = .failed
                        self.documents[docIdx].errorMessage = error.localizedDescription
                    }
                }
            }

            guard self.isCurrentBatchRun(runGeneration) else { return }
            self.totalFramesCount = totalFrames
            if totalFrames == 0 {
                self.errorAlertMessage = self.documents.compactMap(\.errorMessage).first ?? "未能从所选文件中解析出任何有效字幕帧。"
                self.screen = .home
                return
            }

            // 阶段 2：逐文件滑动窗口并发 OCR（最大并发度 4）+ 无损精确缓存 + 高置信度调色板渐出复用
            let maxConcurrency = 4
            var completedSoFar = 0

            for bucket in parsedBuckets {
                guard self.isCurrentBatchRun(runGeneration) else { return }
                guard let docIdx = self.documents.firstIndex(where: { $0.id == bucket.docId }) else { return }

                self.documents[docIdx].status = .processing
                let frames = bucket.frames
                var recognizedItems = [SubtitleItem?](repeating: nil, count: frames.count)
                var exactPNGCache: [UInt64: [(pngData: Data, result: OCRResult)]] = [:]
                var nextIndex = 0
                var inFlight = 0
                var wasCancelled = false

                func cachedOCRResult(for frame: PGSFrame, at pos: Int) -> OCRResult? {
                    // 1. 精确 PNG 字节级缓存（按 bitmapHash 分桶，字节全等比对，零碰撞）
                    if let entries = exactPNGCache[frame.bitmapHash],
                       let hit = entries.first(where: {
                           $0.pngData.count == frame.pngData.count && $0.pngData == frame.pngData
                       }) {
                        return hit.result
                    }

                    // 2. 高置信度调色板更新复用（仅复用紧邻已完成的前帧，且非空高置信度 >= 0.80）
                    if frame.isPaletteUpdate,
                       pos > 0,
                       let prev = recognizedItems[pos - 1],
                       prev.bitmapHash == frame.bitmapHash,
                       prev.imageWidth == frame.width,
                       prev.imageHeight == frame.height,
                       !prev.text.isEmpty,
                       prev.confidence >= 0.80 {
                        return OCRResult(text: prev.text, confidence: prev.confidence)
                    }

                    return nil
                }

                await withTaskGroup(of: (Int, SubtitleItem, OCRResult).self) { group in
                    @MainActor
                    func fillSlots(into group: inout TaskGroup<(Int, SubtitleItem, OCRResult)>) {
                        while inFlight < maxConcurrency && nextIndex < frames.count {
                            guard self.isCurrentBatchRun(runGeneration) else {
                                wasCancelled = true
                                group.cancelAll()
                                return
                            }

                            let pos = nextIndex
                            let frame = frames[pos]
                            nextIndex += 1

                            if let cached = cachedOCRResult(for: frame, at: pos) {
                                recognizedItems[pos] = SubtitleItem(
                                    index: frame.index,
                                    startTime: frame.startTime,
                                    endTime: frame.endTime,
                                    text: cached.text,
                                    confidence: cached.confidence,
                                    isChecked: false,
                                    languageUsed: language,
                                    pngData: frame.pngData,
                                    imageWidth: frame.width,
                                    imageHeight: frame.height,
                                    bitmapHash: frame.bitmapHash,
                                    isPaletteUpdate: frame.isPaletteUpdate
                                )
                                completedSoFar += 1
                                self.updateBatchProgress(completed: completedSoFar, total: totalFrames, startClock: startClock)
                                continue
                            }

                            inFlight += 1
                            group.addTask {
                                let duration = max(0, frame.endTime - frame.startTime)
                                let ocr = engine.recognize(
                                    pngData: frame.pngData,
                                    language: language,
                                    frameDuration: duration
                                )
                                let item = SubtitleItem(
                                    index: frame.index,
                                    startTime: frame.startTime,
                                    endTime: frame.endTime,
                                    text: ocr.text,
                                    confidence: ocr.confidence,
                                    isChecked: false,
                                    languageUsed: language,
                                    pngData: frame.pngData,
                                    imageWidth: frame.width,
                                    imageHeight: frame.height,
                                    bitmapHash: frame.bitmapHash,
                                    isPaletteUpdate: frame.isPaletteUpdate
                                )
                                return (pos, item, ocr)
                            }
                        }
                    }

                    fillSlots(into: &group)

                    for await (pos, item, ocr) in group {
                        inFlight -= 1
                        guard self.isCurrentBatchRun(runGeneration) else {
                            wasCancelled = true
                            group.cancelAll()
                            break
                        }

                        recognizedItems[pos] = item
                        let frame = frames[pos]
                        var entries = exactPNGCache[frame.bitmapHash] ?? []
                        if !entries.contains(where: {
                            $0.pngData.count == frame.pngData.count && $0.pngData == frame.pngData
                        }) {
                            entries.append((pngData: frame.pngData, result: ocr))
                            exactPNGCache[frame.bitmapHash] = entries
                        }

                        completedSoFar += 1
                        self.updateBatchProgress(completed: completedSoFar, total: totalFrames, startClock: startClock)

                        fillSlots(into: &group)
                        if wasCancelled {
                            break
                        }
                    }
                }

                guard !wasCancelled, self.isCurrentBatchRun(runGeneration) else { return }
                guard let finalDocIdx = self.documents.firstIndex(where: { $0.id == bucket.docId }) else { return }

                self.documents[finalDocIdx].items = recognizedItems.compactMap { $0 }
                self.documents[finalDocIdx].status = .completed
            }

            guard self.isCurrentBatchRun(runGeneration) else { return }
            if let firstValid = self.documents.first(where: { !$0.items.isEmpty }) {
                self.activeDocumentId = firstValid.id
                self.selectedItemId = firstValid.items.first?.id
            }
            self.screen = .editor
        }
    }

    private func updateBatchProgress(completed: Int, total: Int, startClock: Date) {
        processedFramesCount = completed
        let elapsed = Date().timeIntervalSince(startClock)
        if completed >= total {
            estimatedRemainingSeconds = 0
        } else if completed > 0 && elapsed >= 0.25 {
            let rate = elapsed / Double(completed)
            estimatedRemainingSeconds = rate * Double(total - completed)
        }
    }

    public func cancelBatchConversion() {
        batchRunGeneration &+= 1
        batchTask?.cancel()
        batchTask = nil
        screen = .home
    }

    public func returnToHome() {
        batchRunGeneration &+= 1
        reOCRRunGeneration &+= 1
        batchTask?.cancel()
        reOCRTask?.cancel()
        isReOCRing = false
        reOCRProgressText = ""
        pendingDestructiveAction = nil
        documents = []
        activeDocumentId = nil
        selectedItemId = nil
        searchText = ""
        filterMode = .all
        bannerMessage = nil
        screen = .home
    }

    // MARK: - Editing & Secondary OCR (二次识别)

    public func selectDocument(_ id: UUID) {
        activeDocumentId = id
        selectedItemId = activeDocument?.items.first?.id
        searchText = ""
        filterMode = .all
    }

    public func toggleCheckAll(checked: Bool) {
        guard let docIdx = activeDocumentIndex else { return }
        let visibleIds = Set(filteredItems.map(\.id))
        for i in documents[docIdx].items.indices {
            if visibleIds.contains(documents[docIdx].items[i].id) {
                documents[docIdx].items[i].isChecked = checked
            }
        }
    }

    public func reRecognizeCheckedItems(using language: OCRLanguage) {
        guard let docIdx = activeDocumentIndex else { return }
        let docId = documents[docIdx].id
        let targets = documents[docIdx].items
            .filter(\.isChecked)
            .map { (itemId: $0.id, pngData: $0.pngData) }
        guard !targets.isEmpty else {
            showBanner("请先在左侧列表勾选需要二次识别的字幕条")
            return
        }
        runReOCR(docId: docId, targets: targets, language: language)
    }

    public func reRecognizeSingleItem(_ itemId: UUID, using language: OCRLanguage) {
        guard let docIdx = activeDocumentIndex,
              let item = documents[docIdx].items.first(where: { $0.id == itemId }) else { return }
        runReOCR(docId: documents[docIdx].id, targets: [(itemId: item.id, pngData: item.pngData)], language: language)
    }

    private func runReOCR(docId: UUID, targets: [(itemId: UUID, pngData: Data)], language: OCRLanguage) {
        guard let docIdx = documents.firstIndex(where: { $0.id == docId }) else { return }
        reOCRTask?.cancel()
        reOCRRunGeneration &+= 1
        let runGeneration = reOCRRunGeneration
        pushUndoSnapshot(docIdx: docIdx)
        isReOCRing = true
        reOCRProgressText = "正在使用「\(language.displayName)」二次识别 0/\(targets.count)…"
        let engine = self.ocrEngine

        reOCRTask = Task { [weak self] in
            guard let self else { return }
            var done = 0
            for target in targets {
                guard self.isCurrentReOCRRun(runGeneration) else { return }
                let pngData = target.pngData
                let ocrTask = Task.detached(priority: .userInitiated) {
                    engine.recognize(pngData: pngData, language: language)
                }
                let result = await withTaskCancellationHandler {
                    await ocrTask.value
                } onCancel: {
                    ocrTask.cancel()
                }

                guard self.isCurrentReOCRRun(runGeneration) else { return }
                if let currentDocIdx = self.documents.firstIndex(where: { $0.id == docId }),
                   let currentItemIdx = self.documents[currentDocIdx].items.firstIndex(where: { $0.id == target.itemId }) {
                    self.documents[currentDocIdx].items[currentItemIdx].text = result.text
                    self.documents[currentDocIdx].items[currentItemIdx].confidence = result.confidence
                    self.documents[currentDocIdx].items[currentItemIdx].languageUsed = language
                    self.documents[currentDocIdx].hasUnsavedChanges = true
                }
                done += 1
                self.reOCRProgressText = "正在使用「\(language.displayName)」二次识别 \(done)/\(targets.count)…"
            }
            guard self.isCurrentReOCRRun(runGeneration) else { return }
            self.isReOCRing = false
            self.reOCRProgressText = ""
            self.showBanner("已完成 \(done) 条字幕的「\(language.displayName)」二次识别")
        }
    }

    // MARK: - SRT 字幕工具箱

    public func markActiveDocumentEdited() {
        guard let docIdx = activeDocumentIndex else { return }
        documents[docIdx].hasUnsavedChanges = true
    }

    public func deduplicateActiveDocument() {
        guard !isReOCRing else {
            showBanner("二次识别进行中，请稍候再修改字幕")
            return
        }
        guard let docIdx = activeDocumentIndex else { return }
        pushUndoSnapshot(docIdx: docIdx)
        let res = SRTToolbox.deduplicate(documents[docIdx].items)
        documents[docIdx].items = res.items
        documents[docIdx].hasUnsavedChanges = true
        ensureValidSelection()
        if res.removedCount > 0 {
            showBanner("已合并并去除 \(res.removedCount) 条重复 PGS 字幕")
        } else {
            showBanner("未发现连续重复的字幕条目")
        }
    }

    public func deduplicateAllDocuments() {
        guard !isReOCRing else {
            showBanner("二次识别进行中，请稍候再修改字幕")
            return
        }
        var totalRemoved = 0
        var processedCount = 0
        for docIdx in documents.indices where !documents[docIdx].items.isEmpty {
            pushUndoSnapshot(docIdx: docIdx)
            let res = SRTToolbox.deduplicate(documents[docIdx].items)
            documents[docIdx].items = res.items
            documents[docIdx].hasUnsavedChanges = true
            totalRemoved += res.removedCount
            processedCount += 1
        }
        ensureValidSelection()
        if processedCount == 0 {
            showBanner("当前没有可去重的字幕文件")
        } else if totalRemoved > 0 {
            showBanner("已在 \(processedCount) 个文件中合并并去除 \(totalRemoved) 条重复 PGS 字幕")
        } else {
            showBanner("所有文件中均未发现连续重复的字幕条目")
        }
    }

    public func reflowActiveDocument() {
        guard !isReOCRing else {
            showBanner("二次识别进行中，请稍候再修改字幕")
            return
        }
        guard let docIdx = activeDocumentIndex else { return }
        pushUndoSnapshot(docIdx: docIdx)
        let res = SRTToolbox.reflow(documents[docIdx].items)
        documents[docIdx].items = res.items
        documents[docIdx].hasUnsavedChanges = true
        ensureValidSelection()
        if res.adjustedCount > 0 {
            showBanner("已重排时间轴与编号，共修正 \(res.adjustedCount) 处异常")
        } else {
            showBanner("时间轴顺序与时长正常，已重新编号")
        }
    }

    public func removeEmptyFromActiveDocument() {
        guard !isReOCRing else {
            showBanner("二次识别进行中，请稍候再修改字幕")
            return
        }
        guard let docIdx = activeDocumentIndex else { return }
        pushUndoSnapshot(docIdx: docIdx)
        let res = SRTToolbox.removeEmpty(documents[docIdx].items)
        documents[docIdx].items = res.items
        documents[docIdx].hasUnsavedChanges = true
        ensureValidSelection()
        showBanner(res.removedCount > 0 ? "已清理 \(res.removedCount) 条空白字幕" : "当前没有空白字幕")
    }

    public func applyBilingualTool(_ mode: SRTToolbox.BilingualFilterMode) {
        guard !isReOCRing else {
            showBanner("二次识别进行中，请稍候再修改字幕")
            return
        }
        guard let docIdx = activeDocumentIndex else { return }
        pushUndoSnapshot(docIdx: docIdx)
        documents[docIdx].items = SRTToolbox.normalizeBilingual(documents[docIdx].items, mode: mode)
        documents[docIdx].hasUnsavedChanges = true
        ensureValidSelection()
        showBanner("已执行「\(mode.rawValue)」处理")
    }

    public func shiftActiveTimestamps(milliseconds: Int) {
        guard !isReOCRing else {
            showBanner("二次识别进行中，请稍候再修改字幕")
            return
        }
        guard let docIdx = activeDocumentIndex else { return }
        pushUndoSnapshot(docIdx: docIdx)
        documents[docIdx].items = SRTToolbox.shiftTimestamps(documents[docIdx].items, offsetMilliseconds: milliseconds)
        documents[docIdx].hasUnsavedChanges = true
        showBanner("已将全部时间轴偏移 \(milliseconds >= 0 ? "+\(milliseconds)" : "\(milliseconds)") ms")
    }

    public func deleteSelectedItem() {
        guard !isReOCRing else {
            showBanner("二次识别进行中，请稍候再修改字幕")
            return
        }
        guard let docIdx = activeDocumentIndex,
              let itemIdx = selectedItemIndex else { return }
        pushUndoSnapshot(docIdx: docIdx)
        documents[docIdx].items.remove(at: itemIdx)
        documents[docIdx].items = SRTToolbox.reindex(documents[docIdx].items)
        documents[docIdx].hasUnsavedChanges = true
        if itemIdx < documents[docIdx].items.count {
            selectedItemId = documents[docIdx].items[itemIdx].id
        } else {
            selectedItemId = documents[docIdx].items.last?.id
        }
    }

    public func mergeSelectedWithPrevious() {
        guard !isReOCRing else {
            showBanner("二次识别进行中，请稍候再修改字幕")
            return
        }
        guard let docIdx = activeDocumentIndex,
              let itemIdx = selectedItemIndex,
              itemIdx > 0 else { return }
        pushUndoSnapshot(docIdx: docIdx)
        let current = documents[docIdx].items[itemIdx]
        var prev = documents[docIdx].items[itemIdx - 1]
        prev.endTime = max(prev.endTime, current.endTime)
        if !current.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if prev.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                prev.text = current.text
            } else if prev.text != current.text {
                prev.text += "\n" + current.text
            }
        }
        documents[docIdx].items[itemIdx - 1] = prev
        documents[docIdx].items.remove(at: itemIdx)
        documents[docIdx].items = SRTToolbox.reindex(documents[docIdx].items)
        documents[docIdx].hasUnsavedChanges = true
        selectedItemId = documents[docIdx].items[itemIdx - 1].id
        showBanner("已合并到上一条字幕")
    }

    public func undoLastToolboxAction() {
        guard !isReOCRing else {
            showBanner("二次识别进行中，请稍候再修改字幕")
            return
        }
        guard let docIdx = activeDocumentIndex,
              let snapshot = documents[docIdx].undoStack.popLast() else { return }
        documents[docIdx].items = snapshot
        documents[docIdx].hasUnsavedChanges = true
        ensureValidSelection()
        showBanner("已撤销上一步批量修改")
    }

    public var canUndoToolboxAction: Bool {
        guard let doc = activeDocument else { return false }
        return !doc.undoStack.isEmpty
    }

    private func pushUndoSnapshot(docIdx: Int) {
        documents[docIdx].undoStack.append(documents[docIdx].items)
        if documents[docIdx].undoStack.count > 10 {
            documents[docIdx].undoStack.removeFirst()
        }
    }

    private func ensureValidSelection() {
        guard let doc = activeDocument else {
            selectedItemId = nil
            return
        }
        if let sid = selectedItemId, doc.items.contains(where: { $0.id == sid }) {
            return
        }
        selectedItemId = doc.items.first?.id
    }

    public func moveSelection(delta: Int) {
        let list = filteredItems
        guard !list.isEmpty else { return }
        guard let sid = selectedItemId, let currentPos = list.firstIndex(where: { $0.id == sid }) else {
            selectedItemId = list.first?.id
            return
        }
        let nextPos = max(0, min(list.count - 1, currentPos + delta))
        selectedItemId = list[nextPos].id
    }

    // MARK: - Export SRT

    public func exportCurrentDocument(encoding: SRTTextEncoding? = nil) {
        guard let docIdx = activeDocumentIndex else { return }
        let doc = documents[docIdx]
        let enc = encoding ?? exportEncoding
        let panel = NSSavePanel()
        panel.title = "导出 SRT 字幕文件（\(enc.rawValue)）"
        panel.nameFieldStringValue = doc.suggestedSRTFileName
        panel.allowedContentTypes = [.init(filenameExtension: "srt") ?? .plainText]

        if panel.runModal() == .OK, let targetURL = panel.url {
            do {
                try SRTToolbox.exportSRT(items: doc.items, to: targetURL, encoding: enc)
                documents[docIdx].hasUnsavedChanges = false
                showBanner("已导出：\(targetURL.lastPathComponent)（\(enc.rawValue)）")
            } catch {
                errorAlertMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    public func exportAllDocuments(encoding: SRTTextEncoding? = nil) {
        let validIndices = documents.indices.filter { !documents[$0].items.isEmpty }
        guard !validIndices.isEmpty else { return }
        let enc = encoding ?? exportEncoding

        let panel = NSOpenPanel()
        panel.title = "选择批量导出 SRT 的目标文件夹（\(enc.rawValue)）"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出到此文件夹"

        if panel.runModal() == .OK, let dirURL = panel.url {
            var count = 0
            var usedLowercasedNames: Set<String> = []
            do {
                for docIdx in validIndices {
                    let doc = documents[docIdx]
                    let targetURL = SRTToolbox.uniqueFileURL(
                        in: dirURL,
                        preferredFileName: doc.suggestedSRTFileName,
                        usedLowercasedNames: &usedLowercasedNames
                    )
                    try SRTToolbox.exportSRT(items: doc.items, to: targetURL, encoding: enc)
                    count += 1
                }
                for docIdx in validIndices {
                    documents[docIdx].hasUnsavedChanges = false
                }
                showBanner("已批量导出 \(count) 个 SRT 文件（\(enc.rawValue)）")
            } catch {
                errorAlertMessage = "批量导出失败：\(error.localizedDescription)"
            }
        }
    }

    public func showBanner(_ message: String) {
        bannerMessage = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if self?.bannerMessage == message {
                self?.bannerMessage = nil
            }
        }
    }
}
