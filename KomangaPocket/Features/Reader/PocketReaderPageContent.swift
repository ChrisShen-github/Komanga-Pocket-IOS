import SwiftUI
import UIKit

enum PocketReaderImageError: Error {
    case unavailable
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
        let task = Task { [weak self] in
            defer { self?.preparing[page] = nil }
            guard let bitmap = PocketArtworkView(artwork: artwork).bitmap,
                  let image = await bitmap.byPreparingForDisplay() else { throw PocketReaderImageError.unavailable }
            self?.store(image, for: page)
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

struct PocketPageLoadError: View {
    let ink: Color
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 13) {
            Text("这一页加载失败").font(.headline)
            Button("重试", action: retry)
                .buttonStyle(.bordered)
                .tint(ink)
                .controlSize(.large)
        }
        .foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .padding(20)
    }
}

struct PocketVerticalReader: View {
    let pageCount: Int
    let jump: PocketReaderJump
    let ink: Color
    let cachedImage: @MainActor (Int) -> UIImage?
    let loadImage: @MainActor (Int) async throws -> UIImage
    let onTap: () -> Void
    let onVisible: (Int?) -> Void

    @Namespace private var coordinateSpace
    @State private var position: Int?
    @State private var loadCenter: Int
    @State private var visiblePage: Int?
    @State private var awaitingJump: Int?
    @State private var zoomScale: CGFloat = 1
    @State private var pan: CGFloat = 0
    @GestureState private var currentZoom: CGFloat = 1
    @GestureState private var currentPan: CGFloat = 0

    init(
        pageCount: Int,
        jump: PocketReaderJump,
        ink: Color,
        cachedImage: @escaping @MainActor (Int) -> UIImage?,
        loadImage: @escaping @MainActor (Int) async throws -> UIImage,
        onTap: @escaping () -> Void,
        onVisible: @escaping (Int?) -> Void
    ) {
        self.pageCount = pageCount
        self.jump = jump
        self.ink = ink
        self.cachedImage = cachedImage
        self.loadImage = loadImage
        self.onTap = onTap
        self.onVisible = onVisible
        _position = State(initialValue: jump.page)
        _loadCenter = State(initialValue: jump.page)
        _awaitingJump = State(initialValue: jump.page)
    }

    var body: some View {
        GeometryReader { viewport in
            let width = max(1, viewport.size.width)
            let height = viewport.size.height
            let scale = min(max(zoomScale * currentZoom, 1), 3)
            let imageWidth = width * scale
            let panLimit = (imageWidth - width) / 2
            let offset = min(max(pan + currentPan, -panLimit), panLimit)

            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 2) {
                        ForEach(1...pageCount, id: \.self) { number in
                            PocketVerticalPage(
                                number: number,
                                viewportWidth: width,
                                imageWidth: imageWidth,
                                horizontalOffset: offset,
                                shouldLoad: abs(number - loadCenter) <= 2,
                                coordinateSpace: coordinateSpace,
                                ink: ink,
                                cachedImage: cachedImage,
                                loadImage: loadImage,
                                onTap: onTap
                            )
                            .id(number)
                        }
                    }
                    .scrollTargetLayout()
                }
                .coordinateSpace(name: coordinateSpace)
                .scrollPosition(id: $position, anchor: .top)
                .simultaneousGesture(zoomGesture)
                .simultaneousGesture(panGesture(pageWidth: width))
                .onChange(of: jump, initial: true) { _, destination in
                    loadCenter = destination.page
                    awaitingJump = destination.page
                    visiblePage = nil
                    position = destination.page
                    reader.scrollTo(destination.page, anchor: .top)
                }
                .onPreferenceChange(PocketVerticalLocations.self) { locations in
                    Task { @MainActor in
                        updateVisiblePage(locations, viewportHeight: height)
                    }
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
            guard visible[awaitingJump]?.isReady == true else { return }
            self.awaitingJump = nil
            updateVisible(awaitingJump)
            return
        }

        let readingLine = viewportHeight * 0.42
        let best = visible.min { left, right in
            distance(from: readingLine, to: left.value.frame) < distance(from: readingLine, to: right.value.frame)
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
    let imageWidth: CGFloat
    let horizontalOffset: CGFloat
    let shouldLoad: Bool
    let coordinateSpace: Namespace.ID
    let ink: Color
    let cachedImage: @MainActor (Int) -> UIImage?
    let loadImage: @MainActor (Int) async throws -> UIImage
    let onTap: () -> Void

    @State private var image: UIImage?
    @State private var aspectRatio: CGFloat = 0.69
    @State private var failed = false
    @State private var retry = 0

    private struct LoadRequest: Hashable {
        let enabled: Bool
        let retry: Int
    }

    var body: some View {
        let displayed = shouldLoad ? image ?? cachedImage(number) : nil
        let displayedAspectRatio = displayed.map { max(0.04, $0.size.width / max(1, $0.size.height)) } ?? aspectRatio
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
            } else if failed {
                PocketPageLoadError(ink: ink) { retry += 1 }
            } else if shouldLoad {
                ProgressView()
                    .tint(ink)
                    .accessibilityLabel("正在加载第 \(number) 页")
            }
        }
        .frame(width: viewportWidth, height: max(120, imageWidth / displayedAspectRatio))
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
        .task(id: LoadRequest(enabled: shouldLoad, retry: retry)) {
            guard shouldLoad else {
                image = nil
                return
            }
            guard image == nil else { return }
            failed = false
            do {
                let loaded = try await loadImage(number)
                try Task.checkCancellation()
                if loaded.size.height > 0 { aspectRatio = max(0.04, loaded.size.width / loaded.size.height) }
                image = loaded
            } catch {
                if !Task.isCancelled { failed = true }
            }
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
    let allowsPageSwipe: Bool
    let edgeTapWidth: PocketReaderTapWidth
    let onTap: (PocketPageTapRegion) -> Void
    let onSelect: (Int, [UIImage]) -> Void

    func makeUIView(context: Context) -> PocketPagingScrollView {
        PocketPagingScrollView(frame: .zero)
    }

    func updateUIView(_ scrollView: PocketPagingScrollView, context: Context) {
        scrollView.onTap = onTap
        scrollView.onSelect = onSelect
        scrollView.edgeTapWidth = edgeTapWidth
        scrollView.update(
            index: index, count: count, images: images, fit: fit, allowsPageSwipe: allowsPageSwipe
        )
    }
}

final class PocketPagingScrollView: UIScrollView, UIScrollViewDelegate {
    var onTap: ((PocketPageTapRegion) -> Void)?
    var onSelect: ((Int, [UIImage]) -> Void)?
    var edgeTapWidth = PocketReaderTapWidth.narrow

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
    private let pageTap = UITapGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        isPagingEnabled = true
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

        aligning = true
        contentSize = CGSize(width: viewport.width * CGFloat(pageCount), height: viewport.height)
        layoutTiles(around: selectedIndex)
        setContentOffset(CGPoint(x: viewport.width * CGFloat(selectedIndex), y: 0), animated: false)
        aligning = false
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

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { reportSelection() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        reportSelection()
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
            layoutTiles(around: index)
            onSelect?(index, images[index] ?? [])
        }
    }

    @objc private func tappedPage(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended, !isDragging, !isDecelerating, bounds.width > 0 else { return }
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
        guard let height = images.map(\.size.height).max(), height > 0 else { return nil }
        let widths = images.map { $0.size.width / max(1, $0.size.height) * height }
        let width = widths.reduce(0, +)
        guard width > 0 else { return nil }

        let scale: CGFloat
        switch fit {
        case .automatic: scale = min(viewport.width / width, viewport.height / height)
        case .width: scale = viewport.width / width
        case .height: scale = viewport.height / height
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
        contentOffset = CGPoint(x: min(max(x, minX), maxX), y: min(max(y, minY), maxY))
    }
}
