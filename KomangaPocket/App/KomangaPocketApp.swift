import SwiftUI

@main
@MainActor
struct KomangaPocketApp: App {
    @State private var connection = ConnectionModel()
    @State private var demoScreen = PocketDemoScreen.launchSelection
    @AppStorage("pocket.appearance") private var appearance: PocketAppearance = .system

    var body: some Scene {
        WindowGroup {
            Group {
                if let demoScreen {
                    PocketCollectionTabs(
                        connection: connection,
                        profile: nil,
                        appearance: $appearance,
                        demoScreen: demoScreen,
                        onExitDemo: { self.demoScreen = nil }
                    )
                } else if !connection.didRestore {
                    ProgressView("正在恢复连接")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let profile = connection.profile {
                    PocketCollectionTabs(connection: connection, profile: profile, appearance: $appearance)
                        .id(connection.progressScope)
                } else {
                    OnboardingView(
                        initialAddress: connection.initialAddress,
                        isConnecting: connection.isWorking,
                        errorMessage: connection.signInError
                    ) { address, credentials in
                        Task { await connection.connect(address: address, credentials: credentials) }
                    }
                    #if DEBUG
                    .safeAreaInset(edge: .bottom) {
                        Button("浏览演示漫画库") { demoScreen = .home }
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                            .foregroundStyle(PocketTheme.accent)
                            .disabled(connection.isWorking)
                    }
                    #endif
                }
            }
            .background(PocketTheme.canvas.ignoresSafeArea())
            .preferredColorScheme(appearance.colorScheme)
            .tint(PocketTheme.accent)
            .task(id: demoScreen == nil) {
                if demoScreen == nil { await connection.restore() }
            }
            .task { await connection.watchNetworkAvailability() }
        }
    }
}
