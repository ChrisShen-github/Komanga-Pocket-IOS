import SwiftUI

struct PocketEPUBLineGuide: View {
    @Binding var position: Double
    let bandHeight: CGFloat
    let dimming: Double

    @Namespace private var track

    var body: some View {
        GeometryReader { viewport in
            let height = min(max(0, bandHeight), viewport.size.height)
            let travel = max(0, viewport.size.height - height)
            let top = travel * CGFloat(min(1, max(0, position)))
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    Color.black.opacity(dimming).frame(height: top)
                    Color.clear.frame(height: height)
                    Color.black.opacity(dimming).frame(height: max(0, travel - top))
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                Image(systemName: "line.3.horizontal")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(PocketTheme.onAccent)
                    .frame(width: 28, height: 25)
                    .background(PocketTheme.accent, in: Capsule())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(track)).onChanged { gesture in
                        guard travel > 0 else { return }
                        position = min(1, max(0, Double((gesture.location.y - height / 2) / travel)))
                    })
                    .accessibilityLabel("阅读辅助线")
                    .accessibilityValue(position.formatted(.percent.precision(.fractionLength(0))))
                    .accessibilityAdjustableAction { direction in
                        guard travel > 0 else { return }
                        let step = Double(height / travel)
                        switch direction {
                        case .increment: position = min(1, position + step)
                        case .decrement: position = max(0, position - step)
                        @unknown default: break
                        }
                    }
                    .position(x: max(22, viewport.size.width - 25), y: top + height / 2)
            }
            .coordinateSpace(name: track)
        }
    }
}
