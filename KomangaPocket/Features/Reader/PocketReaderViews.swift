import Combine
import SwiftUI
import UIKit

enum PocketReaderMode: String, CaseIterable, Identifiable, Hashable {
    case single
    case spread
    case vertical

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .single: "单页"
        case .spread: "双页"
        case .vertical: "连续滚动"
        }
    }

    func pages(containing page: Int, total: Int) -> [Int] {
        guard self == .spread, page > 1 else { return [page] }
        let first = page - page % 2
        return first < total ? [first, first + 1] : [first]
    }
}

enum PocketReaderFit: String, CaseIterable, Identifiable {
    case automatic
    case original
    case width
    case height

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .automatic: "显示整页"
        case .original: "原始比例（不放大）"
        case .width: "适应宽度"
        case .height: "适应高度"
        }
    }
}

private enum PocketReaderBackground: String, CaseIterable, Identifiable {
    case black
    case dark
    case light

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .black: "纯黑"
        case .dark: "深灰"
        case .light: "奶油白"
        }
    }

    var scheme: ColorScheme { self == .light ? .light : .dark }

    var paper: Color {
        switch self {
        case .black: .black
        case .dark: PocketTheme.readerBackground
        case .light: Color(red: 0.98, green: 0.97, blue: 0.93)
        }
    }

    var ink: Color { self == .light ? .init(red: 0.15, green: 0.13, blue: 0.12) : PocketTheme.readerInk }
    var secondaryInk: Color { ink.opacity(0.75) }
}

struct PocketMangaReader: View {
    let mangaTitle: String
    let chapter: PocketChapter
    let isDemo: Bool
    let loadPage: @MainActor (Int) async throws -> PocketArtwork
    let onClose: () -> Void
    let onSuspend: @MainActor () -> Void
    let onPageRead: @MainActor (Int, Bool) -> Void
    let syncStatus: String?
    let onPreviousChapter: (() -> Void)?
    let onNextChapter: (() -> Void)?
    let isBookmarked: ((Int) -> Bool)?
    let onToggleBookmark: ((Int) -> Void)?
    let onPageVisible: ((Int) -> Void)?

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    private static let modePreferenceKey = "pocket.reader.presentation"

    @AppStorage("pocket.reader.presentation") private var storedMode = PocketReaderMode.single.rawValue
    @AppStorage("pocket.reader.fit") private var storedFit = PocketReaderFit.automatic.rawValue
    @AppStorage("pocket.reader.zoomEnabled") private var allowsZoom = true
    @AppStorage("pocket.reader.background") private var storedBackground = PocketReaderBackground.dark.rawValue
    @AppStorage("pocket.reader.brightness") private var brightness = 1.0
    @AppStorage("pocket.reader.rightToLeft") private var isRightToLeft = true
    @AppStorage(PocketReaderTurnGesture.storageKey) private var turnGesture = PocketReaderTurnGesture.swipe
    @AppStorage("pocket.reader.swipeDirection") private var storedSwipeDirection = PocketReaderTurnDirection.following.rawValue
    @AppStorage("pocket.reader.edgeTapDirection") private var storedEdgeDirection = PocketReaderTurnDirection.following.rawValue
    @AppStorage(PocketReaderTapWidth.storageKey) private var configuredEdgeTapWidth = PocketReaderTapWidth.narrow
    @AppStorage("pocket.reader.progressDirection") private var storedProgressDirection = PocketReaderProgressDirection.leftToRight.rawValue
    @AppStorage(PocketReadAhead.storageKey) private var readAheadPages = PocketReadAhead.standard.rawValue
    @State private var mode: PocketReaderMode
    @State private var pageNumber: Int
    @State private var progressPreviewPage: Int?
    @State private var verticalJump: PocketReaderJump
    @State private var revision = 0
    @State private var pageState: PageState = .loading
    @State private var imageCache = PocketReaderImageCache()
    @State private var swipePreviewImages: [Int: UIImage] = [:]
    @State private var controlsRequested = false
    @State private var settingsPresented = false
    @State private var visiblePage: Int?
    @State private var latestVisiblePage: Int?
    @State private var lastReportedPage: Int?
    @State private var markedComplete = false
    @State private var isClosing = false

    private struct PageRequest: Hashable {
        let pages: [Int]
        let revision: Int
        let mode: PocketReaderMode
    }

    private struct SwipePreviewRequest: Hashable {
        let anchor: PageRequest
        let pages: [Int]
    }

    private enum PageState {
        case loading
        case ready(PageRequest, [UIImage])
        case failed(PageRequest, PocketPageFailure)
    }

    init(
        mangaTitle: String,
        chapter: PocketChapter,
        isDemo: Bool,
        loadPage: @escaping @MainActor (Int) async throws -> PocketArtwork,
        onClose: @escaping () -> Void,
        onSuspend: @escaping @MainActor () -> Void = {},
        onPageRead: @escaping @MainActor (Int, Bool) -> Void = { _, _ in },
        syncStatus: String? = nil,
        onPreviousChapter: (() -> Void)? = nil,
        onNextChapter: (() -> Void)? = nil,
        isBookmarked: ((Int) -> Bool)? = nil,
        onToggleBookmark: ((Int) -> Void)? = nil,
        onPageVisible: ((Int) -> Void)? = nil
    ) {
        self.mangaTitle = mangaTitle
        self.chapter = chapter
        self.isDemo = isDemo
        self.loadPage = loadPage
        self.onClose = onClose
        self.onSuspend = onSuspend
        self.onPageRead = onPageRead
        self.syncStatus = syncStatus
        self.onPreviousChapter = onPreviousChapter
        self.onNextChapter = onNextChapter
        self.isBookmarked = isBookmarked
        self.onToggleBookmark = onToggleBookmark
        self.onPageVisible = onPageVisible
        let startingMode = UserDefaults.standard.string(forKey: Self.modePreferenceKey) ?? ""
        _mode = State(initialValue: PocketReaderMode(rawValue: startingMode) ?? .single)
        let initialPage = max(1, min(chapter.currentPage ?? 1, chapter.pageCount))
        _pageNumber = State(initialValue: initialPage)
        _verticalJump = State(initialValue: PocketReaderJump(page: initialPage, revision: 0))
        #if DEBUG
        if isDemo && ProcessInfo.processInfo.arguments.contains("--pocket-reader-settings") {
            _settingsPresented = State(initialValue: true)
            _controlsRequested = State(initialValue: true)
        }
        #endif
    }

    private var request: PageRequest {
        PageRequest(pages: mode.pages(containing: pageNumber, total: chapter.pageCount), revision: revision, mode: mode)
    }

    private var swipePreviewRequest: SwipePreviewRequest? {
        guard turnGesture == .swipe, mode != .vertical, chapter.pageCount > 0, readAheadPages > 0,
              loadedImages(for: request) != nil else { return nil }
        let index = readingIndex(for: pageNumber)
        let neighbors = mode == .spread ? [index + 1, index - 1] : [index + 1, index - 1, index + 2, index - 2]
        let pages = neighbors.filter {
            (0..<horizontalCount).contains($0)
        }.flatMap {
            mode.pages(containing: pageNumber(at: $0), total: chapter.pageCount)
        }
        return SwipePreviewRequest(anchor: request, pages: pages)
    }

    private var fit: PocketReaderFit { PocketReaderFit(rawValue: storedFit) ?? .automatic }

    private var edgeTapWidth: PocketReaderTapWidth { turnGesture == .tap ? configuredEdgeTapWidth : .narrow }

    private var background: PocketReaderBackground { PocketReaderBackground(rawValue: storedBackground) ?? .dark }

    private var progressDirection: PocketReaderProgressDirection {
        PocketReaderProgressDirection(rawValue: storedProgressDirection) ?? .leftToRight
    }

    private var pageFailure: PocketPageFailure? {
        guard mode != .vertical, case let .failed(failedRequest, failure) = pageState, failedRequest == request else {
            return nil
        }
        return failure
    }

    private var controlsVisible: Bool {
        controlsRequested || voiceOverEnabled || pageFailure != nil || chapter.pageCount < 1
    }

    private var canMarkComplete: Bool {
        !chapter.isRead && !markedComplete && chapter.pageCount > 0 && visiblePage == chapter.pageCount
    }

    private var leftOffset: Int { isRightToLeft ? 1 : -1 }
    private var bookmarkPage: Int { visiblePage ?? pageNumber }

    var body: some View {
        let currentRequest = request
        let currentVisible = scenePhase == .active ? visiblePage : nil
        let previewRequest = swipePreviewRequest

        ZStack {
            background.paper.ignoresSafeArea()
                .animation(reduceMotion ? nil : PocketMotion.reveal, value: background)

            pageContent(request: currentRequest)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    Color.black.opacity(1 - brightness)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                // Keep the reader viewport fixed when the status bar changes the safe area.
                .ignoresSafeArea(.container, edges: .vertical)
        }
        .overlay { readerChrome }
        .preferredColorScheme(background.scheme)
        .statusBarHidden(!controlsVisible)
        .persistentSystemOverlays(controlsVisible ? .visible : .hidden)
        .task(id: currentRequest) {
            if currentRequest.mode != .vertical { await fetchPages(currentRequest) }
        }
        .task(id: previewRequest, priority: .utility) {
            guard !Task.isCancelled else { return }
            guard let previewRequest else {
                if !swipePreviewImages.isEmpty { swipePreviewImages.removeAll() }
                return
            }
            await prepareSwipePreview(previewRequest)
        }
        .task(id: currentVisible) {
            guard let currentVisible else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, !isClosing, scenePhase == .active, currentVisible == visiblePage else { return }
            reportVisiblePage(currentVisible)
        }
        .onChange(of: scenePhase) { previous, current in
            guard !isClosing else { return }
            if current == .active {
                if let visiblePage { latestVisiblePage = visiblePage }
                return
            }
            guard previous == .active else { return }
            reportLatestVisiblePage()
            onSuspend()
        }
        .onChange(of: storedMode) { _, value in
            changeMode(PocketReaderMode(rawValue: value) ?? .single)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            swipePreviewImages.removeAll()
            imageCache.trimForMemoryPressure()
        }
        .sheet(isPresented: $settingsPresented) {
            readerSettings
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .accessibilityAction(.escape) { leaveChapter(using: onClose) }
    }

    @ViewBuilder
    private func pageContent(request: PageRequest) -> some View {
        if chapter.pageCount < 1 {
            Text("此章节暂无可读页面")
                .foregroundStyle(background.ink)
        } else if mode == .vertical {
            let jump = verticalJump
            PocketVerticalReader(
                pageCount: chapter.pageCount,
                jump: jump,
                fit: fit,
                allowsZoom: allowsZoom,
                ink: background.ink,
                cachedImage: { imageCache.image(for: $0) },
                loadImage: loadImage,
                onTap: { controlsRequested.toggle() },
                onVisible: { handleVerticalPage($0, for: jump) }
            )
        } else {
            let ready = loadedImages(for: request) != nil
            PocketHorizontalReader(
                index: horizontalIndex(for: readingIndex(for: pageNumber)),
                count: horizontalCount,
                images: horizontalImages(for: request),
                fit: fit,
                allowsZoom: allowsZoom,
                allowsPageSwipe: turnGesture == .swipe,
                edgeTapWidth: edgeTapWidth,
                onTap: handlePageTap,
                onSelect: selectHorizontalPage
            )
            .accessibilityElement()
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel(pageAccessibilityLabel(for: request.pages))
            .accessibilityIdentifier("manga-reader-page")
            .accessibilityHidden(!ready)
            .overlay {
                if let pageFailure {
                    PocketPageLoadError(failure: pageFailure, ink: background.ink) { revision += 1 }
                } else if !ready {
                    PocketReaderPageLoading(number: pageNumber, ink: background.ink)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: ready ? request : nil, initial: true) { _, updated in
                if let updated { setVisiblePage(updated.pages.last) }
            }
        }
    }

    private var readerChrome: some View {
        VStack(spacing: 0) {
            if controlsVisible {
                readerHeader
                    .transition(.opacity.combined(with: .offset(x: 0, y: -6)))
            }

            Spacer(minLength: 0)

            if controlsVisible && chapter.pageCount > 0 {
                pagingControls
                    .transition(.opacity.combined(with: .offset(x: 0, y: 6)))
            }
        }
        .animation(reduceMotion ? nil : PocketMotion.reveal, value: controlsVisible)
        .allowsHitTesting(controlsVisible)
        .accessibilityHidden(!controlsVisible)
    }

    private var chromePadding: CGFloat { verticalSizeClass == .compact ? PocketSpacing.xxs : PocketSpacing.xs }

    private var chromeSurface: some View { background.paper.opacity(0.96) }

    private var chromeSeparator: some View {
        Rectangle()
            .fill(background.ink.opacity(0.13))
            .frame(height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var readerHeader: some View {
        HStack(alignment: .center, spacing: PocketSpacing.xs) {
            readerButton("关闭阅读器", symbol: "chevron.backward") { leaveChapter(using: onClose) }
                .accessibilityIdentifier("manga-reader-close")

            VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                Text(mangaTitle)
                    .font(.headline)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .accessibilityAddTraits(.isHeader)
                Text(chapter.title)
                    .font(.footnote)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .foregroundStyle(background.secondaryInk)
                if let syncStatus, !syncStatus.isEmpty {
                    Text(syncStatus)
                        .font(.caption)
                        .foregroundStyle(background.secondaryInk)
                } else if isDemo {
                    Text("演示漫画")
                        .font(.caption)
                        .foregroundStyle(background.secondaryInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let onToggleBookmark, visiblePage != nil {
                let saved = isBookmarked?(bookmarkPage) == true
                readerButton(saved ? "移除书签" : "添加书签", symbol: saved ? "bookmark.fill" : "bookmark") {
                    onToggleBookmark(bookmarkPage)
                }
                .accessibilityIdentifier("manga-reader-bookmark")
            }
            readerButton("阅读设置", symbol: "slider.horizontal.3") { settingsPresented = true }
                .accessibilityIdentifier("manga-reader-settings")
        }
        .foregroundStyle(background.ink)
        .padding(.horizontal, PocketSpacing.sm)
        .padding(.vertical, chromePadding)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .background { chromeSurface.ignoresSafeArea(.container, edges: .top) }
        .overlay(alignment: .bottom) { chromeSeparator }
    }

    private var pagingControls: some View {
        VStack(spacing: PocketSpacing.xxs) {
            HStack(spacing: PocketSpacing.xs) {
                pagingButton(offset: leftOffset, symbol: "chevron.left")
                VStack(spacing: 0) {
                    Text(pageProgress)
                        .font(.callout.monospacedDigit().weight(.semibold))
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("manga-reader-page-counter")

                    if chapter.pageCount > 1 {
                        PocketReaderProgressControl(
                            page: pageNumber, previewPage: progressPreviewPage, pageCount: chapter.pageCount,
                            direction: progressDirection, ink: background.ink,
                            onPreview: { progressPreviewPage = $0 },
                            onCommit: { jump(to: $0) }
                        )
                    }
                }
                .frame(maxWidth: .infinity)
                pagingButton(offset: -leftOffset, symbol: "chevron.right")
            }

            if onPreviousChapter != nil || onNextChapter != nil || canMarkComplete {
                chapterControls
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .foregroundStyle(background.ink)
        .padding(.horizontal, PocketSpacing.md)
        .padding(.vertical, chromePadding)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .background { chromeSurface.ignoresSafeArea(.container, edges: .bottom) }
        .overlay(alignment: .top) { chromeSeparator }
    }

    private var chapterControls: some View {
        HStack(spacing: PocketSpacing.xs) {
            if let onPreviousChapter {
                chapterButton("上一章", symbol: "backward.end", identifier: "manga-reader-previous-chapter") {
                    leaveChapter(using: onPreviousChapter)
                }
            }

            Spacer(minLength: 0)

            if canMarkComplete {
                chapterButton("标为已读", symbol: "checkmark.circle", identifier: "manga-reader-complete", action: markComplete)
            }

            Spacer(minLength: 0)

            if let onNextChapter {
                chapterButton("下一章", symbol: "forward.end", identifier: "manga-reader-next-chapter") {
                    leaveChapter(using: onNextChapter)
                }
            }
        }
    }

    private func chapterButton(_ title: LocalizedStringKey, symbol: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if typeSize.isAccessibilitySize || verticalSizeClass == .compact {
                Label(title, systemImage: symbol)
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                Label(title, systemImage: symbol)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, PocketSpacing.xs)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(PocketPressStyle(scale: 0.95))
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }

    private var pageProgress: String {
        if let progressPreviewPage { return "跳到第 \(progressPreviewPage) 页" }
        if mode == .spread, let first = request.pages.first, let last = request.pages.last, first != last {
            return "\(first)–\(last) / \(chapter.pageCount)"
        }
        return "\(pageNumber) / \(chapter.pageCount)"
    }

    private var readerSettings: some View {
        NavigationStack {
            Form {
                Section("阅读方式") {
                    Picker("阅读模式", selection: $storedMode) {
                        ForEach(PocketReaderMode.allCases) { choice in Text(choice.title).tag(choice.rawValue) }
                    }
                    .accessibilityIdentifier("reader-pref-mode")

                    Picker("页面适应", selection: $storedFit) {
                        ForEach(PocketReaderFit.allCases) { choice in Text(choice.title).tag(choice.rawValue) }
                    }
                    .accessibilityIdentifier("reader-pref-fit")
                }

                Section {
                    Picker("漫画阅读方向", selection: $isRightToLeft) {
                        Text("从右向左").tag(true)
                        Text("从左向右").tag(false)
                    }
                    .accessibilityIdentifier("reader-pref-reading-direction")

                    PocketReaderTurnGestureSettings(isRightToLeft: isRightToLeft)
                } header: {
                    Text("单页与双页翻页")
                }

                Section {
                    Toggle("双指缩放", isOn: $allowsZoom)
                        .accessibilityIdentifier("reader-pref-zoom")
                } footer: {
                    Text("点击画面中央可显示或隐藏阅读工具。")
                }

                Section("外观与进度") {
                    Picker("页面背景", selection: $storedBackground) {
                        ForEach(PocketReaderBackground.allCases) { choice in Text(choice.title).tag(choice.rawValue) }
                    }
                    .accessibilityIdentifier("reader-pref-background")

                    brightnessSetting

                    Picker("进度条页码增大方向", selection: $storedProgressDirection) {
                        Text("从左向右递增").tag(PocketReaderProgressDirection.leftToRight.rawValue)
                        Text("从右向左递增").tag(PocketReaderProgressDirection.rightToLeft.rawValue)
                    }
                    .accessibilityIdentifier("reader-pref-progress-direction")
                }

                Section("加载") {
                    Picker("提前加载", selection: $readAheadPages) {
                        ForEach(PocketReadAhead.allCases, id: \.rawValue) { option in
                            Text(option.rawValue == 0 ? "关闭" : "\(option.rawValue) 页").tag(option.rawValue)
                        }
                    }
                    .accessibilityIdentifier("reader-pref-read-ahead")
                }

                if let isBookmarked, chapter.pageCount > 0 {
                    let savedPages = (1...chapter.pageCount).filter(isBookmarked)
                    if !savedPages.isEmpty {
                        Section("本章书签") {
                            ForEach(savedPages, id: \.self) { page in
                                Button {
                                    settingsPresented = false
                                    jump(to: page)
                                } label: {
                                    Label("第 \(page) 页", systemImage: "bookmark")
                                }
                            }
                        }
                    }
                }
            }
            .pickerStyle(.menu)
            .scrollContentBackground(.hidden)
            .background(PocketTheme.canvas)
            .tint(PocketTheme.accent)
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { settingsPresented = false }
                        .accessibilityIdentifier("reader-settings-done")
                }
            }
        }
    }

    private var brightnessSetting: some View {
        let percent = Int((brightness * 100).rounded())

        return VStack(alignment: .leading, spacing: PocketSpacing.xs) {
            HStack {
                Text("页图亮度")
                Spacer(minLength: PocketSpacing.xs)
                Text("\(percent)%")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(PocketTheme.secondaryInk)
            }
            .accessibilityHidden(true)

            Slider(value: $brightness, in: 0.35...1) {
                Text("页图亮度")
            } minimumValueLabel: {
                Image(systemName: "sun.min").accessibilityHidden(true)
            } maximumValueLabel: {
                Image(systemName: "sun.max").accessibilityHidden(true)
            }
            .accessibilityValue("\(percent)%")
            .accessibilityIdentifier("reader-pref-brightness")
        }
    }

    private func readerButton(_ label: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PocketPressStyle(scale: 0.95))
        .accessibilityLabel(label)
    }

    private func pagingButton(offset: Int, symbol: String) -> some View {
        let target = pageTurnTarget(offset)
        let available = (1...max(1, chapter.pageCount)).contains(target)
        let title: LocalizedStringKey = offset < 0 ? "上一页" : "下一页"

        return Button {
            jump(to: target)
        } label: {
            VStack(spacing: PocketSpacing.xxs) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                if !typeSize.isAccessibilitySize && verticalSizeClass != .compact {
                    Text(title)
                        .font(.caption2.weight(.medium))
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PocketPressStyle(scale: 0.95))
        .accessibilityLabel(title)
        .accessibilityIdentifier(offset < 0 ? "manga-reader-previous-page" : "manga-reader-next-page")
        .disabled(!available)
        .opacity(available ? 1 : 0.48)
    }

    private func pageAccessibilityLabel(for pages: [Int]) -> String {
        if pages.count == 2 { return "第 \(pages[0]) 至 \(pages[1]) 页漫画" }
        return "第 \(pages.first ?? pageNumber) 页漫画"
    }

    private func pageTurnTarget(_ offset: Int) -> Int {
        guard mode == .spread else { return pageNumber + offset }
        return offset < 0 ? (request.pages.first ?? pageNumber) - 1 : (request.pages.last ?? pageNumber) + 1
    }

    private func handlePageTap(_ region: PocketPageTapRegion) {
        switch region {
        case .left: turnFromEdge(right: false)
        case .center: controlsRequested.toggle()
        case .right: turnFromEdge(right: true)
        }
    }

    private func turnFromEdge(right: Bool) {
        guard turnGesture == .tap else { return }
        let direction = PocketReaderTurnDirection(rawValue: storedEdgeDirection) ?? .following
        let advances = direction.advances(onRight: right, defaultRight: !isRightToLeft)
        jump(to: pageTurnTarget(advances ? 1 : -1))
    }

    private var horizontalCount: Int {
        mode == .spread ? chapter.pageCount / 2 + 1 : chapter.pageCount
    }

    private func readingIndex(for page: Int) -> Int {
        mode == .spread ? page / 2 : page - 1
    }

    private func pageNumber(at index: Int) -> Int {
        mode == .spread ? max(1, index * 2) : index + 1
    }

    private func horizontalIndex(for index: Int) -> Int {
        let direction = PocketReaderTurnDirection(rawValue: storedSwipeDirection) ?? .following
        let advancesOnRightSwipe = direction.advances(onRight: true, defaultRight: isRightToLeft)
        return advancesOnRightSwipe ? horizontalCount - 1 - index : index
    }

    private func loadedImages(for request: PageRequest) -> [UIImage]? {
        guard case .ready(let loaded, let images) = pageState, loaded == request else { return nil }
        return images
    }

    private func horizontalImages(for request: PageRequest) -> [Int: [UIImage]] {
        let current = readingIndex(for: pageNumber)
        var imagesByIndex: [Int: [UIImage]] = [:]
        for index in max(0, current - 2)...min(horizontalCount - 1, current + 2) {
            let pages = mode.pages(containing: pageNumber(at: index), total: chapter.pageCount)
            let images = index == current ? loadedImages(for: request) ?? [] : pages.compactMap {
                swipePreviewImages[$0] ?? imageCache.image(for: $0)
            }
            if images.count == pages.count {
                imagesByIndex[horizontalIndex(for: index)] = isRightToLeft ? Array(images.reversed()) : images
            }
        }
        return imagesByIndex
    }

    private func prepareSwipePreview(_ previewRequest: SwipePreviewRequest) async {
        guard !isClosing, !Task.isCancelled, request == previewRequest.anchor else { return }
        let targets = Set(previewRequest.pages)
        let retained = swipePreviewImages.filter { targets.contains($0.key) }
        if retained.count != swipePreviewImages.count { swipePreviewImages = retained }
        for number in previewRequest.pages where swipePreviewImages[number] == nil {
            let image = try? await loadImage(number)
            guard !isClosing, !Task.isCancelled, request == previewRequest.anchor else { return }
            if let image { swipePreviewImages[number] = image }
        }
    }

    private func selectHorizontalPage(_ index: Int, preview: [UIImage]) {
        guard turnGesture == .swipe, (0..<horizontalCount).contains(index) else { return }
        let page = pageNumber(at: horizontalIndex(for: index))
        jump(to: page, preview: isRightToLeft ? Array(preview.reversed()) : preview)
    }

    private func jump(to number: Int, preview: [UIImage] = []) {
        guard !isClosing, chapter.pageCount > 0 else { return }
        guard (1...chapter.pageCount).contains(number) else { return }
        guard number != pageNumber || (mode == .vertical && visiblePage == nil) else { return }
        let pagesBefore = request.pages
        pageNumber = number
        if mode == .vertical {
            setVisiblePage(nil)
            scheduleVerticalJump(to: number)
        } else if pagesBefore != request.pages {
            setVisiblePage(nil)
            revision += 1
            let targetRequest = request
            let cached = preview.count == targetRequest.pages.count ? preview : targetRequest.pages.compactMap {
                swipePreviewImages[$0] ?? imageCache.image(for: $0)
            }
            if cached.count == targetRequest.pages.count {
                pageState = .ready(targetRequest, cached)
            }
        }
    }

    private func scheduleVerticalJump(to page: Int) {
        verticalJump = PocketReaderJump(page: page, revision: verticalJump.revision + 1)
    }

    private func changeMode(_ newMode: PocketReaderMode) {
        guard newMode != mode else { return }
        if newMode == .vertical { scheduleVerticalJump(to: pageNumber) }
        setVisiblePage(nil)
        progressPreviewPage = nil
        mode = newMode
    }

    private func handleVerticalPage(_ page: Int?, for jump: PocketReaderJump) {
        guard mode == .vertical, jump == verticalJump, !isClosing else { return }
        if let page { pageNumber = page }
        setVisiblePage(page)
    }

    private func setVisiblePage(_ number: Int?) {
        guard !isClosing, number != visiblePage else { return }
        visiblePage = number
        guard let number else { return }
        imageCache.didPresent(mode == .vertical ? [number] : request.pages)
        if scenePhase == .active { latestVisiblePage = number }
        onPageVisible?(number)
        if canMarkComplete { controlsRequested = true }
    }

    private func reportVisiblePage(_ number: Int) {
        guard lastReportedPage != number else { return }
        lastReportedPage = number
        onPageRead(number, false)
    }

    private func reportLatestVisiblePage() {
        if let latestVisiblePage { reportVisiblePage(latestVisiblePage) }
    }

    private func markComplete() {
        guard !isClosing, canMarkComplete else { return }
        markedComplete = true
        lastReportedPage = chapter.pageCount
        onPageRead(chapter.pageCount, true)
    }

    private func leaveChapter(using action: () -> Void) {
        guard !isClosing else { return }
        isClosing = true
        reportLatestVisiblePage()
        action()
    }

    private func fetchPages(_ requested: PageRequest) async {
        guard chapter.pageCount > 0, !isClosing, !Task.isCancelled, request == requested else { return }
        if case .ready(let shown, _) = pageState, shown == requested { return }
        pageState = .loading
        do {
            var images: [UIImage] = []
            for number in requested.pages {
                images.append(try await loadImage(number))
                try Task.checkCancellation()
            }
            guard !isClosing, request == requested else { return }
            pageState = .ready(requested, images)
        } catch {
            guard !isClosing, !Task.isCancelled, request == requested else { return }
            pageState = .failed(requested, PocketPageFailure(error: error))
        }
    }

    private func loadImage(_ number: Int) async throws -> UIImage {
        try await imageCache.image(for: number, load: loadPage)
    }
}
