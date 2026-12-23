import SwiftUI
import AppKit

/// 识别与修改主工作区（1:1 复刻三栏结构：左侧复选列表 + 中间 SUP 图形字幕流 + 右侧双语编辑框 + 顶部工具栏）
public struct EditorWorkspaceView: View {
    @ObservedObject var appState: AppState

    public var body: some View {
        VStack(spacing: 0) {
            topToolbar
            Divider()

            if let banner = appState.bannerMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(banner)
                        .font(.system(size: 12.5))
                    Spacer()
                    Button {
                        appState.bannerMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.green.opacity(0.1))
                Divider()
            }

            if appState.isReOCRing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(appState.reOCRProgressText)
                        .font(.system(size: 12.5))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.08))
                Divider()
            }

            // 三栏主体
            HSplitView {
                leftSubtitleListPane
                    .frame(minWidth: 280, idealWidth: 340, maxWidth: 460)

                centerPGSGraphicsPane
                    .frame(minWidth: 320, idealWidth: 460)

                rightEditorPane
                    .frame(minWidth: 280, idealWidth: 340, maxWidth: 480)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $appState.showTimeShiftSheet) {
            timeShiftSheet
        }
    }

    // MARK: - Top Toolbar

    private var topToolbar: some View {
        HStack(spacing: 10) {
            // 多文件切换下拉框
            if appState.documents.count > 1 {
                Picker("文件", selection: Binding(
                    get: { appState.activeDocumentId ?? appState.documents.first?.id ?? UUID() },
                    set: { appState.selectDocument($0) }
                )) {
                    ForEach(appState.documents) { doc in
                        Text("\(doc.fileName) (\(doc.items.count)条)").tag(doc.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
            } else if let doc = appState.activeDocument {
                HStack(spacing: 6) {
                    Image(systemName: "doc.plaintext")
                        .foregroundColor(.accentColor)
                    Text(doc.fileName)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("(\(doc.items.count) 条 · 双语 \(doc.bilingualCount) 条)")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            // 二次识别菜单（针对左侧勾选条目）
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
            .disabled(appState.isReOCRing)

            // Srt 字幕工具箱（与公众号截图保持一致，包含去重、双语整理等）
            Menu {
                Button {
                    appState.deduplicateActiveDocument()
                } label: {
                    Label("去重（合并 PGS 连续重复字幕）", systemImage: "wand.and.stars")
                }

                Button {
                    appState.removeEmptyFromActiveDocument()
                } label: {
                    Label("清理空白字幕条", systemImage: "trash")
                }

                Divider()

                Menu("中英双语格式处理") {
                    ForEach(SRTToolbox.BilingualFilterMode.allCases) { mode in
                        Button(mode.rawValue) {
                            appState.applyBilingualTool(mode)
                        }
                    }
                }

                Button {
                    appState.timeShiftMsInput = "0"
                    appState.showTimeShiftSheet = true
                } label: {
                    Label("时间轴整体偏移...", systemImage: "clock.arrow.2.circlepath")
                }

                Divider()

                Button {
                    appState.undoLastToolboxAction()
                } label: {
                    Label("撤销上一步工具箱操作", systemImage: "arrow.uturn.backward")
                }
                .disabled(!appState.canUndoToolboxAction)
            } label: {
                Label("Srt字幕工具箱", systemImage: "wrench.and.screwdriver")
            }

            // 导出 SRT 菜单（支持 UTF-8 / UTF-8 BOM / GBK 及单文件/批量导出）
            Menu {
                Section("当前导出编码：\(appState.exportEncoding.rawValue)") {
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

                if appState.documents.count > 1 {
                    Button {
                        appState.exportAllDocuments()
                    } label: {
                        Label("批量导出全部 \(appState.documents.count) 个 SRT...", systemImage: "folder.badge.plus")
                    }
                }
            } label: {
                Label("导出 SRT", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)

            // 返回主页按钮（对应步骤 5）
            Button {
                appState.returnToHome()
            } label: {
                Label("返回", systemImage: "chevron.backward")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Left Pane: Subtitle List with Checkboxes

    private var leftSubtitleListPane: some View {
        VStack(spacing: 0) {
            // 搜索与筛选条
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                        .font(.system(size: 12))
                    TextField("搜索字幕、序号或时间...", text: $appState.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !appState.searchText.isEmpty {
                        Button {
                            appState.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                HStack {
                    Picker("", selection: $appState.filterMode) {
                        ForEach(SubtitleFilterMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                // 表头 + 全选复选框
                HStack(spacing: 8) {
                    let visible = appState.filteredItems
                    let allChecked = !visible.isEmpty && visible.allSatisfy(\.isChecked)
                    Toggle("", isOn: Binding(
                        get: { allChecked },
                        set: { appState.toggleCheckAll(checked: $0) }
                    ))
                    .toggleStyle(.checkbox)
                    .labelsHidden()

                    Text("序号")
                        .frame(width: 36, alignment: .leading)
                    Text("时间 / 识别文本")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.top, 2)
            }
            .padding(8)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

            Divider()

            ScrollViewReader { proxy in
                List(selection: $appState.selectedItemId) {
                    ForEach(appState.filteredItems) { item in
                        subtitleRow(item: item)
                            .tag(item.id)
                            .id(item.id)
                    }
                }
                .listStyle(.inset)
                .onChange(of: appState.selectedItemId) { newId in
                    if let newId {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(newId, anchor: .center)
                        }
                    }
                }
            }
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
            .toggleStyle(.checkbox)
            .labelsHidden()
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("#\(item.index)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(.secondary)

                    Text(item.timeRangeString)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    Spacer()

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
        .padding(.vertical, 3)
    }

    // MARK: - Center Pane: Original PGS Subtitle Graphics Stream

    private var centerPGSGraphicsPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("SUP 原始图形字幕预览")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    appState.previewDarkBackground.toggle()
                } label: {
                    Label(
                        appState.previewDarkBackground ? "深色底" : "浅色底",
                        systemImage: appState.previewDarkBackground ? "moon.fill" : "sun.max.fill"
                    )
                    .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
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
                    .padding(12)
                }
                .background(appState.previewDarkBackground ? Color(white: 0.13) : Color(white: 0.94))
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

    // MARK: - Right Pane: Bilingual Text & Timestamp Editor

    private var rightEditorPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let docIdx = appState.activeDocumentIndex,
               let itemIdx = appState.selectedItemIndex {
                let item = appState.documents[docIdx].items[itemIdx]

                HStack {
                    Text("字幕编辑 #\(item.index)")
                        .font(.system(size: 13.5, weight: .semibold))

                    Spacer()

                    Text(String(format: "置信度 %.0f%%", item.confidence * 100))
                        .font(.system(size: 11.5))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(item.isLowConfidence ? Color.orange.opacity(0.18) : Color.green.opacity(0.15))
                        )
                        .foregroundColor(item.isLowConfidence ? .orange : .green)
                }

                // 开始/结束时间编辑
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("开始时间")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        TextField("00:00:00,000", text: Binding(
                            get: { item.startTimeString },
                            set: { newVal in
                                if let parsed = SRTTimeFormatter.parse(newVal) {
                                    appState.documents[docIdx].items[itemIdx].startTime = parsed
                                }
                            }
                        ))
                        .font(.system(size: 12, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("结束时间")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        TextField("00:00:00,000", text: Binding(
                            get: { item.endTimeString },
                            set: { newVal in
                                if let parsed = SRTTimeFormatter.parse(newVal) {
                                    appState.documents[docIdx].items[itemIdx].endTime = max(item.startTime + 0.04, parsed)
                                }
                            }
                        ))
                        .font(.system(size: 12, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                    }
                }

                // 放大版当前图形对照
                if let nsImage = NSImage(data: item.pngData) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("当前帧图像对照 (\(item.imageWidth)×\(item.imageHeight))")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Image(nsImage: nsImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 110)
                            .padding(8)
                            .background(appState.previewDarkBackground ? Color(white: 0.10) : Color(white: 0.95))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }

                // 正文编辑框（支持中英多行双语直接编辑）
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("字幕内容（支持多行双语编辑）")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("清洗双语标点") {
                            let cleaned = BilingualPostProcessor.process(item.text, language: .zhEnMixed)
                            appState.documents[docIdx].items[itemIdx].text = cleaned
                        }
                        .font(.system(size: 11))
                        .buttonStyle(.link)
                    }

                    TextEditor(text: Binding(
                        get: { appState.documents[docIdx].items[itemIdx].text },
                        set: { appState.documents[docIdx].items[itemIdx].text = $0 }
                    ))
                    .font(.system(size: 14.5))
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                    .frame(minHeight: 140, maxHeight: .infinity)
                }

                // 单条快捷操作
                HStack(spacing: 8) {
                    Menu("重新识别此条") {
                        ForEach(OCRLanguage.allCases) { lang in
                            Button(lang.displayName) {
                                appState.reRecognizeSingleItem(item.id, using: lang)
                            }
                        }
                    }

                    Button("合并到上一条") {
                        appState.mergeSelectedWithPrevious()
                    }
                    .disabled(itemIdx == 0)

                    Spacer()

                    Button(role: .destructive) {
                        appState.deleteSelectedItem()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("删除当前字幕条")
                }

                Divider()

                // 导航按钮
                HStack {
                    Button {
                        appState.moveSelection(delta: -1)
                    } label: {
                        Label("上一条", systemImage: "chevron.up")
                    }
                    .keyboardShortcut(.upArrow, modifiers: [.command])

                    Spacer()

                    Button {
                        appState.moveSelection(delta: 1)
                    } label: {
                        Label("下一条", systemImage: "chevron.down")
                    }
                    .keyboardShortcut(.downArrow, modifiers: [.command])
                }
            } else {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "text.cursor")
                        .font(.system(size: 28))
                        .foregroundColor(.secondary)
                    Text("在左侧或中间选择一条字幕即可编辑")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Time Shift Sheet

    private var timeShiftSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("时间轴整体偏移")
                .font(.headline)
            Text("输入偏移毫秒数（正数向后推迟，负数向前提前，例如 500 或 -250）：")
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)
            TextField("毫秒数 (ms)", text: $appState.timeShiftMsInput)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") {
                    appState.showTimeShiftSheet = false
                }
                Button("应用") {
                    if let ms = Int(appState.timeShiftMsInput.trimmingCharacters(in: .whitespaces)) {
                        appState.shiftActiveTimestamps(milliseconds: ms)
                    }
                    appState.showTimeShiftSheet = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

/// 中栏单张 PGS 字幕图形预览卡片
private struct PGSGraphicCard: View {
    let item: SubtitleItem
    let isSelected: Bool
    let darkBackground: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("#\(item.index)")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(isSelected ? .white : .secondary)
                Text(item.timeRangeString)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(isSelected ? .white.opacity(0.9) : .secondary)
                Spacer()
                if item.isBilingual {
                    Text("双语")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(isSelected ? 0.45 : 0.2)))
                        .foregroundColor(isSelected ? .white : .accentColor)
                }
            }

            if let nsImage = NSImage(data: item.pngData) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 130)
                    .padding(.vertical, 4)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.85) : (darkBackground ? Color(white: 0.18) : Color.white))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.22), lineWidth: isSelected ? 2 : 1)
        )
    }
}
