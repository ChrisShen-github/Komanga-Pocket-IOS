import SwiftUI

struct PocketCollectionTabs: View {
    private enum Tab {
        case home, library, me
    }

    private struct ReadingSelection: Identifiable {
        let manga: PocketManga
        let chapter: PocketChapter

        var id: String { chapter.id }
    }

    let connection: ConnectionModel
    let profile: ServerProfile?
    @Binding var appearance: PocketAppearance
    private let demoScreen: PocketDemoScreen?
    private let onExitDemo: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("pocket.reader.rightToLeft") private var rightToLeft = true
    @State private var progress = PocketReadingModel()
    @State private var tab: Tab
    @State private var homePath: [PocketManga] = []
    @State private var libraryPath: [PocketManga]
    @State private var series: [PocketManga] = []
    @State private var serverRecents: [PocketManga] = []
    @State private var pendingCatalogPage: Int?
    @State private var didLoad = false
    @State private var isFetching = false
    @State private var loadError: String?
    @State private var reading: ReadingSelection?
    @State private var didOpenDemoReader = false

    init(
        connection: ConnectionModel,
        profile: ServerProfile?,
        appearance: Binding<PocketAppearance>,
        demoScreen: PocketDemoScreen? = nil,
        onExitDemo: @escaping () -> Void = {}
    ) {
        self.connection = connection
        self.profile = profile
        _appearance = appearance
        self.demoScreen = demoScreen
        self.onExitDemo = onExitDemo
        let initialTab: Tab = switch demoScreen {
        case .library, .detail: .library
        case .me: .me
        default: .home
        }
        _tab = State(initialValue: initialTab)
        _libraryPath = State(initialValue: demoScreen == .detail ? Array(PocketDemoCatalog.manga.prefix(1)) : [])
    }

    private var isDemo: Bool { demoScreen != nil }
    private var libraryItems: [PocketManga] {
        if isDemo { return PocketDemoCatalog.manga }
        let active = Dictionary(activeSeries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return series.map { active[$0.id] ?? $0 }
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
            let chapter = PocketChapter(
                id: local.id, title: local.chapterTitle, pageCount: local.pageCount, currentPage: local.page,
                isRead: local.baseline?.completed == true,
                serverProgress: local.baseline, hasServerProgressSnapshot: local.baselineKnown
            )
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

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $homePath) {
                PocketCatalogHome(
                    manga: homeItems, isDemo: isDemo, isLoading: isLoading, errorMessage: errorMessage,
                    onRefresh: reload, onSearch: { tab = .library }, onOpen: { homePath.append($0) }, onContinue: openReader
                )
                .navigationDestination(for: PocketManga.self, destination: detail)
            }
            .tabItem { Label("首页", systemImage: "house") }
            .tag(Tab.home)

            NavigationStack(path: $libraryPath) {
                PocketCatalogLibrary(
                    manga: libraryItems, isDemo: isDemo, isLoading: isLoading, errorMessage: errorMessage,
                    onRefresh: reload, onOpen: { libraryPath.append($0) }
                )
                .navigationDestination(for: PocketManga.self, destination: detail)
            }
            .tabItem { Label("漫画库", systemImage: "books.vertical") }
            .tag(Tab.library)

            NavigationStack {
                if let profile {
                    PocketAccountView(connection: connection, profile: profile, appearance: $appearance)
                } else {
                    demoAccount
                }
            }
            .tabItem { Label("我的", systemImage: "person.crop.circle") }
            .tag(Tab.me)
        }
        .fullScreenCover(item: $reading) { selection in
            PocketMangaReader(
                mangaTitle: selection.manga.title,
                chapter: selection.chapter,
                isDemo: isDemo,
                loadPage: { number in
                    if isDemo { return .pageTile(number - 1) }
                    return try await connection.page(number, bookID: selection.chapter.id)
                },
                onClose: {
                    if !isDemo { progress.flush(bookID: selection.chapter.id, connection: connection) }
                    reading = nil
                },
                onPageRead: { page, complete in
                    if !isDemo {
                        progress.record(page: page, completed: complete, manga: selection.manga,
                                        chapter: selection.chapter, connection: connection)
                    }
                },
                syncStatus: isDemo ? nil : progress.syncStatus(bookID: selection.chapter.id),
                isRightToLeft: rightToLeft
            )
            .modifier(conflictDialog(inReader: true))
        }
        .modifier(conflictDialog(inReader: false))
        .environment(\.pocketCoverLoader, isDemo ? nil : PocketCoverLoader { id in try await connection.cover(seriesID: id) })
        .task(id: connection.libraries != nil) {
            progress.activate(isDemo ? nil : connection.progressScope)
            if demoScreen == .reader, !didOpenDemoReader,
               let manga = homeItems.first, let chapter = manga.featured {
                didOpenDemoReader = true
                openReader(manga, chapter)
            }
            if !isDemo, !didLoad, connection.libraries != nil { await refreshShelf() }
        }
        .onChange(of: scenePhase) { _, phase in
            guard !isDemo else { return }
            if phase == .active {
                Task { await progress.retryPending(connection: connection); await fetchRecents() }
            } else if let reading {
                progress.flush(bookID: reading.chapter.id, connection: connection)
            }
        }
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
            }
            .listRowBackground(PocketTheme.paper)
        }
        .scrollContentBackground(.hidden)
        .background(PocketTheme.canvas)
        .navigationTitle("我的")
    }

    private func detail(_ manga: PocketManga) -> some View {
        PocketDetailRoute(manga: manga, connection: connection, progress: progress, isDemo: isDemo) { chapter in
            openReader(manga, chapter)
        }
        .toolbar(.hidden, for: .tabBar)
    }

    private func openReader(_ manga: PocketManga, _ chapter: PocketChapter) {
        guard !chapter.isEPUB else { return }
        reading = ReadingSelection(manga: manga, chapter: isDemo ? chapter : progress.chapterForReading(chapter))
    }

    private func reload() async {
        guard !isDemo else { return }
        if connection.libraries == nil { await connection.refresh() }
        if connection.libraries != nil { await refreshShelf() }
    }

    private func refreshShelf() async {
        async let catalog: Void = fetchCatalog()
        async let recents: Void = fetchRecents()
        async let sync: Void = progress.retryPending(connection: connection)
        _ = await (catalog, recents, sync)
    }

    private func fetchRecents() async {
        guard connection.libraries != nil else { return }
        if let result = try? await connection.continueReading(), !Task.isCancelled {
            serverRecents = result
        }
    }

    private func fetchCatalog() async {
        guard !isFetching else { return }
        isFetching = true
        loadError = nil
        defer { isFetching = false }
        do {
            let startingPage = pendingCatalogPage ?? 0
            var loaded = startingPage == 0 ? [] : series
            var ids = Set(loaded.map(\.id))
            var next: Int? = startingPage
            while let page = next {
                pendingCatalogPage = page
                let result = try await connection.catalogPage(page)
                try Task.checkCancellation()
                loaded.append(contentsOf: result.items.filter { ids.insert($0.id).inserted })
                series = loaded
                next = result.nextPage
            }
            pendingCatalogPage = nil
            didLoad = true
        } catch {
            if !Task.isCancelled {
                let message = series.isEmpty ? "漫画库加载失败。" : "漫画库加载中断，已加载的作品仍可浏览。"
                loadError = "\(message)\(error.localizedDescription)"
            }
        }
    }

    private func conflictDialog(inReader: Bool) -> PocketReadingConflictDialog {
        PocketReadingConflictDialog(
            progress: progress, connection: connection,
            canPresent: inReader ? reading?.id == progress.conflict?.id : reading == nil,
            onUseServer: {
                if inReader { reading = nil }
                Task { await fetchRecents() }
            }
        )
    }
}

private struct PocketDetailRoute: View {
    let manga: PocketManga
    let connection: ConnectionModel
    let progress: PocketReadingModel
    let isDemo: Bool
    let onRead: (PocketChapter) -> Void

    @State private var chapters: [PocketChapter] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        PocketMangaDetail(
            manga: isDemo ? manga : manga.featuring(manga.featured.map(progress.presenting)),
            chapters: isDemo ? demoChapters : chapters.map(progress.presenting),
            isDemo: isDemo,
            isLoading: isLoading,
            errorMessage: errorMessage,
            onRead: onRead
        )
        .task(id: manga.id) { await loadChapters() }
        .refreshable { await loadChapters() }
    }

    private var demoChapters: [PocketChapter] {
        manga.id == PocketDemoCatalog.manga.first?.id ? PocketDemoCatalog.chapters : []
    }

    private func loadChapters() async {
        guard !isDemo, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let loaded = try await connection.chapters(of: manga.id)
            try Task.checkCancellation()
            chapters = loaded
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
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
