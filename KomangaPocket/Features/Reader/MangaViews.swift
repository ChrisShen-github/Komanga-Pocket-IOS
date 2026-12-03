import SwiftUI

struct PocketMangaDetail: View {
    let manga: PocketManga
    let chapters: [PocketChapter]
    let isDemo: Bool
    let isLoading: Bool
    let errorMessage: String?
    let tags: [String]
    let isFavorite: Bool
    let onToggleFavorite: (() -> Void)?
    let downloadStatus: ((PocketChapter) -> String?)?
    let downloadActionTitle: ((PocketChapter) -> String?)?
    let onDownloadAction: ((PocketChapter) -> Void)?
    let onRead: (PocketChapter) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        manga: PocketManga,
        chapters: [PocketChapter],
        isDemo: Bool,
        isLoading: Bool,
        errorMessage: String?,
        tags: [String] = [],
        isFavorite: Bool = false,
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
        self.onToggleFavorite = onToggleFavorite
        self.downloadStatus = downloadStatus
        self.downloadActionTitle = downloadActionTitle
        self.onDownloadAction = onDownloadAction
        self.onRead = onRead
    }

    private var nextChapter: PocketChapter? {
        if let featured = manga.featured,
           let current = chapters.first(where: { $0.id == featured.id }) ?? (chapters.isEmpty ? featured : nil),
           !current.isEPUB {
            return current
        }
        return chapters.first { !$0.isEPUB && !$0.isRead } ?? chapters.first { !$0.isEPUB }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                overview

                if let nextChapter {
                    readButton(nextChapter)
                }

                if !manga.summary.isEmpty {
                    Text(manga.summary)
                        .font(.body)
                        .foregroundStyle(PocketTheme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !tags.isEmpty {
                    tagList
                }

                chapterList
            }
            .frame(maxWidth: 660)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .background(PocketTheme.canvas.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if let onToggleFavorite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onToggleFavorite) {
                        Label(isFavorite ? "取消收藏" : "收藏漫画", systemImage: isFavorite ? "heart.fill" : "heart")
                    }
                    .tint(PocketTheme.accent)
                    .accessibilityIdentifier("manga-detail-favorite")
                }
            }
        }
    }

    private var overview: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 18))

        return layout {
            PocketCover(artwork: manga.cover)
                .frame(width: 114, height: 161)
                .clipShape(.rect(cornerRadius: 11))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 7) {
                if !manga.libraryName.isEmpty || isDemo {
                    Text(manga.libraryName.isEmpty ? PocketDemoCatalog.libraryName : manga.libraryName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PocketTheme.accent)
                }

                Text(manga.title)
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(PocketTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                if !manga.author.isEmpty {
                    Text(manga.author)
                        .font(.subheadline)
                        .foregroundStyle(PocketTheme.secondaryInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func readButton(_ chapter: PocketChapter) -> some View {
        let isContinuing = !chapter.isRead && (chapter.currentPage ?? 0) > 0

        return Button {
            onRead(chapter)
        } label: {
            Label(isContinuing ? "继续阅读" : "开始阅读", systemImage: "book")
                .font(.headline)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(PocketTheme.onAccent)
                .background(PocketTheme.accent, in: .rect(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .accessibilityHint(chapter.title)
        .accessibilityIdentifier("manga-detail-read")
    }

    private var tagList: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(Set(tags)).sorted(), id: \.self) { tag in
                    Text(tag)
                        .font(.subheadline)
                        .foregroundStyle(PocketTheme.secondaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(PocketTheme.subtle, in: Capsule())
                }
            }
        }
        .scrollIndicators(.hidden)
        .accessibilityLabel("漫画标签")
    }

    private var chapterList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("章节")
                .font(.title2.weight(.bold))
                .foregroundStyle(PocketTheme.ink)
                .accessibilityAddTraits(.isHeader)

            if !chapters.isEmpty {
                Text("已读 \(chapters.filter(\.isRead).count) / \(chapters.count) 章")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(PocketTheme.secondaryInk)
            }

            if isLoading && chapters.isEmpty {
                ProgressView("正在加载章节")
                    .tint(PocketTheme.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(PocketTheme.errorInk)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PocketTheme.errorSurface, in: .rect(cornerRadius: 12))
            } else if chapters.isEmpty {
                Text("暂无章节")
                    .font(.subheadline)
                    .foregroundStyle(PocketTheme.secondaryInk)
                    .padding(.vertical, 12)
            }

            if !chapters.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(chapters, id: \.id) { chapter in
                        chapterRow(chapter)
                        if chapter.id != chapters.last?.id {
                            Divider()
                                .overlay(PocketTheme.separator)
                                .padding(.leading, 14)
                        }
                    }
                }
                .background(PocketTheme.paper, in: .rect(cornerRadius: 13))
            }
        }
    }

    private func chapterRow(_ chapter: PocketChapter) -> some View {
        HStack(spacing: 0) {
            Button {
                onRead(chapter)
            } label: {
                chapterSummary(chapter)
            }
            .buttonStyle(.plain)
            .disabled(chapter.isEPUB)

            if let title = downloadActionTitle?(chapter), let onDownloadAction {
                Menu {
                    Button(title, systemImage: "arrow.down.circle") { onDownloadAction(chapter) }
                } label: {
                    Label("章节下载操作", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(PocketTheme.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("manga-detail-download-\(chapter.id)")
                .padding(.trailing, 6)
            }
        }
    }

    private func chapterSummary(_ chapter: PocketChapter) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(chapter.title)
                    .font(.headline)
                    .foregroundStyle(PocketTheme.ink)

                Text(chapterStatus(chapter))
                    .font(.footnote)
                    .foregroundStyle(PocketTheme.secondaryInk)

                if let status = downloadStatus?(chapter) {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(PocketTheme.accent)
                }
            }

            Spacer(minLength: 0)

            if !chapter.isEPUB {
                Image(systemName: chapter.isRead ? "checkmark.circle.fill" : "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(chapter.isRead ? PocketTheme.accent : PocketTheme.quietInk)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func chapterStatus(_ chapter: PocketChapter) -> String {
        if chapter.isEPUB {
            return "暂不支持 EPUB 阅读"
        }
        if chapter.isRead {
            return "已读"
        }
        if let page = chapter.currentPage, page > 0 {
            return "已读至第 \(page) 页"
        }
        if chapter.pageCount > 0 {
            return "\(chapter.pageCount) 页"
        }
        return "未读"
    }
}
