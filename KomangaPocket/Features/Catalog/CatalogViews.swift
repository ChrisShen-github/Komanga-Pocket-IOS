import Foundation
import SwiftUI

struct PocketCatalogHome: View {
    let manga: [PocketManga]
    let isDemo: Bool
    let isLoading: Bool
    let errorMessage: String?
    let onRefresh: @MainActor () async -> Void
    let onSearch: () -> Void
    let onOpen: (PocketManga) -> Void
    let onContinue: (PocketManga, PocketChapter) -> Void
    var recentlyAdded: [PocketManga] = []
    var recentlyUpdated: [PocketManga] = []
    var collections: [PocketServerCollection] = []
    var onOpenCollection: (PocketServerCollection) -> Void = { _ in }
    var showsBrowsing: Bool = true
    var onAddServer: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if showsBrowsing {
            ScrollView {
                VStack(alignment: .leading, spacing: 27) {
                    masthead
                    catalogContents
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .background(PocketTheme.canvas.ignoresSafeArea())
            .refreshable { await onRefresh() }
        } else {
            PocketDisconnectedCatalog(onAddServer: onAddServer, onRefresh: onRefresh)
        }
    }

    @ViewBuilder
    private var catalogContents: some View {
        if let errorMessage {
            PocketCatalogError(message: errorMessage, onRefresh: onRefresh)
        }

        if manga.isEmpty && recentlyAdded.isEmpty && recentlyUpdated.isEmpty && collections.isEmpty {
            PocketCatalogEmpty(isLoading: isLoading, hasError: errorMessage != nil, onRefresh: onRefresh)
        } else {
            let inProgress = manga.filter { $0.featured?.hasReadingPosition == true }
            if let reading = inProgress.first, let chapter = reading.featured {
                continuation(reading, chapter: chapter)
                coverRow("正在阅读", items: Array(inProgress.dropFirst()))
            }

            coverRow("最近入库", items: recentlyAdded)
            collectionRow
            coverRow("最近更新", items: recentlyUpdated)

            if recentlyAdded.isEmpty && recentlyUpdated.isEmpty {
                coverRow("漫画库", items: manga.filter { $0.featured?.hasReadingPosition != true }, opensLibrary: true)
            }
        }
    }

    @ViewBuilder
    private var collectionRow: some View {
        if !collections.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                PocketCatalogSectionTitle("收藏专题")
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(collections) { collection in
                            Button { onOpenCollection(collection) } label: {
                                VStack(alignment: .leading, spacing: 9) {
                                    Image(systemName: "square.stack")
                                        .foregroundStyle(PocketTheme.accent)
                                        .accessibilityHidden(true)
                                    Text(collection.name)
                                        .font(.headline)
                                        .foregroundStyle(PocketTheme.ink)
                                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                }
                                .padding(14)
                                .frame(width: dynamicTypeSize.isAccessibilitySize ? 218 : 156, alignment: .leading)
                                .background(PocketTheme.paper, in: .rect(cornerRadius: 10))
                                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(PocketTheme.separator) }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var masthead: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                PocketCatalogWordmark()
                Spacer(minLength: 0)
                Button(action: onSearch) {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.medium))
                        .foregroundStyle(PocketTheme.ink)
                        .frame(width: 44, height: 44)
                        .background(PocketTheme.paper, in: Circle())
                        .overlay { Circle().strokeBorder(PocketTheme.separator) }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("搜索漫画库")
            }
            if isDemo {
                PocketCatalogDemoBadge()
            }
            PocketCatalogRule()
        }
    }

    private func continuation(_ manga: PocketManga, chapter: PocketChapter) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Capsule()
                    .fill(PocketTheme.accent)
                    .frame(width: 3, height: 16)
                    .accessibilityHidden(true)
                PocketCatalogSectionTitle("继续阅读")
            }

            if dynamicTypeSize.isAccessibilitySize {
                stackedContinuation(manga, chapter: chapter)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 18) {
                        continuationCover(manga)
                        continuationDetails(manga, chapter: chapter)
                            .frame(minWidth: 146, idealWidth: 164, maxWidth: .infinity, alignment: .leading)
                    }
                    stackedContinuation(manga, chapter: chapter)
                }
            }

            PocketCatalogRule()
        }
    }

    private func stackedContinuation(_ manga: PocketManga, chapter: PocketChapter) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            continuationCover(manga)
            continuationDetails(manga, chapter: chapter)
        }
    }

    private func continuationCover(_ manga: PocketManga) -> some View {
        Button { onOpen(manga) } label: {
            PocketCatalogCover(artwork: manga.cover)
                .frame(width: 118)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(manga.title)详情")
    }

    private func continuationDetails(_ manga: PocketManga, chapter: PocketChapter) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(manga.title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(PocketTheme.ink)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            Text(chapter.title)
                .font(.subheadline)
                .foregroundStyle(PocketTheme.secondaryInk)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

            if let page = chapter.currentPage {
                if chapter.pageCount >= page {
                    ProgressView(value: Double(page), total: Double(chapter.pageCount))
                        .tint(PocketTheme.accent)
                        .accessibilityHidden(true)
                    Text("第 \(page) 页 / 共 \(chapter.pageCount) 页")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(PocketTheme.secondaryInk)
                } else {
                    Text("第 \(page) 页")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(PocketTheme.secondaryInk)
                }
            }

            Button { onContinue(manga, chapter) } label: {
                Label("继续阅读", systemImage: "arrow.right")
            }
            .buttonStyle(PocketPrimaryButtonStyle())
            .padding(.top, 3)
        }
    }

    @ViewBuilder
    private func coverRow(_ title: LocalizedStringKey, items: [PocketManga], opensLibrary: Bool = false) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    PocketCatalogSectionTitle(title)
                    if opensLibrary {
                        Spacer(minLength: 4)
                        Button(action: onSearch) {
                            Label("查看全部", systemImage: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(PocketTheme.accent)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看全部漫画")
                    }
                }
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(items.prefix(10)) { item in
                            PocketCatalogTile(manga: item, showsAuthor: false) { onOpen(item) }
                                .frame(width: dynamicTypeSize.isAccessibilitySize ? 152 : 106)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

struct PocketServerCollectionView: View {
    let collection: PocketServerCollection
    let load: @MainActor () async throws -> [PocketManga]
    let onOpen: (PocketManga) -> Void

    @State private var manga: [PocketManga] = []
    @State private var isLoading = false
    @State private var didLoad = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let errorMessage {
                    PocketCatalogError(message: errorMessage, onRefresh: reload)
                }
                if manga.isEmpty && (isLoading || !didLoad) && errorMessage == nil {
                    ProgressView("正在加载专题")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                } else if manga.isEmpty && errorMessage == nil {
                    ContentUnavailableView("专题暂无漫画", systemImage: "square.stack")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 240), spacing: 12)], spacing: 18) {
                    ForEach(manga) { item in
                        PocketCatalogTile(manga: item, showsAuthor: true) { onOpen(item) }
                    }
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(PocketTheme.canvas.ignoresSafeArea())
        .navigationTitle(collection.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await reload() }
        .task(id: collection.id) { await reload() }
    }

    private func reload() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let result = try await load()
            try Task.checkCancellation()
            manga = result
            didLoad = true
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}

struct PocketCatalogLibrary: View {
    private enum CatalogOrder: String, CaseIterable {
        case shelf
        case title
        case author

        var label: LocalizedStringKey {
            switch self {
            case .shelf: "默认顺序"
            case .title: "按标题"
            case .author: "按作者"
            }
        }
    }

    private enum CatalogLayout: String, CaseIterable {
        case standard
        case large
        case compact
        case list

        var label: LocalizedStringKey {
            switch self {
            case .standard: "标准封面"
            case .large: "大封面"
            case .compact: "紧凑封面"
            case .list: "列表"
            }
        }

        var minimumTileWidth: CGFloat {
            switch self {
            case .standard: 96
            case .large: 140
            case .compact: 75
            case .list: 0
            }
        }
    }

    let manga: [PocketManga]
    let isDemo: Bool
    let isLoading: Bool
    let errorMessage: String?
    let onRefresh: @MainActor () async -> Void
    let onOpen: (PocketManga) -> Void
    var favoriteFolders: [PocketFavoriteFolder] = []
    var showsBrowsing: Bool = true
    var onAddServer: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var selectedLibrary: String?
    @State private var selectedAuthor: String?
    @State private var selectedTag: String?
    @State private var selectedReadingStatus: PocketMangaReadingStatus?
    @State private var selectedFolder: UUID?
    @State private var order = CatalogOrder.shelf
    @State private var layout = CatalogLayout.standard

    var body: some View {
        Group {
            if showsBrowsing {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        heading
                        catalogContents
                    }
                    .frame(maxWidth: 900, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity)
                }
                .background(PocketTheme.canvas.ignoresSafeArea())
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await onRefresh() }
            } else {
                PocketDisconnectedCatalog(onAddServer: onAddServer, onRefresh: onRefresh)
            }
        }
        .onChange(of: favoriteFolders.map(\.id)) { _, ids in
            if let selectedFolder, !ids.contains(selectedFolder) { self.selectedFolder = nil }
        }
    }

    @ViewBuilder
    private var catalogContents: some View {
        let results = matchingManga

        searchField
        if !manga.isEmpty { toolbox }
        PocketCatalogRule()

        if let errorMessage {
            PocketCatalogError(message: errorMessage, onRefresh: onRefresh)
        }
        if manga.isEmpty {
            PocketCatalogEmpty(isLoading: isLoading, hasError: errorMessage != nil, onRefresh: onRefresh)
        } else if results.isEmpty && isLoading {
            ProgressView("正在加载更多漫画")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 38)
        } else if results.isEmpty {
            ContentUnavailableView {
                Label("找不到漫画", systemImage: "magnifyingglass")
            } description: {
                Text("试试其他关键词，或清除筛选条件。")
            } actions: {
                Button("清除搜索与筛选", action: clearFilters)
                    .buttonStyle(.bordered)
                    .tint(PocketTheme.accent)
            }
            .frame(maxWidth: .infinity)
        } else {
            Text("\(results.count) 部作品")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(PocketTheme.secondaryInk)
            if layout == .list {
                list(results)
            } else {
                grid(results)
            }
            if isLoading {
                ProgressView("正在加载更多漫画")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
            }
        }
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "Komanga Pocket")
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .foregroundStyle(PocketTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if isDemo {
                PocketCatalogDemoBadge()
                    .fixedSize()
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(PocketTheme.secondaryInk)
                .accessibilityHidden(true)
            TextField("搜索标题、作者或标签", text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .tint(PocketTheme.accent)
                .foregroundStyle(PocketTheme.ink)
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(PocketTheme.secondaryInk)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .font(.body)
        .padding(.leading, 12)
        .padding(.trailing, query.isEmpty ? 12 : 0)
        .frame(minHeight: 48)
        .background(PocketTheme.paper, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(searchFocused ? PocketTheme.accent : PocketTheme.controlLine)
                .allowsHitTesting(false)
        }
    }

    private var toolbox: some View {
        let stack = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
            : AnyLayout(HStackLayout(spacing: 7))

        return stack {
            Menu {
                if !libraryNames.isEmpty {
                    Picker("漫画库", selection: $selectedLibrary) {
                        Text("全部漫画库").tag(nil as String?)
                        ForEach(libraryNames, id: \.self) { name in Text(name).tag(Optional(name)) }
                    }
                }
                if !authors.isEmpty {
                    Menu("作者") {
                        Picker("作者", selection: $selectedAuthor) {
                            Text("所有作者").tag(nil as String?)
                            ForEach(authors, id: \.self) { name in Text(name).tag(Optional(name)) }
                        }
                    }
                }
                if !tags.isEmpty {
                    Menu("标签") {
                        Picker("标签", selection: $selectedTag) {
                            Text("全部标签").tag(nil as String?)
                            ForEach(tags, id: \.self) { tag in Text(tag).tag(Optional(tag)) }
                        }
                    }
                }
                Menu("阅读状态") {
                    Picker("阅读状态", selection: $selectedReadingStatus) {
                        Text("全部状态").tag(nil as PocketMangaReadingStatus?)
                        ForEach(PocketMangaReadingStatus.allCases, id: \.self) { status in
                            Text(status.label).tag(Optional(status))
                        }
                    }
                }
                if !favoriteFolders.isEmpty {
                    Menu("收藏夹") {
                        Picker("收藏夹", selection: $selectedFolder) {
                            Text("不限收藏夹").tag(nil as UUID?)
                            ForEach(favoriteFolders) { folder in Text(folder.name).tag(Optional(folder.id)) }
                        }
                    }
                }
                if activeFilterCount > 0 {
                    Button("清除筛选", action: clearSelection)
                }
            } label: {
                PocketCatalogToolLabel(
                    title: activeFilterCount > 0 ? "筛选 \(activeFilterCount)" : "筛选",
                    symbol: "line.3.horizontal.decrease",
                    isActive: activeFilterCount > 0
                )
            }
            Menu {
                Picker("排序", selection: $order) {
                    ForEach(CatalogOrder.allCases, id: \.self) { choice in Text(choice.label).tag(choice) }
                }
            } label: {
                PocketCatalogToolLabel(title: "排序", symbol: "arrow.up.arrow.down", isActive: order != .shelf)
            }
            Menu {
                Picker("布局", selection: $layout) {
                    ForEach(CatalogLayout.allCases, id: \.self) { choice in Text(choice.label).tag(choice) }
                }
            } label: {
                PocketCatalogToolLabel(
                    title: "布局",
                    symbol: layout == .list ? "list.bullet" : "square.grid.2x2",
                    isActive: false
                )
            }
        }
        .buttonStyle(.plain)
    }

    private func grid(_ items: [PocketManga]) -> some View {
        let minimumWidth = dynamicTypeSize.isAccessibilitySize ? 142 : layout.minimumTileWidth
        let columns = [GridItem(.adaptive(minimum: minimumWidth, maximum: 240), spacing: 12, alignment: .top)]

        return LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
            ForEach(items) { item in
                PocketCatalogTile(manga: item, showsAuthor: true) { onOpen(item) }
            }
        }
    }

    private func list(_ items: [PocketManga]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                Button { onOpen(item) } label: {
                    HStack(spacing: 13) {
                        PocketCatalogCover(artwork: item.cover)
                            .frame(width: 52)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.headline)
                                .foregroundStyle(PocketTheme.ink)
                            if !item.author.isEmpty {
                                Text(item.author)
                                    .font(.subheadline)
                                    .foregroundStyle(PocketTheme.secondaryInk)
                            }
                            if let status = item.currentReadingStatus, status != .unread {
                                Text(status.label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(status == .inProgress ? PocketTheme.accent : PocketTheme.secondaryInk)
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(PocketTheme.secondaryInk)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                PocketCatalogRule()
            }
        }
    }

    private var libraryNames: [String] {
        Set(manga.map(\.libraryName).filter { !$0.isEmpty }).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    private var authors: [String] {
        Set(manga.flatMap(\.authorsForBrowsing)).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    private var tags: [String] {
        Set(manga.flatMap { $0.tags ?? [] }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var activeFilterCount: Int {
        let applied = [selectedLibrary != nil, selectedAuthor != nil, selectedTag != nil, selectedReadingStatus != nil, selectedFolder != nil]
        return applied.filter { $0 }.count
    }

    private var matchingManga: [PocketManga] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let favoriteIDs = favoriteFolders.first { $0.id == selectedFolder }?.seriesIDs
        let matches = manga.filter { item in
            guard selectedLibrary == nil || item.libraryName == selectedLibrary,
                  selectedAuthor.map({ item.authorsForBrowsing.contains($0) }) != false,
                  selectedTag.map({ item.tags?.contains($0) == true }) != false,
                  selectedReadingStatus == nil || item.currentReadingStatus == selectedReadingStatus,
                  favoriteIDs?.contains(item.id) != false else { return false }

            return trimmedQuery.isEmpty || item.title.localizedStandardContains(trimmedQuery)
                || item.authorsForBrowsing.contains { $0.localizedStandardContains(trimmedQuery) }
                || item.tags?.contains { $0.localizedStandardContains(trimmedQuery) } == true
        }

        switch order {
        case .shelf:
            return matches
        case .title:
            return matches.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author:
            return matches.sorted {
                if $0.author.isEmpty != $1.author.isEmpty {
                    return !$0.author.isEmpty
                }
                let comparison = $0.author.localizedStandardCompare($1.author)
                if comparison == .orderedSame {
                    return $0.title.localizedStandardCompare($1.title) == .orderedAscending
                }
                return comparison == .orderedAscending
            }
        }
    }

    private func clearFilters() {
        query = ""
        clearSelection()
    }

    private func clearSelection() {
        selectedLibrary = nil
        selectedAuthor = nil
        selectedTag = nil
        selectedReadingStatus = nil
        selectedFolder = nil
    }
}

private extension PocketMangaReadingStatus {
    var label: LocalizedStringKey {
        switch self {
        case .unread: "未读"
        case .inProgress: "阅读中"
        case .read: "已读完"
        }
    }
}

private struct PocketCatalogTile: View {
    let manga: PocketManga
    let showsAuthor: Bool
    let onOpen: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 5) {
                PocketCatalogCover(artwork: manga.cover)
                    .accessibilityHidden(true)
                    .overlay(alignment: .bottomTrailing) {
                        if showsAuthor, let status = manga.currentReadingStatus, status != .unread {
                            Image(systemName: status == .inProgress ? "bookmark.fill" : "checkmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(status == .inProgress ? PocketTheme.accent : PocketTheme.secondaryInk)
                                .padding(6)
                                .background(PocketTheme.paper, in: RoundedRectangle(cornerRadius: 5))
                                .padding(5)
                                .accessibilityLabel(Text(status.label))
                        }
                    }
                Text(manga.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PocketTheme.ink)
                    .lineLimit(
                        dynamicTypeSize.isAccessibilitySize ? 4 : 2,
                        reservesSpace: !dynamicTypeSize.isAccessibilitySize
                    )
                if showsAuthor && !manga.author.isEmpty {
                    Text(manga.author)
                        .font(.caption)
                        .foregroundStyle(PocketTheme.secondaryInk)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PocketCatalogCover: View {
    let artwork: PocketArtwork?

    var body: some View {
        PocketTheme.subtle
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay { PocketCover(artwork: artwork) }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(PocketTheme.separator.opacity(0.70)) }
    }
}

private struct PocketCatalogSectionTitle: View {
    private let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title)
            .font(.title2.weight(.semibold))
            .foregroundStyle(PocketTheme.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct PocketCatalogDemoBadge: View {
    var body: some View {
        Text("演示数据")
            .font(.caption.weight(.medium))
            .foregroundStyle(PocketTheme.secondaryInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PocketTheme.subtle, in: Capsule())
    }
}

private struct PocketCatalogRule: View {
    var body: some View {
        Rectangle()
            .fill(PocketTheme.separator)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

private struct PocketCatalogToolLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    let isActive: Bool

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isActive ? PocketTheme.accent : PocketTheme.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(PocketTheme.subtle, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
    }
}

private struct PocketCatalogWordmark: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(verbatim: "Komanga Pocket")
            .font(.system(.largeTitle, design: .serif, weight: .semibold))
            .foregroundStyle(PocketTheme.ink)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.76)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct PocketDisconnectedCatalog: View {
    let onAddServer: (() -> Void)?
    let onRefresh: @MainActor () async -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 27) {
                VStack(alignment: .leading, spacing: 10) {
                    PocketCatalogWordmark()
                        .accessibilityIdentifier("catalog-disconnected-wordmark")
                    PocketCatalogRule()
                }
                serverPrompt
            }
            .frame(maxWidth: 820, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .background(PocketTheme.canvas.ignoresSafeArea())
    }

    @ViewBuilder
    private var serverPrompt: some View {
        if let onAddServer {
            VStack(spacing: 18) {
                Image("WelcomeMangaPanel")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 396)
                    .clipShape(.rect(cornerRadius: 5))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5).strokeBorder(PocketTheme.separator)
                    }
                    .accessibilityHidden(true)

                VStack(spacing: 12) {
                    Text("尚未连接漫画库")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(PocketTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Button("添加 Komga 服务器", action: onAddServer)
                        .buttonStyle(PocketPrimaryButtonStyle())
                        .accessibilityIdentifier("catalog-add-server")
                }
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        } else {
            PocketCatalogEmpty(isLoading: true, hasError: false, onRefresh: onRefresh)
        }
    }
}

private struct PocketCatalogEmpty: View {
    let isLoading: Bool
    let hasError: Bool
    let onRefresh: @MainActor () async -> Void

    var body: some View {
        if isLoading {
            ProgressView("正在加载漫画库")
                .tint(PocketTheme.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
        } else if !hasError {
            ContentUnavailableView {
                Label("漫画库暂无作品", systemImage: "books.vertical")
            } actions: {
                Button("刷新漫画库") { Task { await onRefresh() } }
                    .buttonStyle(.bordered)
                    .tint(PocketTheme.accent)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct PocketCatalogError: View {
    let message: String
    let onRefresh: @MainActor () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.subheadline)
                .foregroundStyle(PocketTheme.errorInk)
            Button("重试") { Task { await onRefresh() } }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PocketTheme.errorInk)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PocketTheme.errorSurface, in: RoundedRectangle(cornerRadius: 10))
    }
}
