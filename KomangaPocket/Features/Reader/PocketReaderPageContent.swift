import SwiftUI
import UIKit

enum PocketReaderImageError: Error {
    case unavailable
}

private actor PocketReaderImageDecoder {
    static let shared = PocketReaderImageDecoder()

    func prepare(_ bytes: Data) throws -> UIImage {
        try Task.checkCancellation()
        guard let image = UIImage(data: bytes)?.preparingForDisplay() else {
            throw PocketReaderImageError.unavailable
        }
        return image
    }
}

@MainActor
final class PocketReaderImageCache {
    private struct Entry {
        let image: UIImage
        let cost: Int
    }

    private let maximumCost = 96 * 1024 * 1024
    private let maximumPages = 16
    private var entries: [Int: Entry] = [:]
    private var preparing: [Int: Task<UIImage, Error>] = [:]
    private var insertionOrder: [Int] = []
    private var recentlyPresented: [Int] = []
    private var cost = 0
    private var memoryGeneration = 0

    func image(for page: Int) -> UIImage? {
        entries[page]?.image
    }

    func didPresent(_ pages: [Int]) {
        for page in pages {
            recentlyPresented.removeAll { $0 == page }
            insertionOrder.removeAll { $0 == page }
            recentlyPresented.append(page)
            if entries[page] != nil { insertionOrder.append(page) }
        }
        recentlyPresented = Array(recentlyPresented.suffix(4))
    }

    func trimForMemoryPressure() {
        memoryGeneration += 1
        entries.removeAll()
        insertionOrder.removeAll()
        cost = 0
    }

    func image(for page: Int, load: @MainActor (Int) async throws -> PocketArtwork) async throws -> UIImage {
        try Task.checkCancellation()
        if let image = image(for: page) { return image }
        let preparation: Task<UIImage, Error>
        if let pending = preparing[page] {
            preparation = pending
        } else {
            let artwork = try await load(page)
            try Task.checkCancellation()
            if let image = image(for: page) { return image }
            preparation = preparing[page] ?? prepare(artwork, for: page)
        }
        let image = try await preparation.value
        try Task.checkCancellation()
        return image
    }

    private func prepare(_ artwork: PocketArtwork, for page: Int) -> Task<UIImage, Error> {
        let memoryGeneration = self.memoryGeneration
        let task = Task { [weak self] in
            defer { self?.preparing[page] = nil }
            let image: UIImage
            if case let .bytes(bytes) = artwork {
                image = try await PocketReaderImageDecoder.shared.prepare(bytes)
            } else {
                guard let bitmap = PocketArtworkView(artwork: artwork).bitmap,
                      let prepared = await bitmap.byPreparingForDisplay() else { throw PocketReaderImageError.unavailable }
                image = prepared
            }
            if self?.memoryGeneration == memoryGeneration { self?.store(image, for: page) }
            return image
        }
        preparing[page] = task
        return task
    }

    private func store(_ image: UIImage, for page: Int) {
        guard let bitmap = image.cgImage else { return }
        let entryCost = bitmap.bytesPerRow * bitmap.height
        guard entryCost <= maximumCost else { return }
        while cost + entryCost > maximumCost || entries.count >= maximumPages {
            guard let candidate = insertionOrder.first(where: { !recentlyPresented.contains($0) })
                ?? insertionOrder.first else { break }
            insertionOrder.removeAll { $0 == candidate }
            cost -= entries.removeValue(forKey: candidate)?.cost ?? 0
        }
        entries[page] = Entry(image: image, cost: entryCost)
        insertionOrder.append(page)
        cost += entryCost
    }
}

struct PocketReaderJump: Equatable {
    let page: Int
    let revision: Int
}

enum PocketPageFailure {
    case unavailable, invalidImage, offline, timedOut, forbidden, other

    init(error: Error) {
        if error is PocketReaderImageError {
            self = .invalidImage
            return
        }
        switch error as? KomgaConnectionError {
        case .pageUnavailable: self = .unavailable
        case .networkUnavailable: self = .offline
        case .timeout: self = .timedOut
        case .pageForbidden: self = .forbidden
        default: self = .other
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .unavailable: "此页已不可用"
        case .invalidImage: "无法显示此页图片"
        case .offline: "网络已断开，此页不在离线缓存中"
        case .timedOut: "加载超时"
        case .forbidden: "没有读取此页的权限"
        case .other: "这一页加载失败"
        }
    }

    var canRetry: Bool {
        switch self {
        case .unavailable, .forbidden: false
        default: true
        }
    }
}

struct PocketReaderPageLoading: View {
    let number: Int
    let ink: Color

    var body: some View {
        ProgressView()
            .tint(ink.opacity(0.65))
            .accessibilityLabel("正在加载第 \(number) 页")
            .accessibilityIdentifier("manga-reader-page-loading")
            .allowsHitTesting(false)
    }
}

struct PocketPageLoadError: View {
    let failure: PocketPageFailure
    let ink: Color
    var pageNumber: Int? = nil
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 13) {
            Text(failure.title)
                .font(.callout.weight(.medium))
                .accessibilityIdentifier(pageNumber.map { "manga-reader-vertical-error-\($0)" } ?? "manga-reader-page-error")
            if failure.canRetry {
                Button("重试", action: retry)
                    .buttonStyle(.bordered)
                    .tint(ink)
                    .controlSize(.large)
                    .accessibilityIdentifier(pageNumber.map { "manga-reader-vertical-retry-\($0)" } ?? "manga-reader-page-retry")
            }
        }
        .foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .padding(20)
    }
}

struct PocketVerticalReader: View {
    let pageCount: Int
    let jump: PocketReaderJump
    let fit: PocketReaderFit
    let allowsZoom: Bool
    let ink: Color
    let cachedImage: @MainActor (Int) -> UIImage?
    let loadImage: @MainActor (Int) async throws -> UIImage
    let onTap: () -> Void
    let onVisible: (Int?) -> Void

    @Namespace private var coordinateSpace
    @State private var appliedJump: PocketReaderJump
    @State private var loadCenter: Int
    @State private var visiblePage: Int?
    @State private var awaitingJump: Int?
    @State private var pageFailures: [Int: PocketPageFailure] = [:]
    @State private var zoomScale: CGFloat = 1
    @State private var pan: CGFloat = 0
    @GestureState private var currentZoom: CGFloat = 1
    @GestureState private var currentPan: CGFloat = 0

    init(
        pageCount: Int,
        jump: PocketReaderJump,
        fit: PocketReaderFit,
        allowsZoom: Bool,
        ink: Color,
        cachedImage: @escaping @MainActor (Int) -> UIImage?,
        loadImage: @escaping @MainActor (Int) async throws -> UIImage,
        onTap: @escaping () -> Void,
        onVisible: @escaping (Int?) -> Void
    ) {
        self.pageCount = pageCount
        self.jump = jump
        self.fit = fit
        self.allowsZoom = allowsZoom
        self.ink = ink
        self.cachedImage = cachedImage
        self.loadImage = loadImage
        self.onTap = onTap
        self.onVisible = onVisible
        _appliedJump = State(initialValue: jump)
        _loadCenter = State(initialValue: jump.page)
        _awaitingJump = State(initialValue: jump.page)
    }

    var body: some View {
        GeometryReader { viewport in
            let width = max(1, viewport.size.width)
            let height = viewport.size.height
            let scale = min(max(zoomScale * currentZoom, 1), 3)

            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 2) {
                        ForEach(1...pageCount, id: \.self) { number in
                            PocketVerticalPage(
                                number: number,
                                viewportWidth: width,
                                viewportHeight: height,
                                fit: fit,
                                zoom: scale,
                                pan: pan + currentPan,
                                shouldLoad: abs(number - loadCenter) <= 2,
                                failure: pageFailures[number],
                                coordinateSpace: coordinateSpace,
                                ink: ink,
                                cachedImage: cachedImage,
                                loadImage: loadImage,
                                onFailure: { pageFailures[number] = $0 },
                                onRetry: { pageFailures.removeValue(forKey: number) },
                                onTap: onTap
                            )
                            .id(number)
                        }
                    }
                }
                .coordinateSpace(name: coordinateSpace)
                .simultaneousGesture(zoomGesture, including: allowsZoom ? .all : .subviews)
                .simultaneousGesture(panGesture(pageWidth: width))
                .onChange(of: allowsZoom) { _, enabled in
                    if !enabled {
                        zoomScale = 1
                        pan = 0
                    }
                }
                .task(id: jump) {
                    let destination = jump.page
                    if appliedJump != jump {
                        appliedJump = jump
                        if awaitingJump == nil, loadCenter == destination {
                            onVisible(visiblePage)
                        } else {
                            loadCenter = destination
                            awaitingJump = destination
                            visiblePage = nil
                        }
                    }
                    await Task.yield()
                    guard !Task.isCancelled, appliedJump == jump,
                          awaitingJump == destination || loadCenter == destination else { return }
                    reader.scrollTo(destination, anchor: .top)
                    // The lazy stack can finish its first layout after the initial scroll request.
                    for delay in [Duration.milliseconds(100), .milliseconds(220)] {
                        try? await Task.sleep(for: delay)
                        guard !Task.isCancelled, awaitingJump == destination else { return }
                        reader.scrollTo(destination, anchor: .top)
                    }
                }
                .onPreferenceChange(PocketVerticalLocations.self) { locations in
                    Task { @MainActor in
                        updateVisiblePage(locations, viewportHeight: height)
                    }
                }
            }
            .overlay {
                if let awaitingJump {
                    PocketReaderPageLoading(number: awaitingJump, ink: ink)
                }
            }
        }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .updating($currentZoom) { value, current, _ in current = value.magnification }
            .onEnded { value in
                zoomScale = min(max(zoomScale * value.magnification, 1), 3)
                if zoomScale == 1 { pan = 0 }
            }
    }

    private func panGesture(pageWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($currentPan) { value, current, _ in
                if zoomScale > 1, abs(value.translation.width) > abs(value.translation.height) {
                    current = value.translation.width
                }
            }
            .onChanged { value in
                if awaitingJump != nil, abs(value.translation.height) > abs(value.translation.width) {
                    awaitingJump = nil
                }
            }
            .onEnded { value in
                guard zoomScale > 1, abs(value.translation.width) > abs(value.translation.height) else { return }
                let limit = pageWidth * (zoomScale - 1) / 2
                pan = min(max(pan + value.translation.width, -limit), limit)
            }
    }

    private func updateVisiblePage(_ locations: [Int: PocketVerticalLocation], viewportHeight: CGFloat) {
        guard viewportHeight > 0 else { return }
        let visible = locations.filter { _, location in
            location.frame.maxY > 0 && location.frame.minY < viewportHeight
        }
        if let awaitingJump {
            // A jump arrives when the target is on screen, even if its image failed.
            // The loading window should follow the viewport as the reader scrolls past it.
            guard let destination = visible[awaitingJump] else { return }
            self.awaitingJump = nil
            updateVisible(destination.isReady ? awaitingJump : nil)
            return
        }

        let readingLine = viewportHeight * 0.42
        let best = visible.min { left, right in
            let leftDistance = distance(from: readingLine, to: left.value.frame)
            let rightDistance = distance(from: readingLine, to: right.value.frame)
            return leftDistance == rightDistance ? left.key < right.key : leftDistance < rightDistance
        }
        if let best { loadCenter = best.key }
        updateVisible(best.flatMap { $0.value.isReady ? $0.key : nil })
    }

    private func updateVisible(_ page: Int?) {
        guard page != visiblePage else { return }
        visiblePage = page
        onVisible(page)
    }

    private func distance(from point: CGFloat, to frame: CGRect) -> CGFloat {
        max(frame.minY - point, point - frame.maxY, 0)
    }
}

private struct PocketVerticalLocation: Equatable, Sendable {
    let frame: CGRect
    let isReady: Bool
}

private struct PocketVerticalLocations: PreferenceKey {
    static let defaultValue: [Int: PocketVerticalLocation] = [:]

    static func reduce(value: inout [Int: PocketVerticalLocation], nextValue: () -> [Int: PocketVerticalLocation]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}

private struct PocketVerticalPage: View {
    let number: Int
    let viewportWidth: CGFloat
    let viewportHeight: CGFloat
    let fit: PocketReaderFit
    let zoom: CGFloat
    let pan: CGFloat
    let shouldLoad: Bool
    let failure: PocketPageFailure?
    let coordinateSpace: Namespace.ID
    let ink: Color
    let cachedImage: @MainActor (Int) -> UIImage?
    let loadImage: @MainActor (Int) async throws -> UIImage
    let onFailure: (PocketPageFailure) -> Void
    let onRetry: () -> Void
    let onTap: () -> Void

    @State private var image: UIImage?
    @State private var sourceSize: CGSize?

    var body: some View {
        let displayed = shouldLoad && failure == nil ? image ?? cachedImage(number) : nil
        let size = displayed?.size ?? sourceSize
        let aspect = pageAspect(for: size)
        let imageWidth = fittedWidth(for: aspect, sourceWidth: size?.width) * zoom
        let panLimit = max(0, (imageWidth - viewportWidth) / 2)
        let horizontalOffset = min(max(pan, -panLimit), panLimit)
        ZStack {
            if let displayed {
                Image(uiImage: displayed)
                    .resizable()
                    .scaledToFit()
                    .frame(width: imageWidth)
                    .offset(x: horizontalOffset)
                    .frame(width: viewportWidth)
                    .accessibilityLabel("第 \(number) 页漫画")
                    .accessibilityIdentifier("manga-reader-vertical-page-\(number)")
            } else if shouldLoad, let failure {
                PocketPageLoadError(failure: failure, ink: ink, pageNumber: number, retry: onRetry)
            } else if shouldLoad {
                PocketReaderPageLoading(number: number, ink: ink)
            }
        }
        .frame(width: viewportWidth, height: max(120, imageWidth / aspect))
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { point in
            if case .center = PocketPageTapRegion.region(at: point.x, width: viewportWidth, edgeWidth: .wide) { onTap() }
        }
        .background {
            GeometryReader { item in
                Color.clear.preference(
                    key: PocketVerticalLocations.self,
                    value: [number: PocketVerticalLocation(frame: item.frame(in: .named(coordinateSpace)), isReady: displayed != nil)]
                )
            }
        }
        .task(id: shouldLoad && failure == nil) {
            guard shouldLoad else {
                image = nil
                return
            }
            guard failure == nil, image == nil else { return }
            do {
                let loaded = try await loadImage(number)
                try Task.checkCancellation()
                sourceSize = loaded.size
                image = loaded
            } catch is CancellationError {
                // The page left the loading window or the reader closed.
            } catch {
                if !Task.isCancelled { onFailure(PocketPageFailure(error: error)) }
            }
        }
    }

    private func pageAspect(for size: CGSize?) -> CGFloat {
        guard let size, size.width > 0, size.height > 0 else { return 0.69 }
        return size.width / size.height
    }

    private func fittedWidth(for aspect: CGFloat, sourceWidth: CGFloat?) -> CGFloat {
        switch fit {
        case .automatic, .width: viewportWidth
        case .height: min(viewportWidth, max(1, viewportHeight * aspect))
        case .original: min(viewportWidth, sourceWidth ?? viewportWidth)
        }
    }
}

enum PocketPageTapRegion {
    case left
    case center
    case right

    static func region(at x: CGFloat, width: CGFloat, edgeWidth: PocketReaderTapWidth) -> Self {
        let edge = width * edgeWidth.fraction
        if x < edge { return .left }
        if x > width - edge { return .right }
        return .center
    }
}

struct PocketHorizontalReader: UIViewRepresentable {
    let index: Int
    let count: Int
    let images: [Int: [UIImage]]
    let fit: PocketReaderFit
    let allowsZoom: Bool
    let allowsPageSwipe: Bool
    let edgeTapWidth: PocketReaderTapWidth
    let onTap: (PocketPageTapRegion) -> Void
    let onSelect: (Int, [UIImage]) -> Void
    let onPagingActivityChanged: (Bool) -> Void

    func makeUIView(context: Context) -> PocketPagingScrollView {
        PocketPagingScrollView(frame: .zero)
    }

    func updateUIView(_ scrollView: PocketPagingScrollView, context: Context) {
        scrollView.onTap = onTap
        scrollView.onSelect = onSelect
        scrollView.onPagingActivityChanged = onPagingActivityChanged
        scrollView.edgeTapWidth = edgeTapWidth
        scrollView.allowsZoom = allowsZoom
        scrollView.update(
            index: index, count: count, images: images, fit: fit, allowsPageSwipe: allowsPageSwipe
        )
    }
}

final class PocketPagingScrollView: UIScrollView, UIScrollViewDelegate {
    private struct PageSnap: Equatable {
        let offset: CGPoint
        let releaseVelocity: CGFloat
    }

    private struct PageSettle {
        let start: CGPoint
        let end: CGPoint
        let startedAt: CFTimeInterval
        let duration: CFTimeInterval
        let initialSlope: CGFloat
    }

    // The reference recording peaks just under eight viewport widths per second.
    private static let maximumSettleWidthsPerSecond: CGFloat = 7.5

    var onTap: ((PocketPageTapRegion) -> Void)?
    var onSelect: ((Int, [UIImage]) -> Void)?
    var onPagingActivityChanged: ((Bool) -> Void)?
    var edgeTapWidth = PocketReaderTapWidth.narrow
    var allowsZoom = true {
        didSet {
            guard oldValue != allowsZoom else { return }
            for tile in tiles.values { tile.setZoomEnabled(allowsZoom) }
        }
    }

    private var selectedIndex = 0
    private var pageCount = 0
    private var images: [Int: [UIImage]] = [:]
    private var fit: PocketReaderFit = .automatic
    private var tiles: [Int: PocketZoomingScrollView] = [:]
    private var reusableTiles: [PocketZoomingScrollView] = []
    private var windowCenter: Int?
    private var viewport = CGSize.zero
    private var needsAlignment = true
    private var aligning = false
    private var dragStartIndex = 0
    private var dragStartOffset: CGFloat = 0
    private var pendingSnap: PageSnap?
    private var pageSettle: PageSettle?
    private var settleDisplayLink: CADisplayLink?
    private let pageTap = UITapGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        decelerationRate = .fast
        isDirectionalLockEnabled = true
        semanticContentAttribute = .forceLeftToRight
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        delaysContentTouches = false
        scrollsToTop = false
        panGestureRecognizer.maximumNumberOfTouches = 1

        pageTap.addTarget(self, action: #selector(tappedPage(_:)))
        addGestureRecognizer(pageTap)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            pendingSnap = nil
            stopPageSettle()
        }
    }

    func update(index: Int, count: Int, images: [Int: [UIImage]], fit: PocketReaderFit, allowsPageSwipe: Bool) {
        if pageCount != count || selectedIndex != index {
            if selectedIndex != index { tiles[selectedIndex]?.resetZoom() }
            selectedIndex = index
            pageCount = count
            needsAlignment = true
            setNeedsLayout()
        }
        if panGestureRecognizer.isEnabled != allowsPageSwipe {
            panGestureRecognizer.isEnabled = allowsPageSwipe
        }
        self.images = images
        self.fit = fit
        if !needsAlignment {
            for (index, tile) in tiles {
                tile.setImages(images[index] ?? [], fit: fit)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, pageCount > 0 else { return }
        guard viewport != bounds.size || needsAlignment else { return }
        viewport = bounds.size
        needsAlignment = false

        let interruptedSnap = pendingSnap != nil
        pendingSnap = nil
        aligning = true
        stopPageSettle()
        contentSize = CGSize(width: viewport.width * CGFloat(pageCount), height: viewport.height)
        layoutTiles(around: selectedIndex)
        setContentOffset(CGPoint(x: viewport.width * CGFloat(selectedIndex), y: 0), animated: false)
        if isDragging {
            dragStartIndex = selectedIndex
            dragStartOffset = contentOffset.x
        }
        aligning = false
        if interruptedSnap && !isDragging { onPagingActivityChanged?(false) }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            let velocity = panGestureRecognizer.velocity(in: self)
            guard pageCount > 1, abs(velocity.x) > abs(velocity.y),
                  tiles[nearestIndex]?.blocksPaging != true else { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !aligning, !needsAlignment, viewport.width > 0, pageCount > 0 else { return }
        let index = nearestIndex
        if windowCenter.map({ abs(index - $0) >= 2 }) ?? true { layoutTiles(around: index) }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pendingSnap = nil
        stopPageSettle()
        dragStartIndex = nearestIndex
        dragStartOffset = contentOffset.x
        onPagingActivityChanged?(true)
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                  targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard viewport.width > 0, pageCount > 1 else { return }
        let width = viewport.width
        let firstIndex = max(0, dragStartIndex - 1)
        let lastIndex = min(pageCount - 1, dragStartIndex + 1)
        let predictedPage = (targetContentOffset.pointee.x / width).rounded()
        var targetIndex = Int(min(max(predictedPage, CGFloat(firstIndex)), CGFloat(lastIndex)))

        // A brief flick can end just as UIKit begins dragging. Include its projected travel.
        let dragDistance = contentOffset.x - dragStartOffset
        let projectedTravel = targetContentOffset.pointee.x - contentOffset.x
        let releaseSpeed = abs(velocity.x)
        let releaseFollowsDrag = dragDistance.sign == velocity.x.sign
        let projectedFlick = releaseSpeed >= 0.24 && abs(projectedTravel) >= 22 && projectedTravel.sign == velocity.x.sign
        let isShortFlick = (abs(dragDistance) < 2 || releaseFollowsDrag)
            && (projectedFlick || (abs(dragDistance) >= 10 && releaseSpeed >= 0.14))
        let isDeliberateDrag = abs(dragDistance) >= 36 && (releaseSpeed < 0.14 || releaseFollowsDrag)
        if targetIndex == dragStartIndex, isShortFlick || isDeliberateDrag {
            let turnDirection = isShortFlick ? velocity.x : dragDistance
            targetIndex = turnDirection > 0 ? lastIndex : firstIndex
        }

        // The scroll view reports velocity in points per millisecond.
        pendingSnap = PageSnap(offset: CGPoint(x: CGFloat(targetIndex) * width, y: contentOffset.y),
                               releaseVelocity: velocity.x * 1_000)
        // UIKit owns the drag. Continue from its release velocity after choosing the page.
        targetContentOffset.pointee = contentOffset
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard let pendingSnap else {
            if !decelerate { finishPaging() }
            return
        }
        // The pan recognizer can still report dragging inside this callback.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingSnap == pendingSnap, !self.isDragging else { return }
            if self.isDecelerating {
                if #available(iOS 17.4, *) {
                    self.stopScrollingAndZooming()
                } else {
                    self.setContentOffset(self.contentOffset, animated: false)
                }
            }
            self.settlePage()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        settlePage()
    }

    private func settlePage() {
        guard !isDragging, settleDisplayLink == nil else { return }
        guard let pendingSnap else {
            finishPaging()
            return
        }
        let start = contentOffset
        let end = pendingSnap.offset
        let travel = end.x - start.x
        let distance = abs(travel)
        if UIAccessibility.isReduceMotionEnabled || distance <= 0.5 {
            setContentOffset(end, animated: false)
            finishPaging()
            return
        }

        let maximumSpeed = viewport.width * Self.maximumSettleWidthsPerSecond
        let forwardVelocity = travel > 0 ? pendingSnap.releaseVelocity : -pendingSnap.releaseVelocity
        let initialSpeed = min(max(forwardVelocity, 0), maximumSpeed)
        let travelFraction = min(distance / viewport.width, 1)
        let naturalDuration = min(0.16 + 0.16 * travelFraction, 0.27)
        // The curve never exceeds the larger of its starting speed and twice its average speed.
        let duration = max(naturalDuration, 2 * distance / maximumSpeed)
        let initialSlope = min(initialSpeed * duration / distance, 4)
        pageSettle = PageSettle(start: start, end: end, startedAt: CACurrentMediaTime(),
                               duration: CFTimeInterval(duration), initialSlope: initialSlope)
        let link = CADisplayLink(target: self, selector: #selector(advancePageSettle(_:)))
        if let refreshRate = window?.windowScene?.screen.maximumFramesPerSecond, refreshRate > 60 {
            let maximum = Float(refreshRate)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: maximum, preferred: maximum)
        }
        settleDisplayLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func advancePageSettle(_ link: CADisplayLink) {
        guard let pageSettle else { return }
        let progress = CGFloat(min(max((link.targetTimestamp - pageSettle.startedAt) / pageSettle.duration, 0), 1))
        let remaining = 1 - progress
        // Match the release speed, then ease both velocity and acceleration to zero at the page edge.
        let remainingSquared = remaining * remaining
        let easedProgress = progress * progress * (1 + 2 * remaining + 3 * remainingSquared)
            + pageSettle.initialSlope * progress * remainingSquared * remaining
        let x = pageSettle.start.x + (pageSettle.end.x - pageSettle.start.x) * easedProgress
        setContentOffset(CGPoint(x: x, y: pageSettle.end.y), animated: false)
        if progress == 1 { finishPaging() }
    }

    private func stopPageSettle() {
        settleDisplayLink?.invalidate()
        settleDisplayLink = nil
        pageSettle = nil
    }

    private func finishPaging() {
        stopPageSettle()
        pendingSnap = nil
        reportSelection()
        onPagingActivityChanged?(false)
    }

    private var nearestIndex: Int {
        guard viewport.width > 0, pageCount > 0 else { return selectedIndex }
        return min(max(Int((contentOffset.x / viewport.width).rounded()), 0), pageCount - 1)
    }

    private func layoutTiles(around center: Int) {
        windowCenter = center
        let visible = max(0, center - 2)...min(pageCount - 1, center + 2)
        for index in Array(tiles.keys) where !visible.contains(index) {
            guard let tile = tiles.removeValue(forKey: index) else { continue }
            tile.removeFromSuperview()
            tile.setImages([], fit: fit)
            reusableTiles.append(tile)
        }
        for index in visible {
            let tile: PocketZoomingScrollView
            if let existing = tiles[index] {
                tile = existing
            } else {
                tile = reusableTiles.popLast() ?? PocketZoomingScrollView(frame: .zero)
                tile.setZoomEnabled(allowsZoom)
                tiles[index] = tile
                addSubview(tile)
            }
            let frame = CGRect(x: CGFloat(index) * viewport.width, y: 0, width: viewport.width, height: viewport.height)
            if tile.frame != frame { tile.frame = frame }
            tile.setImages(images[index] ?? [], fit: fit)
        }
    }

    private func reportSelection() {
        guard !aligning, !needsAlignment else { return }
        let index = nearestIndex
        if index != selectedIndex {
            tiles[selectedIndex]?.resetZoom()
            selectedIndex = index
            // The scrolling window already contains the arriving page and moves when needed.
            onSelect?(index, images[index] ?? [])
        }
    }

    @objc private func tappedPage(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended, !isDragging, !isDecelerating, pendingSnap == nil, bounds.width > 0 else { return }
        let region = PocketPageTapRegion.region(
            at: tap.location(in: self).x - bounds.minX, width: bounds.width, edgeWidth: edgeTapWidth
        )
        if region == .center || tiles[selectedIndex]?.blocksPaging != true {
            onTap?(region)
        }
    }
}

private final class PocketZoomingScrollView: UIScrollView, UIScrollViewDelegate {
    private let spread = UIView()
    private let pageViews = [UIImageView(), UIImageView()]
    private var images: [UIImage] = []
    private var fit: PocketReaderFit = .automatic
    private var fittedViewport = CGSize.zero

    var blocksPaging: Bool {
        isZooming || zoomScale > minimumZoomScale + 0.01 || contentSize.width > bounds.width + 1
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        scrollsToTop = false
        addSubview(spread)
        for page in pageViews {
            page.contentMode = .scaleAspectFit
            spread.addSubview(page)
        }
    }

    required init?(coder: NSCoder) { nil }

    func setImages(_ newImages: [UIImage], fit newFit: PocketReaderFit) {
        guard fit != newFit || images.count != newImages.count
                || !zip(images, newImages).allSatisfy({ $0.0 === $0.1 }) else { return }
        images = newImages
        fit = newFit
        for (index, view) in pageViews.enumerated() {
            view.image = images.indices.contains(index) ? images[index] : nil
        }
        if zoomScale != minimumZoomScale { setZoomScale(minimumZoomScale, animated: false) }
        if images.isEmpty {
            spread.frame = .zero
            contentSize = .zero
            contentInset = .zero
            contentOffset = .zero
        }
        fittedViewport = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let viewport = bounds.size
        guard viewport != fittedViewport, viewport.width > 0, viewport.height > 0,
              let layout = fittedLayout(viewport: viewport) else { return }
        let previousScale = fittedViewport == .zero ? minimumZoomScale : zoomScale
        let focus = focusedPoint
        fittedViewport = viewport
        setZoomScale(minimumZoomScale, animated: false)
        spread.frame = CGRect(origin: .zero, size: layout.size)
        var x = CGFloat.zero
        for (view, pageWidth) in zip(pageViews, layout.widths) {
            view.frame = CGRect(x: x, y: 0, width: pageWidth, height: layout.size.height)
            x += pageWidth
        }
        contentSize = spread.frame.size
        setZoomScale(previousScale, animated: false)
        centerSpread()
        restoreFocus(focus)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { images.isEmpty ? nil : spread }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerSpread() }

    func resetZoom() {
        if zoomScale != minimumZoomScale { setZoomScale(minimumZoomScale, animated: false) }
        centerSpread()
        restoreFocus(nil)
    }

    func setZoomEnabled(_ enabled: Bool) {
        pinchGestureRecognizer?.isEnabled = enabled
        if !enabled { resetZoom() }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            let velocity = panGestureRecognizer.velocity(in: self)
            let canPan = abs(velocity.x) > abs(velocity.y)
                ? contentSize.width > bounds.width + 1
                : contentSize.height > bounds.height + 1
            guard canPan || zoomScale > minimumZoomScale + 0.01 else { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    private func fittedLayout(viewport: CGSize) -> (widths: [CGFloat], size: CGSize)? {
        let pages = images.map(\.size)
        guard let height = pages.map(\.height).max(),
              pages.allSatisfy({ $0.width > 0 && $0.height > 0 }) else { return nil }
        let widths = fit == .original
            ? pages.map(\.width)
            : pages.map { $0.width / $0.height * height }
        let width = widths.reduce(0, +)

        let widthScale = viewport.width / width
        let heightScale = viewport.height / height
        let containedScale = min(widthScale, heightScale)
        // Keep both sides of a spread or a wide scan visible before the reader zooms in.
        let keepsFullWidthAndHeight = pages.count > 1 || width >= height

        let scale: CGFloat
        switch fit {
        case .automatic, .height: scale = containedScale
        case .width: scale = keepsFullWidthAndHeight ? containedScale : widthScale
        case .original: scale = min(1, containedScale)
        }
        return (widths.map { $0 * scale }, CGSize(width: width * scale, height: height * scale))
    }

    private var focusedPoint: CGPoint? {
        guard fittedViewport != .zero, spread.frame.width > 0, spread.frame.height > 0 else { return nil }
        return CGPoint(
            x: (contentOffset.x + fittedViewport.width / 2) / spread.frame.width,
            y: (contentOffset.y + fittedViewport.height / 2) / spread.frame.height
        )
    }

    private func centerSpread() {
        let horizontal = max(0, (bounds.width - spread.frame.width) / 2)
        let vertical = max(0, (bounds.height - spread.frame.height) / 2)
        let inset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        if contentInset != inset { contentInset = inset }
    }

    private func restoreFocus(_ focus: CGPoint?) {
        let minX = -contentInset.left
        let minY = -contentInset.top
        let maxX = max(minX, contentSize.width - bounds.width + contentInset.right)
        let maxY = max(minY, contentSize.height - bounds.height + contentInset.bottom)
        let x = focus.map { $0.x * contentSize.width - bounds.width / 2 } ?? minX
        let y = focus.map { $0.y * contentSize.height - bounds.height / 2 } ?? minY
        let offset = CGPoint(x: min(max(x, minX), maxX), y: min(max(y, minY), maxY))
        if contentOffset != offset { contentOffset = offset }
    }
}
