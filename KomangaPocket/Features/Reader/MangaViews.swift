import SwiftUI
import UIKit

struct PocketMangaDetail: View {
    let manga: PocketManga
    let chapters: [PocketChapter]
    let isDemo: Bool
    let isLoading: Bool
    let errorMessage: String?
    let onRead: (PocketChapter) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private var nextChapter: PocketChapter? {
        if let featured = manga.featured,
           let current = chapters.first(where: { $0.id == featured.id }) ?? (chapters.isEmpty ? featured : nil),
           !current.isEPUB {
            return current
        }
        return chapters.first { !$0.isEPUB && !$0.isRead } ?? chapters.first { !$0.isEPUB }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                overview

                if let nextChapter {
                    readButton(nextChapter)
                }

                if !manga.summary.isEmpty {
                    Text(manga.summary)
                        .font(.body)
                        .foregroundStyle(PocketTheme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                chapterList
            }
            .frame(maxWidth: 660)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .background(PocketTheme.canvas.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private var overview: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 18))

        return layout {
            PocketCover(artwork: manga.cover)
                .frame(width: 114, height: 161)
                .clipShape(.rect(cornerRadius: 11))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 7) {
                if !manga.libraryName.isEmpty || isDemo {
                    Text(manga.libraryName.isEmpty ? PocketDemoCatalog.libraryName : manga.libraryName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PocketTheme.accent)
                }

                Text(manga.title)
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(PocketTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                if !manga.author.isEmpty {
                    Text(manga.author)
                        .font(.subheadline)
                        .foregroundStyle(PocketTheme.secondaryInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func readButton(_ chapter: PocketChapter) -> some View {
        let isContinuing = !chapter.isRead && (chapter.currentPage ?? 0) > 0

        return Button {
            onRead(chapter)
        } label: {
            Label(isContinuing ? "继续阅读" : "开始阅读", systemImage: "book")
                .font(.headline)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(PocketTheme.onAccent)
                .background(PocketTheme.accent, in: .rect(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .accessibilityHint(chapter.title)
        .accessibilityIdentifier("manga-detail-read")
    }

    private var chapterList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("章节")
                .font(.title2.weight(.bold))
                .foregroundStyle(PocketTheme.ink)
                .accessibilityAddTraits(.isHeader)

            if isLoading && chapters.isEmpty {
                ProgressView("正在加载章节")
                    .tint(PocketTheme.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(PocketTheme.errorInk)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PocketTheme.errorSurface, in: .rect(cornerRadius: 12))
            } else if chapters.isEmpty {
                Text("暂无章节")
                    .font(.subheadline)
                    .foregroundStyle(PocketTheme.secondaryInk)
                    .padding(.vertical, 12)
            }

            if !chapters.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(chapters, id: \.id) { chapter in
                        chapterRow(chapter)
                        if chapter.id != chapters.last?.id {
                            Divider()
                                .overlay(PocketTheme.separator)
                                .padding(.leading, 14)
                        }
                    }
                }
                .background(PocketTheme.paper, in: .rect(cornerRadius: 13))
            }
        }
    }

    private func chapterRow(_ chapter: PocketChapter) -> some View {
        Button {
            onRead(chapter)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(chapter.title)
                        .font(.headline)
                        .foregroundStyle(PocketTheme.ink)

                    Text(chapterStatus(chapter))
                        .font(.footnote)
                        .foregroundStyle(PocketTheme.secondaryInk)
                }

                Spacer(minLength: 0)

                if !chapter.isEPUB {
                    Image(systemName: chapter.isRead ? "checkmark.circle.fill" : "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(chapter.isRead ? PocketTheme.accent : PocketTheme.quietInk)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chapter.isEPUB)
    }

    private func chapterStatus(_ chapter: PocketChapter) -> String {
        if chapter.isEPUB {
            return "暂不支持 EPUB 阅读"
        }
        if chapter.isRead {
            return "已读"
        }
        if let page = chapter.currentPage, page > 0 {
            return "已读至第 \(page) 页"
        }
        if chapter.pageCount > 0 {
            return "\(chapter.pageCount) 页"
        }
        return "未读"
    }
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

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var pageNumber: Int
    @State private var requestRevision = 0
    @State private var pageState: PageState = .loading
    @State private var controlsRequested = false
    @State private var latestVisiblePage: PageRequest?
    @State private var lastReportedPage: PageRequest?
    @State private var markedComplete = false
    @State private var isClosing = false

    private struct PageRequest: Hashable {
        let number: Int
        let revision: Int
    }

    private enum PageState {
        case loading
        case ready(PageRequest, UIImage)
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
        isRightToLeft: Bool = true
    ) {
        self.mangaTitle = mangaTitle
        self.chapter = chapter
        self.isDemo = isDemo
        self.loadPage = loadPage
        self.onClose = onClose
        self.onPageRead = onPageRead
        self.syncStatus = syncStatus
        self.isRightToLeft = isRightToLeft
        _pageNumber = State(initialValue: max(1, min(chapter.currentPage ?? 1, chapter.pageCount)))
    }

    private var request: PageRequest {
        PageRequest(number: pageNumber, revision: requestRevision)
    }

    private var loadFailed: Bool {
        if case .failed(let failedRequest) = pageState {
            return failedRequest == request
        }
        return false
    }

    private var controlsVisible: Bool {
        controlsRequested || voiceOverEnabled || loadFailed || chapter.pageCount < 1
    }

    private var canMarkComplete: Bool {
        !chapter.isRead && !markedComplete && chapter.pageCount > 0
            && pageNumber == chapter.pageCount && latestVisiblePage == request
    }

    private var leftOffset: Int { isRightToLeft ? 1 : -1 }

    var body: some View {
        let currentRequest = request

        ZStack {
            PocketTheme.readerBackground.ignoresSafeArea()

            pageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if controlsVisible {
                VStack(spacing: 0) {
                    readerHeader
                    Spacer(minLength: 0)
                    if chapter.pageCount > 0 {
                        pagingControls
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(!controlsVisible)
        .persistentSystemOverlays(controlsVisible ? .visible : .hidden)
        .task(id: currentRequest) {
            await fetchPage(currentRequest)
        }
        .accessibilityAction(.escape, closeReader)
    }

    @ViewBuilder
    private var pageContent: some View {
        if chapter.pageCount < 1 {
            Text("此章节暂无可读页面")
                .foregroundStyle(PocketTheme.readerInk)
        } else if loadFailed {
            VStack(spacing: 13) {
                Text("这一页加载失败")
                    .font(.headline)
                Button("重试") {
                    requestRevision += 1
                }
                .buttonStyle(.bordered)
                .tint(PocketTheme.readerInk)
                .controlSize(.large)
            }
            .foregroundStyle(PocketTheme.readerInk)
            .multilineTextAlignment(.center)
            .padding(24)
        } else if case .ready(let loadedRequest, let image) = pageState, loadedRequest == request {
            PocketZoomablePage(image: image, onTap: handlePageTap, onSwipe: handlePageSwipe)
                .accessibilityElement()
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel("第 \(pageNumber) 页漫画")
                .accessibilityIdentifier("manga-reader-page")
                .onAppear { pageDidAppear(loadedRequest) }
                .task(id: loadedRequest) {
                    do {
                        try await Task.sleep(for: .milliseconds(350))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled, !isClosing, request == loadedRequest else { return }
                    reportVisiblePage(loadedRequest)
                }
                .id(loadedRequest)
        } else {
            ProgressView()
                .tint(PocketTheme.readerInk)
                .accessibilityLabel("正在加载第 \(pageNumber) 页")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { controlsRequested.toggle() }
        }
    }

    private func handlePageTap(_ region: PocketPageTapRegion) {
        switch region {
        case .left: movePage(by: leftOffset)
        case .center: controlsRequested.toggle()
        case .right: movePage(by: -leftOffset)
        }
    }

    private func handlePageSwipe(_ movesRight: Bool) {
        movePage(by: movesRight == isRightToLeft ? 1 : -1)
    }

    private var readerHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            readerButton("关闭阅读器", symbol: "chevron.down", action: closeReader)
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
                        .foregroundStyle(PocketTheme.readerInk.opacity(0.8))
                }
            }

            Spacer(minLength: 0)

            if isDemo {
                Text("演示")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PocketTheme.readerInk.opacity(0.8))
            }
        }
        .foregroundStyle(PocketTheme.readerInk)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(PocketTheme.readerBackground.opacity(0.94))
    }

    private var pagingControls: some View {
        VStack(spacing: 0) {
            if canMarkComplete {
                Button(action: markComplete) {
                    Label("标为已读", systemImage: "checkmark.circle")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("manga-reader-complete")
            }

            HStack(spacing: 12) {
                pagingButton(offset: leftOffset, symbol: "chevron.left")

                Spacer(minLength: 0)

                Text("\(pageNumber) / \(chapter.pageCount)")
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .accessibilityLabel("第 \(pageNumber) 页，共 \(chapter.pageCount) 页")

                Spacer(minLength: 0)

                pagingButton(offset: -leftOffset, symbol: "chevron.right")
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .foregroundStyle(PocketTheme.readerInk)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(PocketTheme.readerBackground.opacity(0.94))
    }

    private func pagingButton(offset: Int, symbol: String) -> some View {
        let canMove = canMovePage(by: offset)
        return readerButton(offset < 0 ? "上一页" : "下一页", symbol: symbol) { movePage(by: offset) }
            .disabled(!canMove)
            .opacity(canMove ? 1 : 0.35)
    }

    private func readerButton(_ label: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func canMovePage(by offset: Int) -> Bool {
        (1...max(1, chapter.pageCount)).contains(pageNumber + offset)
    }

    private func movePage(by offset: Int) {
        guard !isClosing, canMovePage(by: offset) else { return }
        requestRevision += 1
        pageNumber += offset
    }

    private func pageDidAppear(_ loadedRequest: PageRequest) {
        guard !isClosing, request == loadedRequest else { return }
        latestVisiblePage = loadedRequest
        if canMarkComplete { controlsRequested = true }
    }

    private func reportVisiblePage(_ displayed: PageRequest) {
        guard latestVisiblePage == displayed, lastReportedPage != displayed else { return }
        lastReportedPage = displayed
        onPageRead(displayed.number, false)
    }

    private func markComplete() {
        guard !isClosing, canMarkComplete else { return }
        markedComplete = true
        lastReportedPage = request
        onPageRead(pageNumber, true)
    }

    private func closeReader() {
        guard !isClosing else { return }
        isClosing = true
        if let latestVisiblePage { reportVisiblePage(latestVisiblePage) }
        onClose()
    }

    private func fetchPage(_ requested: PageRequest) async {
        guard chapter.pageCount > 0, !isClosing, !Task.isCancelled, request == requested else { return }
        pageState = .loading

        do {
            let artwork = try await loadPage(requested.number)
            guard !isClosing, !Task.isCancelled, request == requested else { return }
            let image = PocketArtworkView(artwork: artwork).bitmap
            let decodedImage = await image?.byPreparingForDisplay()
            guard !isClosing, !Task.isCancelled, request == requested else { return }
            if let decodedImage {
                pageState = .ready(requested, decodedImage)
            } else {
                pageState = .failed(requested)
            }
        } catch {
            guard !isClosing, !Task.isCancelled, request == requested else { return }
            pageState = .failed(requested)
        }
    }
}

private enum PocketPageTapRegion {
    case left
    case center
    case right
}

private struct PocketZoomablePage: UIViewRepresentable {
    let image: UIImage
    let onTap: (PocketPageTapRegion) -> Void
    let onSwipe: (Bool) -> Void

    func makeUIView(context: Context) -> PocketPageScrollView {
        PocketPageScrollView(frame: .zero)
    }

    func updateUIView(_ scrollView: PocketPageScrollView, context: Context) {
        scrollView.onPageTap = onTap
        scrollView.onPageSwipe = onSwipe
        scrollView.show(image)
    }
}

private final class PocketPageScrollView: UIScrollView, UIScrollViewDelegate {
    var onPageTap: ((PocketPageTapRegion) -> Void)?
    var onPageSwipe: ((Bool) -> Void)?

    private let pageImage = UIImageView()
    private let pageTap = UITapGestureRecognizer()
    private let pageSwipe = UIPanGestureRecognizer()
    private var fittedViewport = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        alwaysBounceHorizontal = false
        alwaysBounceVertical = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never

        pageImage.contentMode = .scaleAspectFit
        addSubview(pageImage)

        pageTap.addTarget(self, action: #selector(tappedPage(_:)))
        addGestureRecognizer(pageTap)

        pageSwipe.minimumNumberOfTouches = 1
        pageSwipe.maximumNumberOfTouches = 1
        pageSwipe.addTarget(self, action: #selector(swipedPage(_:)))
        addGestureRecognizer(pageSwipe)
        panGestureRecognizer.require(toFail: pageSwipe)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(_ image: UIImage) {
        guard pageImage.image !== image else { return }
        pageImage.image = image
        fittedViewport = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        let viewport = bounds.size
        guard viewport != fittedViewport, viewport.width > 0, viewport.height > 0,
              let image = pageImage.image, image.size.width > 0, image.size.height > 0 else { return }

        let previousScale = fittedViewport == .zero ? minimumZoomScale : zoomScale
        let previousCenter: CGPoint
        if previousScale > minimumZoomScale, pageImage.frame.width > 0, pageImage.frame.height > 0 {
            previousCenter = CGPoint(
                x: (contentOffset.x + fittedViewport.width / 2) / pageImage.frame.width,
                y: (contentOffset.y + fittedViewport.height / 2) / pageImage.frame.height
            )
        } else {
            previousCenter = CGPoint(x: 0.5, y: 0.5)
        }

        fittedViewport = viewport
        setZoomScale(minimumZoomScale, animated: false)
        let fit = min(viewport.width / image.size.width, viewport.height / image.size.height)
        pageImage.frame = CGRect(x: 0, y: 0, width: image.size.width * fit, height: image.size.height * fit)
        contentSize = pageImage.frame.size
        setZoomScale(previousScale, animated: false)
        centerPage()

        let resized = pageImage.frame.size
        let x = previousCenter.x * resized.width - viewport.width / 2
        let y = previousCenter.y * resized.height - viewport.height / 2
        contentOffset = CGPoint(
            x: max(-contentInset.left, min(x, resized.width - viewport.width + contentInset.right)),
            y: max(-contentInset.top, min(y, resized.height - viewport.height + contentInset.bottom))
        )
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { pageImage }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerPage()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        pageSwipe.isEnabled = false
        pageTap.isEnabled = false
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        pageSwipe.isEnabled = true
        pageTap.isEnabled = true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pageSwipe else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        let velocity = pageSwipe.velocity(in: self)
        return allowsPaging && abs(velocity.x) > abs(velocity.y)
    }

    private var allowsPaging: Bool {
        !isZooming && zoomScale <= minimumZoomScale + 0.01
    }

    private func centerPage() {
        let horizontal = max(0, (bounds.width - pageImage.frame.width) / 2)
        let vertical = max(0, (bounds.height - pageImage.frame.height) / 2)
        let padding = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        if contentInset != padding { contentInset = padding }
    }

    @objc private func tappedPage(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended, !isZooming, bounds.width > 0 else { return }
        guard allowsPaging else {
            onPageTap?(.center)
            return
        }

        let relativeX = (tap.location(in: self).x - bounds.minX) / bounds.width
        if relativeX <= 0.24 {
            onPageTap?(.left)
        } else if relativeX >= 0.76 {
            onPageTap?(.right)
        } else {
            onPageTap?(.center)
        }
    }

    @objc private func swipedPage(_ swipe: UIPanGestureRecognizer) {
        guard swipe.state == .ended, allowsPaging else { return }
        let shift = swipe.translation(in: self)
        guard abs(shift.x) > 40, abs(shift.x) > abs(shift.y) else { return }
        onPageSwipe?(shift.x > 0)
    }
}
