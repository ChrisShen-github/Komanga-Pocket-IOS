import SwiftUI
import UIKit

struct PocketLockGate: ViewModifier {
    @AppStorage(PocketAppLock.preference) private var enabled = false
    @State private var lock = PocketAppLock()
    @State private var opened = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        ZStack {
            PocketTheme.canvas.ignoresSafeArea()
            // Don't mount the catalog on a locked launch. Once mounted, keep the
            // reader and its sheets alive across background/foreground cycles.
            if opened || !lock.locked {
                content
                    .environment(lock)
                    .allowsHitTesting(!lock.covered)
                    .accessibilityHidden(lock.covered)
            }
        }
        .background(PrivacyWindow(lock: lock, covered: lock.covered, scheme: scheme))
        .onChange(of: lock.locked, initial: true) { _, locked in
            if !locked { opened = true }
        }
        .onChange(of: enabled) { _, value in lock.preferenceChanged(value) }
        .onChange(of: phase, initial: true) { _, phase in
            switch phase {
            case .active: lock.activate()
            case .background: lock.background()
            default: lock.deactivate()
            }
        }
    }
}

// A root SwiftUI overlay sits underneath fullScreenCover and sheets. Use a
// window in this scene only, including when a reader is already presented.
private struct PrivacyWindow: UIViewRepresentable {
    let lock: PocketAppLock
    let covered: Bool
    let scheme: ColorScheme

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) {
        view.configuration = self
        view.refresh()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.dismiss() }

    final class Anchor: UIView {
        var configuration: PrivacyWindow?
        private var shield: UIWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: UIScene.willDeactivateNotification, object: nil)
            if let scene = window?.windowScene {
                NotificationCenter.default.addObserver(self, selector: #selector(coverBeforeSnapshot),
                                                       name: UIScene.willDeactivateNotification, object: scene)
            }
            refresh()
        }

        @objc private func coverBeforeSnapshot() {
            if configuration?.lock.enabled == true { show() }
        }

        func refresh() {
            guard window != nil, configuration?.covered == true else { dismiss(); return }
            show()
        }

        private func show() {
            guard let scene = window?.windowScene, let configuration else { return }
            let style: UIUserInterfaceStyle = configuration.scheme == .dark ? .dark : .light
            if let shield, shield.windowScene === scene {
                shield.overrideUserInterfaceStyle = style
                return
            }
            dismiss()
            window?.endEditing(true)
            let cover = UIWindow(windowScene: scene)
            cover.overrideUserInterfaceStyle = style
            cover.windowLevel = .alert + 1
            cover.backgroundColor = UIColor(PocketTheme.canvas)
            let host = UIHostingController(rootView: LockScreen(lock: configuration.lock))
            host.view.backgroundColor = UIColor(PocketTheme.canvas)
            host.view.accessibilityViewIsModal = true
            cover.rootViewController = host
            shield = cover
            cover.makeKeyAndVisible()
        }

        func dismiss() {
            guard let shield else { return }
            let restore = shield.isKeyWindow
            shield.isHidden = true
            self.shield = nil
            if restore { window?.makeKey() }
        }
    }
}

private struct LockScreen: View {
    let lock: PocketAppLock

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: PocketSpacing.md) {
                    if let icon = OnboardingView.appIcon {
                        Image(uiImage: icon)
                            .resizable().scaledToFit()
                            .frame(width: 86, height: 86)
                            .clipShape(.rect(cornerRadius: 19))
                            .accessibilityHidden(true)
                    }
                    Text("Komanga Pocket")
                        .font(PocketTypography.masthead)
                        .foregroundStyle(PocketTheme.ink)
                    Label("应用已锁定", systemImage: "lock.fill")
                        .font(PocketTypography.metadata)
                        .foregroundStyle(PocketTheme.secondaryInk)
                    if let message = lock.message {
                        Text(message).font(.footnote).foregroundStyle(PocketTheme.errorInk)
                    }
                    Button(action: { lock.unlock() }) {
                        Text(lock.busy ? "正在验证…" : "解锁")
                            .frame(minWidth: 132)
                    }
                    .accessibilityIdentifier("app-lock-unlock")
                    .buttonStyle(PocketPrimaryButtonStyle(isLoading: lock.busy))
                    .disabled(lock.busy || !lock.locked)
                    .padding(.top, PocketSpacing.xs)
                    Button(action: { lock.unlock(using: .passcode) }) {
                        Text("使用设备密码")
                            .font(PocketTypography.metadata.weight(.medium))
                            .foregroundStyle(PocketTheme.accent)
                            .frame(minWidth: 132, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PocketPressStyle())
                    .accessibilityIdentifier("app-lock-passcode")
                    .disabled(lock.busy || !lock.locked)
                    .opacity(lock.busy ? 0 : 1)
                    .accessibilityHidden(lock.busy)
                }
                .multilineTextAlignment(.center)
                .padding(PocketSpacing.lg)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(PocketTheme.canvas.ignoresSafeArea())
    }
}

struct PocketLockSetting: View {
    @Environment(PocketAppLock.self) private var lock

    var body: some View {
        Toggle(isOn: Binding(get: { lock.enabled }, set: { lock.setEnabled($0) })) {
            VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                Text("应用锁")
                if let message = lock.message {
                    Text(message).font(.footnote).foregroundStyle(PocketTheme.errorInk)
                }
            }
        }
        .tint(PocketTheme.accent)
        .disabled(lock.busy)
        .accessibilityIdentifier("app-lock-toggle")
    }
}
