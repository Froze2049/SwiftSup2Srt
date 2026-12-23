import SwiftUI
import AppKit

/// 识别与修改主工作区（macOS 26/27 Liquid Glass 三栏 Studio：Vibrancy 侧边栏 + 影院级 PGS 舞台 + 同心圆角双语检查器）
public struct EditorWorkspaceView: View {
    @ObservedObject var appState: AppState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    private let darkCinemaBackground = Color(red: 0.075, green: 0.085, blue: 0.11)
    private let lightCinemaBackground = Color(red: 0.945, green: 0.955, blue: 0.97)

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
                        .frame(minWidth: 280, idealWidth: 340, maxWidth: 460)

                    centerPGSGraphicsPane
                        .frame(minWidth: 320, idealWidth: 460)

                    rightEditorPane
                        .frame(minWidth: 280, idealWidth: 350, maxWidth: 480)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // 悬浮 Liquid Glass 进度与提示胶囊（不推挤三栏主体布局）
            if appState.isReOCRing || appState.bannerMessage != nil {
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
                .padding(.top, 12)
                .padding(.horizontal, 16)
                .zIndex(20)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: appState.isReOCRing)
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: appState.bannerMessage)
    }

    // MARK: - Native Floating Liquid Glass Toolbar (macOS 26/27 + macOS 11–15 Fallback)

    @ViewBuilder
    private func applyEditorToolbar<Content: View>(to content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.toolbar {
                ToolbarItem(placement: .navigation) {
                    returnHomeButton
                }

                ToolbarItem(placement: .principal) {
                    documentSwitcherOrSummary
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    reOCRToolbarMenu
                    toolboxToolbarMenu
                }

                ToolbarSpacer(.fixed, placement: .primaryAction)

                ToolbarItem(placement: .primaryAction) {
                    exportToolbarMenu
                        .liquidGlassButton(prominent: true, tint: .accentColor)
                }
            }
        } else {
            applyLegacyToolbar(to: content)
        }
        #else
        applyLegacyToolbar(to: content)
        #endif
    }

    @ViewBuilder
    private func applyLegacyToolbar<Content: View>(to content: Content) -> some View {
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
                exportToolbarMenu
                    .liquidGlassButton(prominent: true, tint: .accentColor)
            }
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
                    .foregroundColor(.accentColor)
                Text(doc.fileName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(doc.items.count) 条 · 双语 \(doc.bilingualCount) 条")
                    .font(.system(size: 11.5))
                    .compatMonospacedDigit()
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
        }
    }

    private var reOCRToolbarMenu: some View {
        Menu {
            ForEach(OCRLanguage.allCases) { lang in
                Button("用「\(lang.displayName)」重新识别") {
                    appState.reRecognizeCheckedItems(using: lang)
                }
            }
        } label: {
            let checked = appState.activeDocument?.checkedCount ?? 0
            Label(checked > 0 ? "二次识别 (\(checked))" : "二次识别", systemImage: "arrow.clockwise")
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
                Label("时间轴整体偏移...", systemImage: "clock.arrow.2.circlepath")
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
    }

    private var exportToolbarMenu: some View {
        let canExportCurrent = appState.activeDocument.map { $0.status != .failed && !$0.items.isEmpty } ?? false
        let canBatchExport = appState.documents.count > 1 && appState.documents.contains { !$0.items.isEmpty }

        return Menu {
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
                Label("导出当前 SRT...", systemImage: "square.and.arrow.up")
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
                    Label("批量导出全部 \(appState.documents.count) 个 SRT...", systemImage: "folder.badge.plus")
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
        } label: {
            Label("导出 SRT", systemImage: "square.and.arrow.up")
        }
    }

    // MARK: - Failed Document View

    private func failedDocumentView(_ doc: SubtitleDocument) -> some View {
        ZStack {
            LiquidGlassWindowBackdrop()

            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.16))
                        .frame(width: 68, height: 68)
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundColor(.orange)
                }

                Text("文件解析失败：\(doc.fileName)")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.primary)
                    .multilineTextAlignment(.center)

                Text(doc.errorMessage ?? "未能从该文件中解析出有效的 PGS 字幕内容。")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)

                Divider()
                    .padding(.vertical, 2)

                Text("可在顶部工具栏切换其他文件，或直接拖入新的 .sup 文件 / 文件夹。")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(32)
            .frame(maxWidth: 500)
            .liquidGlassSurface(
                in: RoundedRectangle(cornerRadius: 24, style: .continuous),
                tint: Color.orange.opacity(0.08)
            )
            .padding(32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Left Pane: Translucent Vibrancy Sidebar

    private var leftSubtitleListPane: some View {
        let visible = appState.filteredItems
        let allChecked = !visible.isEmpty && visible.allSatisfy(\.isChecked)

        return VStack(spacing: 0) {
            // 搜索与筛选区
            VStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                        .font(.system(size: 12, weight: .medium))
                    TextField("搜索字幕、序号或时间...", text: $appState.searchText)
                        .textFieldStyle(PlainTextFieldStyle())
                        .font(.system(size: 12.5))
                    if !appState.searchText.isEmpty {
                        Button {
                            appState.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                                .font(.system(size: 12))
                        }
                        .buttonStyle(PlainButtonStyle())
                        .help("清除搜索")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .liquidConcentricCard(cornerRadius: 999)

                // 精致药丸筛选条
                HStack(spacing: 4) {
                    ForEach(SubtitleFilterMode.allCases) { mode in
                        let isSelected = appState.filterMode == mode
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                appState.filterMode = mode
                            }
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(isSelected ? .accentColor : .secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4.5)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.15) : Color.clear)
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(isSelected ? Color.accentColor.opacity(0.32) : Color.clear, lineWidth: 0.75)
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
                .padding(2)

                // 全选复选框 + 表头 + 可见条数统计
                HStack(spacing: 8) {
                    Toggle("", isOn: Binding(
                        get: { allChecked },
                        set: { appState.toggleCheckAll(checked: $0) }
                    ))
                    .toggleStyle(CheckboxToggleStyle())
                    .labelsHidden()

                    Text("序号")
                        .frame(width: 34, alignment: .leading)
                    Text("时间 / 识别文本")
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text("\(visible.count) 条")
                        .font(.system(size: 11, weight: .medium))
                        .compatMonospacedDigit()
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(Color.secondary.opacity(colorScheme == .dark ? 0.18 : 0.12))
                        )
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 2)
                .padding(.top, 1)
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()
                .opacity(0.6)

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
                .liquidScrollEdgeSoft(.top)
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
        if reduceTransparency {
            Color(NSColor.windowBackgroundColor)
        } else {
            VisualEffectMaterialView(material: .sidebar, blendingMode: .behindWindow)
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
                        .font(.system(size: 11.5, weight: .semibold))
                        .compatMonospacedDigit()
                        .foregroundColor(.secondary)

                    Text(item.timeRangeString)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if item.isLowConfidence {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 7, height: 7)
                            .help("识别置信度偏低或为空，建议核对")
                    }
                }

                Text(item.text.isEmpty ? "（未识别到文字）" : item.text)
                    .font(.system(size: 12.5))
                    .foregroundColor(item.text.isEmpty ? .secondary : .primary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Center Pane: Cinematic PGS Graphics Stage

    private var centerPGSGraphicsPane: some View {
        let canvasColor = appState.previewDarkBackground ? darkCinemaBackground : lightCinemaBackground

        return ZStack(alignment: .top) {
            canvasColor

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
                    .padding(.horizontal, 14)
                    .padding(.top, 54)
                    .padding(.bottom, 16)
                }
                .liquidScrollEdgeSoft(.top)
                .onChange(of: appState.selectedItemId) { newId in
                    if let newId {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            proxy.scrollTo(newId, anchor: .center)
                        }
                    }
                }
            }
        }
        .overlay(centerFloatingControlBar, alignment: .top)
    }

    private var centerFloatingControlBar: some View {
        LiquidGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "film")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.accentColor)
                    Text("SUP 原始图形预览")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.primary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .liquidGlassSurface(in: Capsule(), clear: true)

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        appState.previewDarkBackground.toggle()
                    }
                } label: {
                    Label(
                        appState.previewDarkBackground ? "深色底" : "浅色底",
                        systemImage: appState.previewDarkBackground ? "moon.fill" : "sun.max.fill"
                    )
                    .font(.system(size: 11.5, weight: .medium))
                }
                .liquidGlassButton(prominent: false)
                .controlSize(.small)
                .help("切换 PGS 图形预览画布背景色")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .environment(\.colorScheme, appState.previewDarkBackground ? .dark : .light)
    }

    // MARK: - Right Pane: Concentric-Corner Bilingual Inspector & Floating Action Dock

    private var rightEditorPane: some View {
        ZStack(alignment: .bottom) {
            Color(NSColor.windowBackgroundColor)

            if let docIdx = appState.activeDocumentIndex,
               let itemIdx = appState.selectedItemIndex {
                let item = appState.documents[docIdx].items[itemIdx]
                let totalCount = appState.documents[docIdx].items.count

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        inspectorMetaAndTimeCard(docIdx: docIdx, itemIdx: itemIdx, item: item)
                        inspectorFramePreviewCard(item: item)
                        inspectorTextEditorCard(docIdx: docIdx, itemIdx: itemIdx, item: item)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .padding(.bottom, 106)
                }
                .liquidScrollEdgeSoft(.bottom)

                floatingInspectorDock(item: item, itemIdx: itemIdx, totalCount: totalCount)
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "text.cursor")
                        .font(.system(size: 30, weight: .light))
                        .foregroundColor(.secondary)
                    Text("在左侧或中间选择一条字幕即可编辑")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func inspectorMetaAndTimeCard(docIdx: Int, itemIdx: Int, item: SubtitleItem) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Text("字幕编辑 #\(item.index)")
                    .font(.system(size: 13.5, weight: .semibold))
                    .compatMonospacedDigit()

                Spacer(minLength: 4)

                Text(item.languageUsed.displayName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule().fill(Color.secondary.opacity(colorScheme == .dark ? 0.2 : 0.12))
                    )
                    .lineLimit(1)

                Text(String(format: "置信度 %.0f%%", item.confidence * 100))
                    .font(.system(size: 10.5, weight: .semibold))
                    .compatMonospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule().fill(
                            item.isLowConfidence
                                ? Color.orange.opacity(0.18)
                                : Color.green.opacity(0.16)
                        )
                    )
                    .foregroundColor(item.isLowConfidence ? .orange : .green)
                    .lineLimit(1)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("开始时间")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                    TimestampEditField(
                        placeholder: "00:00:00,000",
                        itemId: item.id,
                        formattedValue: item.startTimeString
                    ) { parsed in
                        appState.documents[docIdx].items[itemIdx].startTime = parsed
                        appState.markActiveDocumentEdited()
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
                    ) { parsed in
                        let currentStart = appState.documents[docIdx].items[itemIdx].startTime
                        appState.documents[docIdx].items[itemIdx].endTime = max(currentStart + 0.04, parsed)
                        appState.markActiveDocumentEdited()
                    }
                }
            }
        }
        .padding(12)
        .liquidConcentricCard(cornerRadius: 14)
    }

    @ViewBuilder
    private func inspectorFramePreviewCard(item: SubtitleItem) -> some View {
        if let nsImage = PGSImageCache.shared.image(for: item.id, pngData: item.pngData) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("当前帧图像对照")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("\(item.imageWidth)×\(item.imageHeight)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                }

                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 120)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(appState.previewDarkBackground ? darkCinemaBackground : lightCinemaBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color(NSColor.separatorColor).opacity(0.32), lineWidth: 0.75)
                    )
            }
            .padding(12)
            .liquidConcentricCard(cornerRadius: 14)
        }
    }

    private func inspectorTextEditorCard(docIdx: Int, itemIdx: Int, item: SubtitleItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("字幕内容（多行双语）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                Button("清洗双语标点") {
                    let cleaned = BilingualPostProcessor.process(item.text, language: .zhEnMixed)
                    appState.documents[docIdx].items[itemIdx].text = cleaned
                    appState.markActiveDocumentEdited()
                }
                .font(.system(size: 11, weight: .medium))
                .compatLinkButton()
                .disabled(appState.isReOCRing)
            }

            hideScrollBackground(
                TextEditor(text: Binding(
                    get: { appState.documents[docIdx].items[itemIdx].text },
                    set: { newText in
                        if appState.documents[docIdx].items[itemIdx].text != newText {
                            appState.documents[docIdx].items[itemIdx].text = newText
                            appState.markActiveDocumentEdited()
                        }
                    }
                ))
                .font(.system(size: 14.5))
                .frame(minHeight: 168, maxHeight: .infinity)
            )
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(NSColor.textBackgroundColor).opacity(colorScheme == .dark ? 0.5 : 0.7))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color(NSColor.separatorColor).opacity(0.35), lineWidth: 0.75)
            )
        }
        .padding(12)
        .liquidConcentricCard(cornerRadius: 14)
    }

    private func floatingInspectorDock(item: SubtitleItem, itemIdx: Int, totalCount: Int) -> some View {
        LiquidGlassContainer(spacing: 8) {
            VStack(spacing: 7) {
                HStack(spacing: 6) {
                    Menu("重新识别此条") {
                        ForEach(OCRLanguage.allCases) { lang in
                            Button(lang.displayName) {
                                appState.reRecognizeSingleItem(item.id, using: lang)
                            }
                        }
                    }
                    .liquidGlassButton(prominent: false)
                    .controlSize(.small)
                    .disabled(appState.isReOCRing)

                    Button("合并到上一条") {
                        appState.mergeSelectedWithPrevious()
                    }
                    .liquidGlassButton(prominent: false)
                    .controlSize(.small)
                    .disabled(itemIdx == 0 || appState.isReOCRing)

                    Spacer(minLength: 4)

                    Button {
                        appState.deleteSelectedItem()
                    } label: {
                        Image(systemName: "trash")
                            .foregroundColor(appState.isReOCRing ? .secondary : .red)
                    }
                    .liquidGlassButton(prominent: false)
                    .controlSize(.small)
                    .disabled(appState.isReOCRing)
                    .help("删除当前字幕条")
                }

                HStack(spacing: 8) {
                    Button {
                        appState.moveSelection(delta: -1)
                    } label: {
                        Label("上一条", systemImage: "chevron.up")
                    }
                    .liquidGlassButton(prominent: false)
                    .controlSize(.small)
                    .keyboardShortcut(.upArrow, modifiers: [.command])

                    Spacer(minLength: 4)

                    Text("\(item.index) / \(totalCount)")
                        .font(.system(size: 11, weight: .medium))
                        .compatMonospacedDigit()
                        .foregroundColor(.secondary)

                    Spacer(minLength: 4)

                    Button {
                        appState.moveSelection(delta: 1)
                    } label: {
                        Label("下一条", systemImage: "chevron.down")
                    }
                    .liquidGlassButton(prominent: false)
                    .controlSize(.small)
                    .keyboardShortcut(.downArrow, modifiers: [.command])
                }
            }
            .padding(10)
            .liquidGlassSurface(
                in: RoundedRectangle(cornerRadius: 16, style: .continuous),
                interactive: true
            )
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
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
                    .liquidGlassButton(prominent: false)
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
                .liquidGlassButton(prominent: false)

                Button("应用") {
                    if let ms = Int(appState.timeShiftMsInput.trimmingCharacters(in: .whitespaces)) {
                        appState.shiftActiveTimestamps(milliseconds: ms)
                    }
                    appState.showTimeShiftSheet = false
                }
                .liquidGlassButton(prominent: true, tint: .accentColor)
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

/// 时间戳草稿编辑输入框：避免输入过程中即时解析导致光标/文本回弹
private final class TimestampDraftModel: ObservableObject {
    @Published var draft: String = ""
}

private struct TimestampEditField: View {
    let placeholder: String
    let itemId: UUID
    let formattedValue: String
    let onCommitTime: (TimeInterval) -> Void

    @StateObject private var model = TimestampDraftModel()

    var body: some View {
        TextField(
            placeholder,
            text: $model.draft,
            onEditingChanged: { isEditing in
                if !isEditing {
                    commitDraft()
                }
            },
            onCommit: {
                commitDraft()
            }
        )
        .font(.system(size: 12, design: .monospaced))
        .textFieldStyle(RoundedBorderTextFieldStyle())
        .onAppear {
            model.draft = formattedValue
        }
        .onChange(of: itemId) { _ in
            model.draft = formattedValue
        }
        .onChange(of: formattedValue) { newValue in
            model.draft = newValue
        }
    }

    private func commitDraft() {
        let trimmed = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = SRTTimeFormatter.parse(trimmed) else {
            model.draft = formattedValue
            return
        }
        if SRTTimeFormatter.format(parsed) != formattedValue {
            onCommitTime(parsed)
        } else {
            model.draft = formattedValue
        }
    }
}

/// 中栏单张 PGS 字幕图形预览卡片（同心圆角 + 选中态 Accent 光晕边框）
private struct PGSGraphicCard: View {
    let item: SubtitleItem
    let isSelected: Bool
    let darkBackground: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let cardFill: Color = {
            if isSelected {
                return darkBackground
                    ? Color(red: 0.13, green: 0.17, blue: 0.25)
                    : Color.accentColor.opacity(0.09)
            }
            return darkBackground
                ? Color(red: 0.115, green: 0.128, blue: 0.16)
                : Color.white
        }()

        let borderColor: Color = isSelected
            ? Color.accentColor
            : (darkBackground ? Color.white.opacity(0.10) : Color.black.opacity(0.08))

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("#\(item.index)")
                    .font(.system(size: 11.5, weight: .bold))
                    .compatMonospacedDigit()
                    .foregroundColor(isSelected ? .accentColor : .secondary)

                Text(item.timeRangeString)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(isSelected ? .primary.opacity(0.9) : .secondary)
                    .lineLimit(1)

                Spacer()

                if item.isBilingual {
                    LiquidGlassBadgePill("双语")
                }
            }

            if let nsImage = PGSImageCache.shared.image(for: item.id, pngData: item.pngData) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 132)
                    .padding(.vertical, 4)
            }
        }
        .padding(12)
        .background(shape.fill(cardFill))
        .overlay(
            shape.strokeBorder(borderColor, lineWidth: isSelected ? 2 : 0.75)
        )
        .shadow(
            color: isSelected
                ? Color.accentColor.opacity(darkBackground ? 0.42 : 0.24)
                : Color.black.opacity(darkBackground ? 0.25 : 0.05),
            radius: isSelected ? 10 : 4,
            x: 0,
            y: isSelected ? 3 : 1
        )
        .environment(\.colorScheme, darkBackground ? .dark : .light)
    }
}
