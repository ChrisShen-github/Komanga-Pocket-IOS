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
    case width
    case height

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .automatic: "显示整页"
        case .width: "适应宽度"
        case .height: "适应高度"
        }
    }
}

private enum PocketReaderBackground: String, CaseIterable, Identifiable {
    case dark
    case light

    var id: Self { self }
    var title: LocalizedStringKey { self == .dark ? "深色" : "浅色" }
    var scheme: ColorScheme { self == .dark ? .dark : .light }
    var paper: Color { self == .dark ? PocketTheme.readerBackground : .init(red: 0.98, green: 0.97, blue: 0.93) }
    var ink: Color { self == .dark ? PocketTheme.readerInk : .init(red: 0.15, green: 0.13, blue: 0.12) }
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
    @Environment(\.scenePhase) private var scenePhase
    private static let modePreferenceKey = "pocket.reader.presentation"

    @AppStorage("pocket.reader.presentation") private var storedMode = PocketReaderMode.single.rawValue
    @AppStorage("pocket.reader.fit") private var storedFit = PocketReaderFit.automatic.rawValue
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
    @State private var swipePreviewDemand: SwipePreviewDemand?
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

    private struct SwipePreviewDemand {
        let anchor: PageRequest
        let target: Int
        let id = UUID()
    }

    private struct SwipePreviewRequest: Hashable {
        let anchor: PageRequest
        let pages: [Int]
        let demandID: UUID?
    }

    private enum PageState {
        case loading
        case ready(PageRequest, [UIImage])
        case failed(PageRequest)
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
        guard turnGesture == .swipe, mode != .vertical, chapter.pageCount > 0,
              case .ready(let anchor, _) = pageState, anchor == request else { return nil }
        let demand = swipePreviewDemand.flatMap { $0.anchor == anchor ? $0 : nil }
        let preferred = demand?.target
        var targets: [Int] = preferred.map { [$0] } ?? []
        if readAheadPages > 0 {
            for offset in [1, -1] {
                let target = pageTurnTarget(offset)
                if (1...chapter.pageCount).contains(target), target != preferred {
                    targets.append(target)
                }
            }
        }
        let pages = targets.flatMap {
            mode.pages(containing: $0, total: chapter.pageCount)
        }
        return SwipePreviewRequest(anchor: anchor, pages: pages, demandID: demand?.id)
    }

    private var fit: PocketReaderFit { PocketReaderFit(rawValue: storedFit) ?? .automatic }

    private var edgeTapWidth: PocketReaderTapWidth { turnGesture == .tap ? configuredEdgeTapWidth : .narrow }

    private var background: PocketReaderBackground { PocketReaderBackground(rawValue: storedBackground) ?? .dark }

    private var progressDirection: PocketReaderProgressDirection {
        PocketReaderProgressDirection(rawValue: storedProgressDirection) ?? .leftToRight
    }

    private var loadFailed: Bool {
        guard case .failed(let failedRequest) = pageState else { return false }
        return failedRequest == request && mode != .vertical
    }

    private var controlsVisible: Bool {
        controlsRequested || voiceOverEnabled || loadFailed || chapter.pageCount < 1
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
        .overlay {
            if controlsVisible {
                VStack(spacing: 0) {
                    readerHeader
                    Spacer(minLength: 0)
                    if chapter.pageCount > 0 { pagingControls }
                }
            }
        }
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
        .sheet(isPresented: $settingsPresented) {
            readerSettings
                .presentationDetents([.large])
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
                ink: background.ink,
                loadImage: loadImage,
                onTap: { controlsRequested.toggle() },
                onVisible: { handleVerticalPage($0, for: jump) }
            )
        } else if loadFailed {
            PocketPageLoadError(ink: background.ink) { revision += 1 }
        } else if case .ready(let loadedRequest, let images) = pageState, loadedRequest == request {
            PocketZoomablePage(
                images: isRightToLeft ? Array(images.reversed()) : images,
                presentationRevision: loadedRequest.revision,
                fit: fit,
                allowsPageSwipe: turnGesture == .swipe,
                edgeTapWidth: edgeTapWidth,
                leftSwipePreview: swipePreview(movesRight: false),
                rightSwipePreview: swipePreview(movesRight: true),
                onTap: handlePageTap,
                onSwipePreview: requestSwipePreview,
                onSwipe: handlePageSwipe
            )
            .accessibilityElement()
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel(pageAccessibilityLabel(for: loadedRequest.pages))
            .accessibilityIdentifier("manga-reader-page")
            .onChange(of: loadedRequest, initial: true) { _, updated in
                setVisiblePage(updated.pages.last)
            }
        } else {
            GeometryReader { page in
                ProgressView()
                    .tint(background.ink)
                    .accessibilityLabel("正在加载第 \(pageNumber) 页")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { point in
                        if case .center = PocketPageTapRegion.region(
                            at: point.x, width: page.size.width, edgeWidth: edgeTapWidth
                        ) {
                            controlsRequested.toggle()
                        }
                    }
            }
        }
    }

    private var readerHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            readerButton("关闭阅读器", symbol: "chevron.down") { leaveChapter(using: onClose) }
                .accessibilityIdentifier("manga-reader-close")

            VStack(alignment: .leading, spacing: 3) {
                Text(mangaTitle)
                    .font(.headline)
                    .lineLimit(1)
                Text(chapter.title)
                    .font(.subheadline)
                    .lineLimit(1)
                if let syncStatus, !syncStatus.isEmpty {
                    Text(syncStatus)
                        .font(.caption)
                        .foregroundStyle(background.ink.opacity(0.8))
                } else if isDemo {
                    Text("演示漫画")
                        .font(.caption)
                        .foregroundStyle(background.ink.opacity(0.8))
                }
            }

            Spacer(minLength: 0)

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
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(background.paper.opacity(0.94))
    }

    private var pagingControls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let onPreviousChapter {
                    readerButton("上一章", symbol: "backward.end") { leaveChapter(using: onPreviousChapter) }
                }
                Spacer(minLength: 0)
                if canMarkComplete {
                    Button(action: markComplete) {
                        Label("标为已读", systemImage: "checkmark.circle")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("manga-reader-complete")
                }
                Spacer(minLength: 0)
                if let onNextChapter {
                    readerButton("下一章", symbol: "forward.end") { leaveChapter(using: onNextChapter) }
                }
            }

            HStack(spacing: 12) {
                pagingButton(offset: leftOffset, symbol: "chevron.left")
                VStack(spacing: 3) {
                    if chapter.pageCount > 1 {
                        PocketReaderProgressControl(
                            page: pageNumber, previewPage: progressPreviewPage, pageCount: chapter.pageCount,
                            direction: progressDirection, ink: background.ink,
                            onPreview: { progressPreviewPage = $0 },
                            onCommit: { jump(to: $0) }
                        )
                    }

                    Text(pageProgress)
                        .font(.callout.monospacedDigit().weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                pagingButton(offset: -leftOffset, symbol: "chevron.right")
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .foregroundStyle(background.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(background.paper.opacity(0.94))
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
                Section {
                    Picker("漫画阅读方向", selection: $isRightToLeft) {
                        Text("从右向左").tag(true)
                        Text("从左向右").tag(false)
                    }
                    PocketReaderTurnGestureSettings(isRightToLeft: isRightToLeft)
                } header: {
                    Text("单页与双页翻页")
                } footer: {
                    Text("点击画面中央可显示或隐藏阅读工具。")
                }

                Section("进度与加载") {
                    Picker("进度条页码增大方向", selection: $storedProgressDirection) {
                        Text("从左向右递增").tag(PocketReaderProgressDirection.leftToRight.rawValue)
                        Text("从右向左递增").tag(PocketReaderProgressDirection.rightToLeft.rawValue)
                    }
                    .accessibilityIdentifier("reader-pref-progress-direction")
                    Picker("提前加载", selection: $readAheadPages) {
                        ForEach(PocketReadAhead.allCases, id: \.rawValue) { option in
                            Text(option.rawValue == 0 ? "关闭" : "\(option.rawValue) 页").tag(option.rawValue)
                        }
                    }
                    .accessibilityIdentifier("reader-pref-read-ahead")
                }

                Section("显示") {
                    Picker("阅读模式", selection: $storedMode) {
                        ForEach(PocketReaderMode.allCases) { choice in Text(choice.title).tag(choice.rawValue) }
                    }
                    if mode != .vertical {
                        Picker("页面适应", selection: $storedFit) {
                            ForEach(PocketReaderFit.allCases) { choice in Text(choice.title).tag(choice.rawValue) }
                        }
                    }
                    Picker("页面背景", selection: $storedBackground) {
                        ForEach(PocketReaderBackground.allCases) { choice in Text(choice.title).tag(choice.rawValue) }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("页图亮度")
                        Slider(value: $brightness, in: 0.35...1) {
                            Text("页图亮度")
                        }
                    }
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
            .tint(PocketTheme.accent)
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { settingsPresented = false }
                }
            }
        }
    }

    private func readerButton(_ label: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func pagingButton(offset: Int, symbol: String) -> some View {
        let target = pageTurnTarget(offset)
        let available = (1...max(1, chapter.pageCount)).contains(target)
        return readerButton(offset < 0 ? "上一页" : "下一页", symbol: symbol) { jump(to: target) }
            .disabled(!available)
            .opacity(available ? 1 : 0.35)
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

    private func swipeTarget(movesRight: Bool) -> Int? {
        guard turnGesture == .swipe, chapter.pageCount > 0 else { return nil }
        let direction = PocketReaderTurnDirection(rawValue: storedSwipeDirection) ?? .following
        let advances = direction.advances(onRight: movesRight, defaultRight: isRightToLeft)
        let target = pageTurnTarget(advances ? 1 : -1)
        return (1...chapter.pageCount).contains(target) ? target : nil
    }

    private func requestSwipePreview(_ movesRight: Bool) {
        guard let target = swipeTarget(movesRight: movesRight),
              swipePreview(movesRight: movesRight)?.isEmpty == true else { return }
        swipePreviewDemand = SwipePreviewDemand(anchor: request, target: target)
    }

    private func swipePreview(movesRight: Bool) -> [UIImage]? {
        guard let target = swipeTarget(movesRight: movesRight) else { return nil }
        let pages = mode.pages(containing: target, total: chapter.pageCount)
        let images = pages.compactMap { swipePreviewImages[$0] ?? imageCache.image(for: $0) }
        guard images.count == pages.count else { return [] }
        return isRightToLeft ? Array(images.reversed()) : images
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

    private func handlePageSwipe(_ movesRight: Bool, preview: [UIImage]) {
        guard let target = swipeTarget(movesRight: movesRight) else { return }
        let images = isRightToLeft ? Array(preview.reversed()) : preview
        jump(to: target, preview: images)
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
            pageState = .failed(requested)
        }
    }

    private func loadImage(_ number: Int) async throws -> UIImage {
        try Task.checkCancellation()
        if let found = imageCache.image(for: number) { return found }
        let artwork = try await loadPage(number)
        try Task.checkCancellation()
        guard let bitmap = PocketArtworkView(artwork: artwork).bitmap,
              let image = await bitmap.byPreparingForDisplay() else { throw PocketReaderImageError.unavailable }
        try Task.checkCancellation()
        imageCache.store(image, for: number)
        return image
    }
}
