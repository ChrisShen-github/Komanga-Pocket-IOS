import SwiftUI

@main
@MainActor
struct KomangaPocketApp: App {
    private struct DownloadAvailability: Equatable {
        let scope: PocketProgressScope?
        let canTransfer: Bool
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var connection = ConnectionModel()
    @State private var demoScreen = PocketDemoScreen.launchSelection
    @AppStorage("pocket.appearance") private var appearance: PocketAppearance = .system

    var body: some Scene {
        let availability = DownloadAvailability(
            scope: demoScreen == nil ? connection.progressScope : nil,
            canTransfer: demoScreen == nil && connection.canSyncProgress
        )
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
            .task(id: availability) {
                guard !Task.isCancelled else { return }
                await connection.downloads.updateAvailability(
                    scope: availability.scope,
                    canTransfer: availability.canTransfer
                ) { [weak connection] chapter, number in
                    guard let connection, connection.progressScope == availability.scope else {
                        throw CancellationError()
                    }
                    return try await connection.downloadPage(chapter, number: number)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { connection.downloads.resumeAfterForeground() }
            }
        }
    }
}
