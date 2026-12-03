import SwiftUI
import UIKit

enum PocketTheme {
    static var canvas: Color { adaptive(0xFAF7F0, 0x171517) }
    static var paper: Color { adaptive(0xFFFCF7, 0x211D20) }
    static var subtle: Color { adaptive(0xF1EAE0, 0x2B2429) }
    static var ink: Color { adaptive(0x25201E, 0xFAF1ED) }
    static var secondaryInk: Color { adaptive(0x625652, 0xCBBDBF) }
    static var quietInk: Color { adaptive(0x71645C, 0xAE9FA5) }
    static var separator: Color { adaptive(0xDDD2C7, 0x4B3D45) }
    static var controlLine: Color { adaptive(0x87776D, 0x9A858F) }
    static var accent: Color { adaptive(0xA62954, 0xFFADC6) }
    static var onAccent: Color { adaptive(0xFFFFFF, 0x291520) }
    static var accentPressed: Color { adaptive(0x872043, 0xF197B5) }
    static var errorInk: Color { adaptive(0x9E2821, 0xFFB4A8) }
    static var errorSurface: Color { adaptive(0xF8DDD8, 0x422622) }
    static var readerBackground: Color { adaptive(0x100E10, 0x100E10) }
    static var readerInk: Color { adaptive(0xFAF1ED, 0xFAF1ED) }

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

struct PocketPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    private let fillsWidth: Bool
    private let isLoading: Bool

    init(fillsWidth: Bool = false, isLoading: Bool = false) {
        self.fillsWidth = fillsWidth
        self.isLoading = isLoading
    }

    func makeBody(configuration: Configuration) -> some View {
        let showsAccent = isEnabled || isLoading
        let accent = configuration.isPressed ? PocketTheme.accentPressed : PocketTheme.accent

        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(showsAccent ? PocketTheme.onAccent : PocketTheme.quietInk)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 48)
            .background(showsAccent ? accent : PocketTheme.subtle, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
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
