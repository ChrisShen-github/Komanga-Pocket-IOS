import SwiftUI

struct PocketDownloadsView: View {
    let model: PocketDownloadModel
    let loadPage: PocketDownloadModel.PageLoader
    let onOpen: (PocketManga, PocketChapter) -> Void

    @State private var candidateForRemoval: PocketOfflineDownload?

    var body: some View {
        Group {
            if model.items.isEmpty {
                ContentUnavailableView("暂无下载", systemImage: "arrow.down.circle",
                                       description: Text("从漫画详情下载章节，即可离线阅读。"))
            } else {
                List {
                    Section {
                        LabeledContent("下载占用", value: storageLabel(model.items.reduce(Int64(0)) { $0 + $1.bytes }))
                    }
                    .listRowBackground(PocketTheme.paper)

                    Section("章节") {
                        ForEach(model.items) { item in
                            row(for: item)
                                .listRowBackground(PocketTheme.paper)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("删除", systemImage: "trash", role: .destructive) {
                                        candidateForRemoval = item
                                    }
                                }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(PocketTheme.canvas)
        .navigationTitle("下载")
        .confirmationDialog("删除这份下载？", isPresented: removalIsPresented, titleVisibility: .visible) {
            if let item = candidateForRemoval {
                Button("删除下载", role: .destructive) {
                    candidateForRemoval = nil
                    Task { await model.remove(item.id) }
                }
            }
        } message: {
            if let item = candidateForRemoval {
                Text("\(item.chapter.title) · \(storageLabel(item.bytes))")
            }
        }
        .alert("下载操作失败", isPresented: Binding(get: { model.actionError != nil }, set: { shown in
            if !shown { model.clearActionError() }
        })) {
            Button("好", role: .cancel) { model.clearActionError() }
        } message: {
            if let message = model.actionError { Text(message) }
        }
    }

    private var removalIsPresented: Binding<Bool> {
        Binding(get: { candidateForRemoval != nil }, set: { shown in
            if !shown { candidateForRemoval = nil }
        })
    }

    private func row(for item: PocketOfflineDownload) -> some View {
        let status = model.status(for: item)
        return VStack(alignment: .leading, spacing: 7) {
            Text(item.manga.title)
                .font(.headline)
                .foregroundStyle(PocketTheme.ink)
            Text(item.chapter.title)
                .foregroundStyle(PocketTheme.secondaryInk)
            Text(statusLabel(status, item: item))
                .font(.footnote)
                .foregroundStyle(PocketTheme.secondaryInk)
            if status == .downloading {
                ProgressView(value: Double(item.pagesSaved), total: Double(max(1, item.chapter.pageCount)))
                    .tint(PocketTheme.accent)
            }
            HStack(spacing: 16) {
                switch status {
                case .downloaded:
                    Button("阅读", systemImage: "book") { onOpen(item.manga, item.chapter) }
                case .downloading, .queued:
                    Button("暂停", systemImage: "pause.circle") { model.pause(item.id) }
                case .paused:
                    Button("继续下载", systemImage: "arrow.down.circle") { resume(item) }
                case .failed:
                    Button("重试", systemImage: "arrow.clockwise") { resume(item) }
                }
                Menu("更多", systemImage: "ellipsis.circle") {
                    Button("删除下载", systemImage: "trash", role: .destructive) { candidateForRemoval = item }
                }
                .accessibilityLabel("下载操作")
            }
            .buttonStyle(.borderless)
            .tint(PocketTheme.accent)
            .font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 5)
    }

    private func statusLabel(_ status: PocketDownloadModel.Status, item: PocketOfflineDownload) -> String {
        let progress = "\(item.pagesSaved) / \(item.chapter.pageCount) 页"
        return switch status {
        case .downloaded: "已下载 · \(storageLabel(item.bytes))"
        case .queued: "排队中 · \(progress)"
        case .downloading: "下载中 · \(progress)"
        case .paused: "已暂停 · \(progress)"
        case .failed(let message): "\(progress) · \(message)"
        }
    }

    private func resume(_ item: PocketOfflineDownload) {
        model.download(item.manga, chapter: item.chapter, loadPage: loadPage)
    }

    private func storageLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
