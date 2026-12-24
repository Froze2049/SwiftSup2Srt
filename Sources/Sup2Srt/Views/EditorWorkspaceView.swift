import SwiftUI
import AppKit

private final class SearchFocusCoordinator: ObservableObject {
    @Published var requestID: Int = 0
}

/// 识别与修改主工作区（原生 macOS 26/27 三栏工作台：Vibrancy 侧边栏 + 中性画布与 PGS 衬底视窗 + 平铺分节检查器）
public struct EditorWorkspaceView: View {
    @ObservedObject var appState: AppState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var searchFocusCoordinator = SearchFocusCoordinator()

    public var body: some View {
        applyEditorToolbar(to: workspaceBody)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                DropURLHelper.loadFileURLs(from: providers) { urls in
                    appState.handleDroppedURLs(urls)
                }
            }
            .sheet(isPresented: $appState.showTimeShiftSheet) {
                timeShiftSheet
            }
    }

    private var workspaceBody: some View {
        ZStack(alignment: .top) {
            if let doc = appState.activeDocument, doc.status == .failed {
                failedDocumentView(doc)
            } else {
                HSplitView {
                    leftSubtitleListPane
                        .frame(minWidth: 300, idealWidth: 340, maxWidth: 460)

                    centerPGSGraphicsPane
                        .frame(minWidth: 320, idealWidth: 460)

                    rightEditorPane
                        .frame(minWidth: 280, idealWidth: 350, maxWidth: 480)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // 顶部悬浮反馈胶囊（唯一悬浮于内容之上的 HUD 层，仅在有进度/提示时短暂显示）
            if appState.isReOCRing || appState.bannerMessage != nil {
                LiquidGlassContainer(spacing: 8) {
                    VStack(spacing: 8) {
                        if appState.isReOCRing {
                            LiquidGlassStatusPill(text: appState.reOCRProgressText)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                        if let banner = appState.bannerMessage {
                            LiquidGlassToastPill(message: banner) {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                    appState.bannerMessage = nil
                                }
                            }
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                }
                .padding(.top, 12)
                .padding(.horizontal, 16)
                .zIndex(20)
            }
        }
        .background(
            Button("") {
                searchFocusCoordinator.requestID += 1
            }
            .keyboardShortcut("f", modifiers: [.command])
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        )
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: appState.isReOCRing)
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: appState.bannerMessage)
    }

    // MARK: - Native Unified Toolbar (macOS 26/27 + macOS 11–15 Fallback)

    @ViewBuilder
    private func applyEditorToolbar<Content: View>(to content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.toolbar {
                ToolbarItem(placement: .navigation) {
                    returnHomeButton
                }

                if appState.documents.count > 1 {
                    ToolbarItem(placement: .principal) {
                        documentSwitcherOrSummary
                    }
                } else {
                    ToolbarItem(placement: .principal) {
                        documentSwitcherOrSummary
                    }
                    .sharedBackgroundVisibility(.hidden)
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    reOCRToolbarMenu
                    toolboxToolbarMenu
                }

                ToolbarSpacer(.fixed, placement: .primaryAction)

                ToolbarItem(placement: .primaryAction) {
                    modernExportToolbarMenu
                }
            }
        } else {
            applyLegacyToolbar(to: content)
        }
        #else
        applyLegacyToolbar(to: content)
        #endif
    }

    private func applyLegacyToolbar<Content: View>(to content: Content) -> AnyView {
        if #available(macOS 12.0, *) {
            return AnyView(
                content.toolbar {
                    ToolbarItem(placement: .navigation) {
                        returnHomeButton
                    }

                    ToolbarItem(placement: .principal) {
                        documentSwitcherOrSummary
                    }

                    ToolbarItem(placement: .primaryAction) {
                        reOCRToolbarMenu
                    }

                    ToolbarItem(placement: .primaryAction) {
                        toolboxToolbarMenu
                    }

                    ToolbarItem(placement: .primaryAction) {
                        modernExportToolbarMenu
                    }
                }
            )
        } else {
            return AnyView(
                content.toolbar {
                    ToolbarItem(placement: .navigation) {
                        returnHomeButton
                    }

                    ToolbarItem(placement: .principal) {
                        documentSwitcherOrSummary
                    }

                    ToolbarItem(placement: .primaryAction) {
                        reOCRToolbarMenu
                    }

                    ToolbarItem(placement: .primaryAction) {
                        toolboxToolbarMenu
                    }

                    ToolbarItem(placement: .primaryAction) {
                        legacyExportToolbarMenu
                    }
                }
            )
        }
    }

    private var returnHomeButton: some View {
        Button {
            appState.requestReturnToHome()
        } label: {
            Label("返回", systemImage: "chevron.backward")
        }
        .help("返回主页")
    }

    @ViewBuilder
    private var documentSwitcherOrSummary: some View {
        if appState.documents.count > 1 {
            Picker("文件", selection: Binding(
                get: { appState.activeDocumentId ?? appState.documents.first?.id ?? UUID() },
                set: { appState.selectDocument($0) }
            )) {
                ForEach(appState.documents) { doc in
                    if doc.status == .failed {
                        Text("\(doc.fileName) (失败)").tag(doc.id)
                    } else {
                        Text("\(doc.fileName) (\(doc.items.count)条)").tag(doc.id)
                    }
                }
            }
            .labelsHidden()
            .frame(maxWidth: 280)
        } else if let doc = appState.activeDocument {
            HStack(spacing: 6) {
                Image(systemName: "doc.plaintext")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
                Text(doc.fileName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(doc.items.count) 条")
                    .font(.system(size: 11.5))
                    .compatMonospacedDigit()
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 6)
        }
    }

    private var reOCRToolbarMenu: some View {
        let checked = appState.activeDocument?.checkedCount ?? 0

        return Menu {
            ForEach(OCRLanguage.allCases) { lang in
                Button("用「\(lang.displayName)」重新识别") {
                    appState.reRecognizeCheckedItems(using: lang)
                }
            }
        } label: {
            if checked > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                    Text("\(checked)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .compatMonospacedDigit()
                }
            } else {
                Label("二次识别", systemImage: "arrow.clockwise")
            }
        }
        .disabled(!appState.canMutateDocument)
        .help("对左侧已勾选的字幕条重新执行 OCR")
    }

    private var toolboxToolbarMenu: some View {
        Menu {
            Button {
                appState.deduplicateActiveDocument()
            } label: {
                Label("去重（合并 PGS 连续重复字幕）", systemImage: "wand.and.stars")
            }
            .disabled(!appState.canMutateDocument)

            if appState.documents.count > 1 {
                Button {
                    appState.deduplicateAllDocuments()
                } label: {
                    Label("批量去重（全部 \(appState.documents.count) 个文件）", systemImage: "square.stack.3d.up")
                }
                .disabled(!appState.canMutateDocument)
            }

            Button {
                appState.reflowActiveDocument()
            } label: {
                Label("重排（排序与修复时间轴重叠）", systemImage: "arrow.up.arrow.down")
            }
            .disabled(!appState.canMutateDocument)

            Button {
                appState.removeEmptyFromActiveDocument()
            } label: {
                Label("清理空白字幕条", systemImage: "trash")
            }
            .disabled(!appState.canMutateDocument)

            Divider()

            Menu("中英双语格式处理") {
                ForEach(SRTToolbox.BilingualFilterMode.allCases) { mode in
                    Button(mode.rawValue) {
                        appState.applyBilingualTool(mode)
                    }
                }
            }
            .disabled(!appState.canMutateDocument)

            Button {
                appState.timeShiftMsInput = "0"
                appState.showTimeShiftSheet = true
            } label: {
                Label("时间轴整体偏移…", systemImage: "clock.arrow.2.circlepath")
            }
            .disabled(!appState.canMutateDocument)

            Divider()

            Button {
                appState.undoLastToolboxAction()
            } label: {
                Label("撤销上一步工具箱操作", systemImage: "arrow.uturn.backward")
            }
            .disabled(!appState.canMutateDocument || !appState.canUndoToolboxAction)
        } label: {
            Label("Srt字幕工具箱", systemImage: "wrench.and.screwdriver")
        }
        .disabled(!appState.canMutateDocument)
        .help("Srt 字幕工具箱")
    }

    @available(macOS 12.0, *)
    private var modernExportToolbarMenu: some View {
        let canExportCurrent = appState.activeDocument.map { $0.status != .failed && !$0.items.isEmpty } ?? false
        let canBatchExport = appState.documents.count > 1 && appState.documents.contains { !$0.items.isEmpty }

        return Menu {
            exportMenuContent(canExportCurrent: canExportCurrent, canBatchExport: canBatchExport)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.up")
                Text("导出")
            }
        } primaryAction: {
            if canExportCurrent {
                appState.exportCurrentDocument()
            } else if canBatchExport {
                appState.exportAllDocuments()
            }
        }
        .disabled(!canExportCurrent && !canBatchExport)
        .help("导出当前 SRT（下拉可切换编码或批量导出）")
    }

    private var legacyExportToolbarMenu: some View {
        let canExportCurrent = appState.activeDocument.map { $0.status != .failed && !$0.items.isEmpty } ?? false
        let canBatchExport = appState.documents.count > 1 && appState.documents.contains { !$0.items.isEmpty }

        return Menu {
            exportMenuContent(canExportCurrent: canExportCurrent, canBatchExport: canBatchExport)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.up")
                Text("导出")
            }
        }
        .disabled(!canExportCurrent && !canBatchExport)
        .help("导出当前 SRT（下拉可切换编码或批量导出）")
    }

    @ViewBuilder
    private func exportMenuContent(canExportCurrent: Bool, canBatchExport: Bool) -> some View {
        Section(header: Text("当前导出编码：\(appState.exportEncoding.rawValue)")) {
            ForEach(SRTTextEncoding.allCases) { enc in
                Button {
                    appState.exportEncoding = enc
                } label: {
                    if appState.exportEncoding == enc {
                        Label(enc.rawValue, systemImage: "checkmark")
                    } else {
                        Text(enc.rawValue)
                    }
                }
            }
        }

        Divider()

        Button {
            appState.exportCurrentDocument()
        } label: {
            Label("导出当前 SRT…", systemImage: "square.and.arrow.up")
        }
        .disabled(!canExportCurrent)

        Button {
            appState.exportEncoding = .utf8
            appState.exportCurrentDocument(encoding: .utf8)
        } label: {
            Text("直接导出当前 SRT (UTF-8)")
        }
        .disabled(!canExportCurrent)

        Button {
            appState.exportEncoding = .utf8BOM
            appState.exportCurrentDocument(encoding: .utf8BOM)
        } label: {
            Text("直接导出当前 SRT (UTF-8 BOM)")
        }
        .disabled(!canExportCurrent)

        Button {
            appState.exportEncoding = .gbk
            appState.exportCurrentDocument(encoding: .gbk)
        } label: {
            Text("直接导出当前 SRT (GBK - Windows)")
        }
        .disabled(!canExportCurrent)

        if appState.documents.count > 1 {
            Divider()

            Button {
                appState.exportAllDocuments()
            } label: {
                Label("批量导出全部 \(appState.documents.count) 个 SRT…", systemImage: "folder.badge.plus")
            }
            .disabled(!canBatchExport)

            Menu("直接批量导出全部 SRT") {
                Button("UTF-8") {
                    appState.exportEncoding = .utf8
                    appState.exportAllDocuments(encoding: .utf8)
                }
                Button("UTF-8 BOM") {
                    appState.exportEncoding = .utf8BOM
                    appState.exportAllDocuments(encoding: .utf8BOM)
                }
                Button("GBK - Windows") {
                    appState.exportEncoding = .gbk
                    appState.exportAllDocuments(encoding: .gbk)
                }
            }
            .disabled(!canBatchExport)
        }
    }

    // MARK: - Failed Document View

    private func failedDocumentView(_ doc: SubtitleDocument) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 36, weight: .light))
                .foregroundColor(.orange)

            Text("文件解析失败：\(doc.fileName)")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.primary)
                .multilineTextAlignment(.center)

            Text(doc.errorMessage ?? "未能从该文件中解析出有效的 PGS 字幕内容。")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)

            Text("可在顶部工具栏切换其他文件，或直接拖入新的 .sup 文件 / 文件夹。")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
    }

    // MARK: - Left Pane: Native macOS Sidebar

    private var leftSubtitleListPane: some View {
        let visible = appState.filteredItems
        let allChecked = !visible.isEmpty && visible.allSatisfy(\.isChecked)
        let checkedCount = appState.activeDocument?.checkedCount ?? 0

        return VStack(spacing: 0) {
            VStack(spacing: 8) {
                // 焦点感知搜索框（支持 ⌘F 聚焦与 Esc 清空/退焦）
                SubtitleSearchField(text: $appState.searchText, focusRequestID: searchFocusCoordinator.requestID)

                // 原生分段筛选器
                Picker("筛选", selection: $appState.filterMode) {
                    ForEach(SubtitleFilterMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(SegmentedPickerStyle())
                .labelsHidden()
                .controlSize(.small)

                // 极简全选与计数行
                HStack(spacing: 6) {
                    Toggle("", isOn: Binding(
                        get: { allChecked },
                        set: { appState.toggleCheckAll(checked: $0) }
                    ))
                    .toggleStyle(CheckboxToggleStyle())
                    .labelsHidden()

                    Text("全选")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)

                    Spacer()

                    Text(checkedCount > 0 ? "已选 \(checkedCount) / \(visible.count) 条" : "\(visible.count) 条")
                        .font(.system(size: 11))
                        .compatMonospacedDigit()
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 2)
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()

            ScrollViewReader { proxy in
                hideScrollBackground(
                    List(selection: $appState.selectedItemId) {
                        ForEach(visible) { item in
                            subtitleRow(item: item)
                                .tag(item.id)
                                .id(item.id)
                        }
                    }
                    .listStyle(InsetListStyle())
                )
                .onChange(of: appState.selectedItemId) { newId in
                    if let newId {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(newId, anchor: .center)
                        }
                    }
                }
            }
        }
        .background(sidebarBackground)
    }

    @ViewBuilder
    private var sidebarBackground: some View {
        if #available(macOS 13.0, *) {
            if reduceTransparency {
                Color(NSColor.windowBackgroundColor)
            } else {
                VisualEffectMaterialView(material: .sidebar, blendingMode: .behindWindow)
            }
        } else {
            Color(NSColor.windowBackgroundColor)
        }
    }

    private func subtitleRow(item: SubtitleItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Toggle("", isOn: Binding(
                get: { item.isChecked },
                set: { newValue in
                    if let docIdx = appState.activeDocumentIndex,
                       let idx = appState.documents[docIdx].items.firstIndex(where: { $0.id == item.id }) {
                        appState.documents[docIdx].items[idx].isChecked = newValue
                    }
                }
            ))
            .toggleStyle(CheckboxToggleStyle())
            .labelsHidden()
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("#\(item.index)")
                        .font(.system(size: 11, weight: .semibold))
                        .compatMonospacedDigit()
                        .foregroundColor(.secondary)

                    Text(item.startTimeString)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if item.isLowConfidence {
                        LowConfidenceBadgeIcon()
                            .help("识别置信度偏低或为空，建议核对")
                    }
                }

                Text(item.text.isEmpty ? "（未识别到文字）" : item.text)
                    .font(.system(size: 12.5))
                    .foregroundColor(item.text.isEmpty ? .secondary : .primary)
                    .lineLimit(3)
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: - Center Pane: Independent Header + System-Appearance Canvas + Matted PGS Wells

    private var centerPGSGraphicsPane: some View {
        VStack(spacing: 0) {
            centerPaneHeader

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(appState.filteredItems) { item in
                            PGSGraphicCard(
                                item: item,
                                isSelected: item.id == appState.selectedItemId,
                                darkBackground: appState.previewDarkBackground
                            )
                            .id(item.id)
                            .onTapGesture {
                                appState.selectedItemId = item.id
                            }
                        }
                    }
                    .padding(14)
                }
                .background(AppSurfaceColors.canvasBackground(for: colorScheme))
                .onChange(of: appState.selectedItemId) { newId in
                    if let newId {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            proxy.scrollTo(newId, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var centerPaneHeader: some View {
        HStack(spacing: 8) {
            Text("原始图形")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)

            Spacer()

            Picker("预览底色", selection: $appState.previewDarkBackground) {
                Text("深底").tag(true)
                Text("浅底").tag(false)
            }
            .pickerStyle(SegmentedPickerStyle())
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 96)
            .help("切换 PGS 原始图形内嵌预览底色")
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(Color(NSColor.windowBackgroundColor))
    }

    // MARK: - Right Pane: Flat Sectioned Native macOS Inspector

    private var rightEditorPane: some View {
        Group {
            if let docIdx = appState.activeDocumentIndex,
               let itemIdx = appState.selectedItemIndex {
                let item = appState.documents[docIdx].items[itemIdx]
                let totalCount = appState.documents[docIdx].items.count

                VStack(spacing: 0) {
                    inspectorHeader(item: item)

                    Divider()

                    inspectorTimeSection(docId: appState.documents[docIdx].id, item: item)

                    Divider()

                    if let nsImage = PGSImageCache.shared.image(for: item.id, pngData: item.pngData) {
                        inspectorFramePreviewSection(item: item, nsImage: nsImage)

                        Divider()
                    }

                    inspectorTextEditorSection(docIdx: docIdx, itemIdx: itemIdx, item: item)
                        .frame(maxHeight: .infinity)

                    Divider()

                    inspectorActionBar(item: item, itemIdx: itemIdx, totalCount: totalCount)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "text.cursor")
                        .font(.system(size: 28, weight: .light))
                        .foregroundColor(.secondary)
                    Text("在左侧或中间选择一条字幕即可编辑")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(NSColor.windowBackgroundColor))
    }

    private func inspectorHeader(item: SubtitleItem) -> some View {
        HStack(spacing: 6) {
            Text("字幕 #\(item.index)")
                .font(.system(size: 12.5, weight: .semibold))
                .compatMonospacedDigit()

            Spacer(minLength: 4)

            Text(item.languageUsed.displayName)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)

            Text("·")
                .font(.system(size: 11))
                .foregroundColor(.secondary)

            Text(String(format: "置信度 %.0f%%", item.confidence * 100))
                .font(.system(size: 11, weight: .medium))
                .compatMonospacedDigit()
                .foregroundColor(item.isLowConfidence ? .orange : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
    }

    private func inspectorTimeSection(docId: UUID, item: SubtitleItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("开始时间")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                TimestampEditField(
                    placeholder: "00:00:00,000",
                    itemId: item.id,
                    formattedValue: item.startTimeString
                ) { targetId, parsed in
                    guard let currentDocIdx = appState.documents.firstIndex(where: { $0.id == docId }),
                          let targetIdx = appState.documents[currentDocIdx].items.firstIndex(where: { $0.id == targetId }) else {
                        return
                    }
                    appState.documents[currentDocIdx].items[targetIdx].startTime = parsed
                    appState.documents[currentDocIdx].hasUnsavedChanges = true
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("结束时间")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                TimestampEditField(
                    placeholder: "00:00:00,000",
                    itemId: item.id,
                    formattedValue: item.endTimeString
                ) { targetId, parsed in
                    guard let currentDocIdx = appState.documents.firstIndex(where: { $0.id == docId }),
                          let targetIdx = appState.documents[currentDocIdx].items.firstIndex(where: { $0.id == targetId }) else {
                        return
                    }
                    let currentStart = appState.documents[currentDocIdx].items[targetIdx].startTime
                    appState.documents[currentDocIdx].items[targetIdx].endTime = max(currentStart + 0.04, parsed)
                    appState.documents[currentDocIdx].hasUnsavedChanges = true
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func inspectorFramePreviewSection(item: SubtitleItem, nsImage: NSImage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("当前帧图像")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(item.imageWidth)×\(item.imageHeight)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            PGSPreviewMatteWell(darkMatte: appState.previewDarkBackground, cornerRadius: 8) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 112)
                    .padding(8)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func inspectorTextEditorSection(docIdx: Int, itemIdx: Int, item: SubtitleItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("字幕内容")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                Button("清洗标点") {
                    let cleaned = BilingualPostProcessor.process(item.text, language: item.languageUsed)
                    appState.documents[docIdx].items[itemIdx].text = cleaned
                    appState.markActiveDocumentEdited()
                }
                .font(.system(size: 11.5))
                .compatLinkButton()
                .disabled(appState.isReOCRing)
            }

            SubtitleTextEditorWell(text: Binding(
                get: { appState.documents[docIdx].items[itemIdx].text },
                set: { newText in
                    if appState.documents[docIdx].items[itemIdx].text != newText {
                        appState.documents[docIdx].items[itemIdx].text = newText
                        appState.markActiveDocumentEdited()
                    }
                }
            ))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func inspectorActionBar(item: SubtitleItem, itemIdx: Int, totalCount: Int) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Menu("重新识别") {
                    ForEach(OCRLanguage.allCases) { lang in
                        Button(lang.displayName) {
                            appState.reRecognizeSingleItem(item.id, using: lang)
                        }
                    }
                }
                .compatBorderedMenu()
                .controlSize(.small)
                .fixedSize()
                .disabled(appState.isReOCRing)

                Button("合并到上一条") {
                    appState.mergeSelectedWithPrevious()
                }
                .compatBorderedButton()
                .controlSize(.small)
                .disabled(itemIdx == 0 || appState.isReOCRing)

                Spacer(minLength: 4)

                destructiveDeleteButton
            }

            HStack(spacing: 8) {
                Button {
                    appState.moveSelection(delta: -1)
                } label: {
                    Label("上一条", systemImage: "chevron.up")
                }
                .compatBorderedButton()
                .controlSize(.small)
                .keyboardShortcut(.upArrow, modifiers: [.command])

                Spacer(minLength: 4)

                Text("\(item.index) / \(totalCount)")
                    .font(.system(size: 11.5))
                    .compatMonospacedDigit()
                    .foregroundColor(.secondary)

                Spacer(minLength: 4)

                Button {
                    appState.moveSelection(delta: 1)
                } label: {
                    Label("下一条", systemImage: "chevron.down")
                }
                .compatBorderedButton()
                .controlSize(.small)
                .keyboardShortcut(.downArrow, modifiers: [.command])
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var destructiveDeleteButton: AnyView {
        if #available(macOS 12.0, *) {
            return AnyView(
                Button(role: .destructive) {
                    appState.deleteSelectedItem()
                } label: {
                    Image(systemName: "trash")
                        .foregroundColor(appState.isReOCRing ? .secondary : .red)
                }
                .compatBorderedButton()
                .controlSize(.small)
                .disabled(appState.isReOCRing)
                .help("删除当前字幕条")
            )
        } else {
            return AnyView(
                Button {
                    appState.deleteSelectedItem()
                } label: {
                    Image(systemName: "trash")
                        .foregroundColor(appState.isReOCRing ? .secondary : .red)
                }
                .compatBorderedButton()
                .controlSize(.small)
                .disabled(appState.isReOCRing)
                .help("删除当前字幕条")
            )
        }
    }

    // MARK: - Time Shift Sheet

    private var timeShiftSheet: some View {
        let presets: [Int] = [-500, -100, 100, 500]

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.2.circlepath")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.accentColor)
                Text("时间轴整体偏移")
                    .font(.headline)
            }

            Text("输入偏移毫秒数（正数向后推迟，负数向前提前，例如 500 或 -250）：")
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)

            TextField("毫秒数 (ms)", text: $appState.timeShiftMsInput)
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .font(.system(size: 13.5, design: .monospaced))

            HStack(spacing: 8) {
                ForEach(presets, id: \.self) { delta in
                    let label = delta > 0 ? "+\(delta)ms" : "\(delta)ms"
                    Button {
                        let current = Int(appState.timeShiftMsInput.trimmingCharacters(in: .whitespaces)) ?? 0
                        appState.timeShiftMsInput = String(current + delta)
                    } label: {
                        Text(label)
                            .font(.system(size: 11.5, weight: .medium))
                            .compatMonospacedDigit()
                            .frame(maxWidth: .infinity)
                    }
                    .compatBorderedButton()
                    .controlSize(.small)
                }
            }

            Divider()
                .padding(.top, 2)

            HStack {
                Button("清零") {
                    appState.timeShiftMsInput = "0"
                }
                .compatLinkButton()
                .font(.system(size: 12))

                Spacer()

                Button("取消") {
                    appState.showTimeShiftSheet = false
                }
                .compatBorderedButton()
                .keyboardShortcut(.cancelAction)

                Button("应用") {
                    if let ms = Int(appState.timeShiftMsInput.trimmingCharacters(in: .whitespaces)) {
                        appState.shiftActiveTimestamps(milliseconds: ms)
                    }
                    appState.showTimeShiftSheet = false
                }
                .compatProminentButton()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 390)
    }

    // MARK: - Helpers

    @ViewBuilder
    private func hideScrollBackground<Content: View>(_ content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content.scrollContentBackground(.hidden)
        } else {
            content
        }
    }
}

/// 低置信度/空字幕提示徽章：macOS 12+ 使用白感叹号 + 橙实心圆调色板渲染，兼顾焦点/失焦/暗黑高对比度
private struct LowConfidenceBadgeIcon: View {
    var body: some View {
        makeBody()
    }

    private func makeBody() -> AnyView {
        if #available(macOS 12.0, *) {
            return AnyView(
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 11))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, Color.orange)
            )
        } else {
            return AnyView(
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
            )
        }
    }
}

/// 左栏焦点感知搜索框：圆角 8pt、侧栏半透明井底色、焦点描边高亮、⌘F 聚焦与 Esc 清空/退焦
private struct SubtitleSearchField: View {
    @Binding var text: String
    let focusRequestID: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        makeBody()
    }

    private func makeBody() -> AnyView {
        if #available(macOS 12.0, *) {
            return AnyView(FocusedSubtitleSearchField(text: $text, focusRequestID: focusRequestID))
        } else {
            return AnyView(
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                        .font(.system(size: 12, weight: .medium))
                    TextField("搜索字幕、序号或时间…", text: $text)
                        .textFieldStyle(PlainTextFieldStyle())
                        .font(.system(size: 12.5))
                        .onExitCommand {
                            if !text.isEmpty {
                                text = ""
                            }
                        }
                    if !text.isEmpty {
                        Button {
                            text = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                                .font(.system(size: 12))
                        }
                        .buttonStyle(PlainButtonStyle())
                        .help("清除搜索")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AppSurfaceColors.sidebarSearchBackground(for: colorScheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(AppSurfaceColors.cardBorder, lineWidth: 1)
                )
            )
        }
    }
}

@available(macOS 12.0, *)
private struct FocusedSubtitleSearchField: View {
    @Binding var text: String
    let focusRequestID: Int
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
                .font(.system(size: 12, weight: .medium))
            TextField("搜索字幕、序号或时间…", text: $text)
                .textFieldStyle(PlainTextFieldStyle())
                .font(.system(size: 12.5))
                .focused($isFocused)
                .onChange(of: focusRequestID) { _ in
                    isFocused = true
                }
                .onExitCommand {
                    if !text.isEmpty {
                        text = ""
                    } else {
                        isFocused = false
                    }
                }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                        .font(.system(size: 12))
                }
                .buttonStyle(PlainButtonStyle())
                .help("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AppSurfaceColors.sidebarSearchBackground(for: colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isFocused ? Color.accentColor.opacity(0.75) : AppSurfaceColors.cardBorder,
                    lineWidth: 1
                )
        )
    }
}

/// 右栏焦点感知文本编辑井：与左栏搜索框对称的圆角 8pt、凹陷井底色与焦点描边高亮
private struct SubtitleTextEditorWell: View {
    @Binding var text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        makeBody()
    }

    private func makeBody() -> AnyView {
        if #available(macOS 12.0, *) {
            return AnyView(FocusedSubtitleTextEditorWell(text: $text))
        } else {
            return AnyView(
                TextEditor(text: $text)
                    .font(.system(size: 14))
                    .frame(minHeight: 120, maxHeight: .infinity)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AppSurfaceColors.editorWellBackground(for: colorScheme))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(AppSurfaceColors.cardBorder, lineWidth: 1)
                    )
            )
        }
    }
}

@available(macOS 12.0, *)
private struct FocusedSubtitleTextEditorWell: View {
    @Binding var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        editorContent
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppSurfaceColors.editorWellBackground(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isFocused ? Color.accentColor.opacity(0.75) : AppSurfaceColors.cardBorder,
                        lineWidth: 1
                    )
            )
    }

    private var editorContent: AnyView {
        let editor = TextEditor(text: $text)
            .font(.system(size: 14))
            .focused($isFocused)
            .frame(minHeight: 120, maxHeight: .infinity)
        if #available(macOS 13.0, *) {
            return AnyView(editor.scrollContentBackground(.hidden))
        } else {
            return AnyView(editor)
        }
    }
}

/// 时间戳草稿编辑输入框：避免输入过程中即时解析导致光标/文本回弹，并防止切行提交竞态
private final class TimestampDraftModel: ObservableObject {
    @Published var draft: String = ""
    var loadedItemId: UUID?
    var loadedFormattedValue: String = ""
    var isEditing: Bool = false
}

private struct TimestampSyncState: Equatable {
    let itemId: UUID
    let formattedValue: String
}

private struct TimestampEditField: View {
    let placeholder: String
    let itemId: UUID
    let formattedValue: String
    let onCommitTime: (UUID, TimeInterval) -> Void

    @StateObject private var model = TimestampDraftModel()

    var body: some View {
        TextField(
            placeholder,
            text: $model.draft,
            onEditingChanged: { isEditing in
                model.isEditing = isEditing
                if !isEditing {
                    commitDraft(for: model.loadedItemId ?? itemId, baseline: model.loadedFormattedValue)
                }
            },
            onCommit: {
                commitDraft(for: model.loadedItemId ?? itemId, baseline: model.loadedFormattedValue)
                model.isEditing = false
            }
        )
        .font(.system(size: 12, design: .monospaced))
        .textFieldStyle(RoundedBorderTextFieldStyle())
        .onAppear {
            model.loadedItemId = itemId
            model.loadedFormattedValue = formattedValue
            model.draft = formattedValue
            model.isEditing = false
        }
        .onChange(of: TimestampSyncState(itemId: itemId, formattedValue: formattedValue)) { next in
            if model.loadedItemId != next.itemId {
                if model.isEditing, let prevId = model.loadedItemId {
                    commitDraft(for: prevId, baseline: model.loadedFormattedValue)
                    model.isEditing = false
                }
                model.loadedItemId = next.itemId
                model.loadedFormattedValue = next.formattedValue
                model.draft = next.formattedValue
            } else if model.loadedFormattedValue != next.formattedValue {
                model.loadedFormattedValue = next.formattedValue
                if !model.isEditing {
                    model.draft = next.formattedValue
                }
            }
        }
    }

    private func commitDraft(for targetId: UUID, baseline: String) {
        let trimmed = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = SRTTimeFormatter.parse(trimmed) else {
            if targetId == itemId {
                model.draft = formattedValue
            }
            return
        }
        if SRTTimeFormatter.format(parsed) != baseline {
            onCommitTime(targetId, parsed)
        } else if targetId == itemId {
            model.draft = baseline
        }
    }
}

/// 中栏单张 PGS 字幕图形预览卡片（严格同心圆角 16pt / 8pt / 8pt + 校准深浅色三层对比）
private struct PGSGraphicCard: View {
    @Environment(\.colorScheme) private var colorScheme

    let item: SubtitleItem
    let isSelected: Bool
    let darkBackground: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("#\(item.index)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .compatMonospacedDigit()
                    .foregroundColor(isSelected ? .accentColor : .secondary)

                Text(item.timeRangeString)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                Spacer()

                if item.isBilingual {
                    Text("双语")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(Color.secondary.opacity(0.12))
                        )
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)

            if let nsImage = PGSImageCache.shared.image(for: item.id, pngData: item.pngData) {
                PGSPreviewMatteWell(darkMatte: darkBackground, cornerRadius: 8) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 132)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                }
            }
        }
        .padding(8)
        .background(
            ZStack {
                shape.fill(AppSurfaceColors.cardBackground(for: colorScheme))
                if isSelected {
                    shape.fill(Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.05))
                }
            }
        )
        .overlay(
            shape.strokeBorder(
                isSelected ? Color.accentColor : AppSurfaceColors.cardBorder,
                lineWidth: isSelected ? 1.5 : 1
            )
            .allowsHitTesting(false)
        )
        .contentShape(shape)
    }
}
