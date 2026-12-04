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
    @State private var availableWidth: CGFloat = 360

    var body: some View {
        if showsBrowsing {
            ScrollView {
                VStack(alignment: .leading, spacing: PocketSpacing.xl) {
                    masthead
                    catalogContents
                }
                .frame(maxWidth: 820, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    geometry.size.width
                } action: { width in
                    availableWidth = width
                }
                .padding(.horizontal, PocketSpacing.page)
                .padding(.top, PocketSpacing.md)
                .padding(.bottom, PocketSpacing.xl)
                .frame(maxWidth: .infinity)
            }
            .background(PocketTheme.canvas.ignoresSafeArea())
            .refreshable { await onRefresh() }
            .safeAreaInset(edge: .top, spacing: 0) { PocketScrollEdge(edge: .top) }
            .safeAreaInset(edge: .bottom, spacing: 0) { PocketScrollEdge(edge: .bottom) }
        } else {
            PocketDisconnectedCatalog(onAddServer: onAddServer, onRefresh: onRefresh)
        }
    }

    private var masthead: some View {
        VStack(alignment: .leading, spacing: PocketSpacing.sm) {
            HStack(alignment: .center, spacing: PocketSpacing.sm) {
                VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                    Text(verbatim: "Komanga Pocket")
                        .font(PocketTypography.masthead)
                        .foregroundStyle(PocketTheme.ink)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .minimumScaleFactor(0.78)
                        .accessibilityAddTraits(.isHeader)

                    Text(verbatim: "MANGA COLLECTION")
                        .font(PocketTypography.caption.weight(.semibold))
                        .tracking(2.4)
                        .foregroundStyle(PocketTheme.accent)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    PocketFeedback.selection()
                    onSearch()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(PocketTheme.ink)
                        .frame(width: 44, height: 44)
                        .background(PocketTheme.paper, in: Circle())
                        .overlay { Circle().strokeBorder(PocketTheme.separator) }
                        .contentShape(Circle())
                }
                .buttonStyle(PocketPressStyle())
                .accessibilityLabel("搜索漫画库")
            }

            if isDemo { PocketCatalogDemoBadge() }

            HStack(spacing: 0) {
                Rectangle()
                    .fill(PocketTheme.accent)
                    .frame(width: PocketSpacing.xxl)
                Rectangle().fill(PocketTheme.separator)
            }
            .frame(height: 1)
            .accessibilityHidden(true)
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
            recentlyUpdatedSection

            if recentlyAdded.isEmpty && recentlyUpdated.isEmpty {
                coverRow("漫画库", items: manga.filter { $0.featured?.hasReadingPosition != true }, opensLibrary: true)
            }
        }
    }

    private func continuation(_ manga: PocketManga, chapter: PocketChapter) -> some View {
        let stacked = dynamicTypeSize.isAccessibilitySize || availableWidth < 312
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PocketSpacing.md))
            : AnyLayout(HStackLayout(alignment: .center, spacing: PocketSpacing.md))
        let coverWidth = min(158, max(116, availableWidth * 0.39))
        let panel = RoundedRectangle(cornerRadius: PocketRadius.control)

        return VStack(alignment: .leading, spacing: PocketSpacing.sm) {
            sectionHeader("继续阅读", accented: true)

            layout {
                Button {
                    PocketFeedback.selection()
                    onOpen(manga)
                } label: {
                    cover(manga)
                        .frame(width: coverWidth)
                        .shadow(color: PocketTheme.ink.opacity(0.10), radius: 6, y: 2)
                }
                .buttonStyle(PocketPressStyle())
                .accessibilityLabel("\(manga.title)详情")

                continuationDetails(manga, chapter: chapter)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(PocketSpacing.md)
            .background {
                panel.fill(
                    LinearGradient(colors: [PocketTheme.blush, PocketTheme.paper], startPoint: .leading, endPoint: .trailing)
                )
            }
            .overlay { panel.strokeBorder(PocketTheme.separator.opacity(0.8)).allowsHitTesting(false) }
        }
    }

    private func continuationDetails(_ manga: PocketManga, chapter: PocketChapter) -> some View {
        VStack(alignment: .leading, spacing: PocketSpacing.xs) {
            Label("阅读中", systemImage: "bookmark.fill")
                .font(PocketTypography.caption.weight(.semibold))
                .foregroundStyle(PocketTheme.accent)

            Text(manga.title)
                .font(PocketTypography.heroTitle)
                .foregroundStyle(PocketTheme.ink)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

            Text(chapter.title)
                .font(PocketTypography.metadata)
                .foregroundStyle(PocketTheme.secondaryInk)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

            if let page = chapter.currentPage {
                if chapter.pageCount >= page {
                    ProgressView(value: Double(page), total: Double(chapter.pageCount))
                        .tint(PocketTheme.accent)
                        .accessibilityHidden(true)
                    Text("第 \(page) 页 / 共 \(chapter.pageCount) 页")
                        .font(PocketTypography.progress)
                        .foregroundStyle(PocketTheme.secondaryInk)
                } else {
                    Text("第 \(page) 页")
                        .font(PocketTypography.progress)
                        .foregroundStyle(PocketTheme.secondaryInk)
                }
            }

            Button {
                PocketFeedback.impact()
                onContinue(manga, chapter)
            } label: {
                Label("继续阅读", systemImage: "arrow.right")
            }
            .buttonStyle(PocketPrimaryButtonStyle(fillsWidth: true))
            .padding(.top, PocketSpacing.xxs)
        }
    }

    @ViewBuilder
    private var collectionRow: some View {
        if !collections.isEmpty {
            VStack(alignment: .leading, spacing: PocketSpacing.sm) {
                sectionHeader("精选专题")
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: PocketSpacing.sm) {
                        ForEach(collections) { collection in
                            Button {
                                PocketFeedback.selection()
                                onOpenCollection(collection)
                            } label: {
                                VStack(alignment: .leading, spacing: PocketSpacing.xs) {
                                    HStack {
                                        Image(systemName: "square.stack")
                                            .foregroundStyle(PocketTheme.accent)
                                        Spacer()
                                        Image(systemName: "arrow.up.right")
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(PocketTheme.secondaryInk)
                                    }
                                    .accessibilityHidden(true)

                                    Text(collection.name)
                                        .font(PocketTypography.mangaTitle)
                                        .foregroundStyle(PocketTheme.ink)
                                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                }
                                .padding(PocketSpacing.md)
                                .frame(width: dynamicTypeSize.isAccessibilitySize ? 232 : 168, alignment: .leading)
                                .background(PocketTheme.lilac, in: RoundedRectangle(cornerRadius: PocketRadius.control))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PocketPressStyle())
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    @ViewBuilder
    private var recentlyUpdatedSection: some View {
        if recentlyUpdated.count > 3 {
            coverRow("最近更新", items: recentlyUpdated)
        } else if !recentlyUpdated.isEmpty {
            VStack(alignment: .leading, spacing: PocketSpacing.sm) {
                sectionHeader("最近更新")
                VStack(spacing: 0) {
                    ForEach(recentlyUpdated) { item in
                        Button {
                            open(item)
                        } label: {
                            HStack(spacing: PocketSpacing.sm) {
                                cover(item)
                                    .frame(width: 52)
                                VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                                    Text(item.title)
                                        .font(PocketTypography.mangaTitle)
                                        .foregroundStyle(PocketTheme.ink)
                                        .lineLimit(2)
                                    if !item.author.isEmpty {
                                        Text(item.author)
                                            .font(PocketTypography.caption)
                                            .foregroundStyle(PocketTheme.secondaryInk)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: PocketSpacing.xxs)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(PocketTheme.accent)
                                    .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, PocketSpacing.xs)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PocketPressStyle())
                        PocketCatalogRule()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func coverRow(_ title: LocalizedStringKey, items: [PocketManga], opensLibrary: Bool = false) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: PocketSpacing.sm) {
                if opensLibrary {
                    HStack(spacing: PocketSpacing.xs) {
                        sectionTitle(title)
                        Spacer(minLength: PocketSpacing.xxs)
                        Button(action: onSearch) {
                            Label("查看全部", systemImage: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(PocketTheme.accent)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PocketPressStyle())
                        .accessibilityLabel("查看全部漫画")
                    }
                } else {
                    sectionHeader(title)
                }

                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: PocketSpacing.sm) {
                        ForEach(items.prefix(10)) { item in
                            Button {
                                open(item)
                            } label: {
                                VStack(alignment: .leading, spacing: PocketSpacing.xs) {
                                    cover(item)
                                    Text(item.title)
                                        .font(PocketTypography.mangaTitle)
                                        .foregroundStyle(PocketTheme.ink)
                                        .lineLimit(2, reservesSpace: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PocketPressStyle())
                            .frame(width: galleryCoverWidth)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var galleryCoverWidth: CGFloat {
        let columns: CGFloat
        if dynamicTypeSize.isAccessibilitySize {
            columns = availableWidth >= 620 ? 3 : 2
        } else {
            columns = availableWidth >= 640 ? 5 : (availableWidth >= 500 ? 4 : 3)
        }
        // Leave room for a quarter of the next cover whenever there are more titles.
        return max(1, (availableWidth - columns * PocketSpacing.sm) / (columns + 0.25))
    }

    private func sectionHeader(_ title: LocalizedStringKey, accented: Bool = false) -> some View {
        HStack(spacing: PocketSpacing.sm) {
            if accented {
                Capsule()
                    .fill(PocketTheme.accent)
                    .frame(width: 3, height: 16)
                    .accessibilityHidden(true)
            }
            sectionTitle(title)
            PocketCatalogRule()
        }
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(PocketTypography.sectionTitle)
            .foregroundStyle(PocketTheme.ink)
            .accessibilityAddTraits(.isHeader)
    }

    private func cover(_ manga: PocketManga) -> some View {
        PocketCover(artwork: manga.cover)
            .overlay {
                RoundedRectangle(cornerRadius: PocketRadius.cover)
                    .strokeBorder(PocketTheme.separator.opacity(0.8))
                    .allowsHitTesting(false)
            }
    }

    private func open(_ manga: PocketManga) {
        PocketFeedback.selection()
        onOpen(manga)
    }
}
