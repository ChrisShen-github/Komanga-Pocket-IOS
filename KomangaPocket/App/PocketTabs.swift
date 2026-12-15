import SwiftUI

struct PocketAboutAuthor: View {
    var body: some View {
        if let configuredAuthor = Bundle.main.object(forInfoDictionaryKey: "PocketAppAuthor") as? String {
            let author = configuredAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
            if !author.isEmpty {
                LabeledContent("作者", value: author)
            }
        }
    }
}

struct PocketAccountView: View {
    let connection: ConnectionModel
    let profile: ServerProfile?
    @Binding var appearance: PocketAppearance
    let records: [PocketReadingRecord]
    let favorites: PocketFavoritesModel
    let onReadHistory: (PocketReadingRecord) -> Void
    let onReadDownload: (PocketManga, PocketChapter) -> Void
    let onAddServer: () -> Void
    let onShowDemo: (() -> Void)?

    @AppStorage("pocket.reader.rightToLeft") private var rightToLeft = true
    @AppStorage("pocket.reader.presentation") private var readerMode = PocketReaderMode.single.rawValue
    @AppStorage("pocket.reader.fit") private var readerFit = PocketReaderFit.automatic.rawValue
    @AppStorage(PocketReadAhead.storageKey) private var readAheadPages = PocketReadAhead.standard.rawValue
    @State private var showsFavorites = false

    private var connectionStatus: String {
        if connection.isWorking { return "正在检查" }
        if connection.connectionError != nil { return "需要检查" }
        return connection.libraries == nil ? "等待检查" : "已连接"
    }

    var body: some View {
        Form {
            Section("Komga 服务器") {
                if let profile {
                    if let current = connection.savedServers.first(where: { $0.id == connection.activeServerID }) {
                        LabeledContent("当前服务器", value: current.displayName)
                    }
                    LabeledContent("账号", value: profile.account.email)
                    LabeledContent("连接状态", value: connectionStatus)
                    if let error = connection.connectionError {
                        Text(error).font(.footnote).foregroundStyle(PocketTheme.errorInk)
                    }
                    if connection.libraries != nil, !profile.account.canStreamPages {
                        Text("当前账号缺少逐页阅读权限。").foregroundStyle(PocketTheme.errorInk)
                    }
                    NavigationLink("管理服务器") { PocketServersView(connection: connection) }
                    Button("检查连接") { Task { await connection.refresh() } }
                        .disabled(connection.isWorking)
                } else {
                    Button("添加 Komga 服务器", action: onAddServer)
                        .accessibilityIdentifier("add-komga-from-account")
                        .disabled(connection.isWorking)
                    if !connection.savedServers.isEmpty {
                        NavigationLink("管理服务器") { PocketServersView(connection: connection) }
                    }
                    if let onShowDemo {
                        Button("浏览演示漫画库", action: onShowDemo)
                            .disabled(connection.isWorking)
                    }
                }
            }
            .listRowBackground(PocketTheme.paper)

            if profile != nil {
                Section("阅读") {
                    NavigationLink("阅读历史") { PocketHistoryView(records: records, onOpen: onReadHistory) }
                    if let scope = connection.progressScope {
                        NavigationLink("阅读统计") {
                            PocketStatisticsView(records: records, days: PocketReadingStore().readingDays(in: scope))
                        }
                    }
                    NavigationLink("下载") {
                        PocketDownloadsView(model: connection.downloads, loadChapter: { chapter in
                            try await connection.offlineDownloadChapter(chapter)
                        }, loadPage: { chapter, number in
                            try await connection.downloadPage(chapter, number: number)
                        }, onOpen: onReadDownload)
                    }
                    Button("我的收藏") { showsFavorites = true }
                }
                .listRowBackground(PocketTheme.paper)
            }

            Section("设置") {
                NavigationLink("外观") {
                    Form {
                        Picker("主题", selection: $appearance) {
                            ForEach(PocketAppearance.allCases) { Text($0.title).tag($0) }
                        }
                        .listRowBackground(PocketTheme.paper)
                    }
                    .scrollContentBackground(.hidden)
                    .background(PocketTheme.canvas)
                    .navigationTitle("外观")
                }
                PocketLockSetting()
                NavigationLink("阅读偏好") {
                    Form {
                        Picker("阅读模式", selection: $readerMode) {
                            ForEach(PocketReaderMode.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        Picker("适配方式", selection: $readerFit) {
                            ForEach(PocketReaderFit.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        Toggle("从右向左阅读", isOn: $rightToLeft)
                        PocketReaderTurnGestureSettings(isRightToLeft: rightToLeft)
                        Picker("提前加载", selection: $readAheadPages) {
                            ForEach(PocketReadAhead.allCases, id: \.rawValue) { option in
                                if option == .off { Text("关闭").tag(option.rawValue) }
                                else { Text("\(option.rawValue) 页").tag(option.rawValue) }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(PocketTheme.canvas)
                    .navigationTitle("阅读偏好")
                }
                if let scope = connection.progressScope {
                    NavigationLink("缓存") { PocketCacheView(connection: connection, scope: scope) }
                }
                NavigationLink("关于") {
                    Form {
                        LabeledContent("应用", value: "Komanga Pocket")
                        PocketAboutAuthor()
                        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                            LabeledContent("版本", value: version)
                        }
                        LabeledContent("漫画来源", value: "Komga")
                    }
                    .scrollContentBackground(.hidden)
                    .background(PocketTheme.canvas)
                    .navigationTitle("关于")
                }
            }
            .listRowBackground(PocketTheme.paper)
        }
        .scrollContentBackground(.hidden)
        .background(PocketTheme.canvas)
        .sheet(isPresented: $showsFavorites) { PocketFavoriteFoldersSheet(model: favorites) }
    }
}

private struct PocketServersView: View {
    let connection: ConnectionModel

    @State private var isAdding = false
    @State private var selectedForRemoval: SavedKomgaServer?
    @State private var selectedForRename: SavedKomgaServer?
    @State private var name = ""
    @State private var failure: String?

    var body: some View {
        List {
            ForEach(connection.savedServers) { server in
                Button {
                    Task { await perform { try await connection.selectServer(server.id) } }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(server.displayName).font(.headline).foregroundStyle(PocketTheme.ink)
                            Text(server.profile.account.email).font(.caption).foregroundStyle(PocketTheme.secondaryInk)
                        }
                        Spacer()
                        if server.id == connection.activeServerID {
                            Image(systemName: "checkmark").foregroundStyle(PocketTheme.accent)
                                .accessibilityLabel("当前服务器")
                        }
                    }
                }
                .contextMenu {
                    Button("重命名", systemImage: "pencil") {
                        name = server.name
                        selectedForRename = server
                    }
                    Button("移除连接", systemImage: "trash", role: .destructive) {
                        selectedForRemoval = server
                    }
                }
                .listRowBackground(PocketTheme.paper)
                .disabled(connection.isWorking)
            }
            Button("新增服务器", systemImage: "plus") { isAdding = true }
                .disabled(connection.isWorking)
        }
        .scrollContentBackground(.hidden)
        .background(PocketTheme.canvas)
        .navigationTitle("服务器")
        .sheet(isPresented: $isAdding) {
            PocketServerConnectionSheet(connection: connection, initialAddress: "")
        }
        .alert("服务器名称", isPresented: Binding(
            get: { selectedForRename != nil }, set: { if !$0 { selectedForRename = nil } }
        )) {
            TextField("昵称", text: $name)
            Button("保存") {
                if let server = selectedForRename {
                    do { try connection.renameServer(server.id, to: name) }
                    catch { failure = error.localizedDescription }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("移除连接？", isPresented: Binding(
            get: { selectedForRemoval != nil }, set: { if !$0 { selectedForRemoval = nil } }
        ), titleVisibility: .visible, presenting: selectedForRemoval) { server in
            Button("移除连接", role: .destructive) {
                Task { await perform { try await connection.removeServer(server) } }
            }
        } message: { server in
            Text("会移除「\(server.displayName)」在此设备上的登录信息、缓存、下载、收藏和阅读记录。")
        }
        .alert("操作失败", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(failure ?? "") }
    }

    private func perform(_ action: () async throws -> Void) async {
        do { try await action() }
        catch { failure = error.localizedDescription }
    }
}

private struct PocketCacheView: View {
    let connection: ConnectionModel
    let scope: PocketProgressScope
    @State private var bytes: Int64 = 0
    @State private var confirmsClear = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("漫画库与封面", value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                Button("清除缓存", role: .destructive) { confirmsClear = true }
                    .disabled(bytes == 0)
            } footer: {
                Text("清除漫画库和封面的本机缓存。下载的章节、阅读进度和收藏仍可使用。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(PocketTheme.canvas)
        .navigationTitle("缓存")
        .task { bytes = await connection.media.cacheSize(in: scope) }
        .confirmationDialog("清除漫画库和封面缓存？", isPresented: $confirmsClear) {
            Button("清除缓存", role: .destructive) {
                Task {
                    do {
                        try await connection.clearCache(in: scope)
                        bytes = await connection.media.cacheSize(in: scope)
                    } catch { errorMessage = error.localizedDescription }
                }
            }
        }
        .alert("清除缓存失败", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
}

private struct PocketHistoryView: View {
    let records: [PocketReadingRecord]
    let onOpen: (PocketReadingRecord) -> Void

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter
    }()

    var body: some View {
        Group {
            if records.isEmpty {
                ContentUnavailableView("暂无阅读记录", systemImage: "clock")
            } else {
                List(records) { item in
                    Button {
                        onOpen(item)
                    } label: {
                        HStack(spacing: 12) {
                            PocketCover(artwork: .coverReference(item.mangaID))
                                .frame(width: 46, height: 69)

                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.mangaTitle).font(.headline).foregroundStyle(PocketTheme.ink)
                                Text(item.chapterTitle).font(.subheadline).foregroundStyle(PocketTheme.secondaryInk)
                                Text(readingStatus(item))
                                    .font(.footnote).foregroundStyle(PocketTheme.accent)
                                Text(Self.dateFormatter.string(from: item.updated))
                                    .font(.caption).foregroundStyle(PocketTheme.secondaryInk)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .listRowBackground(PocketTheme.paper)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(PocketTheme.canvas)
        .navigationTitle("阅读历史")
    }

    private func readingStatus(_ item: PocketReadingRecord) -> LocalizedStringKey {
        if item.completed { return "已读完" }
        if let fraction = item.epubProgression {
            return "已读 \(fraction, format: .percent.precision(.fractionLength(0)))"
        }
        return "第 \(item.page) 页 / 共 \(item.pageCount) 页"
    }
}

private struct PocketStatisticsView: View {
    let records: [PocketReadingRecord]
    let days: Int

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                statistic("阅读天数", number: days)
                statistic("读完章节", number: records.filter(\.completed).count)
                statistic("阅读过的作品", number: Set(records.map(\.mangaID)).count)
            }
            .frame(maxWidth: 520)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(PocketTheme.canvas)
        .navigationTitle("本机阅读统计")
    }

    private func statistic(_ label: LocalizedStringKey, number: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(number.formatted()).font(.system(.largeTitle, design: .serif, weight: .semibold))
                .foregroundStyle(PocketTheme.accent)
            Text(label).font(.subheadline).foregroundStyle(PocketTheme.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(PocketTheme.paper, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
