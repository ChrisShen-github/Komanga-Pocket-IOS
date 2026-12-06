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

    private var hasWideColumn: Bool { availableWidth >= 600 }

    var body: some View {
        if showsBrowsing {
            ScrollView {
                VStack(alignment: .leading, spacing: hasWideColumn ? PocketSpacing.xxl : PocketSpacing.xl) {
                    masthead
                    catalogContents
                }
                .frame(maxWidth: 780, alignment: .leading)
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
            .modifier(PocketCatalogBottomEdge())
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

            coverRow("最近入库", items: recentlyAdded, showsDivider: true)
            collectionRow
            recentlyUpdatedSection

            if recentlyAdded.isEmpty && recentlyUpdated.isEmpty {
                coverRow("漫画库", items: manga.filter { $0.featured?.hasReadingPosition != true }, opensLibrary: true)
            }
        }
    }

    private func continuation(_ manga: PocketManga, chapter: PocketChapter) -> some View {
        let stacked = dynamicTypeSize.isAccessibilitySize || availableWidth < 312
        let coverWidth = min(192, availableWidth * 0.22 + 54)
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PocketSpacing.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: hasWideColumn ? PocketSpacing.xl : PocketSpacing.md))

        return VStack(alignment: .leading, spacing: PocketSpacing.sm) {
            HStack(spacing: PocketSpacing.xs) {
                Capsule()
                    .fill(PocketTheme.accent)
                    .frame(width: 3, height: 16)
                    .accessibilityHidden(true)
                sectionTitle("继续阅读")
            }

            layout {
                Button {
                    open(manga)
                } label: {
                    cover(manga)
                        .frame(width: coverWidth)
                        .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
                        .padding([.trailing, .bottom], PocketSpacing.xs)
                        .background {
                            RoundedRectangle(cornerRadius: PocketRadius.cover)
                                .fill(PocketTheme.blush)
                                .padding([.leading, .top], PocketSpacing.xs)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PocketPressStyle())
                .accessibilityLabel("\(manga.title)详情")

                continuationDetails(manga, chapter: chapter)
                    .frame(maxWidth: hasWideColumn && !stacked ? 384 : .infinity, alignment: .leading)
            }
        }
    }

    private func continuationDetails(_ manga: PocketManga, chapter: PocketChapter) -> some View {
        let serverFraction = chapter.usesEPUBReader && chapter.pageCount > 0
            ? chapter.currentPage.map { Double($0) / Double(chapter.pageCount) }
            : nil
        return VStack(alignment: .leading, spacing: PocketSpacing.xs) {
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

            if let fraction = chapter.epubProgression ?? serverFraction {
                VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                    ProgressView(value: fraction)
                        .tint(PocketTheme.accent)
                        .accessibilityHidden(true)
                    Text("已读 \(fraction, format: .percent.precision(.fractionLength(0)))")
                }
                .font(PocketTypography.progress)
                .foregroundStyle(PocketTheme.secondaryInk)
                .frame(maxWidth: hasWideColumn ? 304 : .infinity, alignment: .leading)
                .padding(.top, PocketSpacing.xxs)
            } else if let page = chapter.currentPage {
                VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                    if chapter.pageCount >= page {
                        ProgressView(value: Double(page), total: Double(chapter.pageCount))
                            .tint(PocketTheme.accent)
                            .accessibilityHidden(true)
                        Text("第 \(page) 页 / 共 \(chapter.pageCount) 页")
                    } else {
                        Text("第 \(page) 页")
                    }
                }
                .font(PocketTypography.progress)
                .foregroundStyle(PocketTheme.secondaryInk)
                .frame(maxWidth: hasWideColumn ? 304 : .infinity, alignment: .leading)
                .padding(.top, PocketSpacing.xxs)
            }

            Button {
                PocketFeedback.impact()
                onContinue(manga, chapter)
            } label: {
                Label("继续阅读", systemImage: "arrow.right")
            }
            .buttonStyle(PocketPrimaryButtonStyle())
            .padding(.top, PocketSpacing.xxs)
        }
    }

    @ViewBuilder
    private var collectionRow: some View {
        if !collections.isEmpty {
            VStack(alignment: .leading, spacing: PocketSpacing.sm) {
                sectionTitle("精选专题")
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
            let columnCount = hasWideColumn && recentlyUpdated.count > 1 && !dynamicTypeSize.isAccessibilitySize ? 2 : 1
            let columns = Array(repeating: GridItem(.flexible(), spacing: PocketSpacing.sm), count: columnCount)
            VStack(alignment: .leading, spacing: PocketSpacing.sm) {
                sectionTitle("最近更新")
                LazyVGrid(columns: columns, spacing: PocketSpacing.xs) {
                    ForEach(recentlyUpdated) { item in
                        recentUpdate(item)
                    }
                }
                .frame(maxWidth: columnCount == 1 ? 416 : .infinity, alignment: .leading)
            }
        }
    }

    private func recentUpdate(_ item: PocketManga) -> some View {
        Button {
            open(item)
        } label: {
            HStack(spacing: PocketSpacing.sm) {
                cover(item)
                    .frame(width: 60)
                VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                    Text(item.title)
                        .font(PocketTypography.mangaTitle)
                        .foregroundStyle(PocketTheme.ink)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    if !item.author.isEmpty {
                        Text(item.author)
                            .font(PocketTypography.caption)
                            .foregroundStyle(PocketTheme.secondaryInk)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(PocketTheme.accent)
                    .accessibilityHidden(true)
            }
            .padding(PocketSpacing.xs)
            .padding(.trailing, PocketSpacing.xs)
            .background(PocketTheme.paper, in: RoundedRectangle(cornerRadius: PocketRadius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(PocketPressStyle())
    }

    @ViewBuilder
    private func coverRow(
        _ title: LocalizedStringKey,
        items: [PocketManga],
        opensLibrary: Bool = false,
        showsDivider: Bool = false
    ) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: PocketSpacing.sm) {
                if showsDivider { PocketCatalogRule() }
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
                    sectionTitle(title)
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
        let compactColumns: CGFloat = dynamicTypeSize.isAccessibilitySize ? 2 : 3
        let maximumWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 224 : 140
        // Preserve a partial next cover on the phone and let wider layouts show additional titles.
        let compactWidth = (availableWidth - compactColumns * PocketSpacing.sm) / (compactColumns + 0.25)
        return min(maximumWidth, max(1, compactWidth))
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
