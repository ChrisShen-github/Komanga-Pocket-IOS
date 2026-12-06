import SwiftUI

struct PocketMangaDetail: View {
    let manga: PocketManga
    let chapters: [PocketChapter]
    let isDemo: Bool
    let isLoading: Bool
    let errorMessage: String?
    let tags: [String]
    let isFavorite: Bool
    let favoriteFeedbackRevision: Int?
    let onToggleFavorite: (() -> Void)?
    let downloadStatus: ((PocketChapter) -> String?)?
    let downloadActionTitle: ((PocketChapter) -> String?)?
    let onDownloadAction: ((PocketChapter) -> Void)?
    let onRead: (PocketChapter) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSynopsisExpanded = false

    private let maxContentWidth: CGFloat = 820

    init(
        manga: PocketManga,
        chapters: [PocketChapter],
        isDemo: Bool,
        isLoading: Bool,
        errorMessage: String?,
        tags: [String] = [],
        isFavorite: Bool = false,
        favoriteFeedbackRevision: Int? = nil,
        onToggleFavorite: (() -> Void)? = nil,
        downloadStatus: ((PocketChapter) -> String?)? = nil,
        downloadActionTitle: ((PocketChapter) -> String?)? = nil,
        onDownloadAction: ((PocketChapter) -> Void)? = nil,
        onRead: @escaping (PocketChapter) -> Void
    ) {
        self.manga = manga
        self.chapters = chapters
        self.isDemo = isDemo
        self.isLoading = isLoading
        self.errorMessage = errorMessage
        self.tags = tags
        self.isFavorite = isFavorite
        self.favoriteFeedbackRevision = favoriteFeedbackRevision
        self.onToggleFavorite = onToggleFavorite
        self.downloadStatus = downloadStatus
        self.downloadActionTitle = downloadActionTitle
        self.onDownloadAction = onDownloadAction
        self.onRead = onRead
    }

    private var nextChapter: PocketChapter? {
        if let featured = manga.featured,
           let current = chapters.first(where: { $0.id == featured.id }) ?? (chapters.isEmpty ? featured : nil),
           current.isReadable {
            return current
        }
        return chapters.first { $0.isReadable && !$0.isRead } ?? chapters.first { $0.isReadable }
    }

    private var favoriteFeedbackValue: Int {
        favoriteFeedbackRevision ?? (isFavorite ? 1 : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            PocketScrollEdge(edge: .top)
            GeometryReader { viewport in
                ScrollView {
                    detailContent(width: min(maxContentWidth, viewport.size.width - PocketSpacing.page * 2))
                }
                .clipped()
                .accessibilityIdentifier("manga-detail-scroll")
            }
            PocketScrollEdge(edge: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PocketTheme.canvas.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(PocketTheme.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            if let onToggleFavorite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onToggleFavorite) {
                        favoriteIcon
                    }
                    .tint(PocketTheme.accent)
                    .accessibilityLabel(isFavorite ? "取消收藏" : "收藏漫画")
                    .accessibilityIdentifier("manga-detail-favorite")
                }
            }
        }
        .onChange(of: favoriteFeedbackValue) { _, _ in
            if onToggleFavorite != nil { PocketFeedback.selection() }
        }
    }

    private func detailContent(width: CGFloat) -> some View {
        let resumingChapter = nextChapter
        let isWide = width >= 580 && !typeSize.isAccessibilitySize

        return VStack(alignment: .leading, spacing: PocketSpacing.lg) {
            if isWide {
                wideOverview(width: width, resumingChapter: resumingChapter)
            } else {
                compactOverview(width: width)

                if let resumingChapter {
                    readButton(resumingChapter)
                }
                synopsis
                if !tags.isEmpty {
                    tagList
                }
            }

            chapterList(resumingChapter: resumingChapter)
        }
        .frame(maxWidth: maxContentWidth, alignment: .leading)
        .padding(.horizontal, PocketSpacing.page)
        .padding(.top, PocketSpacing.sm)
        .padding(.bottom, PocketSpacing.xxl)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var favoriteIcon: some View {
        let icon = Image(systemName: isFavorite ? "heart.fill" : "heart")
        if reduceMotion {
            icon
        } else {
            icon.symbolEffect(.bounce, value: favoriteFeedbackValue)
        }
    }

    private func compactOverview(width: CGFloat) -> some View {
        let stacked = width < 322 || typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PocketSpacing.md))
            : AnyLayout(HStackLayout(alignment: .center, spacing: PocketSpacing.md))
        let coverWidth = min(160, max(140, width * 0.415))
        let shape = RoundedRectangle(cornerRadius: PocketRadius.sheet)

        return layout {
            cover(width: coverWidth)
            identity(titleFont: PocketTypography.heroTitle)
        }
        .padding(PocketSpacing.md)
        .background {
            shape.fill(PocketTheme.paper)
                .overlay {
                    shape.fill(
                        LinearGradient(
                            colors: [PocketTheme.apricot.opacity(0.52), PocketTheme.paper.opacity(0)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
        }
        .overlay {
            shape.strokeBorder(PocketTheme.separator)
                .allowsHitTesting(false)
        }
    }

    private func wideOverview(width: CGFloat, resumingChapter: PocketChapter?) -> some View {
        HStack(alignment: .top, spacing: PocketSpacing.xl) {
            cover(width: min(210, max(180, width * 0.27)))

            VStack(alignment: .leading, spacing: PocketSpacing.md) {
                identity(titleFont: PocketTypography.pageTitle)
                synopsis
                if !tags.isEmpty {
                    tagList
                }
                if let resumingChapter {
                    readButton(resumingChapter)
                        .frame(maxWidth: 300)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func cover(width: CGFloat) -> some View {
        PocketCover(artwork: manga.cover, allowsRetry: true)
            .frame(width: width)
            .overlay {
                RoundedRectangle(cornerRadius: PocketRadius.cover)
                    .strokeBorder(PocketTheme.separator)
                    .allowsHitTesting(false)
            }
            .shadow(color: PocketTheme.coverShadow, radius: 8, x: 0, y: 4)
    }

    private func identity(titleFont: Font) -> some View {
        VStack(alignment: .leading, spacing: PocketSpacing.xs) {
            if !manga.libraryName.isEmpty || isDemo {
                Text(manga.libraryName.isEmpty ? PocketDemoCatalog.libraryName : manga.libraryName)
                    .font(PocketTypography.caption.weight(.semibold))
                    .foregroundStyle(PocketTheme.accent)
                    .padding(.horizontal, PocketSpacing.xs)
                    .padding(.vertical, PocketSpacing.xxs)
                    .background(PocketTheme.blush, in: .rect(cornerRadius: PocketRadius.tag))
            }

            Text(manga.title)
                .font(titleFont)
                .foregroundStyle(PocketTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if !manga.author.isEmpty {
                Text(manga.author)
                    .font(PocketTypography.metadata)
                    .foregroundStyle(PocketTheme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var synopsis: some View {
        if !manga.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            PocketMangaSynopsis(summary: manga.summary, isExpanded: $isSynopsisExpanded)
        }
    }

    private func readButton(_ chapter: PocketChapter) -> some View {
        let isContinuing = chapter.hasReadingPosition

        return Button {
            onRead(chapter)
            PocketFeedback.impact()
        } label: {
            Label(isContinuing ? "继续阅读" : "开始阅读", systemImage: "book")
        }
        .buttonStyle(PocketPrimaryButtonStyle(fillsWidth: true))
        .accessibilityHint(chapter.title)
        .accessibilityIdentifier("manga-detail-read")
    }

    private var tagList: some View {
        ScrollView(.horizontal) {
            HStack(spacing: PocketSpacing.xs) {
                ForEach(Array(Set(tags)).sorted(), id: \.self) { tag in
                    Text(tag)
                        .font(PocketTypography.metadata)
                        .foregroundStyle(PocketTheme.secondaryInk)
                        .padding(.horizontal, PocketSpacing.sm)
                        .padding(.vertical, PocketSpacing.xs)
                        .background(PocketTheme.subtle, in: .rect(cornerRadius: PocketRadius.tag))
                }
            }
        }
        .scrollIndicators(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("漫画标签")
    }

    private func chapterList(resumingChapter: PocketChapter?) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PocketSpacing.xxs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: PocketSpacing.sm))
        let shape = RoundedRectangle(cornerRadius: PocketRadius.control)

        return VStack(alignment: .leading, spacing: PocketSpacing.sm) {
            PocketTheme.separator.frame(height: 1)
                .accessibilityHidden(true)

            layout {
                Text("章节")
                    .font(PocketTypography.sectionTitle)
                    .foregroundStyle(PocketTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !chapters.isEmpty {
                    Text("已读 \(chapters.filter(\.isRead).count) / \(chapters.count) 章")
                        .font(PocketTypography.progress)
                        .foregroundStyle(PocketTheme.secondaryInk)
                }
            }

            if isLoading && chapters.isEmpty {
                ProgressView("正在加载章节")
                    .tint(PocketTheme.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, PocketSpacing.sm)
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(PocketTheme.errorInk)
                    .padding(PocketSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PocketTheme.errorSurface, in: shape)
            } else if chapters.isEmpty {
                Text("暂无章节")
                    .font(.subheadline)
                    .foregroundStyle(PocketTheme.secondaryInk)
                    .padding(.vertical, PocketSpacing.sm)
            }

            if !chapters.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(chapters, id: \.id) { chapter in
                        let isCurrent = resumingChapter?.id == chapter.id && chapter.hasReadingPosition
                        chapterRow(chapter, isCurrent: isCurrent)
                        if chapter.id != chapters.last?.id {
                            PocketTheme.separator.frame(height: 1)
                                .padding(.leading, PocketSpacing.xxl)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .background(PocketTheme.paper, in: shape)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(PocketTheme.separator)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func chapterRow(_ chapter: PocketChapter, isCurrent: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                onRead(chapter)
            } label: {
                chapterSummary(chapter, isCurrent: isCurrent)
            }
            .buttonStyle(PocketPressStyle())
            .disabled(!chapter.isReadable)
            .accessibilityIdentifier("manga-detail-chapter-\(chapter.id)")

            if let title = downloadActionTitle?(chapter), let onDownloadAction {
                Menu {
                    Button(title, systemImage: "arrow.down.circle") { onDownloadAction(chapter) }
                } label: {
                    Label("章节下载操作", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(PocketTheme.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("manga-detail-download-\(chapter.id)")
                .padding(.trailing, PocketSpacing.xxs)
            }
        }
        .background(isCurrent ? PocketTheme.blush : .clear)
    }

    private func chapterSummary(_ chapter: PocketChapter, isCurrent: Bool) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PocketSpacing.xxs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: PocketSpacing.xs))

        return HStack(spacing: PocketSpacing.xs) {
            Image(systemName: chapterMarker(chapter))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(chapter.isRead || chapter.hasReadingPosition ? PocketTheme.accent : PocketTheme.quietInk)
                .frame(width: PocketSpacing.page)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                Text(chapter.title)
                    .font(PocketTypography.mangaTitle)
                    .foregroundStyle(PocketTheme.ink)

                layout {
                    if chapter.usesImagePages {
                        Text("\(chapter.pageCount) 页")
                            .font(PocketTypography.progress)
                            .foregroundStyle(PocketTheme.secondaryInk)
                    }
                    Text(chapterStatus(chapter))
                        .font(PocketTypography.caption.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? PocketTheme.accent : PocketTheme.secondaryInk)
                }

                if let status = downloadStatus?(chapter) {
                    Text(status)
                        .font(PocketTypography.caption)
                        .foregroundStyle(PocketTheme.accent)
                }
            }

            Spacer(minLength: 0)

            if chapter.isReadable && !typeSize.isAccessibilitySize {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(PocketTheme.quietInk)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PocketSpacing.sm)
        .padding(.vertical, PocketSpacing.xs)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func chapterMarker(_ chapter: PocketChapter) -> String {
        if chapter.isRead { return "checkmark.circle.fill" }
        if chapter.hasReadingPosition { return "bookmark.fill" }
        return chapter.usesEPUBReader ? "book.closed" : "circle"
    }

    private func chapterStatus(_ chapter: PocketChapter) -> LocalizedStringKey {
        if chapter.isRead {
            return "已读"
        }
        if chapter.usesEPUBReader {
            return chapter.hasReadingPosition ? "EPUB · 阅读中" : "EPUB · 未读"
        }
        if let page = chapter.currentPage, page > 0 {
            return "已读至第 \(page) 页"
        }
        return "未读"
    }
}

private struct PocketMangaSynopsis: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var collapsedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    let summary: String
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: PocketSpacing.xs) {
            Text("简介")
                .font(PocketTypography.sectionTitle)
                .foregroundStyle(PocketTheme.ink)
                .accessibilityAddTraits(.isHeader)

            summaryText
                .lineLimit(isExpanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        summaryText
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { collapsedHeight = $0 }
                        summaryText
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { fullHeight = $0 }
                    }
                    .hidden()
                    .accessibilityHidden(true)
                }

            if collapsedHeight > 0 && fullHeight > collapsedHeight + 1 {
                Button {
                    withAnimation(reduceMotion ? nil : PocketMotion.layout) {
                        isExpanded.toggle()
                    }
                } label: {
                    Label(isExpanded ? "收起简介" : "展开简介",
                          systemImage: isExpanded ? "chevron.up" : "chevron.down")
                        .font(PocketTypography.metadata.weight(.semibold))
                        .foregroundStyle(PocketTheme.accent)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PocketPressStyle())
                .accessibilityIdentifier("manga-detail-synopsis-toggle")
            }
        }
    }

    private var summaryText: some View {
        Text(summary)
            .font(.body)
            .foregroundStyle(PocketTheme.secondaryInk)
            .lineSpacing(PocketSpacing.xxs)
    }
}
