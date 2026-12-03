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
    let onPageRead: @MainActor (Int, Bool) -> Void
    let syncStatus: String?
    let isRightToLeft: Bool
    let onPreviousChapter: (() -> Void)?
    let onNextChapter: (() -> Void)?
    let isBookmarked: ((Int) -> Bool)?
    let onToggleBookmark: ((Int) -> Void)?
    let onPageVisible: ((Int) -> Void)?

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    private static let modePreferenceKey = "pocket.reader.presentation"

    @AppStorage("pocket.reader.presentation") private var storedMode = PocketReaderMode.single.rawValue
    @AppStorage("pocket.reader.fit") private var storedFit = PocketReaderFit.automatic.rawValue
    @AppStorage("pocket.reader.background") private var storedBackground = PocketReaderBackground.dark.rawValue
    @AppStorage("pocket.reader.brightness") private var brightness = 1.0
    @State private var mode: PocketReaderMode
    @State private var pageNumber: Int
    @State private var sliderPage: Double
    @State private var verticalJump: PocketReaderJump
    @State private var revision = 0
    @State private var pageState: PageState = .loading
    @State private var imageCache = PocketReaderImageCache()
    @State private var controlsRequested = false
    @State private var settingsPresented = false
    @State private var sliderEditing = false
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
        onPageRead: @escaping @MainActor (Int, Bool) -> Void = { _, _ in },
        syncStatus: String? = nil,
        isRightToLeft: Bool = true,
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
        self.onPageRead = onPageRead
        self.syncStatus = syncStatus
        self.isRightToLeft = isRightToLeft
        self.onPreviousChapter = onPreviousChapter
        self.onNextChapter = onNextChapter
        self.isBookmarked = isBookmarked
        self.onToggleBookmark = onToggleBookmark
        self.onPageVisible = onPageVisible
        let startingMode = UserDefaults.standard.string(forKey: Self.modePreferenceKey) ?? ""
        _mode = State(initialValue: PocketReaderMode(rawValue: startingMode) ?? .single)
        let initialPage = max(1, min(chapter.currentPage ?? 1, chapter.pageCount))
        _pageNumber = State(initialValue: initialPage)
        _sliderPage = State(initialValue: Double(initialPage))
        _verticalJump = State(initialValue: PocketReaderJump(page: initialPage, revision: 0))
    }

    private var request: PageRequest {
        PageRequest(pages: mode.pages(containing: pageNumber, total: chapter.pageCount), revision: revision, mode: mode)
    }

    private var fit: PocketReaderFit { PocketReaderFit(rawValue: storedFit) ?? .automatic }

    private var background: PocketReaderBackground { PocketReaderBackground(rawValue: storedBackground) ?? .dark }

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
        let currentVisible = visiblePage

        ZStack {
            background.paper.ignoresSafeArea()

            pageContent(request: currentRequest)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    Color.black.opacity(1 - brightness)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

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
        .task(id: currentVisible) {
            guard let currentVisible else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, !isClosing, currentVisible == visiblePage else { return }
            reportVisiblePage(currentVisible)
        }
        .onChange(of: storedMode) { _, value in
            changeMode(PocketReaderMode(rawValue: value) ?? .single)
        }
        .sheet(isPresented: $settingsPresented) {
            readerSettings
                .presentationDetents([.medium, .large])
        }
        .accessibilityAction(.escape) { leaveChapter(using: onClose) }
    }

    @ViewBuilder
    private func pageContent(request: PageRequest) -> some View {
        if chapter.pageCount < 1 {
            Text("此章节暂无可读页面")
                .foregroundStyle(background.ink)
        } else if mode == .vertical {
            PocketVerticalReader(
                pageCount: chapter.pageCount,
                jump: verticalJump,
                ink: background.ink,
                loadImage: loadImage,
                onTap: { controlsRequested.toggle() },
                onVisible: handleVerticalPage
            )
        } else if loadFailed {
            PocketPageLoadError(ink: background.ink) { revision += 1 }
        } else if case .ready(let loadedRequest, let images) = pageState, loadedRequest == request {
            PocketZoomablePage(
                images: isRightToLeft ? Array(images.reversed()) : images,
                fit: fit,
                onTap: handlePageTap,
                onSwipe: handlePageSwipe
            )
            .accessibilityElement()
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel(pageAccessibilityLabel(for: loadedRequest.pages))
            .accessibilityIdentifier("manga-reader-page")
            .onAppear { setVisiblePage(loadedRequest.pages.last) }
            .id(loadedRequest)
        } else {
            ProgressView()
                .tint(background.ink)
                .accessibilityLabel("正在加载第 \(pageNumber) 页")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { controlsRequested.toggle() }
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
                        Slider(value: $sliderPage, in: 1...Double(chapter.pageCount), step: 1) { editing in
                            sliderEditing = editing
                            if !editing { jump(to: Int(sliderPage.rounded())) }
                        }
                        .tint(background.ink)
                        .accessibilityLabel("跳到页码")
                        .accessibilityValue("第 \(Int(sliderPage)) 页")
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: jump(to: Int(sliderPage) + 1)
                            case .decrement: jump(to: Int(sliderPage) - 1)
                            @unknown default: break
                            }
                        }
                        .accessibilityIdentifier("manga-reader-jump")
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
        if sliderEditing { return "\(Int(sliderPage)) / \(chapter.pageCount)" }
        if mode == .spread, let first = request.pages.first, let last = request.pages.last, first != last {
            return "\(first)–\(last) / \(chapter.pageCount)"
        }
        return "\(pageNumber) / \(chapter.pageCount)"
    }

    private var readerSettings: some View {
        NavigationStack {
            Form {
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
        case .left: jump(to: pageTurnTarget(leftOffset))
        case .center: controlsRequested.toggle()
        case .right: jump(to: pageTurnTarget(-leftOffset))
        }
    }

    private func handlePageSwipe(_ movesRight: Bool) {
        jump(to: pageTurnTarget(movesRight == isRightToLeft ? 1 : -1))
    }

    private func jump(to number: Int) {
        guard !isClosing, chapter.pageCount > 0 else { return }
        let target = min(max(number, 1), chapter.pageCount)
        guard number == target else {
            sliderPage = Double(pageNumber)
            return
        }
        sliderPage = Double(target)
        guard target != pageNumber else { return }
        let pagesBefore = request.pages
        pageNumber = target
        if mode == .vertical {
            setVisiblePage(nil)
            scheduleVerticalJump(to: target)
        } else if pagesBefore != request.pages {
            setVisiblePage(nil)
            revision += 1
            let targetRequest = request
            let cached = targetRequest.pages.compactMap(imageCache.image(for:))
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
        sliderPage = Double(pageNumber)
        mode = newMode
    }

    private func handleVerticalPage(_ page: Int?) {
        guard mode == .vertical, !isClosing else { return }
        if let page {
            pageNumber = page
            if !sliderEditing { sliderPage = Double(page) }
        }
        setVisiblePage(page)
    }

    private func setVisiblePage(_ number: Int?) {
        guard !isClosing, number != visiblePage else { return }
        visiblePage = number
        guard let number else { return }
        latestVisiblePage = number
        onPageVisible?(number)
        if canMarkComplete { controlsRequested = true }
    }

    private func reportVisiblePage(_ number: Int) {
        guard lastReportedPage != number else { return }
        lastReportedPage = number
        onPageRead(number, false)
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
        if let latestVisiblePage { reportVisiblePage(latestVisiblePage) }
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
