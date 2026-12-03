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

    @GestureState private var isTracking = false

    private let thumbRadius: CGFloat = 9
    private var displayPage: Int { previewPage ?? page }

    var body: some View {
        GeometryReader { geometry in
            let trackWidth = max(1, geometry.size.width - thumbRadius * 2)
            let fraction = CGFloat(displayPage - 1) / CGFloat(pageCount - 1)
            let thumbX = thumbRadius + trackWidth * direction.position(for: fraction)
            let filled = trackWidth * fraction
            let fillStart = direction == .leftToRight ? thumbRadius : thumbX

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(ink.opacity(0.23))
                    .frame(width: trackWidth, height: 4)
                    .offset(x: thumbRadius)
                if filled > 0 {
                    Capsule()
                        .fill(ink)
                        .frame(width: filled, height: 4)
                        .offset(x: fillStart)
                }
                Circle()
                    .fill(ink)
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
