import SwiftUI

enum PocketReaderTurnDirection: String {
    case following
    case left
    case right

    func advances(onRight right: Bool, defaultRight: Bool) -> Bool {
        switch self {
        case .following: right == defaultRight
        case .left: !right
        case .right: right
        }
    }
}

enum PocketReaderTurnGesture: String, CaseIterable, Hashable {
    case swipe
    case tap
    case off

    static let storageKey = "pocket.reader.turnGesture"

    var title: LocalizedStringKey {
        switch self {
        case .swipe: "滑动"
        case .tap: "点按"
        case .off: "关闭"
        }
    }

    static func migrate(from defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: storageKey) == nil else { return }

        let swipeKey = "pocket.reader.swipeTurnsPages"
        let tapKey = "pocket.reader.edgeTapTurnsPages"
        let wasSwiping = defaults.object(forKey: swipeKey) == nil || defaults.bool(forKey: swipeKey)
        let wasTapping = defaults.object(forKey: tapKey) == nil || defaults.bool(forKey: tapKey)
        let gesture: Self = wasSwiping ? .swipe : (wasTapping ? .tap : .off)
        defaults.set(gesture.rawValue, forKey: storageKey)
    }
}

enum PocketReaderTapWidth: Int, CaseIterable, Hashable {
    case veryNarrow = 10
    case narrow = 15
    case medium = 20
    case wide = 27

    static let storageKey = "pocket.reader.edgeTapWidth"

    var fraction: CGFloat { CGFloat(rawValue) / 100 }
}

struct PocketReaderTurnGestureSettings: View {
    let isRightToLeft: Bool

    @AppStorage(PocketReaderTurnGesture.storageKey) private var gesture = PocketReaderTurnGesture.swipe
    @AppStorage(PocketReaderTapWidth.storageKey) private var tapWidth = PocketReaderTapWidth.narrow
    @AppStorage("pocket.reader.swipeDirection") private var swipeDirection = PocketReaderTurnDirection.following.rawValue
    @AppStorage("pocket.reader.edgeTapDirection") private var tapDirection = PocketReaderTurnDirection.following.rawValue

    var body: some View {
        Picker("翻页手势", selection: $gesture) {
            ForEach(PocketReaderTurnGesture.allCases, id: \.self) { option in
                Text(option.title).tag(option)
            }
        }
        .accessibilityIdentifier("reader-pref-turn-gesture")

        switch gesture {
        case .swipe:
            Picker("滑动前进方向", selection: $swipeDirection) {
                Text(isRightToLeft ? "随阅读方向（右滑到下一页）" : "随阅读方向（左滑到下一页）")
                    .tag(PocketReaderTurnDirection.following.rawValue)
                Text("左滑到下一页").tag(PocketReaderTurnDirection.left.rawValue)
                Text("右滑到下一页").tag(PocketReaderTurnDirection.right.rawValue)
            }
            .accessibilityIdentifier("reader-pref-swipe-direction")
        case .tap:
            Picker("点按前进区域", selection: $tapDirection) {
                Text(isRightToLeft ? "随阅读方向（点左侧到下一页）" : "随阅读方向（点右侧到下一页）")
                    .tag(PocketReaderTurnDirection.following.rawValue)
                Text("点左侧到下一页").tag(PocketReaderTurnDirection.left.rawValue)
                Text("点右侧到下一页").tag(PocketReaderTurnDirection.right.rawValue)
            }
            .accessibilityIdentifier("reader-pref-edge-direction")

            Picker("边缘点按宽度", selection: $tapWidth) {
                ForEach(PocketReaderTapWidth.allCases, id: \.self) { width in
                    Text("每侧 \(width.rawValue)%").tag(width)
                }
            }
            .accessibilityIdentifier("reader-pref-edge-width")
        case .off:
            EmptyView()
        }
    }
}

enum PocketReaderProgressDirection: String {
    case leftToRight
    case rightToLeft

    func position(for fraction: CGFloat) -> CGFloat {
        self == .leftToRight ? fraction : 1 - fraction
    }
}

struct PocketReaderProgressControl: View {
    let page: Int
    let previewPage: Int?
    let pageCount: Int
    let direction: PocketReaderProgressDirection
    let ink: Color
    let onPreview: (Int?) -> Void
    let onCommit: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isTracking = false

    private let thumbRadius: CGFloat = 9
    private var displayPage: Int { previewPage ?? page }

    var body: some View {
        GeometryReader { geometry in
            let trackWidth = max(1, geometry.size.width - thumbRadius * 2)
            let fraction = CGFloat(displayPage - 1) / CGFloat(max(1, pageCount - 1))
            let thumbX = thumbRadius + trackWidth * direction.position(for: fraction)
            let filled = trackWidth * fraction
            let fillStart = direction == .leftToRight ? thumbRadius : thumbX

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(ink.opacity(0.25))
                    .frame(width: trackWidth, height: 3)
                    .offset(x: thumbRadius)
                if filled > 0 {
                    Capsule()
                        .fill(ink)
                        .frame(width: filled, height: 4)
                        .offset(x: fillStart)
                }
                Circle()
                    .fill(ink)
                    .frame(width: 13, height: 13)
                    .scaleEffect(isTracking && !reduceMotion ? 1.25 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isTracking)
                    .frame(width: thumbRadius * 2, height: thumbRadius * 2)
                    .offset(x: thumbX - thumbRadius)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(scrubGesture(trackWidth: trackWidth))
        }
        .frame(height: 44)
        .environment(\.layoutDirection, .leftToRight)
        .onChange(of: isTracking) { _, tracking in
            if !tracking { onPreview(nil) }
        }
        .onDisappear { onPreview(nil) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("跳到页码")
        .accessibilityValue("第 \(displayPage) 页，共 \(pageCount) 页")
        .accessibilityAdjustableAction { adjustment in
            switch adjustment {
            case .increment: onCommit(min(page + 1, pageCount))
            case .decrement: onCommit(max(page - 1, 1))
            @unknown default: break
            }
        }
        .accessibilityIdentifier("manga-reader-jump")
    }

    private func scrubGesture(trackWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($isTracking) { _, tracking, _ in tracking = true }
            .onChanged { event in
                onPreview(page(at: event.location.x, trackWidth: trackWidth))
            }
            .onEnded { event in
                onCommit(page(at: event.location.x, trackWidth: trackWidth))
                onPreview(nil)
            }
    }

    private func page(at x: CGFloat, trackWidth: CGFloat) -> Int {
        let normalized = min(max((x - thumbRadius) / trackWidth, 0), 1)
        return Int((direction.position(for: normalized) * CGFloat(pageCount - 1)).rounded()) + 1
    }
}
