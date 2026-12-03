import SwiftUI
import UIKit

enum PocketReaderImageError: Error {
    case unavailable
}

@MainActor
final class PocketReaderImageCache {
    private let images = NSCache<NSNumber, UIImage>()

    init() {
        images.countLimit = 8
        images.totalCostLimit = 48 * 1024 * 1024
    }

    func image(for page: Int) -> UIImage? {
        images.object(forKey: NSNumber(value: page))
    }

    func store(_ image: UIImage, for page: Int) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        images.setObject(image, forKey: NSNumber(value: page), cost: cost)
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
        loadImage: @escaping @MainActor (Int) async throws -> UIImage,
        onTap: @escaping () -> Void,
        onVisible: @escaping (Int?) -> Void
    ) {
        self.pageCount = pageCount
        self.jump = jump
        self.ink = ink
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
        ZStack {
            if let image {
                Image(uiImage: image)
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
        .frame(width: viewportWidth, height: max(120, imageWidth / aspectRatio))
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { point in
            if case .center = PocketPageTapRegion.region(at: point.x, width: viewportWidth) { onTap() }
        }
        .background {
            GeometryReader { item in
                Color.clear.preference(
                    key: PocketVerticalLocations.self,
                    value: [number: PocketVerticalLocation(frame: item.frame(in: .named(coordinateSpace)), isReady: image != nil)]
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

    static func region(at x: CGFloat, width: CGFloat) -> Self {
        if x < width * 0.27 { return .left }
        if x > width * 0.73 { return .right }
        return .center
    }
}

struct PocketZoomablePage: UIViewRepresentable {
    let images: [UIImage]
    let fit: PocketReaderFit
    let allowsPageSwipe: Bool
    let onTap: (PocketPageTapRegion) -> Void
    let onSwipe: (Bool) -> Void

    func makeUIView(context: Context) -> PocketPageScrollView {
        PocketPageScrollView(frame: .zero)
    }

    func updateUIView(_ scrollView: PocketPageScrollView, context: Context) {
        scrollView.allowsPageSwipe = allowsPageSwipe
        scrollView.onPageTap = onTap
        scrollView.onPageSwipe = onSwipe
        scrollView.setContent(images, fit: fit)
    }
}

final class PocketPageScrollView: UIScrollView, UIScrollViewDelegate {
    var onPageTap: ((PocketPageTapRegion) -> Void)?
    var onPageSwipe: ((Bool) -> Void)?
    var allowsPageSwipe = true {
        didSet {
            let enable = allowsPageSwipe && !isZooming
            if pageSwipe.isEnabled != enable { pageSwipe.isEnabled = enable }
        }
    }

    private let spread = UIView()
    private let pageViews = [UIImageView(), UIImageView()]
    private let pageTap = UITapGestureRecognizer()
    private let pageSwipe = UIPanGestureRecognizer()
    private var images: [UIImage] = []
    private var fit: PocketReaderFit = .automatic
    private var fittedViewport = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        addSubview(spread)
        for page in pageViews {
            page.contentMode = .scaleAspectFit
            spread.addSubview(page)
        }

        pageTap.addTarget(self, action: #selector(tappedPage(_:)))
        addGestureRecognizer(pageTap)

        pageSwipe.minimumNumberOfTouches = 1
        pageSwipe.maximumNumberOfTouches = 1
        pageSwipe.addTarget(self, action: #selector(swipedPage(_:)))
        addGestureRecognizer(pageSwipe)
        panGestureRecognizer.require(toFail: pageSwipe)
    }

    required init?(coder: NSCoder) { nil }

    func setContent(_ newImages: [UIImage], fit newFit: PocketReaderFit) {
        let sameImages = images.count == newImages.count
            && zip(images, newImages).allSatisfy { $0.0 === $0.1 }
        guard !sameImages || fit != newFit else { return }
        images = newImages
        fit = newFit
        for (index, view) in pageViews.enumerated() {
            view.image = images.indices.contains(index) ? images[index] : nil
        }
        fittedViewport = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let viewport = bounds.size
        guard viewport != fittedViewport, viewport.width > 0, viewport.height > 0,
              let height = images.map(\.size.height).max(), height > 0 else { return }

        let widths = images.map { $0.size.width / max(1, $0.size.height) * height }
        let width = widths.reduce(0, +)
        guard width > 0 else { return }
        let previousScale = fittedViewport == .zero ? minimumZoomScale : zoomScale
        let focus = focusedPoint
        fittedViewport = viewport
        setZoomScale(minimumZoomScale, animated: false)
        let fitScale: CGFloat
        switch fit {
        case .automatic: fitScale = min(viewport.width / width, viewport.height / height)
        case .width: fitScale = viewport.width / width
        case .height: fitScale = viewport.height / height
        }
        spread.frame = CGRect(x: 0, y: 0, width: width * fitScale, height: height * fitScale)
        var x = CGFloat.zero
        for (view, naturalWidth) in zip(pageViews, widths) {
            let pageWidth = naturalWidth * fitScale
            view.frame = CGRect(x: x, y: 0, width: pageWidth, height: spread.frame.height)
            x += pageWidth
        }
        contentSize = spread.frame.size
        setZoomScale(previousScale, animated: false)
        centerSpread()
        restoreFocus(focus)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { spread }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerSpread()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        pageSwipe.isEnabled = false
        pageTap.isEnabled = false
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        pageSwipe.isEnabled = allowsPageSwipe
        pageTap.isEnabled = true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pageSwipe else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        let velocity = pageSwipe.velocity(in: self)
        return allowsPageSwipe && canTurnPages && abs(velocity.x) > abs(velocity.y)
    }

    private var canTurnPages: Bool {
        !isZooming && zoomScale <= minimumZoomScale + 0.01 && contentSize.width <= bounds.width + 1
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

    @objc private func tappedPage(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended, !isZooming, bounds.width > 0 else { return }
        let region = PocketPageTapRegion.region(at: tap.location(in: self).x - bounds.minX, width: bounds.width)
        if case .center = region {
            onPageTap?(.center)
        } else if canTurnPages {
            onPageTap?(region)
        }
    }

    @objc private func swipedPage(_ swipe: UIPanGestureRecognizer) {
        guard swipe.state == .ended, allowsPageSwipe, canTurnPages else { return }
        let shift = swipe.translation(in: self)
        guard abs(shift.x) > 40, abs(shift.x) > abs(shift.y) * 1.3 else { return }
        onPageSwipe?(shift.x > 0)
    }
}
