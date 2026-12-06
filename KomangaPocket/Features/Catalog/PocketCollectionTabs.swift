import SwiftUI
import UIKit

struct PocketCollectionTabs: View {
    private enum Tab {
        case home, library, me
    }

    private enum ReaderContent {
        case pages(PocketPagePipeline?)
        case epub(Result<KomgaEPUBAccess, Error>)
    }

    private struct ReadingSelection: Identifiable {
        let manga: PocketManga
        let chapter: PocketChapter
        let content: ReaderContent

        var id: String { chapter.id }

        var pipeline: PocketPagePipeline? {
            guard case let .pages(pipeline) = content else { return nil }
            return pipeline
        }
    }

    private struct CoverWarmupRequest: Equatable {
        let scope: PocketProgressScope
        let catalogRevision: Int
    }

    let connection: ConnectionModel
    let profile: ServerProfile?
    @Binding var appearance: PocketAppearance
    private let demoScreen: PocketDemoScreen?
    private let onExitDemo: () -> Void
    private let onAddServer: () -> Void
    private let onShowDemo: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var libraryCoverTransition
    @AppStorage(PocketReadAhead.storageKey) private var readAheadPages = PocketReadAhead.standard.rawValue
    @State private var progress = PocketReadingModel()
    @State private var favorites = PocketFavoritesModel()
    @State private var bookmarks = PocketBookmarks()
    @State private var libraryPresentation: PocketCatalogLibraryState
    @State private var tab: Tab
    @State private var sidebarVisibility: NavigationSplitViewVisibility = .all
    @State private var requestedSidebarVisibility: NavigationSplitViewVisibility = .all
    @State private var homePath = NavigationPath()
    @State private var libraryPath: [PocketManga]
    @State private var series: [PocketManga] = []
    @State private var serverRecents: [PocketManga] = []
    @State private var recentlyAdded: [PocketManga] = []
    @State private var recentlyUpdated: [PocketManga] = []
    @State private var collections: [PocketServerCollection] = []
    @State private var pendingCatalogItems: [PocketManga] = []
    @State private var pendingCatalogPage: Int?
    @State private var pendingCatalogWatermark: Date?
    @State private var pendingCatalogLibraries: [String: String]?
    @State private var catalogSnapshot: PocketCachedCatalog?
    @State private var didLoad = false
    @State private var isFetching = false
    @State private var loadError: String?
    @State private var reading: ReadingSelection?
    @State private var readerChapters: [PocketChapter] = []
    @State private var showingCachedCatalog = false
    @State private var catalogRevision = 0
    @State private var warmedCatalogRevision: Int?
    @State private var didOpenDemoReader = false

    init(
        connection: ConnectionModel,
        profile: ServerProfile?,
        appearance: Binding<PocketAppearance>,
        demoScreen: PocketDemoScreen? = nil,
        onExitDemo: @escaping () -> Void,
        onAddServer: @escaping () -> Void,
        onShowDemo: (() -> Void)?
    ) {
        self.connection = connection
        self.profile = profile
        _appearance = appearance
        self.demoScreen = demoScreen
        self.onExitDemo = onExitDemo
        self.onAddServer = onAddServer
        self.onShowDemo = onShowDemo
        _libraryPresentation = State(initialValue: PocketCatalogLibraryState(remembersLayout: demoScreen == nil))
        let initialTab: Tab = switch demoScreen {
        case .library, .detail: .library
        case .me: .me
        default: .home
        }
        _tab = State(initialValue: initialTab)
        _libraryPath = State(initialValue: demoScreen == .detail ? Array(PocketDemoCatalog.manga.prefix(1)) : [])
    }

    private var isDemo: Bool { demoScreen != nil }
    private var showsBrowsing: Bool { isDemo || profile != nil }
    private var addServerAction: (() -> Void)? {
        connection.didRestore && !showsBrowsing ? onAddServer : nil
    }
    private var libraryItems: [PocketManga] {
        if isDemo { return PocketDemoCatalog.manga }
        let active = Dictionary(activeSeries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return series.map { manga in active[manga.id].map { manga.featuring($0.featured) } ?? manga }
    }

    private var homeItems: [PocketManga] {
        if isDemo { return PocketDemoCatalog.manga }
        let reading = activeSeries
        let ids = Set(reading.map(\.id))
        return reading + Array(series.lazy.filter { !ids.contains($0.id) }.prefix(18))
    }

    private var activeSeries: [PocketManga] {
        let catalog = Dictionary(series.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteBySeries = Dictionary(serverRecents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var used: Set<String> = []
        var combined: [PocketManga] = []

        for local in progress.recent where !local.completed {
            let remote = remoteBySeries[local.mangaID]
            let remoteChapter = remote?.featured
            if progress.prefersServer(remoteChapter?.serverProgress, over: local) { continue }
            guard used.insert(local.mangaID).inserted else { continue }
            let metadata = remote ?? catalog[local.mangaID] ?? PocketManga(
                id: local.mangaID, title: local.mangaTitle, author: "", summary: "", libraryName: "",
                cover: .coverReference(local.mangaID), featured: nil
            )
            let chapter = historyChapter(local, isRead: local.baseline?.completed == true)
            combined.append(metadata.featuring(chapter))
        }

        for remote in serverRecents {
            guard let featured = remote.featured else { continue }
            if let local = progress.records[featured.id], local.completed,
               !progress.prefersServer(featured.serverProgress, over: local) { continue }
            guard used.insert(remote.id).inserted else { continue }
            let actual = progress.presenting(featured)
            if !actual.isRead { combined.append(remote.featuring(actual)) }
        }
        return combined
    }
    private var errorMessage: String? { isDemo ? nil : loadError ?? connection.connectionError }
    private var isLoading: Bool { !isDemo && (isFetching || connection.isWorking) }

    private var coverWarmupRequest: CoverWarmupRequest? {
        guard !isDemo, scenePhase == .active, reading == nil,
              connection.networkAvailable, connection.libraries != nil,
              warmedCatalogRevision != catalogRevision, !series.isEmpty,
              didLoad || showingCachedCatalog || !isFetching,
              let scope = connection.progressScope else { return nil }
        return CoverWarmupRequest(scope: scope, catalogRevision: catalogRevision)
    }

    var body: some View {
        let warmup = coverWarmupRequest
        let retryScope = !isDemo && scenePhase == .active && connection.canSyncProgress ? connection.progressScope : nil
        navigation
        .fullScreenCover(isPresented: Binding(get: { reading != nil }, set: { if !$0 { closeReader() } })) {
            if let reading { reader(reading) }
        }
        .modifier(conflictDialog(inReader: false))
        .environment(\.pocketCoverLoader, coverLoader)
        .task(id: connection.progressScope) { await restoreCatalog() }
        .task(id: retryScope) {
            guard let retryScope, !Task.isCancelled, retryScope == connection.progressScope else { return }
            progress.activate(retryScope)
            await progress.retryPending(connection: connection)
        }
        .task(id: warmup, priority: .utility) {
            guard let warmup else { return }
            do {
                try await Task.sleep(for: .milliseconds(350))
                try await connection.warmMissingCovers(in: series.map(\.id), scope: warmup.scope)
                try Task.checkCancellation()
                warmedCatalogRevision = warmup.catalogRevision
            } catch {
                // Browsing and foreground cover requests continue independently of this pass.
            }
        }
        .task(id: connection.libraries) {
            if demoScreen == .reader, !didOpenDemoReader,
               let manga = homeItems.first, let chapter = manga.featured {
                didOpenDemoReader = true
                openReader(manga, chapter, chapters: PocketDemoCatalog.chapters)
            }
            if !isDemo, let libraryNames = catalogLibraryNames,
               !didLoad || libraryNames != catalogSnapshot?.libraries { await refreshShelf() }
        }
        .onChange(of: scenePhase) { _, phase in
            guard !isDemo, phase == .active else { return }
            Task {
                if connection.connectionError != nil { await connection.refresh() }
                if let catalogSnapshot, catalogSnapshot.updated.timeIntervalSinceNow < -300 {
                    await refreshShelf()
                } else {
                    await fetchRecents()
                }
            }
        }
    }

    private var coverLoader: PocketCoverLoader? {
        guard !isDemo, let scope = connection.progressScope else { return nil }
        return PocketCoverLoader(allowsNetwork: connection.libraries != nil, scope: scope) { id in
            try await connection.cover(seriesID: id)
        }
    }

    @ViewBuilder
    private var navigation: some View {
        if horizontalSizeClass == .regular {
            NavigationSplitView(columnVisibility: $sidebarVisibility) {
                List(selection: Binding<Tab?>(get: { tab }, set: { if let value = $0 { tab = value } })) {
                    Text(verbatim: "Komanga Pocket")
                        .font(PocketTypography.sidebarTitle)
                        .foregroundStyle(PocketTheme.ink)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.72)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 6)
                        .listRowSeparator(.hidden)
                        .selectionDisabled()
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("ipad-sidebar-wordmark")
                    sidebarRow("首页", systemImage: "house", tab: .home)
                    sidebarRow("漫画库", systemImage: "books.vertical", tab: .library)
                    sidebarRow("我的", systemImage: "person.crop.circle", tab: .me)
                }
                .scrollContentBackground(.hidden)
                .background(PocketTheme.paper)
                .navigationSplitViewColumnWidth(min: 228, ideal: 252, max: 276)
                .toolbar(removing: .sidebarToggle)
                .toolbar(.hidden, for: .navigationBar)
                // Keep this control visible even when the sidebar has no navigation bar.
                .safeAreaInset(edge: .top, spacing: 0) {
                    sidebarControl(expand: false)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, PocketSpacing.md)
                        .background(PocketTheme.paper)
                }
            } detail: {
                Group {
                    switch tab {
                    case .home: homeTab
                    case .library: libraryTab
                    case .me: accountTab
                    }
                }
                .toolbar(removing: .sidebarToggle)
                // All tabs share the same fixed control when the sidebar is hidden.
                .safeAreaInset(edge: .top, spacing: 0) {
                    if sidebarVisibility == .detailOnly {
                        sidebarControl(expand: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, PocketSpacing.page)
                            .background(PocketTheme.canvas)
                    }
                }
            }
            .navigationSplitViewStyle(.balanced)
            .task(id: sidebarVisibility) {
                // iPadOS can change the native column preference while rotating.
                let requested = requestedSidebarVisibility
                guard sidebarVisibility != requested else { return }
                await Task.yield()
                guard !Task.isCancelled, requestedSidebarVisibility == requested,
                      sidebarVisibility != requested else { return }
                sidebarVisibility = requested
            }
        } else {
            if #available(iOS 26.0, *) {
                compactTabs
                    .tabBarMinimizeBehavior(.never)
            } else {
                compactTabs
            }
        }
    }

    private func sidebarControl(expand: Bool) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : PocketMotion.layout) {
                let visibility: NavigationSplitViewVisibility = expand ? .all : .detailOnly
                requestedSidebarVisibility = visibility
                sidebarVisibility = visibility
            }
        } label: {
            Image(systemName: "sidebar.leading")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(PocketTheme.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PocketPressStyle(scale: 0.94))
        .accessibilityLabel(expand ? Text("展开侧边栏") : Text("收起侧边栏"))
        .accessibilityIdentifier(expand ? "ipad-sidebar-expand" : "ipad-sidebar-collapse")
    }

    private func sidebarRow(_ title: LocalizedStringKey, systemImage: String, tab item: Tab) -> some View {
        Label(title, systemImage: systemImage)
            .listItemTint(tab == item ? PocketTheme.accent : PocketTheme.ink)
            .tag(item)
    }

    private var compactTabs: some View {
        TabView(selection: $tab) {
            compactTabBackground(homeTab)
                .tabItem { Label("首页", systemImage: "house") }.tag(Tab.home)
            compactTabBackground(libraryTab)
                .tabItem { Label("漫画库", systemImage: "books.vertical") }.tag(Tab.library)
            compactTabBackground(accountTab)
                .tabItem { Label("我的", systemImage: "person.crop.circle") }.tag(Tab.me)
        }
    }

    @ViewBuilder
    private func compactTabBackground<Content: View>(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.toolbarBackgroundVisibility(.hidden, for: .tabBar)
        } else {
            content
                .toolbarBackground(PocketTheme.paper, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
        }
    }

    private var homeTab: some View {
        NavigationStack(path: $homePath) {
            PocketCatalogHome(
                manga: homeItems, isDemo: isDemo, isLoading: isLoading, errorMessage: errorMessage,
                onRefresh: reload, onSearch: { tab = .library }, onOpen: { homePath.append($0) },
                onContinue: { openReader($0, $1) }, recentlyAdded: recentlyAdded,
                recentlyUpdated: recentlyUpdated, collections: collections,
                onOpenCollection: { homePath.append($0) },
                showsBrowsing: showsBrowsing, onAddServer: addServerAction
            )
            .navigationDestination(for: PocketManga.self, destination: detail)
            .navigationDestination(for: PocketServerCollection.self) { collection in
                PocketServerCollectionView(collection: collection, load: { try await connection.collectionSeries(collection.id) }) {
                    homePath.append($0)
                }
            }
        }
    }

    private var libraryTab: some View {
        NavigationStack(path: $libraryPath) {
            PocketCatalogLibrary(
                manga: libraryItems, isDemo: isDemo, isLoading: isLoading, errorMessage: errorMessage,
                onRefresh: reload, onOpen: openLibraryManga, presentationState: libraryPresentation,
                favoriteFolders: favorites.folders,
                coverTransitionNamespace: reduceMotion ? nil : libraryCoverTransition,
                showsBrowsing: showsBrowsing, onAddServer: addServerAction
            )
            .navigationDestination(for: PocketManga.self, destination: libraryDetail)
        }
    }

    private func openLibraryManga(_ manga: PocketManga) {
        guard libraryPath.isEmpty else { return }
        libraryPath.append(manga)
    }

    @ViewBuilder
    private func libraryDetail(_ manga: PocketManga) -> some View {
        if #available(iOS 18.0, *), !reduceMotion, demoScreen != .detail {
            detail(manga).navigationTransition(.zoom(sourceID: manga.id, in: libraryCoverTransition))
        } else {
            detail(manga)
        }
    }

    private var accountTab: some View {
        NavigationStack {
            if isDemo {
                demoAccount
            } else {
                PocketAccountView(connection: connection, profile: profile, appearance: $appearance,
                                  records: progress.recent, favorites: favorites,
                                  onReadHistory: openHistory, onReadDownload: { openReader($0, $1) },
                                  onAddServer: onAddServer, onShowDemo: onShowDemo)
            }
        }
    }

    private func restoreCatalog() async {
        let scope = isDemo ? nil : connection.progressScope
        progress.activate(scope)
        favorites.activate(scope)
        bookmarks.activate(scope)
        guard let scope else { return }
        async let offlineDownloads: Void = connection.downloads.activate(scope)
        await restoreCatalogSnapshot(in: scope)
        await offlineDownloads
    }

    @ViewBuilder
    private func reader(_ selection: ReadingSelection) -> some View {
        switch selection.content {
        case .pages:
            mangaReader(selection)
        case .epub(.success(let access)):
            PocketEPUBReader(
                manga: selection.manga, chapter: selection.chapter, access: access,
                onProgressChange: { fraction in
                    guard reading?.id == selection.id, connection.progressScope == access.scope else { return }
                    progress.recordEPUBProgress(fraction, manga: selection.manga, chapter: selection.chapter, in: access.scope)
                },
                onClose: closeReader
            )
                .id(selection.id)
        case .epub(.failure(let error)):
            VStack(spacing: PocketSpacing.md) {
                ContentUnavailableView("无法打开 EPUB", systemImage: "book.closed",
                                       description: Text(error.localizedDescription))
                Button("返回", action: closeReader)
                    .buttonStyle(PocketPrimaryButtonStyle())
            }
            .padding(PocketSpacing.page)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PocketTheme.canvas.ignoresSafeArea())
        }
    }

    private func mangaReader(_ selection: ReadingSelection) -> some View {
        let chapter = selection.chapter
        let previous = adjacentChapter(to: chapter, offset: -1)
        let next = adjacentChapter(to: chapter, offset: 1)
        return PocketMangaReader(
            mangaTitle: selection.manga.title, chapter: chapter, isDemo: isDemo,
            loadPage: { number in
                if isDemo { return .pageTile(number - 1) }
                guard let pipeline = selection.pipeline else { throw KomgaConnectionError.pageUnavailable }
                return try await pipeline.page(number)
            },
            onClose: closeReader,
            onSuspend: {
                guard !isDemo, reading?.id == chapter.id else { return }
                progress.flush(bookID: chapter.id, connection: connection)
            },
            onPageRead: { page, complete in
                guard !isDemo, reading?.id == chapter.id, let scope = connection.progressScope else { return }
                progress.record(page: page, completed: complete, manga: selection.manga, chapter: chapter, connection: connection)
                PocketReadingStore().markReadingDay(in: scope)
            },
            syncStatus: isDemo ? nil : progress.syncStatus(bookID: chapter.id, canReachServer: connection.canSyncProgress),
            onPreviousChapter: previous.map { previous in { openReader(selection.manga, previous, chapters: readerChapters) } },
            onNextChapter: next.map { next in { openReader(selection.manga, next, chapters: readerChapters) } },
            isBookmarked: isDemo ? nil : { bookmarks.contains($0, in: chapter.id) },
            onToggleBookmark: isDemo ? nil : { bookmarks.toggle($0, in: chapter.id) },
            onPageVisible: { selection.pipeline?.didPresent($0) }
        )
        .id(chapter.id)
        .onChange(of: readAheadPages) { _, count in
            selection.pipeline?.setReadAhead(PocketReadAhead(rawValue: count) ?? .standard)
        }
        .task(id: chapter.id) {
            if readerChapters.isEmpty { await findReaderChapters(for: selection) }
        }
        .modifier(conflictDialog(inReader: true))
    }

    private var demoAccount: some View {
        Form {
            Section("当前漫画库") {
                LabeledContent("来源", value: "演示漫画")
                LabeledContent("作品", value: "\(homeItems.count) 部")
                Button("退出演示", action: onExitDemo)
            }
            .listRowBackground(PocketTheme.paper)
            Section("外观") {
                Picker("主题", selection: $appearance) {
                    ForEach(PocketAppearance.allCases) { option in Text(option.title).tag(option) }
                }
            }
            .listRowBackground(PocketTheme.paper)
            Section("关于") {
                LabeledContent("应用", value: "Komanga Pocket")
                PocketAboutAuthor()
            }
            .listRowBackground(PocketTheme.paper)
        }
        .scrollContentBackground(.hidden)
        .background(PocketTheme.canvas)
    }

    private func detail(_ manga: PocketManga) -> some View {
        PocketDetailRoute(manga: manga, connection: connection, progress: progress, favorites: favorites, isDemo: isDemo) { chapter, chapters in
            openReader(manga, chapter, chapters: chapters)
        }
        .toolbar(.hidden, for: .tabBar)
        .background {
            if #available(iOS 26.0, *), horizontalSizeClass == .compact {
                PocketDetailTabBarVisibility()
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
    }

    private func openReader(_ manga: PocketManga, _ chapter: PocketChapter, chapters: [PocketChapter] = []) {
        guard chapter.isReadable else { return }
        closeReader(resetSelection: false)
        readerChapters = chapters
        if chapter.usesEPUBReader {
            let access = Result { try connection.epubAccess(for: chapter.id) }
            reading = ReadingSelection(manga: manga, chapter: chapter, content: .epub(access))
            return
        }
        let scope = isDemo ? nil : connection.progressScope
        let pipeline = scope.map { scope in
            PocketPagePipeline(scope: scope, pageCount: chapter.pageCount,
                               readAhead: PocketReadAhead(rawValue: readAheadPages) ?? .standard) { number in
                guard scope == connection.progressScope else { throw CancellationError() }
                return try await connection.readerPage(chapter, number: number)
            }
        }
        reading = ReadingSelection(manga: manga, chapter: isDemo ? chapter : progress.chapterForReading(chapter), content: .pages(pipeline))
    }

    private func closeReader() { closeReader(resetSelection: true) }

    private func closeReader(resetSelection: Bool) {
        if let reading, case .pages = reading.content {
            reading.pipeline?.stop()
            if !isDemo { progress.flush(bookID: reading.chapter.id, connection: connection) }
        }
        if resetSelection {
            if reading?.chapter.usesEPUBReader == true { Task { await fetchRecents() } }
            reading = nil
            readerChapters = []
        }
    }

    private func adjacentChapter(to chapter: PocketChapter, offset: Int) -> PocketChapter? {
        let readable = readerChapters.filter(\.isReadable)
        guard let index = readable.firstIndex(where: { $0.id == chapter.id }), readable.indices.contains(index + offset) else {
            return nil
        }
        return readable[index + offset]
    }

    private func findReaderChapters(for selection: ReadingSelection) async {
        guard let scope = connection.progressScope else { return }
        if let cached = await connection.media.chapters(for: selection.manga.id, in: scope),
           !Task.isCancelled, reading?.id == selection.id {
            readerChapters = cached
        }
        if let updated = try? await connection.chapters(of: selection.manga.id),
           !Task.isCancelled, reading?.id == selection.id {
            readerChapters = updated
        }
    }

    private func openHistory(_ item: PocketReadingRecord) {
        let manga = series.first(where: { $0.id == item.mangaID }) ?? PocketManga(
            id: item.mangaID, title: item.mangaTitle, author: "", summary: "", libraryName: "",
            cover: .coverReference(item.mangaID), featured: nil
        )
        openReader(manga, historyChapter(item, isRead: item.completed))
    }

    private func historyChapter(_ item: PocketReadingRecord, isRead: Bool) -> PocketChapter {
        PocketChapter(id: item.id, title: item.chapterTitle, pageCount: item.pageCount,
                      currentPage: item.epubProgression == nil ? item.page : nil, isRead: isRead,
                      serverProgress: item.baseline, hasServerProgressSnapshot: item.baselineKnown,
                      isEPUB: item.epubProgression != nil, epubProgression: item.epubProgression)
    }

    private func reload() async {
        guard !isDemo else { return }
        if connection.libraries == nil {
            await connection.refresh()
            if connection.libraries != nil { await refreshShelf() }
            return
        }
        async let shelf: Void = refreshShelf()
        if scenePhase == .active, connection.canSyncProgress {
            await progress.retryPending(connection: connection)
        }
        await shelf
    }

    private func refreshShelf() async {
        async let catalog: Void = fetchCatalog()
        async let recents: Void = fetchRecents()
        _ = await (catalog, recents)
        if let added = try? await connection.recentSeries(.added), !Task.isCancelled { recentlyAdded = added }
        if let updated = try? await connection.recentSeries(.updated), !Task.isCancelled { recentlyUpdated = updated }
        if let topics = try? await connection.collections(), !Task.isCancelled { collections = topics }
    }

    private func fetchRecents() async {
        guard connection.libraries != nil else { return }
        if let result = try? await connection.continueReading(), !Task.isCancelled {
            serverRecents = result
        }
    }

    private var catalogLibraryNames: [String: String]? {
        connection.libraries.map { libraries in
            Dictionary(libraries.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private func restoreCatalogSnapshot(in scope: PocketProgressScope) async {
        guard catalogSnapshot == nil,
              let saved = await connection.media.catalog(in: scope),
              !Task.isCancelled, scope == connection.progressScope,
              catalogSnapshot == nil, !didLoad else { return }
        catalogSnapshot = saved
        series = saved.items
        showingCachedCatalog = true
    }

    private func fetchCatalog() async {
        guard !isFetching, let scope = connection.progressScope, let libraries = catalogLibraryNames else { return }
        isFetching = true
        loadError = nil
        defer { isFetching = false }
        do {
            await restoreCatalogSnapshot(in: scope)
            try checkCatalogConnection(scope: scope, libraries: libraries)
            let snapshot: PocketCachedCatalog
            if pendingCatalogPage == nil, let cached = catalogSnapshot,
               let refreshed = try await incrementalCatalog(cached, in: scope, libraries: libraries) {
                snapshot = refreshed
            } else {
                snapshot = try await fullCatalog(in: scope, libraries: libraries)
            }
            try checkCatalogConnection(scope: scope, libraries: libraries)
            pendingCatalogPage = nil
            pendingCatalogItems = []
            pendingCatalogWatermark = nil
            pendingCatalogLibraries = nil
            if series != snapshot.items {
                series = snapshot.items
                catalogRevision += 1
            }
            catalogSnapshot = snapshot
            showingCachedCatalog = false
            didLoad = true
            try? await connection.media.saveCatalog(snapshot, in: scope)
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled {
                let message = series.isEmpty ? "漫画库加载失败。" : "漫画库加载中断，已加载的作品仍可浏览。"
                loadError = "\(message)\(error.localizedDescription)"
            }
        }
    }

    private func incrementalCatalog(
        _ cached: PocketCachedCatalog,
        in scope: PocketProgressScope,
        libraries: [String: String]
    ) async throws -> PocketCachedCatalog? {
        guard cached.libraries == libraries, let watermark = cached.watermark,
              let lastFull = cached.lastFullRefresh else { return nil }
        let fullAge = Date.now.timeIntervalSince(lastFull)
        guard fullAge >= 0, fullAge < 86_400 else { return nil }

        var delta = PocketCatalogDelta(watermark: watermark)
        var nextPage: Int? = 0
        do {
            while let page = nextPage {
                guard page < 12 else { return nil }
                let updates = try await connection.catalogChanges(page, in: scope)
                try checkCatalogConnection(scope: scope, libraries: libraries)
                if page == 0, let newest = updates.changes.first?.lastModified, newest < watermark { return nil }
                nextPage = delta.apply(updates)
            }
        } catch KomgaConnectionError.endpointUnavailable, KomgaConnectionError.invalidResponse {
            return nil
        }

        let items = delta.merged(with: cached.items)
        // An item can vanish without a tombstone after a hard delete or loss of access.
        let active = try await connection.catalogPage(0, pageSize: 1).totalCount
        if let active, active != items.count { return nil }
        return PocketCachedCatalog(
            items: items, updated: .now, watermark: delta.watermark, lastFullRefresh: lastFull, libraries: libraries
        )
    }

    private func fullCatalog(in scope: PocketProgressScope, libraries: [String: String]) async throws -> PocketCachedCatalog {
        if pendingCatalogLibraries != libraries {
            pendingCatalogPage = nil
            pendingCatalogItems = []
        }
        let startingPage = pendingCatalogPage ?? 0
        if startingPage == 0 {
            // Anchor before scanning so changes made mid-scan remain eligible for the next delta.
            let latest = try? await connection.catalogChanges(0, pageSize: 1, in: scope)
            try checkCatalogConnection(scope: scope, libraries: libraries)
            pendingCatalogWatermark = latest.map { $0.changes.first?.lastModified ?? .distantPast }
            pendingCatalogLibraries = libraries
        }
        let retainSnapshot = catalogSnapshot != nil || didLoad
        var loaded = startingPage == 0 ? [] : pendingCatalogItems
        var ids = Set(loaded.map(\.id))
        var next: Int? = startingPage
        var expectedCount: Int?
        while let page = next {
            pendingCatalogPage = page
            let result = try await connection.catalogPage(page)
            try checkCatalogConnection(scope: scope, libraries: libraries)
            loaded.append(contentsOf: result.items.filter { ids.insert($0.id).inserted })
            pendingCatalogItems = loaded
            if !retainSnapshot { series = loaded }
            expectedCount = result.totalCount
            next = result.nextPage
        }
        if let expectedCount, loaded.count != expectedCount {
            pendingCatalogPage = nil
            pendingCatalogItems = []
            throw KomgaConnectionError.invalidResponse
        }
        let now = Date.now
        return PocketCachedCatalog(
            items: PocketCatalogDelta.ordered(loaded), updated: now,
            watermark: pendingCatalogWatermark, lastFullRefresh: now, libraries: libraries
        )
    }

    private func checkCatalogConnection(scope: PocketProgressScope, libraries: [String: String]) throws {
        try Task.checkCancellation()
        guard connection.progressScope == scope, libraries == catalogLibraryNames else { throw CancellationError() }
    }

    private func conflictDialog(inReader: Bool) -> PocketReadingConflictDialog {
        PocketReadingConflictDialog(
            progress: progress, connection: connection,
            canPresent: inReader ? reading?.id == progress.conflict?.id : reading == nil,
            onUseServer: {
                if inReader { closeReader() }
                Task { await fetchRecents() }
            }
        )
    }
}

@available(iOS 26.0, *)
private struct PocketDetailTabBarVisibility: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        if controller.viewIfLoaded?.window != nil { controller.hideTabBar() }
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restoreTabBar()
    }

    final class Controller: UIViewController {
        private weak var hiddenTabBar: UITabBarController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            hideTabBar()
        }

        // A scrolling iOS 26 detail can leave the tab bar visible despite the toolbar preference.
        func hideTabBar() {
            guard let tabBarController, !tabBarController.isTabBarHidden else { return }
            hiddenTabBar = tabBarController
            tabBarController.setTabBarHidden(true, animated: false)
        }

        func restoreTabBar() {
            hiddenTabBar?.setTabBarHidden(false, animated: false)
            hiddenTabBar = nil
        }
    }
}

private struct PocketDetailRoute: View {
    let manga: PocketManga
    let connection: ConnectionModel
    let progress: PocketReadingModel
    let favorites: PocketFavoritesModel
    let isDemo: Bool
    let onRead: (PocketChapter, [PocketChapter]) -> Void

    @State private var chapters: [PocketChapter] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showsFavorites = false
    @State private var favoriteAtPresentation = false
    @State private var favoriteFeedbackRevision = 0
    @State private var removingDownload: PocketChapter?

    var body: some View {
        detailContent
            .task(id: connection.libraries != nil) { await loadChapters() }
            .refreshable { await loadChapters() }
            .sheet(isPresented: $showsFavorites, onDismiss: favoriteSheetDidClose) {
                PocketFavoriteFoldersSheet(model: favorites, series: manga)
            }
            .confirmationDialog("删除这份下载？", isPresented: removalPresented, presenting: removingDownload) { chapter in
                Button("删除下载", role: .destructive) { Task { await connection.downloads.remove(chapter.id) } }
            } message: { chapter in
                Text("将删除「\(chapter.title)」在此设备上保存的所有下载版本。")
            }
    }

    private var detailContent: PocketMangaDetail {
        let selectedChapters = isDemo ? demoChapters : availableChapters
        let toggleFavorite: (() -> Void)?
        let status: ((PocketChapter) -> String?)?
        let actionTitle: ((PocketChapter) -> String?)?
        let download: ((PocketChapter) -> Void)?
        if isDemo {
            toggleFavorite = nil
            status = nil
            actionTitle = nil
            download = nil
        } else {
            toggleFavorite = {
                favoriteAtPresentation = isFavorite
                showsFavorites = true
            }
            status = { chapter in downloadStatus(chapter) }
            actionTitle = { chapter in downloadActionTitle(chapter) }
            download = { chapter in performDownloadAction(chapter) }
        }
        return PocketMangaDetail(
            manga: isDemo ? manga : manga.featuring(manga.featured.map(progress.presenting)),
            chapters: isDemo ? selectedChapters : selectedChapters.map(progress.presenting),
            isDemo: isDemo,
            isLoading: isLoading,
            errorMessage: errorMessage,
            tags: manga.tags ?? [],
            isFavorite: isFavorite,
            favoriteFeedbackRevision: favoriteFeedbackRevision,
            onToggleFavorite: toggleFavorite,
            downloadStatus: status,
            downloadActionTitle: actionTitle,
            onDownloadAction: download,
            onRead: { onRead($0, selectedChapters) }
        )
    }

    private var isFavorite: Bool {
        favorites.folders.contains { $0.seriesIDs.contains(manga.id) }
    }

    private func favoriteSheetDidClose() {
        if isFavorite != favoriteAtPresentation { favoriteFeedbackRevision += 1 }
    }

    private var removalPresented: Binding<Bool> {
        Binding(
            get: { removingDownload != nil }, set: { if !$0 { removingDownload = nil } }
        )
    }

    private var demoChapters: [PocketChapter] {
        manga.id == PocketDemoCatalog.manga.first?.id ? PocketDemoCatalog.chapters : []
    }

    private var availableChapters: [PocketChapter] {
        guard chapters.isEmpty else { return chapters }
        return connection.downloads.items.filter { $0.manga.id == manga.id && $0.isComplete }.map(\.chapter)
    }

    private func loadChapters() async {
        guard !isDemo, !isLoading, let scope = connection.progressScope else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        if chapters.isEmpty, let cached = await connection.media.chapters(for: manga.id, in: scope), !Task.isCancelled {
            chapters = cached
        }
        guard !Task.isCancelled else { return }
        guard connection.libraries != nil else {
            if availableChapters.isEmpty { errorMessage = connection.connectionError }
            return
        }
        do {
            let loaded = try await connection.chapters(of: manga.id)
            try Task.checkCancellation()
            chapters = loaded
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    private func downloadStatus(_ chapter: PocketChapter) -> String? {
        guard let item = connection.downloads.items.first(where: { $0.id == chapter.id }) else { return nil }
        let progress = "\(item.pagesSaved)/\(item.chapter.pageCount) 页"
        switch connection.downloads.status(for: item, currentChapter: chapter) {
        case .downloaded: return "已下载"
        case .downloading: return "下载中 · \(progress)"
        case .repairing: return "正在修复 · \(progress)"
        case .damaged: return "存在损坏页面 · \(progress)"
        case .partial: return "部分下载 · \(progress)"
        case .queued: return "等待下载"
        case .paused: return "已暂停 · \(progress)"
        case .outdated: return "下载版本已过期 · 已保留旧版"
        case .legacy: return "旧下载 · 版本未确认"
        case .failed(let message): return "下载失败。\(message)"
        }
    }

    private func downloadActionTitle(_ chapter: PocketChapter) -> String? {
        if connection.downloads.isDownloaded(chapter) { return "删除下载" }
        if connection.downloads.isDownloading(chapter.id) { return "暂停下载" }
        guard chapter.usesImagePages, connection.profile?.account.canStreamPages == true else { return nil }
        guard let item = connection.downloads.items.first(where: { $0.id == chapter.id }) else { return "下载章节" }
        return switch connection.downloads.status(for: item, currentChapter: chapter) {
        case .outdated, .legacy: "下载当前版本"
        case .damaged: "修复损坏页"
        case .failed: "重试下载"
        default: "继续下载"
        }
    }

    private func performDownloadAction(_ chapter: PocketChapter) {
        if connection.downloads.isDownloaded(chapter) {
            removingDownload = chapter
        } else if connection.downloads.isDownloading(chapter.id) {
            connection.downloads.pause(chapter.id)
        } else {
            connection.downloads.download(
                manga,
                chapter: chapter,
                loadChapter: { chapter in try await connection.offlineDownloadChapter(chapter) },
                loadPage: { chapter, number in try await connection.downloadPage(chapter, number: number) }
            )
        }
    }
}

private struct PocketReadingConflictDialog: ViewModifier {
    let progress: PocketReadingModel
    let connection: ConnectionModel
    let canPresent: Bool
    let onUseServer: () -> Void

    func body(content: Content) -> some View {
        content.alert("阅读位置不同", isPresented: Binding(
            get: { canPresent && progress.conflict != nil },
            set: { _ in }
        ), presenting: progress.conflict) { choice in
            Button("保留本机位置") { progress.keepLocal(choice, connection: connection) }
            Button("使用服务器位置") {
                progress.useServer(choice)
                onUseServer()
            }
            Button("稍后处理", role: .cancel) { progress.deferConflict() }
        } message: { choice in
            if let remote = choice.remote {
                Text("本机在第 \(choice.record.page) 页，Komga 在第 \(remote.page) 页。")
            } else {
                Text("本机在第 \(choice.record.page) 页，Komga 的阅读记录已清除。")
            }
        }
    }
}
