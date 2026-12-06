import SwiftUI
import UIKit

enum PocketTheme {
    static let canvasLightHex: UInt32 = 0xFAF7F0
    static let inkLightHex: UInt32 = 0x25201E
    static let inkDarkHex: UInt32 = 0xFAF1ED
    static let accentLightHex: UInt32 = 0xA62954
    static let accentDarkHex: UInt32 = 0xFFADC6
    static let readerBackgroundHex: UInt32 = 0x1F1C1F

    static var canvas: Color { adaptive(canvasLightHex, 0x171517) }
    static var paper: Color { adaptive(0xFFFCF7, 0x211D20) }
    static var subtle: Color { adaptive(0xF1EAE0, 0x2B2429) }
    static var ink: Color { adaptive(inkLightHex, inkDarkHex) }
    static var secondaryInk: Color { adaptive(0x625652, 0xCBBDBF) }
    static var quietInk: Color { adaptive(0x71645C, 0xAE9FA5) }
    static var separator: Color { adaptive(0xDDD2C7, 0x4B3D45) }
    static var controlLine: Color { adaptive(0x87776D, 0x9A858F) }
    static var accent: Color { adaptive(accentLightHex, accentDarkHex) }
    static var onAccent: Color { adaptive(0xFFFFFF, 0x291520) }
    static var accentPressed: Color { adaptive(0x872043, 0xF197B5) }
    static var blush: Color { adaptive(0xF7E4E8, 0x402A34) }
    static var lilac: Color { adaptive(0xEDE8F3, 0x322A3D) }
    static var apricot: Color { adaptive(0xF7E8DB, 0x3B2D27) }
    static var coverShadow: Color { adaptive(0x583C2F, 0x000000).opacity(0.14) }
    static var errorInk: Color { adaptive(0x9E2821, 0xFFB4A8) }
    static var errorSurface: Color { adaptive(0xF8DDD8, 0x422622) }
    static var readerBackground: Color { fixedColor(readerBackgroundHex) }
    static var readerInk: Color { fixedColor(inkDarkHex) }

    static func fixedColor(_ hex: UInt32) -> Color { adaptive(hex, hex) }

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

enum PocketSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let page: CGFloat = 20
    static let lg: CGFloat = 24
    static let xl: CGFloat = 32
    static let xxl: CGFloat = 40
    static let section: CGFloat = 48
}

enum PocketRadius {
    static let tag: CGFloat = 9
    static let cover: CGFloat = 8
    static let control: CGFloat = 14
    static let sheet: CGFloat = 22
}

enum PocketTypography {
    static let masthead: Font = .system(.largeTitle, design: .serif, weight: .semibold)
    static let sidebarTitle: Font = .system(.title2, design: .serif, weight: .semibold)
    static let pageTitle: Font = .largeTitle.weight(.semibold)
    static let sectionTitle: Font = .title2.weight(.semibold)
    static let heroTitle: Font = .title.weight(.semibold)
    static let mangaTitle: Font = .subheadline.weight(.semibold)
    static let metadata: Font = .subheadline
    static let caption: Font = .caption
    static let progress: Font = .footnote.monospacedDigit()
}

enum PocketMotion {
    static let press = Animation.spring(response: 0.24, dampingFraction: 0.88)
    static let layout = Animation.smooth(duration: 0.28)
    static let reveal = Animation.easeOut(duration: 0.22)
}

enum PocketFeedback {
    @MainActor
    static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    @MainActor
    static func impact() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }
}

struct PocketPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    var scale: CGFloat = 0.975

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed && isEnabled
        configuration.label
            .scaleEffect(isPressed && !reduceMotion ? scale : 1)
            .opacity(isPressed && reduceMotion ? 0.84 : 1)
            .animation(reduceMotion ? nil : PocketMotion.press, value: isPressed)
    }
}

struct PocketScrollEdge: View {
    let edge: Edge.Set

    var body: some View {
        PocketTheme.canvas
            .frame(height: 1)
            .background(PocketTheme.canvas, ignoresSafeAreaEdges: edge)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PocketCatalogBottomEdge: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), horizontalSizeClass != .regular {
            // The floating tab bar draws its own transition over the scroll content.
            content.scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                PocketScrollEdge(edge: .bottom)
            }
        }
    }
}

struct PocketPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let fillsWidth: Bool
    private let isLoading: Bool

    init(fillsWidth: Bool = false, isLoading: Bool = false) {
        self.fillsWidth = fillsWidth
        self.isLoading = isLoading
    }

    func makeBody(configuration: Configuration) -> some View {
        let showsAccent = isEnabled || isLoading
        let accent = configuration.isPressed ? PocketTheme.accentPressed : PocketTheme.accent
        let isPressed = configuration.isPressed && isEnabled

        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(showsAccent ? PocketTheme.onAccent : PocketTheme.quietInk)
            .padding(.horizontal, PocketSpacing.page)
            .padding(.vertical, PocketSpacing.sm)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 48)
            .background(showsAccent ? accent : PocketTheme.subtle, in: RoundedRectangle(cornerRadius: PocketRadius.control))
            .contentShape(Rectangle())
            .scaleEffect(isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : PocketMotion.press, value: isPressed)
    }
}

enum PocketAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
