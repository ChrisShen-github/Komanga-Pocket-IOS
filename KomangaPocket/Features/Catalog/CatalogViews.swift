import Foundation
import Observation
import SwiftUI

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

@MainActor
@Observable
final class PocketCatalogLibraryState {
    enum CatalogOrder: String, CaseIterable {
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

    enum CatalogLayout: String, CaseIterable {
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

    var query = ""
    var selectedLibrary: String?
    var selectedAuthor: String?
    var selectedTag: String?
    var selectedReadingStatus: PocketMangaReadingStatus?
    var selectedFolder: UUID?
    var order = CatalogOrder.shelf
    private static let layoutPreferenceKey = "pocket.catalogLayout"
    @ObservationIgnored private let remembersLayout: Bool
    var layout: CatalogLayout {
        didSet {
            if remembersLayout { UserDefaults.standard.set(layout.rawValue, forKey: Self.layoutPreferenceKey) }
        }
    }

    init(remembersLayout: Bool) {
        self.remembersLayout = remembersLayout
        let saved = remembersLayout ? UserDefaults.standard.string(forKey: Self.layoutPreferenceKey) : nil
        layout = saved.flatMap(CatalogLayout.init(rawValue:)) ?? .standard
    }
}

struct PocketCatalogLibrary: View {
    private typealias CatalogOrder = PocketCatalogLibraryState.CatalogOrder
    private typealias CatalogLayout = PocketCatalogLibraryState.CatalogLayout

    private enum CatalogSheet: String, Identifiable {
        case filters, order, layout

        var id: Self { self }
    }

    private struct ActiveFilter: Identifiable {
        let id: String
        let name: Text
        let remove: () -> Void
    }

    let manga: [PocketManga]
    let isDemo: Bool
    let isLoading: Bool
    let errorMessage: String?
    let onRefresh: @MainActor () async -> Void
    let onOpen: (PocketManga) -> Void
    @Bindable var presentationState: PocketCatalogLibraryState
    var favoriteFolders: [PocketFavoriteFolder] = []
    var coverTransitionNamespace: Namespace.ID? = nil
    var showsBrowsing: Bool = true
    var onAddServer: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var openSheet: CatalogSheet?
    @State private var filterDetent: PresentationDetent = .medium

    private var isWide: Bool { horizontalSizeClass == .regular }
    private var contentWidth: CGFloat { isWide ? 1_040 : 900 }
    private var gridSpacing: CGFloat { isWide ? PocketSpacing.md : PocketSpacing.sm }

    private var query: String {
        get { presentationState.query }
        nonmutating set { presentationState.query = newValue }
    }

    private var selectedLibrary: String? {
        get { presentationState.selectedLibrary }
        nonmutating set { presentationState.selectedLibrary = newValue }
    }

    private var selectedAuthor: String? {
        get { presentationState.selectedAuthor }
        nonmutating set { presentationState.selectedAuthor = newValue }
    }

    private var selectedTag: String? {
        get { presentationState.selectedTag }
        nonmutating set { presentationState.selectedTag = newValue }
    }

    private var selectedReadingStatus: PocketMangaReadingStatus? {
        get { presentationState.selectedReadingStatus }
        nonmutating set { presentationState.selectedReadingStatus = newValue }
    }

    private var selectedFolder: UUID? {
        get { presentationState.selectedFolder }
        nonmutating set { presentationState.selectedFolder = newValue }
    }

    private var order: CatalogOrder {
        get { presentationState.order }
        nonmutating set { presentationState.order = newValue }
    }

    private var layout: CatalogLayout {
        get { presentationState.layout }
        nonmutating set { presentationState.layout = newValue }
    }

    var body: some View {
        Group {
            if showsBrowsing {
                ScrollView {
                    VStack(alignment: .leading, spacing: PocketSpacing.md) {
                        if activeFilterCount > 0 { appliedFilters }
                        catalogContents
                    }
                    .padding(.horizontal, PocketSpacing.page)
                    .frame(maxWidth: contentWidth, alignment: .leading)
                    .padding(.top, PocketSpacing.md)
                    .padding(.bottom, PocketSpacing.xl)
                    .frame(maxWidth: .infinity)
                }
                .background(PocketTheme.canvas.ignoresSafeArea())
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await onRefresh() }
                .safeAreaInset(edge: .top, spacing: 0) { libraryHeader }
                .safeAreaInset(edge: .bottom, spacing: 0) { PocketScrollEdge(edge: .bottom) }
            } else {
                PocketDisconnectedCatalog(onAddServer: onAddServer, onRefresh: onRefresh)
            }
        }
        .onChange(of: favoriteFolders.map(\.id), initial: true) { _, ids in
            if let selectedFolder, !ids.contains(selectedFolder) { self.selectedFolder = nil }
        }
        .sheet(item: $openSheet) { sheet in
            sheetContent(sheet)
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(PocketRadius.sheet)
                .presentationBackground(PocketTheme.paper)
        }
    }

    @ViewBuilder
    private var catalogContents: some View {
        let results = matchingManga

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
            HStack(spacing: PocketSpacing.sm) {
                Text("\(results.count) 部作品")
                    .font(PocketTypography.progress)
                    .foregroundStyle(PocketTheme.secondaryInk)
                    .fixedSize(horizontal: true, vertical: false)
                PocketCatalogRule()
            }
            books(results)
            if isLoading {
                ProgressView("正在加载更多漫画")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
            }
        }
    }

    private var libraryHeader: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: PocketSpacing.sm) {
                let headingLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: PocketSpacing.xxs))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: PocketSpacing.xs))
                headingLayout {
                    Text(verbatim: "Komanga Pocket")
                        .font(PocketTypography.masthead)
                        .foregroundStyle(PocketTheme.ink)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.82)
                        .accessibilityAddTraits(.isHeader)
                    if isDemo { PocketCatalogDemoBadge() }
                }
                searchField
                if !manga.isEmpty { toolbox }
            }
            .padding(.horizontal, PocketSpacing.page)
            .padding(.top, PocketSpacing.xs)
            .padding(.bottom, PocketSpacing.sm)
            .frame(maxWidth: contentWidth)
            .frame(maxWidth: .infinity)
            PocketCatalogRule()
        }
        .background(PocketTheme.canvas, ignoresSafeAreaEdges: .top)
        .zIndex(1)
    }

    private var searchField: some View {
        HStack(spacing: PocketSpacing.xs) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(PocketTheme.secondaryInk)
                .accessibilityHidden(true)
            TextField(
                "搜索标题、作者或标签",
                text: $presentationState.query,
                prompt: Text("搜索标题、作者或标签").foregroundStyle(PocketTheme.quietInk)
            )
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .tint(PocketTheme.accent)
                .foregroundStyle(PocketTheme.ink)
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
                .accessibilityIdentifier("library-search")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(PocketTheme.secondaryInk)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PocketPressStyle())
                .accessibilityLabel("清除搜索")
                .accessibilityIdentifier("library-search-clear")
            }
        }
        .font(.body)
        .padding(.leading, PocketSpacing.sm)
        .padding(.trailing, query.isEmpty ? PocketSpacing.sm : 0)
        .frame(minHeight: 46)
        .background(PocketTheme.paper, in: RoundedRectangle(cornerRadius: PocketRadius.control))
        .overlay {
            RoundedRectangle(cornerRadius: PocketRadius.control)
                .strokeBorder(searchFocused ? PocketTheme.accent : PocketTheme.separator)
                .allowsHitTesting(false)
        }
    }

    private var toolbox: some View {
        HStack(spacing: PocketSpacing.xs) {
            toolButton(
                activeFilterCount == 0 ? "筛选" : "筛选 \(activeFilterCount)",
                symbol: "line.3.horizontal.decrease",
                active: activeFilterCount > 0,
                sheet: .filters,
                identifier: "library-filter"
            )
            toolButton(
                "排序", symbol: "arrow.up.arrow.down",
                active: order != .shelf, sheet: .order, identifier: "library-sort"
            )
            toolButton(
                "布局", symbol: layout == .list ? "list.bullet" : "square.grid.2x2",
                active: layout != .standard, sheet: .layout, identifier: "library-layout"
            )
        }
    }

    private func toolButton(
        _ title: LocalizedStringKey,
        symbol: String,
        active: Bool,
        sheet: CatalogSheet,
        identifier: String
    ) -> some View {
        Button {
            searchFocused = false
            if sheet == .filters {
                filterDetent = preferredFilterDetent
            }
            openSheet = sheet
        } label: {
            PocketCatalogToolLabel(
                title: title, symbol: symbol, isActive: active, hidesTitle: dynamicTypeSize.isAccessibilitySize
            )
        }
        .buttonStyle(PocketPressStyle())
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(identifier)
    }

    private var appliedFilters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: PocketSpacing.xs) {
                ForEach(activeFilters) { filter in
                    Button {
                        filter.remove()
                        PocketFeedback.selection()
                    } label: {
                        HStack(spacing: PocketSpacing.xxs) {
                            filter.name.lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .font(PocketTypography.caption.weight(.medium))
                        .foregroundStyle(PocketTheme.ink)
                        .padding(.horizontal, PocketSpacing.xs)
                        .padding(.vertical, PocketSpacing.xxs)
                        .background(PocketTheme.blush, in: .rect(cornerRadius: PocketRadius.tag))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PocketPressStyle())
                    .accessibilityLabel(Text("清除筛选：\(filter.name)"))
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var activeFilters: [ActiveFilter] {
        var filters: [ActiveFilter] = []
        if let selectedLibrary {
            filters.append(.init(id: "library", name: Text(verbatim: selectedLibrary)) { self.selectedLibrary = nil })
        }
        if let selectedAuthor {
            filters.append(.init(id: "author", name: Text(verbatim: selectedAuthor)) { self.selectedAuthor = nil })
        }
        if let selectedTag {
            filters.append(.init(id: "tag", name: Text(verbatim: selectedTag)) { self.selectedTag = nil })
        }
        if let selectedReadingStatus {
            filters.append(.init(id: "status", name: Text(selectedReadingStatus.label)) { self.selectedReadingStatus = nil })
        }
        if let folder = favoriteFolders.first(where: { $0.id == selectedFolder }) {
            filters.append(.init(id: "folder", name: Text(verbatim: folder.name)) { selectedFolder = nil })
        }
        return filters
    }

    private var columns: [GridItem] {
        if layout == .list { return [GridItem(.flexible())] }
        if dynamicTypeSize >= .accessibility3 { return [GridItem(.flexible())] }
        if layout == .standard && horizontalSizeClass == .compact && !dynamicTypeSize.isAccessibilitySize {
            return Array(repeating: GridItem(.flexible(), spacing: gridSpacing, alignment: .top), count: 3)
        }

        let minimumWidth: CGFloat
        let maximumWidth: CGFloat
        switch layout {
        case .standard where isWide:
            minimumWidth = dynamicTypeSize.isAccessibilitySize ? 142 : 124
            maximumWidth = 176
        case .large where isWide:
            minimumWidth = 164
            maximumWidth = 216
        case .compact where isWide:
            minimumWidth = dynamicTypeSize.isAccessibilitySize ? 142 : 96
            maximumWidth = 144
        default:
            minimumWidth = dynamicTypeSize.isAccessibilitySize ? 142 : layout.minimumTileWidth
            maximumWidth = 240
        }
        return [GridItem(.adaptive(minimum: minimumWidth, maximum: maximumWidth), spacing: gridSpacing, alignment: .top)]
    }

    private func books(_ items: [PocketManga]) -> some View {
        let favorites = Set(favoriteFolders.flatMap(\.seriesIDs))
        return LazyVGrid(columns: columns, alignment: .leading, spacing: layout == .list ? 0 : PocketSpacing.page) {
            ForEach(items) { item in
                PocketCatalogTile(
                    manga: item,
                    showsAuthor: true,
                    presentation: layout == .list ? .list : .grid,
                    isFavorite: favorites.contains(item.id),
                    coverTransitionNamespace: coverTransitionNamespace
                ) { onOpen(item) }
            }
        }
        .animation(reduceMotion ? nil : PocketMotion.layout, value: layout)
        .animation(reduceMotion ? nil : PocketMotion.reveal, value: order)
    }

    @ViewBuilder
    private func sheetContent(_ sheet: CatalogSheet) -> some View {
        switch sheet {
        case .filters:
            filterSheet
                .presentationDetents(filterDetents, selection: selectedFilterDetent)
        case .order:
            selectionSheet(title: "排序", options: CatalogOrder.allCases, selection: order, label: \.label) { choice in
                if order != choice {
                    order = choice
                    PocketFeedback.selection()
                }
            }
        case .layout:
            selectionSheet(title: "布局", options: CatalogLayout.allCases, selection: layout, label: \.label) { choice in
                if layout != choice {
                    layout = choice
                    PocketFeedback.selection()
                }
            }
        }
    }

    private var preferredFilterDetent: PresentationDetent {
        if dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact { return .large }
        return isWide ? .height(520) : .medium
    }

    private var filterDetents: Set<PresentationDetent> {
        [preferredFilterDetent, .large]
    }

    private var selectedFilterDetent: Binding<PresentationDetent> {
        Binding(
            get: { filterDetents.contains(filterDetent) ? filterDetent : preferredFilterDetent },
            set: { filterDetent = $0 }
        )
    }

    private var filterSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                sheetHeader("筛选漫画", subtitle: "已选 \(activeFilterCount) 项")
                PocketCatalogRule()
                ScrollView {
                    VStack(alignment: .leading, spacing: PocketSpacing.md) {
                        filterSection("漫画库") {
                            let libraryChoices = libraryNames.map {
                                CatalogFilterChoice(value: Optional($0), name: Text(verbatim: $0))
                            }
                            filterOptions(
                                [CatalogFilterChoice(value: nil, name: Text("全部漫画库"))] + libraryChoices,
                                selection: $presentationState.selectedLibrary
                            )
                        }

                        filterSection("阅读状态") {
                            filterOptions(
                                [CatalogFilterChoice(value: nil, name: Text("全部状态"))]
                                    + PocketMangaReadingStatus.allCases.map {
                                        CatalogFilterChoice(value: Optional($0), name: Text($0.label))
                                    },
                                selection: $presentationState.selectedReadingStatus
                            )
                        }

                        secondaryFilters
                    }
                    .padding(.horizontal, PocketSpacing.page)
                    .padding(.vertical, PocketSpacing.md)
                }
                filterFooter
            }
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
            .background(PocketTheme.paper)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    @ViewBuilder
    private var secondaryFilters: some View {
        let authorOptions = authors
        let tagOptions = tags
        if !authorOptions.isEmpty || !tagOptions.isEmpty || !favoriteFolders.isEmpty {
            VStack(spacing: 0) {
                if !authorOptions.isEmpty {
                    filterDestination(
                        "作者",
                        current: selectedAuthor.map { Text(verbatim: $0) } ?? Text("所有作者"),
                        hasSelection: selectedAuthor != nil,
                        identifier: "library-filter-author"
                    ) {
                        CatalogFilterOptionsPage(
                            title: "作者", allLabel: "所有作者", selection: $presentationState.selectedAuthor,
                            options: authorOptions.map {
                                CatalogFilterChoice(value: $0, name: Text(verbatim: $0), searchName: $0)
                            }
                        )
                    }
                }

                if !tagOptions.isEmpty {
                    if !authorOptions.isEmpty { PocketCatalogRule().padding(.horizontal, PocketSpacing.sm) }
                    filterDestination(
                        "标签",
                        current: selectedTag.map { Text(verbatim: $0) } ?? Text("全部标签"),
                        hasSelection: selectedTag != nil,
                        identifier: "library-filter-tag"
                    ) {
                        CatalogFilterOptionsPage(
                            title: "标签", allLabel: "全部标签", selection: $presentationState.selectedTag,
                            options: tagOptions.map {
                                CatalogFilterChoice(value: $0, name: Text(verbatim: $0), searchName: $0)
                            }
                        )
                    }
                }

                if !favoriteFolders.isEmpty {
                    if !authorOptions.isEmpty || !tagOptions.isEmpty {
                        PocketCatalogRule().padding(.horizontal, PocketSpacing.sm)
                    }
                    filterDestination(
                        "收藏夹",
                        current: favoriteFolders.first { $0.id == selectedFolder }
                            .map { Text(verbatim: $0.name) } ?? Text("不限收藏夹"),
                        hasSelection: selectedFolder != nil,
                        identifier: "library-filter-folder"
                    ) {
                        CatalogFilterOptionsPage(
                            title: "收藏夹", allLabel: "不限收藏夹", selection: $presentationState.selectedFolder,
                            options: favoriteFolders.map {
                                CatalogFilterChoice(value: $0.id, name: Text(verbatim: $0.name), searchName: $0.name)
                            }
                        )
                    }
                }
            }
            .background(PocketTheme.subtle.opacity(0.56), in: .rect(cornerRadius: PocketRadius.control))
            .overlay {
                RoundedRectangle(cornerRadius: PocketRadius.control)
                    .strokeBorder(PocketTheme.separator)
                    .allowsHitTesting(false)
            }
        }
    }

    private var filterFooter: some View {
        VStack(spacing: 0) {
            PocketCatalogRule()
            let actionLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: PocketSpacing.xxs))
                : AnyLayout(HStackLayout(spacing: PocketSpacing.sm))
            actionLayout {
                Button("重置") {
                    clearSelection()
                    PocketFeedback.selection()
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(activeFilterCount > 0 ? PocketTheme.accent : PocketTheme.quietInk)
                .frame(minWidth: 64, minHeight: 44)
                .buttonStyle(PocketPressStyle())
                .disabled(activeFilterCount == 0)
                .accessibilityIdentifier("library-filter-reset")

                Button("显示结果") { openSheet = nil }
                    .buttonStyle(PocketPrimaryButtonStyle(fillsWidth: true))
                    .accessibilityIdentifier("library-filter-apply")
            }
            .padding(.horizontal, PocketSpacing.page)
            .padding(.vertical, PocketSpacing.xs)
        }
        .background(PocketTheme.paper, ignoresSafeAreaEdges: .bottom)
    }

    private func sheetHeader(_ title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil) -> some View {
        HStack(alignment: .top, spacing: PocketSpacing.sm) {
            VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                Text(title)
                    .font(PocketTypography.sectionTitle)
                    .foregroundStyle(PocketTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(PocketTypography.progress)
                        .foregroundStyle(PocketTheme.secondaryInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                openSheet = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(PocketTheme.ink)
                    .frame(width: 44, height: 44)
                    .background(PocketTheme.subtle, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(PocketPressStyle())
            .accessibilityLabel("关闭")
            .accessibilityIdentifier(subtitle == nil ? "library-options-close" : "library-filter-close")
        }
        .padding(.top, PocketSpacing.page)
        .padding(.bottom, PocketSpacing.sm)
        .padding(.horizontal, PocketSpacing.page)
    }

    private func selectionSheet<Value: Hashable>(
        title: LocalizedStringKey,
        options: [Value],
        selection: Value,
        label: KeyPath<Value, LocalizedStringKey>,
        select: @escaping (Value) -> Void
    ) -> some View {
        VStack(spacing: 0) {
            sheetHeader(title)
            PocketCatalogRule()
            ScrollView {
                VStack(spacing: PocketSpacing.xxs) {
                    ForEach(options, id: \.self) { option in
                        Button {
                            select(option)
                            openSheet = nil
                        } label: {
                            CatalogOptionRow(name: Text(option[keyPath: label]), isSelected: option == selection)
                        }
                        .buttonStyle(PocketPressStyle(scale: 0.99))
                        .accessibilityAddTraits(option == selection ? .isSelected : [])
                    }
                }
                .padding(PocketSpacing.page)
            }
        }
        .frame(maxWidth: 500)
        .frame(maxWidth: .infinity)
        .background(PocketTheme.paper)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }

    private func filterSection<Content: View>(
        _ title: LocalizedStringKey, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: PocketSpacing.xs) {
            Text(title)
                .font(.headline)
                .foregroundStyle(PocketTheme.ink)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func filterDestination<Content: View>(
        _ label: LocalizedStringKey,
        current: Text,
        hasSelection: Bool,
        identifier: String,
        @ViewBuilder destination: () -> Content
    ) -> some View {
        NavigationLink {
            destination()
                .onAppear { filterDetent = .large }
        } label: {
            HStack(spacing: PocketSpacing.xs) {
                let titleLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: PocketSpacing.xxs))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: PocketSpacing.sm))
                titleLayout {
                    Text(label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PocketTheme.ink)
                        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
                    current
                        .font(PocketTypography.metadata)
                        .foregroundStyle(hasSelection ? PocketTheme.accent : PocketTheme.secondaryInk)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PocketTheme.secondaryInk)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PocketSpacing.sm)
            .padding(.vertical, PocketSpacing.xxs)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PocketPressStyle(scale: 0.99))
        .accessibilityLabel(Text(label))
        .accessibilityValue(current)
        .accessibilityIdentifier(identifier)
    }

    private func filterOptions<Value: Hashable>(
        _ options: [CatalogFilterChoice<Value>], selection: Binding<Value>
    ) -> some View {
        CatalogChipRows {
            filterChips(options, selection: selection)
        }
    }

    private func filterChips<Value: Hashable>(
        _ options: [CatalogFilterChoice<Value>], selection: Binding<Value>
    ) -> some View {
        ForEach(options) { option in
            let selected = selection.wrappedValue == option.value
            Button {
                if !selected {
                    selection.wrappedValue = option.value
                    PocketFeedback.selection()
                }
            } label: {
                HStack(spacing: PocketSpacing.xxs) {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    option.name
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(selected ? PocketTheme.accent : PocketTheme.ink)
                .padding(.horizontal, PocketSpacing.xs)
                .padding(.vertical, 6)
                .background(selected ? PocketTheme.blush : PocketTheme.subtle, in: .rect(cornerRadius: PocketRadius.tag))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : PocketMotion.reveal, value: selected)
            }
            .buttonStyle(PocketPressStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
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

private struct CatalogChipRows: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(subviews, width: bounds.width).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        let gap = PocketSpacing.xxs
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var contentWidth: CGFloat = 0

        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = ideal.width <= width
                ? ideal
                : subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + gap
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width
            contentWidth = max(contentWidth, x)
            x += PocketSpacing.xs
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: contentWidth, height: y + rowHeight), frames)
    }
}

private struct CatalogFilterChoice<Value: Hashable>: Identifiable {
    let value: Value
    let name: Text
    var searchName = ""

    var id: Value { value }
}

private struct CatalogFilterOptionsPage<Value: Hashable>: View {
    let title: LocalizedStringKey
    let allLabel: LocalizedStringKey
    @Binding var selection: Value?
    let options: [CatalogFilterChoice<Value>]

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = search.isEmpty ? options : options.filter { $0.searchName.localizedStandardContains(search) }

        VStack(spacing: PocketSpacing.xs) {
            if options.count >= 12 {
                HStack(spacing: PocketSpacing.xs) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(PocketTheme.secondaryInk)
                        .accessibilityHidden(true)
                    TextField("搜索选项", text: $query)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("library-option-search")
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(PocketTheme.secondaryInk)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PocketPressStyle())
                        .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.leading, PocketSpacing.sm)
                .padding(.trailing, query.isEmpty ? PocketSpacing.sm : 0)
                .frame(minHeight: 44)
                .background(PocketTheme.subtle, in: .rect(cornerRadius: PocketRadius.control))
                .padding(.horizontal, PocketSpacing.page)
            }
            ScrollView {
                LazyVStack(spacing: PocketSpacing.xxs) {
                    optionRow(Text(allLabel), value: nil)
                    ForEach(filtered) { option in
                        optionRow(option.name, value: option.value)
                    }
                    if !search.isEmpty && filtered.isEmpty {
                        Text("没有匹配的选项")
                            .font(PocketTypography.metadata)
                            .foregroundStyle(PocketTheme.secondaryInk)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(PocketSpacing.sm)
                    }
                }
                .padding(.horizontal, PocketSpacing.page)
                .padding(.vertical, PocketSpacing.xs)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: 500)
        .frame(maxWidth: .infinity)
        .background(PocketTheme.paper.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private func optionRow(_ name: Text, value: Value?) -> some View {
        Button {
            if selection != value {
                selection = value
                PocketFeedback.selection()
            }
            dismiss()
        } label: {
            CatalogOptionRow(name: name, isSelected: selection == value)
        }
        .buttonStyle(PocketPressStyle(scale: 0.99))
        .accessibilityAddTraits(selection == value ? .isSelected : [])
    }
}

private struct CatalogOptionRow: View {
    let name: Text
    let isSelected: Bool

    var body: some View {
        HStack(spacing: PocketSpacing.xs) {
            name
                .font(.body)
                .foregroundStyle(PocketTheme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(PocketTheme.accent)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PocketSpacing.sm)
        .padding(.vertical, PocketSpacing.xs)
        .frame(minHeight: 44)
        .background(isSelected ? PocketTheme.blush : .clear, in: .rect(cornerRadius: PocketRadius.control))
        .contentShape(Rectangle())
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

struct PocketCatalogTile: View {
    enum Presentation {
        case grid, list
    }

    let manga: PocketManga
    let showsAuthor: Bool
    var presentation: Presentation = .grid
    var isFavorite = false
    var coverTransitionNamespace: Namespace.ID? = nil
    let onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isList: Bool { presentation == .list }
    private var readingStatus: PocketMangaReadingStatus? { showsAuthor ? manga.currentReadingStatus : nil }

    var body: some View {
        Button {
            PocketFeedback.impact()
            onOpen()
        } label: {
            let layout = isList
                ? AnyLayout(HStackLayout(alignment: .center, spacing: PocketSpacing.sm))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: PocketSpacing.xs))
            layout {
                cover
                    .accessibilityHidden(true)
                    .overlay(alignment: .bottomTrailing) { coverMarkers }

                VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                    Text(manga.title)
                        .font(PocketTypography.mangaTitle)
                        .foregroundStyle(PocketTheme.ink)
                        .lineLimit(2)
                    if showsAuthor && !manga.author.isEmpty {
                        Text(manga.author)
                            .font(PocketTypography.caption)
                            .foregroundStyle(PocketTheme.secondaryInk)
                            .lineLimit(1)
                    }
                    if isList, let status = readingStatus {
                        Text(status.label)
                            .font(PocketTypography.caption.weight(.medium))
                            .foregroundStyle(status == .inProgress ? PocketTheme.accent : PocketTheme.secondaryInk)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isList {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PocketTheme.quietInk)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, isList ? PocketSpacing.xs : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                if isList { PocketCatalogRule().padding(.leading, 52 + PocketSpacing.sm) }
            }
        }
        .buttonStyle(PocketPressStyle(scale: isList ? 0.99 : 0.975))
        .accessibilityValue(statusDescription)
    }

    @ViewBuilder
    private var cover: some View {
        let artwork = PocketCatalogCover(artwork: manga.cover)
            .frame(width: isList ? 52 : nil)
        if #available(iOS 18.0, *), let coverTransitionNamespace, !reduceMotion {
            artwork.matchedTransitionSource(id: manga.id, in: coverTransitionNamespace)
        } else {
            artwork
        }
    }

    private var statusDescription: Text {
        if let status = manga.currentReadingStatus, showsAuthor {
            if isFavorite { return Text("\(Text(status.label))，已收藏") }
            return Text(status.label)
        }
        if isFavorite { return Text("已收藏") }
        return Text(verbatim: "")
    }

    @ViewBuilder
    private var coverMarkers: some View {
        let status = isList ? nil : readingStatus
        if isFavorite || status == .inProgress || status == .read {
            HStack(spacing: PocketSpacing.xxs) {
                if status == .inProgress {
                    Image(systemName: "book.fill")
                        .foregroundStyle(PocketTheme.accent)
                } else if status == .read {
                    Image(systemName: "checkmark")
                        .foregroundStyle(PocketTheme.secondaryInk)
                }
                if isFavorite {
                    Image(systemName: "heart.fill")
                        .foregroundStyle(PocketTheme.accent)
                }
            }
            .font(.caption2.weight(.semibold))
            .padding(PocketSpacing.xxs)
            .background(PocketTheme.paper, in: .rect(cornerRadius: PocketRadius.tag))
            .padding(PocketSpacing.xxs)
            .accessibilityHidden(true)
        }
    }
}

struct PocketCatalogCover: View {
    let artwork: PocketArtwork?

    var body: some View {
        PocketTheme.subtle
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay { PocketCover(artwork: artwork) }
            .clipShape(.rect(cornerRadius: PocketRadius.cover))
            .overlay { RoundedRectangle(cornerRadius: PocketRadius.cover).strokeBorder(PocketTheme.separator.opacity(0.70)) }
            .shadow(color: PocketTheme.coverShadow, radius: 5, y: 2)
    }
}

struct PocketCatalogSectionTitle: View {
    private let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title)
            .font(.title2.weight(.semibold))
            .foregroundStyle(PocketTheme.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

struct PocketCatalogDemoBadge: View {
    var body: some View {
        Text("演示数据")
            .font(.caption.weight(.medium))
            .foregroundStyle(PocketTheme.secondaryInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PocketTheme.subtle, in: Capsule())
    }
}

struct PocketCatalogRule: View {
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
    let hidesTitle: Bool

    var body: some View {
        Group {
            if hidesTitle {
                Image(systemName: symbol)
            } else {
                Label(title, systemImage: symbol)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(isActive ? PocketTheme.accent : PocketTheme.ink)
            .padding(.horizontal, PocketSpacing.sm)
            .frame(minWidth: 44, minHeight: 44)
            .background {
                RoundedRectangle(cornerRadius: PocketRadius.control)
                    .fill(isActive ? PocketTheme.blush : PocketTheme.paper)
                    .padding(.vertical, PocketSpacing.xxs)
            }
            .overlay {
                RoundedRectangle(cornerRadius: PocketRadius.control)
                    .strokeBorder(PocketTheme.separator.opacity(isActive ? 0 : 0.75))
                    .padding(.vertical, PocketSpacing.xxs)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
    }
}

struct PocketCatalogWordmark: View {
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

struct PocketDisconnectedCatalog: View {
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

struct PocketCatalogEmpty: View {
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

struct PocketCatalogError: View {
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
