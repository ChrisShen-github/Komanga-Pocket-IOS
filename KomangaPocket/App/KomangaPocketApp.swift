import SwiftUI

@main
@MainActor
struct KomangaPocketApp: App {
    private struct DownloadAvailability: Equatable {
        let scope: PocketProgressScope?
        let canTransfer: Bool
    }

    private struct CollectionIdentity: Hashable {
        let scope: PocketProgressScope?
        let demoScreen: PocketDemoScreen?
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var connection = ConnectionModel()
    @State private var demoScreen = PocketDemoScreen.launchSelection
    @State private var isAddingServer = false
    @AppStorage("pocket.appearance") private var appearance: PocketAppearance = .system

    init() {
        PocketReaderTurnGesture.migrate()
    }

    var body: some Scene {
        let availability = DownloadAvailability(
            scope: demoScreen == nil ? connection.progressScope : nil,
            canTransfer: demoScreen == nil && connection.canSyncProgress
        )
        WindowGroup {
            PocketCollectionTabs(
                connection: connection,
                profile: demoScreen == nil ? connection.profile : nil,
                appearance: $appearance,
                demoScreen: demoScreen,
                onExitDemo: { demoScreen = nil },
                onAddServer: { isAddingServer = true },
                onShowDemo: showDemoAction
            )
            .id(CollectionIdentity(scope: availability.scope, demoScreen: demoScreen))
            .sheet(isPresented: $isAddingServer) {
                PocketServerConnectionSheet(connection: connection, initialAddress: connection.initialAddress)
            }
            .background(PocketTheme.canvas.ignoresSafeArea())
            .tint(PocketTheme.accent)
            .task(id: demoScreen == nil) {
                if demoScreen == nil { await connection.restore() }
            }
            .task { await connection.watchNetworkAvailability() }
            .task(id: availability) {
                guard !Task.isCancelled else { return }
                await connection.downloads.updateAvailability(
                    scope: availability.scope,
                    canTransfer: availability.canTransfer,
                    loadChapter: { [weak connection] chapter in
                        guard let connection, connection.progressScope == availability.scope else {
                            throw CancellationError()
                        }
                        return try await connection.offlineDownloadChapter(chapter)
                    },
                    loadPage: { [weak connection] chapter, number in
                        guard let connection, connection.progressScope == availability.scope else {
                            throw CancellationError()
                        }
                        return try await connection.downloadPage(chapter, number: number)
                    }
                )
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { connection.downloads.resumeAfterForeground() }
            }
            .modifier(PocketLockGate())
            .preferredColorScheme(appearance.colorScheme)
        }
    }

    private var showDemoAction: (() -> Void)? {
        #if DEBUG
        return { demoScreen = .home }
        #else
        return nil
        #endif
    }
}
