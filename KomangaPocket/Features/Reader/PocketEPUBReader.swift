import Observation
import ReadiumNavigator
@preconcurrency import ReadiumShared
import SwiftUI
import UIKit

private typealias EPUBLink = ReadiumShared.Link

struct PocketEPUBReader: View {
    let manga: PocketManga
    let chapter: PocketChapter
    let access: KomgaEPUBAccess
    var onProgressChange: (Double) -> Void = { _ in }
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("reader.epub.fontScale") private var fontScale = 1.0
    @AppStorage("reader.epub.theme") private var theme = PocketEPUBTheme.system
    @AppStorage("reader.epub.scroll") private var scrolls = false
    @AppStorage("reader.epub.edgeTurns") private var edgeTurns = true
    @AppStorage("reader.epub.font") private var font = PocketEPUBFont.book
    @AppStorage("reader.epub.lineSpacing") private var lineSpacing = PocketEPUBSpacing.standard
    @AppStorage("reader.epub.margins") private var margins = PocketEPUBSpacing.standard
    @AppStorage("reader.epub.columns") private var columns = PocketEPUBColumns.automatic
    @AppStorage("reader.epub.justified") private var justified = false
    @AppStorage("reader.epub.weight") private var fontWeight = PocketEPUBWeight.standard
    @AppStorage("reader.epub.letterSpacing") private var letterSpacing = 0.0
    @AppStorage("reader.epub.wordSpacing") private var wordSpacing = 0.0
    @AppStorage("reader.epub.focusLineEnabled") private var focusLineEnabled = false
    @AppStorage("reader.epub.focusLineDimming") private var focusLineDimming = 0.42
    @AppStorage("reader.epub.brightness") private var brightness = 1.0
    @AppStorage("reader.epub.deviceID") private var deviceID = ""
    @ScaledMetric(relativeTo: .body) private var systemFontScale = 1.0
    @State private var model = PocketEPUBReaderModel()
    @State private var panel: Panel?
    @State private var contentsTab = ContentsTab.chapters
    @State private var searchTerm = ""
    @State private var previewProgress: Double?
    @State private var noteEditor: PocketEPUBAnnotation?
    @State private var noteText = ""
    @State private var focusLinePosition = 0.44
    @State private var attempt = 0

    init(manga: PocketManga, chapter: PocketChapter, access: KomgaEPUBAccess,
         onProgressChange: @escaping (Double) -> Void = { _ in }, onClose: @escaping () -> Void) {
        self.manga = manga
        self.chapter = chapter
        self.access = access
        self.onProgressChange = onProgressChange
        self.onClose = onClose
    }

    private enum Panel: String, Identifiable {
        case contents, settings
        var id: Self { self }
    }

    private enum ContentsTab: String, CaseIterable, Identifiable {
        case chapters, bookmarks, annotations, search
        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .chapters: "目录"
            case .bookmarks: "书签"
            case .annotations: "标注"
            case .search: "搜索"
            }
        }
    }

    private var dark: Bool { theme == .dark || (theme == .system && colorScheme == .dark) }
    private var showsControls: Bool { voiceOver || model.controlsVisible || model.navigator == nil || model.error != nil }
    private var paperHex: UInt32 { dark ? PocketTheme.readerBackgroundHex : PocketTheme.canvasLightHex }
    private var inkHex: UInt32 { dark ? PocketTheme.inkDarkHex : PocketTheme.inkLightHex }
    private var paper: SwiftUI.Color { PocketTheme.fixedColor(paperHex) }
    private var ink: SwiftUI.Color { PocketTheme.fixedColor(inkHex) }
    private var accent: SwiftUI.Color { PocketTheme.fixedColor(dark ? PocketTheme.accentDarkHex : PocketTheme.accentLightHex) }
    private var iPadColumns: Bool {
        horizontalSizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad && !typeSize.isAccessibilitySize
    }

    private var canChooseColumns: Bool { iPadColumns && model.reflowable && !scrolls && !model.verticalText }

    private var preferences: EPUBPreferences {
        EPUBPreferences(
            backgroundColor: .init(rawValue: Int(paperHex)),
            columnCount: canChooseColumns ? columns.value : .one,
            fontFamily: font.value,
            fontSize: fontScale * systemFontScale,
            fontWeight: fontWeight.value,
            letterSpacing: letterSpacing,
            lineHeight: lineSpacing.leading,
            pageMargins: margins.inset,
            publisherStyles: false,
            scroll: scrolls,
            textAlign: justified ? .justify : .start,
            textColor: .init(rawValue: Int(inkHex)),
            theme: dark ? .dark : .light,
            wordSpacing: wordSpacing
        )
    }

    var body: some View {
        ZStack {
            paper.ignoresSafeArea()
            if let error = model.error {
                VStack(spacing: PocketSpacing.md) {
                    Label("电子书暂时无法打开", systemImage: "book.closed")
                        .font(.headline)
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(ink.opacity(0.72))
                    Button("重试") { attempt += 1 }
                        .buttonStyle(PocketPressStyle(scale: 0.96))
                        .foregroundStyle(accent)
                        .padding(PocketSpacing.xs)
                        .accessibilityIdentifier("epub-reader-retry")
                }
                .multilineTextAlignment(.center)
                .padding(PocketSpacing.xl)
            } else if let navigator = model.navigator {
                PocketEPUBNavigatorView(navigator: navigator, onSelection: useSelection)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay { SwiftUI.Color.black.opacity(1 - brightness).allowsHitTesting(false).accessibilityHidden(true) }
                    .overlay {
                        if focusLineEnabled {
                            PocketEPUBLineGuide(position: $focusLinePosition,
                                                bandHeight: max(26, CGFloat(20 * fontScale * systemFontScale * lineSpacing.leading)),
                                                dimming: focusLineDimming)
                        }
                    }
                    .ignoresSafeArea(.container, edges: .vertical)
                    .accessibilityIdentifier("epub-reader-content")
            } else {
                ProgressView("正在加载电子书…")
                    .tint(accent)
            }
        }
        .foregroundStyle(ink)
        .overlay {
            if showsControls {
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 0)
                    if model.navigator != nil && model.error == nil { footer }
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : PocketMotion.reveal, value: showsControls)
        .statusBarHidden(!showsControls)
        .preferredColorScheme(theme == .system ? nil : (dark ? .dark : .light))
        .sheet(item: $panel) { panel in
            switch panel {
            case .contents: contentsSheet
            case .settings: settingsSheet
            }
        }
        .sheet(item: Binding(get: { panel == nil ? noteEditor : nil }, set: { noteEditor = $0 })) { item in
            noteSheet(item)
        }
        .task(id: attempt) {
            if deviceID.isEmpty { deviceID = UUID().uuidString }
            model.onProgressChange = onProgressChange
            model.edgeTurns = edgeTurns
            model.reduceMotion = reduceMotion
            await model.open(access: access, bookID: chapter.id, deviceID: deviceID, preferences: preferences)
        }
        .onChange(of: preferences) { _, value in model.submitPreferences(value) }
        .onChange(of: edgeTurns) { _, value in model.edgeTurns = value }
        .onChange(of: reduceMotion) { _, value in model.reduceMotion = value }
        .onChange(of: scenePhase) { _, value in
            if value == .background { model.flushProgress() }
        }
        .onDisappear { model.flushProgress() }
    }

    private var header: some View {
        HStack(spacing: PocketSpacing.xs) {
            readerButton("关闭阅读器", icon: "chevron.backward", identifier: "epub-reader-close") {
                model.flushProgress()
                onClose()
            }
            VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                Text(manga.title)
                    .font(.headline)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .accessibilityAddTraits(.isHeader)
                if chapter.title != manga.title {
                    Text(chapter.title)
                        .font(.caption)
                        .foregroundStyle(ink.opacity(0.68))
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            readerButton("目录", icon: "list.bullet", identifier: "epub-reader-contents") { panel = .contents }
                .disabled(model.contents.isEmpty)
            readerButton(model.isCurrentBookmarked ? "移除书签" : "添加书签",
                         icon: model.isCurrentBookmarked ? "bookmark.fill" : "bookmark",
                         identifier: "epub-reader-bookmark") {
                if model.toggleBookmark() { PocketFeedback.selection() }
            }
            .foregroundStyle(model.isCurrentBookmarked ? accent : ink)
            .disabled(!model.canBookmark)
            readerButton("阅读设置", icon: "slider.horizontal.3", identifier: "epub-reader-settings") { panel = .settings }
        }
        .padding(.horizontal, PocketSpacing.sm)
        .padding(.vertical, PocketSpacing.xxs)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) { chromeSurface(at: .top) }
        .overlay(alignment: .bottom) { separator }
    }

    private var footer: some View {
        HStack(spacing: PocketSpacing.sm) {
            readerButton("上一页", icon: "chevron.backward", identifier: "epub-reader-previous") {
                Task { await model.turn(forward: false, animated: !reduceMotion) }
            }
            progressControl
                .frame(maxWidth: .infinity)
            readerButton("下一页", icon: "chevron.forward", identifier: "epub-reader-next") {
                Task { await model.turn(forward: true, animated: !reduceMotion) }
            }
        }
        .padding(.horizontal, PocketSpacing.sm)
        .padding(.vertical, PocketSpacing.xs)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) { chromeSurface(at: .bottom) }
        .overlay(alignment: .top) { separator }
    }

    private var progressControl: some View {
        VStack(spacing: PocketSpacing.xxs) {
            if let progress = previewProgress ?? model.progress {
                if model.canJump {
                    Slider(value: Binding(get: { previewProgress ?? model.progress ?? 0 },
                                          set: { previewProgress = $0 }), in: 0...1, onEditingChanged: { editing in
                        if !editing, let target = previewProgress {
                            previewProgress = nil
                            Task { await model.jump(to: target, animated: !reduceMotion) }
                        }
                    })
                    .tint(accent)
                    .accessibilityLabel("阅读进度")
                    .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
                    .accessibilityAdjustableAction { direction in
                        let step: Double
                        switch direction {
                        case .increment: step = 0.05
                        case .decrement: step = -0.05
                        @unknown default: return
                        }
                        Task { await model.jump(to: min(1, max(0, progress + step)), animated: !reduceMotion) }
                    }
                    .accessibilityIdentifier("epub-reader-progress-slider")
                } else {
                    ProgressView(value: progress).tint(accent).accessibilityHidden(true)
                }
                HStack(spacing: PocketSpacing.xs) {
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .font(PocketTypography.progress)
                        .accessibilityIdentifier("epub-reader-progress")
                    if let jumpLabel = model.jumpLabel {
                        Spacer(minLength: 0)
                        Button {
                            Task { await model.returnFromJump(animated: !reduceMotion) }
                        } label: {
                            Text(jumpLabel)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(accent)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(PocketPressStyle())
                        .accessibilityIdentifier("epub-reader-jump-return")
                    }
                }
            } else {
                Text("阅读进度")
                    .font(PocketTypography.progress)
                    .accessibilityIdentifier("epub-reader-progress")
            }
        }
    }

    private func chromeSurface(at edge: Edge.Set) -> some View {
        LinearGradient(colors: [paper.opacity(0.98), paper.opacity(0.91)],
                       startPoint: edge == .top ? .top : .bottom,
                       endPoint: edge == .top ? .bottom : .top)
            .ignoresSafeArea(.container, edges: edge)
    }

    private var separator: some View {
        Rectangle()
            .fill(ink.opacity(0.10))
            .frame(height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func readerButton(_ title: LocalizedStringKey, icon: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PocketPressStyle(scale: 0.95))
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }

    private var contentsSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if typeSize.isAccessibilitySize {
                    contentsPicker.pickerStyle(.menu)
                } else {
                    contentsPicker.pickerStyle(.segmented)
                        .padding(.horizontal, PocketSpacing.page)
                        .padding(.vertical, PocketSpacing.xs)
                }
                contentsList
            }
            .background(PocketTheme.canvas)
            .navigationTitle(contentsTab.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { panel = nil } } }
            .sheet(item: $noteEditor) { item in noteSheet(item) }
        }
        .tint(PocketTheme.accent)
        .accessibilityIdentifier("epub-reader-contents-sheet")
    }

    private var contentsPicker: some View {
        Picker("本书导航", selection: $contentsTab) {
            ForEach(ContentsTab.allCases) { item in Text(item.title).tag(item) }
        }
        .accessibilityIdentifier("epub-reader-contents-tab")
    }

    @ViewBuilder
    private var contentsList: some View {
        if contentsTab == .search {
            searchResults
                .searchable(text: $searchTerm, placement: .navigationBarDrawer(displayMode: .always), prompt: "在书中搜索")
                .task(id: searchTerm) { await model.search(searchTerm) }
        } else {
            List {
                switch contentsTab {
                case .chapters:
                    ForEach(model.contents) { item in
                        Button {
                            panel = nil
                            Task { await model.open(item.link, animated: !reduceMotion) }
                        } label: {
                            Text(item.link.title ?? "章节 \(item.id + 1)")
                                .padding(.leading, CGFloat(min(4, item.depth)) * PocketSpacing.sm)
                        }
                        .foregroundStyle(PocketTheme.ink)
                        .listRowBackground(PocketTheme.paper)
                    }
                case .bookmarks:
                    if model.bookmarks.isEmpty {
                        ContentUnavailableView("还没有书签", systemImage: "bookmark")
                            .listRowBackground(PocketTheme.paper)
                    }
                    ForEach(model.bookmarks) { bookmark in
                        Button {
                            panel = nil
                            Task { await model.open(bookmark, animated: !reduceMotion) }
                        } label: {
                            VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                                Text(bookmark.locator.title ?? "正文")
                                if let fraction = bookmark.locator.locations.totalProgression {
                                    Text(fraction, format: .percent.precision(.fractionLength(0)))
                                        .font(.caption)
                                        .foregroundStyle(PocketTheme.secondaryInk)
                                }
                            }
                        }
                        .foregroundStyle(PocketTheme.ink)
                        .listRowBackground(PocketTheme.paper)
                        .swipeActions {
                            Button("删除", role: .destructive) { model.removeBookmark(bookmark) }
                        }
                    }
                case .annotations:
                    if model.annotations.isEmpty {
                        ContentUnavailableView("还没有标注", systemImage: "highlighter",
                                               description: Text("长按选中文字即可高亮或写笔记。"))
                            .listRowBackground(PocketTheme.paper)
                    }
                    ForEach(model.annotations) { annotation in
                        Button {
                            panel = nil
                            Task { await model.open(annotation, animated: !reduceMotion) }
                        } label: {
                            VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                                Text(annotation.selectedText).lineLimit(3)
                                if !annotation.note.isEmpty {
                                    Text(annotation.note).font(.caption).foregroundStyle(PocketTheme.secondaryInk).lineLimit(3)
                                }
                            }
                        }
                        .foregroundStyle(PocketTheme.ink)
                        .listRowBackground(PocketTheme.paper)
                        .swipeActions {
                            Button("删除", role: .destructive) { model.removeAnnotation(annotation) }
                            Button("笔记") { editNote(annotation) }.tint(PocketTheme.accent)
                        }
                    }
                case .search:
                    EmptyView()
                }
            }
            .scrollContentBackground(.hidden)
        }
    }

    private var searchResults: some View {
        List {
            ForEach(model.searchResults) { hit in
                Button {
                    panel = nil
                    Task { await model.open(hit.locator, animated: !reduceMotion) }
                } label: {
                    VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                        if let title = hit.locator.title {
                            Text(title).font(.caption).foregroundStyle(PocketTheme.secondaryInk)
                        }
                        Text(hit.snippet).lineLimit(3)
                    }
                }
                .foregroundStyle(PocketTheme.ink)
                .listRowBackground(PocketTheme.paper)
            }
        }
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("epub-reader-search-results")
        .overlay {
            if model.searching {
                HStack(spacing: PocketSpacing.xs) {
                    ProgressView()
                        .tint(PocketTheme.accent)
                        .accessibilityHidden(true)
                    Text("正在搜索…")
                        .font(.subheadline)
                        .foregroundStyle(PocketTheme.secondaryInk)
                        .accessibilityIdentifier("epub-reader-search-loading")
                }
                .padding(.horizontal, PocketSpacing.page)
                .multilineTextAlignment(.center)
            } else if model.searchFailed {
                ContentUnavailableView("搜索暂时失败", systemImage: "magnifyingglass",
                                       description: Text("检查连接或更换关键字后重试。"))
            } else if model.searchResults.isEmpty {
                ContentUnavailableView(searchTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "在书中搜索" : "没有找到内容",
                                       systemImage: "magnifyingglass")
            }
        }
    }

    private func editNote(_ annotation: PocketEPUBAnnotation) {
        noteText = annotation.note
        noteEditor = annotation
    }

    private func useSelection(_ action: PocketEPUBSelectionAction, locator: Locator) {
        switch action {
        case .highlight:
            _ = model.annotate(locator, style: .highlight)
        case .underline:
            _ = model.annotate(locator, style: .underline)
        case .note:
            if let annotation = model.annotate(locator) { editNote(annotation) }
        case .search:
            guard let query = locator.text.highlight?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else { return }
            searchTerm = String(query.prefix(256))
            contentsTab = .search
            panel = .contents
        }
    }

    private func noteSheet(_ annotation: PocketEPUBAnnotation) -> some View {
        NavigationStack {
            Form {
                Section("选中文字") {
                    Text(annotation.selectedText).foregroundStyle(PocketTheme.secondaryInk)
                }
                .listRowBackground(PocketTheme.paper)
                Section("笔记") {
                    TextField("写下你的想法", text: $noteText, axis: .vertical)
                        .lineLimit(4...12)
                }
                .listRowBackground(PocketTheme.paper)
            }
            .scrollContentBackground(.hidden)
            .background(PocketTheme.canvas)
            .navigationTitle("笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { noteEditor = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        model.updateNote(noteText, in: annotation)
                        noteEditor = nil
                    }
                }
            }
        }
        .tint(PocketTheme.accent)
        .accessibilityIdentifier("epub-reader-note-sheet")
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                if model.reflowable {
                    Section("正文") {
                        Picker("字体", selection: $font) {
                            ForEach(PocketEPUBFont.allCases) { choice in Text(choice.title).tag(choice) }
                        }
                        .accessibilityIdentifier("epub-reader-font-family")
                        Stepper(value: $fontScale, in: 0.8...1.8, step: 0.1) {
                            LabeledContent("字号", value: fontScale.formatted(.percent.precision(.fractionLength(0))))
                        }
                        .accessibilityIdentifier("epub-reader-font-size")
                        Picker("行距", selection: $lineSpacing) {
                            ForEach(PocketEPUBSpacing.allCases) { choice in Text(choice.title).tag(choice) }
                        }
                        .accessibilityIdentifier("epub-reader-line-spacing")
                        Picker("页边距", selection: $margins) {
                            ForEach(PocketEPUBSpacing.allCases) { choice in Text(choice.title).tag(choice) }
                        }
                        .accessibilityIdentifier("epub-reader-margins")
                        if model.supportsTextAlignment {
                            Toggle("两端对齐", isOn: $justified)
                                .accessibilityIdentifier("epub-reader-justification")
                        }
                        DisclosureGroup("更多排版选项") {
                            Picker("字重", selection: $fontWeight) {
                                ForEach(PocketEPUBWeight.allCases) { choice in Text(choice.title).tag(choice) }
                            }
                            .accessibilityIdentifier("epub-reader-font-weight")
                            if model.supportsTextSpacing {
                                spacingStepper("字间距", value: $letterSpacing, identifier: "epub-reader-letter-spacing")
                                spacingStepper("词间距", value: $wordSpacing, identifier: "epub-reader-word-spacing")
                            }
                        }
                    }
                    .listRowBackground(PocketTheme.paper)
                }
                Section("阅读方式") {
                    if model.reflowable && !model.verticalText {
                        Toggle("连续滚动", isOn: $scrolls)
                            .accessibilityIdentifier("epub-reader-layout")
                    }
                    if canChooseColumns {
                        Picker("分栏", selection: $columns) {
                            ForEach(PocketEPUBColumns.allCases) { item in Text(item.title).tag(item) }
                        }
                        .accessibilityIdentifier("epub-reader-columns")
                    }
                    if model.navigator?.presentation.scroll != true {
                        Toggle("点按边缘翻页", isOn: $edgeTurns)
                            .accessibilityIdentifier("epub-reader-edge-turns")
                    }
                }
                .listRowBackground(PocketTheme.paper)
                Section("外观") {
                    Picker("页面背景", selection: $theme) {
                        ForEach(PocketEPUBTheme.allCases) { choice in Text(choice.title).tag(choice) }
                    }
                    .accessibilityIdentifier("epub-reader-theme")
                    VStack(alignment: .leading, spacing: PocketSpacing.xs) {
                        LabeledContent("页面亮度", value: brightness.formatted(.percent.precision(.fractionLength(0))))
                        Slider(value: $brightness, in: 0.35...1) { Text("页面亮度") }
                            .accessibilityIdentifier("epub-reader-brightness")
                    }
                    Toggle("阅读辅助线", isOn: $focusLineEnabled)
                        .accessibilityIdentifier("epub-reader-line-guide")
                    if focusLineEnabled {
                        Slider(value: $focusLineDimming, in: 0.15...0.75) { Text("辅助线遮罩强度") }
                            .accessibilityLabel("辅助线遮罩强度")
                            .accessibilityIdentifier("epub-reader-line-guide-dimming")
                    }
                }
                .listRowBackground(PocketTheme.paper)
                Section {
                    Button("恢复默认设置", action: resetPreferences)
                        .accessibilityIdentifier("epub-reader-reset")
                }
                .listRowBackground(PocketTheme.paper)
            }
            .scrollContentBackground(.hidden)
            .background(PocketTheme.canvas)
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { panel = nil } } }
        }
        .tint(PocketTheme.accent)
        .accessibilityIdentifier("epub-reader-settings-sheet")
    }

    private func spacingStepper(_ label: LocalizedStringKey, value: Binding<Double>, identifier: String) -> some View {
        Stepper(value: value, in: 0...0.2, step: 0.05) {
            LabeledContent {
                Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
            } label: {
                Text(label)
            }
        }
        .accessibilityIdentifier(identifier)
    }

    private func resetPreferences() {
        fontScale = 1
        font = .book
        lineSpacing = .standard
        margins = .standard
        columns = .automatic
        justified = false
        fontWeight = .standard
        letterSpacing = 0
        wordSpacing = 0
        scrolls = false
        theme = .system
        edgeTurns = true
        brightness = 1
        focusLineEnabled = false
        focusLineDimming = 0.42
        focusLinePosition = 0.44
    }
}

private enum PocketEPUBTheme: String, CaseIterable, Identifiable {
    case system, paper, dark
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .system: "跟随系统"
        case .paper: "米白"
        case .dark: "深色"
        }
    }
}

private enum PocketEPUBFont: String, CaseIterable, Identifiable {
    case book, serif, sansSerif, georgia
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .book: "默认"
        case .serif: "衬线"
        case .sansSerif: "无衬线"
        case .georgia: "Georgia"
        }
    }

    var value: FontFamily? {
        switch self {
        case .book: nil
        case .serif: .serif
        case .sansSerif: .sansSerif
        case .georgia: .georgia
        }
    }
}

private enum PocketEPUBSpacing: String, CaseIterable, Identifiable {
    case compact, standard, wide
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .compact: "紧凑"
        case .standard: "标准"
        case .wide: "宽松"
        }
    }

    var leading: Double {
        switch self {
        case .compact: 1.35
        case .standard: 1.6
        case .wide: 1.9
        }
    }

    var inset: Double {
        switch self {
        case .compact: 0.7
        case .standard: 1.2
        case .wide: 1.75
        }
    }
}

private enum PocketEPUBWeight: String, CaseIterable, Identifiable {
    case standard, medium, bold
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .standard: "标准"
        case .medium: "中等"
        case .bold: "粗体"
        }
    }

    var value: Double? {
        switch self {
        case .standard: nil
        case .medium: 1.25
        case .bold: 1.75
        }
    }
}

private enum PocketEPUBColumns: String, CaseIterable, Identifiable {
    case automatic, single, double
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .automatic: "自动"
        case .single: "单栏"
        case .double: "双栏"
        }
    }

    var value: ColumnCount {
        switch self {
        case .automatic: .auto
        case .single: .one
        case .double: .two
        }
    }
}

private enum PocketEPUBSelectionAction {
    case highlight, underline, note, search
}

private struct PocketEPUBNavigatorView: UIViewControllerRepresentable {
    let navigator: EPUBNavigatorViewController
    let onSelection: (PocketEPUBSelectionAction, Locator) -> Void

    func makeUIViewController(context: Context) -> PocketEPUBHostController {
        PocketEPUBHostController(navigator: navigator, onSelection: onSelection)
    }

    func updateUIViewController(_ uiViewController: PocketEPUBHostController, context: Context) {
        uiViewController.onSelection = onSelection
    }
}

private final class PocketEPUBHostController: UIViewController {
    let navigator: EPUBNavigatorViewController
    var onSelection: (PocketEPUBSelectionAction, Locator) -> Void

    init(navigator: EPUBNavigatorViewController, onSelection: @escaping (PocketEPUBSelectionAction, Locator) -> Void) {
        self.navigator = navigator
        self.onSelection = onSelection
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let content = navigator.view else { return }
        addChild(navigator)
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: view.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        navigator.didMove(toParent: self)
    }

    @objc func highlightSelection() { use(.highlight) }
    @objc func underlineSelection() { use(.underline) }
    @objc func addSelectionNote() { use(.note) }
    @objc func searchSelection() { use(.search) }

    private func use(_ action: PocketEPUBSelectionAction) {
        guard let locator = navigator.currentSelection?.locator else { return }
        navigator.clearSelection()
        onSelection(action, locator)
    }
}

private struct PocketEPUBContentsRow: Identifiable {
    let id: Int
    let link: EPUBLink
    let depth: Int

    static func rows(_ links: [EPUBLink]) -> [Self] {
        var rows: [Self] = []
        func appendLinks(_ links: [EPUBLink], depth: Int) {
            for link in links {
                rows.append(Self(id: rows.count, link: link, depth: depth))
                appendLinks(link.children, depth: depth + 1)
            }
        }
        appendLinks(links, depth: 0)
        return rows
    }
}

@MainActor @Observable
private final class PocketEPUBReaderModel: EPUBNavigatorDelegate {
    private(set) var navigator: EPUBNavigatorViewController?
    private(set) var contents: [PocketEPUBContentsRow] = []
    private(set) var error: String?
    private(set) var progress: Double?
    private(set) var controlsVisible = true
    private(set) var reflowable = true
    private(set) var verticalText = false
    private(set) var supportsTextAlignment = true
    private(set) var supportsTextSpacing = true
    private(set) var canJump = false
    private(set) var bookmarks: [PocketEPUBBookmark] = []
    private(set) var annotations: [PocketEPUBAnnotation] = []
    private(set) var searching = false
    private(set) var searchFailed = false
    private(set) var searchResults: [PocketEPUBSearchHit] = []
    private var currentBookmarkLocation: KomgaEPUBLocator?
    private var lastJump: Jump?
    var onProgressChange: (Double) -> Void = { _ in }
    var edgeTurns = true
    var reduceMotion = false

    private struct Jump {
        let origin: Locator
        let destination: Locator
        var atDestination = true
    }

    var canBookmark: Bool { currentBookmarkLocation != nil && bookmarkStore != nil }
    var isCurrentBookmarked: Bool {
        guard let currentBookmarkLocation else { return false }
        return bookmarks.contains { sameBookmarkLocation($0.locator, currentBookmarkLocation) }
    }
    var jumpLabel: LocalizedStringKey? {
        lastJump.map { $0.atDestination ? "返回原位置" : "回到跳转位置" }
    }

    @ObservationIgnored private var access: KomgaEPUBAccess?
    @ObservationIgnored private var device: KomgaEPUBDevice?
    @ObservationIgnored private var locationKey: String?
    @ObservationIgnored private var lastLocation: KomgaEPUBLocator?
    @ObservationIgnored private var initialResource: AnyURL?
    @ObservationIgnored private var requestedPreferences: EPUBPreferences?
    @ObservationIgnored private var reflowStarted: ContinuousClock.Instant?
    @ObservationIgnored private var pending: KomgaEPUBProgression?
    @ObservationIgnored private var saveDelay: Task<Void, Never>?
    @ObservationIgnored private var writing = false
    @ObservationIgnored private var flushRequested = false
    @ObservationIgnored private var bookmarkStore: PocketEPUBBookmarkStore?
    @ObservationIgnored private var annotationStore: PocketEPUBAnnotationStore?
    @ObservationIgnored private var searchID = UUID()
    @ObservationIgnored private var jumping = false

    func open(access: KomgaEPUBAccess, bookID: String, deviceID: String, preferences: EPUBPreferences) async {
        error = nil
        navigator = nil
        controlsVisible = true
        contents = []
        lastJump = nil
        currentBookmarkLocation = nil
        canJump = false
        bookmarkStore = .init(scope: access.scope, bookID: bookID)
        annotationStore = .init(scope: access.scope, bookID: bookID)
        bookmarks = bookmarkStore?.load() ?? []
        annotations = annotationStore?.load() ?? []
        requestedPreferences = preferences
        self.access = access
        device = .init(id: deviceID, name: UIDevice.current.model)
        let storageComponents = [access.scope.server.absoluteString, access.scope.accountID, bookID]
        let key = "reader.epub.location." + Data(storageComponents.joined(separator: "\u{0}").utf8).base64EncodedString()
        locationKey = key
        let local = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(KomgaEPUBProgression.self, from: $0) }

        do {
            async let remotePosition = Self.existingProgress(access)
            async let remotePositions = try? access.positions()
            let (data, _) = try await access.data(for: access.manifestURL)
            let manifest = try PocketEPUBPublication.manifest(data, access: access)
            let remoteResult = await remotePosition
            let remote = try? remoteResult.get()
            let restore = [local, remote].compactMap { $0 }.max { $0.modified < $1.modified }
            let positions = await remotePositions ?? []
            let publication = PocketEPUBPublication.open(manifest: manifest, positions: positions, access: access)
            let first = restore.flatMap { PocketEPUBPublication.navigatorLocator($0.locator, in: manifest, access: access) }
            try Task.checkCancellation()

            let reader = try EPUBNavigatorViewController(
                publication: publication, initialLocation: first,
                config: .init(preferences: requestedPreferences ?? preferences,
                              editingActions: EditingAction.defaultActions + [
                                  EditingAction(title: "高亮", action: #selector(PocketEPUBHostController.highlightSelection)),
                                  EditingAction(title: "下划线", action: #selector(PocketEPUBHostController.underlineSelection)),
                                  EditingAction(title: "写笔记", action: #selector(PocketEPUBHostController.addSelectionNote)),
                                  EditingAction(title: "在书中搜索", action: #selector(PocketEPUBHostController.searchSelection)),
                              ],
                              contentInset: [.compact: (top: 60, bottom: 92), .regular: (top: 64, bottom: 94)],
                              preloadPreviousPositionCount: 1, preloadNextPositionCount: 2)
            )
            lastLocation = nil
            initialResource = (first?.href ?? manifest.readingOrder.first?.url())?.removingFragment().normalized
            reflowStarted = nil
            progress = first?.locations.totalProgression
            canJump = positions.contains { PocketEPUBPublication.fraction($0.locations.totalProgression) != nil }
            reflowable = manifest.metadata.layout != .fixed
            updateCapabilities(reader, using: requestedPreferences ?? preferences)
            contents = PocketEPUBContentsRow.rows(manifest.tableOfContents.isEmpty ? manifest.readingOrder : manifest.tableOfContents)
            reader.delegate = self
            navigator = reader
            refreshAnnotations()
            if let local, first != nil, local.modified == restore?.modified,
               case .success(let serverProgression) = remoteResult,
               local.modified > (serverProgression?.modified ?? .distantPast) {
                pending = local
                scheduleSave()
            }
        } catch where !(error is CancellationError) && !Task.isCancelled {
            self.error = "请检查 Komga 连接后重试。"
        } catch {}
    }

    private nonisolated static func existingProgress(_ access: KomgaEPUBAccess) async -> Result<KomgaEPUBProgression?, any Error> {
        do { return .success(try await access.progression()) }
        catch { return .failure(error) }
    }

    func open(_ link: EPUBLink, animated: Bool) async {
        guard let destination = await navigator?.publication.locate(link) else { return }
        await open(destination, animated: animated)
    }

    func open(_ bookmark: PocketEPUBBookmark, animated: Bool) async {
        guard let reader = navigator, let access,
              let destination = bookmark.nativeLocator ?? PocketEPUBPublication.navigatorLocator(bookmark.locator, in: reader.publication.manifest, access: access) else { return }
        await open(destination, animated: animated)
    }

    func open(_ annotation: PocketEPUBAnnotation, animated: Bool) async {
        guard let destination = annotation.locator else { return }
        await open(destination, animated: animated)
    }

    func open(_ location: Locator, animated: Bool) async {
        guard let navigator, !jumping else { return }
        jumping = true
        defer { jumping = false }
        let origin = navigator.currentLocation
        guard await navigator.go(to: location, options: .init(animated: animated)), let origin, origin != location else { return }
        lastJump = Jump(origin: origin, destination: location)
    }

    func jump(to fraction: Double, animated: Bool) async {
        guard canJump, let navigator,
              let location = await navigator.publication.locate(progression: fraction) else { return }
        await open(location, animated: animated)
    }

    func returnFromJump(animated: Bool) async {
        guard let navigator, var jump = lastJump, !jumping else { return }
        jumping = true
        defer { jumping = false }
        let location = jump.atDestination ? jump.origin : jump.destination
        guard await navigator.go(to: location, options: .init(animated: animated)) else { return }
        jump.atDestination.toggle()
        lastJump = jump
    }

    func toggleBookmark() -> Bool {
        guard let bookmarkStore, let location = currentBookmarkLocation else { return false }
        var stored = bookmarkStore.load()
        if let index = stored.firstIndex(where: { sameBookmarkLocation($0.locator, location) }) {
            stored.remove(at: index)
        } else {
            stored.insert(PocketEPUBBookmark(locator: location, nativeLocator: navigator?.currentLocation), at: 0)
        }
        bookmarkStore.save(stored)
        bookmarks = stored
        return true
    }

    func removeBookmark(_ bookmark: PocketEPUBBookmark) {
        guard let bookmarkStore else { return }
        let stored = bookmarkStore.load().filter { $0.id != bookmark.id }
        bookmarkStore.save(stored)
        bookmarks = stored
    }

    private func sameBookmarkLocation(_ lhs: KomgaEPUBLocator, _ rhs: KomgaEPUBLocator) -> Bool {
        guard lhs.href == rhs.href else { return false }
        return abs((lhs.locations.progression ?? 0) - (rhs.locations.progression ?? 0)) < 0.01
    }

    func annotate(_ location: Locator, style: PocketEPUBAnnotationStyle? = nil) -> PocketEPUBAnnotation? {
        guard let annotationStore, let annotation = PocketEPUBAnnotation(locator: location, style: style) else { return nil }
        var stored = annotationStore.load()
        let selected: PocketEPUBAnnotation
        if let index = stored.firstIndex(where: { $0.locator == location }) {
            if let style { stored[index].style = style }
            selected = stored[index]
        } else {
            stored.insert(annotation, at: 0)
            selected = annotation
        }
        annotationStore.save(stored)
        annotations = stored
        refreshAnnotations()
        return selected
    }

    func updateNote(_ text: String, in annotation: PocketEPUBAnnotation) {
        guard let annotationStore else { return }
        var stored = annotationStore.load()
        guard let index = stored.firstIndex(where: { $0.id == annotation.id }) else { return }
        stored[index].note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        annotationStore.save(stored)
        annotations = stored
    }

    func removeAnnotation(_ annotation: PocketEPUBAnnotation) {
        guard let annotationStore else { return }
        let stored = annotationStore.load().filter { $0.id != annotation.id }
        annotationStore.save(stored)
        annotations = stored
        refreshAnnotations()
    }

    private func refreshAnnotations() {
        let accent = UIColor(PocketTheme.fixedColor(PocketTheme.accentLightHex))
        let decorations = annotations.compactMap { item -> Decoration? in
            guard let location = item.locator else { return nil }
            let style: Decoration.Style = item.style == .underline
                ? .underline(tint: accent)
                : .highlight(tint: accent.withAlphaComponent(0.36))
            return Decoration(id: item.id.uuidString, locator: location, style: style)
        }
        navigator?.apply(decorations: decorations, in: "epub-annotations")
    }

    func search(_ text: String) async {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = UUID()
        searchID = request
        searchResults = []
        searchFailed = false
        guard !query.isEmpty, let publication = navigator?.publication else {
            searching = false
            return
        }
        searching = true
        defer { if searchID == request { searching = false } }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let results = try await PocketEPUBTextSearch.search(query, in: publication)
            guard !Task.isCancelled, searchID == request else { return }
            searchResults = results
        } catch where !Task.isCancelled && searchID == request {
            searchFailed = true
        } catch {}
    }

    func turn(forward: Bool, animated: Bool) async {
        if forward { _ = await navigator?.goForward(options: .init(animated: animated)) }
        else { _ = await navigator?.goBackward(options: .init(animated: animated)) }
    }

    func submitPreferences(_ preferences: EPUBPreferences) {
        requestedPreferences = preferences
        guard let navigator else { return }
        reflowStarted = .now
        navigator.submitPreferences(preferences)
        updateCapabilities(navigator, using: preferences)
    }

    private func updateCapabilities(_ navigator: EPUBNavigatorViewController, using preferences: EPUBPreferences) {
        verticalText = navigator.settings.verticalText
        let editor = navigator.editor(of: preferences)
        supportsTextAlignment = editor.textAlign.isEffective
        supportsTextSpacing = editor.letterSpacing.isEffective && editor.wordSpacing.isEffective
    }

    func navigator(_ navigator: any VisualNavigator, didTapAt point: CGPoint) {
        guard let reader = self.navigator, reader.currentSelection == nil,
              let view = reader.viewIfLoaded, view.bounds.width > 0 else { return }
        let position = point.x / view.bounds.width
        if (0.25...0.75).contains(position) {
            controlsVisible.toggle()
        } else if edgeTurns && !reader.presentation.scroll && (position < 0.20 || position > 0.80) {
            let tappedLeft = position < 0.20
            let forward = reader.presentation.readingProgression == .rtl ? tappedLeft : !tappedLeft
            let animated = !reduceMotion
            Task {
                if forward {
                    await reader.goForward(options: .init(animated: animated))
                } else {
                    await reader.goBackward(options: .init(animated: animated))
                }
            }
        }
    }

    func navigator(_ navigator: any Navigator, presentError error: NavigatorError) {
        self.error = "这本电子书的内容暂时无法显示。"
    }

    func navigator(_ navigator: any Navigator, didFailToLoadResourceAt href: RelativeURL, withError error: ReadError) {
        let visible = navigator.currentLocation?.href.removingFragment().normalized ?? initialResource
        guard visible == href.anyURL.removingFragment().normalized else { return }
        self.error = "当前章节加载失败，请检查网络后重试。"
    }

    func navigator(_ navigator: any Navigator, locationDidChange locator: Locator) {
        guard let access, let device,
              let href = PocketEPUBPublication.relativePath(locator.href.removingFragment().string, access: access),
              let section = PocketEPUBPublication.fraction(locator.locations.progression) else { return }

        let total = PocketEPUBPublication.fraction(locator.locations.totalProgression)
        let location = KomgaEPUBLocator(
            href: href, type: locator.mediaType.string, title: locator.title,
            locations: .init(fragments: locator.locations.fragments, position: locator.locations.position,
                             progression: section, totalProgression: total)
        )
        currentBookmarkLocation = location
        if let total { progress = total }
        guard let previous = lastLocation else {
            lastLocation = location
            return
        }
        let movement = abs((previous.locations.progression ?? 0) - section)
        if previous.href == href {
            if let reflowStarted, reflowStarted.duration(to: .now) < .seconds(1), movement < 0.03 {
                lastLocation = location
                return
            }
            guard movement >= 0.001 else { return }
        }
        lastLocation = location
        let checkpoint = KomgaEPUBProgression(modified: .now, device: device, locator: location)
        storeLocal(checkpoint)
        if let total { onProgressChange(total) }
        pending = checkpoint
        scheduleSave()
    }

    func flushProgress() {
        saveDelay?.cancel()
        saveDelay = nil
        flushRequested = true
        saveProgress()
    }

    private func storeLocal(_ progression: KomgaEPUBProgression) {
        guard let locationKey, let data = try? JSONEncoder().encode(progression) else { return }
        UserDefaults.standard.set(data, forKey: locationKey)
    }

    private func scheduleSave() {
        guard pending != nil, saveDelay == nil, !writing else { return }
        saveDelay = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self else { return }
            saveDelay = nil
            saveProgress()
        }
    }

    private func saveProgress() {
        guard !writing, let access, let payload = pending else { return }
        pending = nil
        flushRequested = false
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PocketEPUBReadOnly") { return }
        #endif
        writing = true
        Task {
            var failed = false
            do {
                try await access.saveProgression(payload)
            } catch KomgaEPUBError.progressConflict {
                if let remote = try? await access.progression(), remote.modified >= payload.modified, pending == nil {
                    storeLocal(remote)
                }
            } catch {
                pending = pending ?? payload
                failed = true
            }
            writing = false
            if !failed {
                if flushRequested { saveProgress() }
                else { scheduleSave() }
            }
        }
    }
}

private enum PocketEPUBPublication {
    enum Error: Swift.Error { case invalidManifest }

    static func manifest(_ data: Data, access: KomgaEPUBAccess) throws -> Manifest {
        var manifest = try Manifest(jsonData: data)
        guard manifest.conforms(to: .epub) else { throw Error.invalidManifest }
        let readingOrder = manifest.readingOrder.compactMap { link($0, access: access) }
        guard readingOrder.count == manifest.readingOrder.count else { throw Error.invalidManifest }
        let contents = manifest.tableOfContents.compactMap { link($0, access: access) }
        manifest.links = []
        manifest.readingOrder = readingOrder
        manifest.resources = manifest.resources.compactMap { link($0, access: access) }
        manifest.subcollections = [:]
        manifest.tableOfContents = contents
        return manifest
    }

    static func open(manifest: Manifest, positions: [KomgaEPUBLocator], access: KomgaEPUBAccess) -> Publication {
        let readingOrder = manifest.readingOrder.map { $0.url().removingFragment().normalized }
        let readingURLs = Set(readingOrder)
        let locators = positions.compactMap { navigatorLocator($0, in: readingURLs, access: access) }
        let groups = Dictionary(grouping: locators) { $0.href.removingFragment().normalized }
        let positionsByReadingOrder = readingOrder.map { groups[$0] ?? [] }
        return Publication(manifest: manifest, container: PocketEPUBContainer(access: access), servicesBuilder: .init(setup: {
            if !locators.isEmpty {
                $0.setPositionsServiceFactory(InMemoryPositionsService.makeFactory(positionsByReadingOrder: positionsByReadingOrder))
            }
            $0.setContentServiceFactory(DefaultContentService.makeFactory(resourceContentIteratorFactories: [HTMLResourceContentIterator.Factory()]))
            $0.setSearchServiceFactory(ContentSearchService.makeFactory())
        }))
    }

    static func navigatorLocator(_ locator: KomgaEPUBLocator, in manifest: Manifest, access: KomgaEPUBAccess) -> Locator? {
        navigatorLocator(locator, in: Set(manifest.readingOrder.map { $0.url().removingFragment().normalized }), access: access)
    }

    private static func navigatorLocator(_ locator: KomgaEPUBLocator, in readingOrder: Set<AnyURL>, access: KomgaEPUBAccess) -> Locator? {
        guard let path = relativePath(locator.href, access: access), let href = AnyURL(string: path),
              let mediaType = MediaType(locator.type),
              readingOrder.contains(href.removingFragment().normalized) else { return nil }
        return Locator(href: href, mediaType: mediaType, title: locator.title,
                       locations: .init(fragments: locator.locations.fragments ?? [],
                                        progression: fraction(locator.locations.progression),
                                        totalProgression: fraction(locator.locations.totalProgression),
                                        position: locator.locations.position))
    }

    static func relativePath(_ href: String, access: KomgaEPUBAccess) -> String? {
        guard !href.isEmpty else { return nil }
        if let absolute = URL(string: href), absolute.scheme != nil || href.hasPrefix("/") {
            let resolved = URL(string: href, relativeTo: access.resourceRoot)?.absoluteURL ?? absolute
            return access.relativeResource(for: resolved)
        }
        return access.resourceURL(for: href).flatMap { access.relativeResource(for: $0) }
    }

    static func fraction(_ value: Double?) -> Double? {
        value.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
    }

    private static func link(_ link: EPUBLink, access: KomgaEPUBAccess) -> EPUBLink? {
        guard !link.templated, let href = relativePath(link.href, access: access) else { return nil }
        var result = link
        result.href = href
        result.children = link.children.compactMap { Self.link($0, access: access) }
        result.alternates = link.alternates.compactMap { Self.link($0, access: access) }
        return result
    }
}

private struct PocketEPUBContainer: Container {
    let access: KomgaEPUBAccess
    let sourceURL: (any AbsoluteURL)? = nil
    let entries: Set<AnyURL> = []

    subscript(url: any URLConvertible) -> (any Resource)? {
        let path = url.anyURL.removingFragment().string
        guard let endpoint = access.resourceURL(for: path) else { return nil }
        let access = access
        return DataResource {
            do { return .success(try await access.data(for: endpoint).0) }
            catch { return .failure(ReadError.wrap(error) ?? .unsupportedOperation(error)) }
        }
    }
}
