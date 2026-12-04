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
            if case .center = PocketPageTapRegion.region(at: point.x, width: viewportWidth, edgeWidth: .wide) { onTap() }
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

    static func region(at x: CGFloat, width: CGFloat, edgeWidth: PocketReaderTapWidth) -> Self {
        let edge = width * edgeWidth.fraction
        if x < edge { return .left }
        if x > width - edge { return .right }
        return .center
    }
}

struct PocketZoomablePage: UIViewRepresentable {
    let images: [UIImage]
    let presentationRevision: Int
    let fit: PocketReaderFit
    let allowsPageSwipe: Bool
    let edgeTapWidth: PocketReaderTapWidth
    let leftSwipePreview: [UIImage]?
    let rightSwipePreview: [UIImage]?
    let onTap: (PocketPageTapRegion) -> Void
    let onSwipePreview: (Bool) -> Void
    let onSwipe: (Bool, [UIImage]) -> Void

    func makeUIView(context: Context) -> PocketPageScrollView {
        PocketPageScrollView(frame: .zero)
    }

    func updateUIView(_ scrollView: PocketPageScrollView, context: Context) {
        scrollView.allowsPageSwipe = allowsPageSwipe
        scrollView.edgeTapWidth = edgeTapWidth
        scrollView.onPageTap = onTap
        scrollView.onSwipePreview = onSwipePreview
        scrollView.onPageSwipe = onSwipe
        scrollView.setContent(images, presentationRevision: presentationRevision, fit: fit)
        scrollView.setSwipePreviews(left: leftSwipePreview, right: rightSwipePreview)
    }
}

final class PocketPageScrollView: UIScrollView, UIScrollViewDelegate {
    var onPageTap: ((PocketPageTapRegion) -> Void)?
    var onSwipePreview: ((Bool) -> Void)?
    var onPageSwipe: ((Bool, [UIImage]) -> Void)?
    var edgeTapWidth = PocketReaderTapWidth.narrow
    var allowsPageSwipe = true {
        didSet {
            if !allowsPageSwipe, swipePresentation != nil { resetSwipePresentation() }
            let enable = allowsPageSwipe && !isZooming
            if pageSwipe.isEnabled != enable { pageSwipe.isEnabled = enable }
        }
    }

    private let spread = UIView()
    private let pageViews = [UIImageView(), UIImageView()]
    private let swipePanels = SwipePresentation()
    private let pageTap = UITapGestureRecognizer()
    private let pageSwipe = UIPanGestureRecognizer()
    private var images: [UIImage] = []
    private var presentationRevision: Int?
    private var fit: PocketReaderFit = .automatic
    private var fittedViewport = CGSize.zero
    private var leftSwipePreview: [UIImage]?
    private var rightSwipePreview: [UIImage]?
    private var swipePresentation: SwipePresentation?
    private var swipeAnimator: UIViewPropertyAnimator?
    private var committingSwipe = false
    private var dragStartTranslation: CGFloat = 0

    private static let edgeResistance: CGFloat = 0.18

    private final class SwipePanel: UIView {
        let pageViews = [UIImageView(), UIImageView()]
        var images: [UIImage] = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            for page in pageViews {
                page.contentMode = .scaleAspectFit
                addSubview(page)
            }
        }

        required init?(coder: NSCoder) { nil }
    }

    @MainActor
    private final class SwipePresentation {
        let overlay = UIView()
        let currentPanel = SwipePanel(frame: .zero)
        let leftPanel = SwipePanel(frame: .zero)
        let rightPanel = SwipePanel(frame: .zero)
        var neighborPanel: SwipePanel?
        var movesRight: Bool?
        var translation: CGFloat = 0

        init() {
            overlay.isUserInteractionEnabled = false
            overlay.accessibilityElementsHidden = true
            overlay.clipsToBounds = true
            overlay.isHidden = true
            overlay.addSubview(leftPanel)
            overlay.addSubview(rightPanel)
            overlay.addSubview(currentPanel)
        }
    }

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
        addSubview(swipePanels.overlay)

        pageTap.addTarget(self, action: #selector(tappedPage(_:)))
        addGestureRecognizer(pageTap)

        pageSwipe.minimumNumberOfTouches = 1
        pageSwipe.maximumNumberOfTouches = 1
        pageSwipe.addTarget(self, action: #selector(swipedPage(_:)))
        addGestureRecognizer(pageSwipe)
        panGestureRecognizer.require(toFail: pageSwipe)
    }

    required init?(coder: NSCoder) { nil }

    func setContent(_ newImages: [UIImage], presentationRevision newRevision: Int, fit newFit: PocketReaderFit) {
        guard presentationRevision != newRevision || fit != newFit || !sameImages(images, newImages) else { return }
        resetSwipePresentation()
        images = newImages
        presentationRevision = newRevision
        fit = newFit
        for (index, view) in pageViews.enumerated() {
            let image = images.indices.contains(index) ? images[index] : nil
            view.image = image
            swipePanels.currentPanel.pageViews[index].image = image
        }
        fittedViewport = .zero
        setNeedsLayout()
    }

    func setSwipePreviews(left: [UIImage]?, right: [UIImage]?) {
        leftSwipePreview = left
        rightSwipePreview = right

        let leftImages = right ?? []
        let rightImages = left ?? []
        if !sameImages(swipePanels.leftPanel.images, leftImages) {
            fillSwipePanel(swipePanels.leftPanel, with: leftImages)
        }
        if !sameImages(swipePanels.rightPanel.images, rightImages) {
            fillSwipePanel(swipePanels.rightPanel, with: rightImages)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let viewport = bounds.size
        if swipePresentation != nil, viewport != swipePanels.overlay.bounds.size {
            resetSwipePresentation()
        }
        if swipePanels.overlay.frame.origin != bounds.origin {
            swipePanels.overlay.frame.origin = bounds.origin
        }
        guard viewport != fittedViewport, viewport.width > 0, viewport.height > 0,
              let layout = fittedLayout(for: images, viewport: viewport) else { return }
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
        layoutSwipePanels()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { spread }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerSpread()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        resetSwipePresentation()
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
        let canStart = swipePresentation == nil || (swipeAnimator != nil && !committingSwipe)
        return allowsPageSwipe && canTurnPages && canStart
            && (leftSwipePreview != nil || rightSwipePreview != nil) && abs(velocity.x) > abs(velocity.y)
    }

    private var canTurnPages: Bool {
        !isZooming && zoomScale <= minimumZoomScale + 0.01 && contentSize.width <= bounds.width + 1
    }

    private func fittedLayout(for images: [UIImage], viewport: CGSize) -> (widths: [CGFloat], size: CGSize)? {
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

    @objc private func tappedPage(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended, !isZooming, swipePresentation == nil, bounds.width > 0 else { return }
        let region = PocketPageTapRegion.region(
            at: tap.location(in: self).x - bounds.minX,
            width: bounds.width,
            edgeWidth: edgeTapWidth
        )
        if case .center = region {
            onPageTap?(.center)
        } else if canTurnPages {
            onPageTap?(region)
        }
    }

    @objc private func swipedPage(_ swipe: UIPanGestureRecognizer) {
        let shift = swipe.translation(in: self)
        switch swipe.state {
        case .began:
            beginSwipePresentation()
            updateSwipePresentation(translation: dragStartTranslation + shift.x)
        case .changed:
            updateSwipePresentation(translation: dragStartTranslation + shift.x)
        case .ended:
            updateSwipePresentation(translation: dragStartTranslation + shift.x)
            settleSwipe(velocity: swipe.velocity(in: self).x, canCommit: allowsPageSwipe && canTurnPages)
        case .cancelled, .failed:
            settleSwipe(velocity: 0, canCommit: false)
        default:
            break
        }
    }

    private func swipePreview(movesRight: Bool) -> [UIImage]? {
        movesRight ? rightSwipePreview : leftSwipePreview
    }

    private func beginSwipePresentation() {
        guard canTurnPages, bounds.width > 0, bounds.height > 0 else { return }
        if let presentation = swipePresentation, let animator = swipeAnimator, !committingSwipe {
            let shown = presentation.currentPanel.layer.presentation()?.affineTransform().tx ?? presentation.translation
            animator.stopAnimation(true)
            swipeAnimator = nil
            dragStartTranslation = presentation.neighborPanel == nil ? shown / Self.edgeResistance : shown
            positionSwipe(presentation, at: shown)
            return
        }
        guard swipePresentation == nil else { return }
        dragStartTranslation = 0
        for (page, copy) in zip(pageViews, swipePanels.currentPanel.pageViews) {
            copy.frame = page.convert(page.bounds, to: self).offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        }
        swipePanels.overlay.frame.origin = bounds.origin
        swipePanels.overlay.isHidden = false
        spread.isHidden = true
        swipePresentation = swipePanels
    }

    private func updateSwipePresentation(translation: CGFloat) {
        guard let presentation = swipePresentation, swipeAnimator == nil else { return }
        if translation != 0 {
            let movesRight = translation > 0
            if presentation.movesRight != movesRight {
                presentation.movesRight = movesRight
                if let preview = swipePreview(movesRight: movesRight) {
                    presentation.neighborPanel = movesRight ? presentation.leftPanel : presentation.rightPanel
                    if preview.isEmpty { onSwipePreview?(movesRight) }
                } else {
                    presentation.neighborPanel = nil
                }
            }
        }
        let width = presentation.overlay.bounds.width
        let distance = min(max(translation, -width), width)
        positionSwipe(presentation, at: presentation.neighborPanel == nil ? distance * Self.edgeResistance : distance)
    }

    private func layoutSwipePanels() {
        swipePanels.overlay.frame = bounds
        let viewport = swipePanels.overlay.bounds
        for panel in [swipePanels.leftPanel, swipePanels.currentPanel, swipePanels.rightPanel] {
            panel.bounds = viewport
            panel.center = CGPoint(x: viewport.midX, y: viewport.midY)
        }
        fillSwipePanel(swipePanels.leftPanel, with: swipePanels.leftPanel.images)
        fillSwipePanel(swipePanels.rightPanel, with: swipePanels.rightPanel.images)
        positionSwipe(swipePanels, at: 0)
    }

    private func sameImages(_ first: [UIImage], _ second: [UIImage]) -> Bool {
        first.count == second.count && zip(first, second).allSatisfy { $0.0 === $0.1 }
    }

    private func fillSwipePanel(_ panel: SwipePanel, with images: [UIImage]) {
        panel.images = images
        let layout = fittedLayout(for: images, viewport: panel.bounds.size)
        var x = max(0, (panel.bounds.width - (layout?.size.width ?? 0)) / 2)
        let y = max(0, (panel.bounds.height - (layout?.size.height ?? 0)) / 2)
        for (index, page) in panel.pageViews.enumerated() {
            let image = images.indices.contains(index) ? images[index] : nil
            if page.image !== image { page.image = image }
            if image != nil, let layout {
                let width = layout.widths[index]
                page.frame = CGRect(x: x, y: y, width: width, height: layout.size.height)
                x += width
            }
        }
    }

    private func positionSwipe(_ presentation: SwipePresentation, at translation: CGFloat) {
        presentation.translation = translation
        let width = presentation.overlay.bounds.width
        presentation.currentPanel.transform = CGAffineTransform(translationX: translation, y: 0)
        presentation.leftPanel.transform = CGAffineTransform(translationX: translation - width, y: 0)
        presentation.rightPanel.transform = CGAffineTransform(translationX: translation + width, y: 0)
    }

    private func settleSwipe(velocity: CGFloat, canCommit: Bool) {
        guard let presentation = swipePresentation, swipeAnimator == nil else { return }
        let width = presentation.overlay.bounds.width
        let distance = abs(presentation.translation)
        let movesRight = presentation.movesRight == true
        let speedTowardTarget = velocity * (movesRight ? 1 : -1)
        let fastRelease = distance >= min(24, width * 0.15) && speedTowardTarget >= 650
        let commits = canCommit && presentation.neighborPanel != nil && swipePreview(movesRight: movesRight) != nil
            && onPageSwipe != nil
            && (distance >= width * 0.30 || fastRelease)
        let destination: CGFloat = commits ? (movesRight ? width : -width) : 0
        let remaining = destination - presentation.translation
        committingSwipe = commits

        if UIAccessibility.isReduceMotionEnabled || abs(remaining) <= 0.5 {
            positionSwipe(presentation, at: destination)
            finishSwipe(presentation, committedDirection: commits ? movesRight : nil)
            return
        }
        let duration = min(0.21, max(0.085, abs(remaining) / max(width * 4.5, abs(velocity))))
        let initialSpeed = max(0, velocity * duration / remaining)
        let animator = UIViewPropertyAnimator(
            duration: TimeInterval(duration),
            controlPoint1: CGPoint(x: 0.22, y: min(initialSpeed * 0.22, 0.55)),
            controlPoint2: CGPoint(x: 0.50, y: 1)
        ) { [weak self] in
            self?.positionSwipe(presentation, at: destination)
        }
        animator.addCompletion { [weak self, weak animator] position in
            guard position == .end, let self, let animator, self.swipeAnimator === animator else { return }
            self.finishSwipe(presentation, committedDirection: commits ? movesRight : nil)
        }
        swipeAnimator = animator
        animator.startAnimation()
    }

    private func finishSwipe(_ presentation: SwipePresentation, committedDirection: Bool?) {
        guard swipePresentation === presentation else { return }
        swipeAnimator = nil
        if let committedDirection, let onPageSwipe {
            onPageSwipe(committedDirection, presentation.neighborPanel?.images ?? [])
        } else {
            resetSwipePresentation()
        }
    }

    private func resetSwipePresentation() {
        swipeAnimator?.stopAnimation(true)
        swipeAnimator = nil
        committingSwipe = false
        dragStartTranslation = 0
        swipePresentation = nil
        swipePanels.overlay.isHidden = true
        swipePanels.neighborPanel = nil
        swipePanels.movesRight = nil
        positionSwipe(swipePanels, at: 0)
        spread.isHidden = false
    }
}
