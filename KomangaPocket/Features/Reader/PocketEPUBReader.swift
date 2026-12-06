import Observation
import ReadiumNavigator
import ReadiumShared
import SwiftUI
import UIKit

private typealias EPUBLink = ReadiumShared.Link

struct PocketEPUBReader: View {
    let manga: PocketManga
    let chapter: PocketChapter
    let access: KomgaEPUBAccess
    var onProgressChange: (Double) -> Void = { _ in }
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("reader.epub.fontScale") private var fontScale = 1.0
    @AppStorage("reader.epub.theme") private var theme = PocketEPUBTheme.system
    @AppStorage("reader.epub.scroll") private var scrolls = false
    @AppStorage("reader.epub.deviceID") private var deviceID = ""
    @ScaledMetric(relativeTo: .body) private var systemFontScale = 1.0
    @State private var model = PocketEPUBReaderModel()
    @State private var panel: Panel?
    @State private var attempt = 0

    init(manga: PocketManga, chapter: PocketChapter, access: KomgaEPUBAccess,
         onProgressChange: @escaping (Double) -> Void = { _ in }, onClose: @escaping () -> Void) {
        self.manga = manga
        self.chapter = chapter
        self.access = access
        self.onProgressChange = onProgressChange
        self.onClose = onClose
    }

    private enum Panel: String, Identifiable {
        case contents, settings
        var id: Self { self }
    }

    private var dark: Bool { theme == .dark || (theme == .system && colorScheme == .dark) }
    private var showsControls: Bool { voiceOver || model.controlsVisible || model.navigator == nil || model.error != nil }
    private var paperHex: UInt32 { dark ? PocketTheme.readerBackgroundHex : PocketTheme.canvasLightHex }
    private var inkHex: UInt32 { dark ? PocketTheme.inkDarkHex : PocketTheme.inkLightHex }
    private var paper: SwiftUI.Color { PocketTheme.fixedColor(paperHex) }
    private var ink: SwiftUI.Color { PocketTheme.fixedColor(inkHex) }
    private var accent: SwiftUI.Color { PocketTheme.fixedColor(dark ? PocketTheme.accentDarkHex : PocketTheme.accentLightHex) }

    private var preferences: EPUBPreferences {
        EPUBPreferences(
            backgroundColor: .init(rawValue: Int(paperHex)),
            columnCount: .one,
            fontSize: fontScale * systemFontScale,
            lineHeight: 1.6,
            pageMargins: 1.2,
            publisherStyles: false,
            scroll: scrolls,
            textColor: .init(rawValue: Int(inkHex)),
            theme: dark ? .dark : .light
        )
    }

    var body: some View {
        ZStack {
            paper.ignoresSafeArea()
            if let error = model.error {
                VStack(spacing: PocketSpacing.md) {
                    Label("电子书暂时无法打开", systemImage: "book.closed")
                        .font(.headline)
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(ink.opacity(0.72))
                    Button("重试") { attempt += 1 }
                        .buttonStyle(PocketPressStyle(scale: 0.96))
                        .foregroundStyle(accent)
                        .padding(PocketSpacing.xs)
                        .accessibilityIdentifier("epub-reader-retry")
                }
                .multilineTextAlignment(.center)
                .padding(PocketSpacing.xl)
            } else if let navigator = model.navigator {
                PocketEPUBNavigatorView(navigator: navigator)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .vertical)
                    .accessibilityIdentifier("epub-reader-content")
            } else {
                ProgressView("正在加载电子书…")
                    .tint(accent)
            }
        }
        .foregroundStyle(ink)
        .overlay {
            if showsControls {
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 0)
                    if model.navigator != nil && model.error == nil { footer }
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : PocketMotion.reveal, value: showsControls)
        .statusBarHidden(!showsControls)
        .preferredColorScheme(theme == .system ? nil : (dark ? .dark : .light))
        .sheet(item: $panel) { panel in
            switch panel {
            case .contents: contentsSheet
            case .settings: settingsSheet
            }
        }
        .task(id: attempt) {
            if deviceID.isEmpty { deviceID = UUID().uuidString }
            model.onProgressChange = onProgressChange
            await model.open(access: access, bookID: chapter.id, deviceID: deviceID, preferences: preferences)
        }
        .onChange(of: preferences) { _, value in model.submitPreferences(value) }
        .onChange(of: scenePhase) { _, value in
            if value == .background { model.flushProgress() }
        }
        .onDisappear { model.flushProgress() }
    }

    private var header: some View {
        HStack(spacing: PocketSpacing.xs) {
            readerButton("关闭阅读器", icon: "chevron.backward", identifier: "epub-reader-close") {
                model.flushProgress()
                onClose()
            }
            VStack(alignment: .leading, spacing: PocketSpacing.xxs) {
                Text(manga.title)
                    .font(.headline)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .accessibilityAddTraits(.isHeader)
                if chapter.title != manga.title {
                    Text(chapter.title)
                        .font(.caption)
                        .foregroundStyle(ink.opacity(0.68))
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            readerButton("目录", icon: "list.bullet", identifier: "epub-reader-contents") { panel = .contents }
                .disabled(model.contents.isEmpty)
            readerButton("阅读设置", icon: "slider.horizontal.3", identifier: "epub-reader-settings") { panel = .settings }
        }
        .padding(.horizontal, PocketSpacing.sm)
        .padding(.vertical, PocketSpacing.xxs)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) { chromeSurface(at: .top) }
        .overlay(alignment: .bottom) { separator }
    }

    private var footer: some View {
        HStack(spacing: PocketSpacing.sm) {
            readerButton("上一页", icon: "chevron.backward", identifier: "epub-reader-previous") {
                Task { await model.turn(forward: false, animated: !reduceMotion) }
            }
            VStack(spacing: PocketSpacing.xxs) {
                if let progress = model.progress {
                    ProgressView(value: progress)
                        .tint(accent)
                        .accessibilityHidden(true)
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .font(PocketTypography.progress)
                        .accessibilityLabel("阅读进度")
                        .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
                        .accessibilityIdentifier("epub-reader-progress")
                } else {
                    Text("阅读进度")
                        .font(PocketTypography.progress)
                        .accessibilityIdentifier("epub-reader-progress")
                }
            }
            .frame(maxWidth: .infinity)
            readerButton("下一页", icon: "chevron.forward", identifier: "epub-reader-next") {
                Task { await model.turn(forward: true, animated: !reduceMotion) }
            }
        }
        .padding(.horizontal, PocketSpacing.sm)
        .padding(.vertical, PocketSpacing.xs)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) { chromeSurface(at: .bottom) }
        .overlay(alignment: .top) { separator }
    }

    private func chromeSurface(at edge: Edge.Set) -> some View {
        LinearGradient(colors: [paper.opacity(0.98), paper.opacity(0.91)],
                       startPoint: edge == .top ? .top : .bottom,
                       endPoint: edge == .top ? .bottom : .top)
            .ignoresSafeArea(.container, edges: edge)
    }

    private var separator: some View {
        Rectangle()
            .fill(ink.opacity(0.10))
            .frame(height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func readerButton(_ title: LocalizedStringKey, icon: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PocketPressStyle(scale: 0.95))
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }

    private var contentsSheet: some View {
        NavigationStack {
            List(model.contents) { item in
                Button {
                    panel = nil
                    Task { await model.open(item.link, animated: !reduceMotion) }
                } label: {
                    Text(item.link.title ?? "章节 \(item.id + 1)")
                        .padding(.leading, CGFloat(min(4, item.depth)) * PocketSpacing.sm)
                        .foregroundStyle(PocketTheme.ink)
                }
                .listRowBackground(PocketTheme.paper)
            }
            .scrollContentBackground(.hidden)
            .background(PocketTheme.canvas)
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { panel = nil } } }
        }
        .tint(PocketTheme.accent)
        .accessibilityIdentifier("epub-reader-contents-sheet")
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("正文") {
                    Stepper(value: $fontScale, in: 0.8...1.8, step: 0.1) {
                        LabeledContent("字号", value: fontScale.formatted(.percent.precision(.fractionLength(0))))
                    }
                    .accessibilityIdentifier("epub-reader-font-size")
                    Toggle("连续滚动", isOn: $scrolls)
                        .accessibilityIdentifier("epub-reader-layout")
                }
                .listRowBackground(PocketTheme.paper)
                Section("外观") {
                    Picker("页面背景", selection: $theme) {
                        ForEach(PocketEPUBTheme.allCases) { choice in Text(choice.title).tag(choice) }
                    }
                    .accessibilityIdentifier("epub-reader-theme")
                }
                .listRowBackground(PocketTheme.paper)
            }
            .scrollContentBackground(.hidden)
            .background(PocketTheme.canvas)
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { panel = nil } } }
        }
        .tint(PocketTheme.accent)
        .accessibilityIdentifier("epub-reader-settings-sheet")
    }
}

private enum PocketEPUBTheme: String, CaseIterable, Identifiable {
    case system, paper, dark
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .system: "跟随系统"
        case .paper: "米白"
        case .dark: "深色"
        }
    }
}

private struct PocketEPUBNavigatorView: UIViewControllerRepresentable {
    let navigator: EPUBNavigatorViewController

    func makeUIViewController(context: Context) -> EPUBNavigatorViewController { navigator }
    func updateUIViewController(_ uiViewController: EPUBNavigatorViewController, context: Context) {}
}

private struct PocketEPUBContentsRow: Identifiable {
    let id: Int
    let link: EPUBLink
    let depth: Int

    static func rows(_ links: [EPUBLink]) -> [Self] {
        var rows: [Self] = []
        func appendLinks(_ links: [EPUBLink], depth: Int) {
            for link in links {
                rows.append(Self(id: rows.count, link: link, depth: depth))
                appendLinks(link.children, depth: depth + 1)
            }
        }
        appendLinks(links, depth: 0)
        return rows
    }
}

@MainActor @Observable
private final class PocketEPUBReaderModel: EPUBNavigatorDelegate {
    private(set) var navigator: EPUBNavigatorViewController?
    private(set) var contents: [PocketEPUBContentsRow] = []
    private(set) var error: String?
    private(set) var progress: Double?
    private(set) var controlsVisible = true
    var onProgressChange: (Double) -> Void = { _ in }

    @ObservationIgnored private var access: KomgaEPUBAccess?
    @ObservationIgnored private var device: KomgaEPUBDevice?
    @ObservationIgnored private var locationKey: String?
    @ObservationIgnored private var lastLocation: KomgaEPUBLocator?
    @ObservationIgnored private var initialResource: AnyURL?
    @ObservationIgnored private var requestedPreferences: EPUBPreferences?
    @ObservationIgnored private var reflowStarted: ContinuousClock.Instant?
    @ObservationIgnored private var pending: KomgaEPUBProgression?
    @ObservationIgnored private var saveDelay: Task<Void, Never>?
    @ObservationIgnored private var writing = false
    @ObservationIgnored private var flushRequested = false

    func open(access: KomgaEPUBAccess, bookID: String, deviceID: String, preferences: EPUBPreferences) async {
        error = nil
        navigator = nil
        controlsVisible = true
        contents = []
        requestedPreferences = preferences
        self.access = access
        device = .init(id: deviceID, name: UIDevice.current.model)
        let storageComponents = [access.scope.server.absoluteString, access.scope.accountID, bookID]
        let key = "reader.epub.location." + Data(storageComponents.joined(separator: "\u{0}").utf8).base64EncodedString()
        locationKey = key
        let local = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(KomgaEPUBProgression.self, from: $0) }

        do {
            async let remotePosition = Self.existingProgress(access)
            async let remotePositions = try? access.positions()
            let (data, _) = try await access.data(for: access.manifestURL)
            let manifest = try PocketEPUBPublication.manifest(data, access: access)
            let remoteResult = await remotePosition
            let remote = try? remoteResult.get()
            let restore = [local, remote].compactMap { $0 }.max { $0.modified < $1.modified }
            let positions = await remotePositions ?? []
            let publication = PocketEPUBPublication.open(manifest: manifest, positions: positions, access: access)
            let first = restore.flatMap { PocketEPUBPublication.navigatorLocator($0.locator, in: manifest, access: access) }
            try Task.checkCancellation()

            let reader = try EPUBNavigatorViewController(
                publication: publication, initialLocation: first,
                config: .init(preferences: requestedPreferences ?? preferences,
                              contentInset: [.compact: (top: 60, bottom: 76), .regular: (top: 64, bottom: 78)],
                              preloadPreviousPositionCount: 1, preloadNextPositionCount: 2)
            )
            lastLocation = nil
            initialResource = (first?.href ?? manifest.readingOrder.first?.url())?.removingFragment().normalized
            reflowStarted = nil
            progress = first?.locations.totalProgression
            contents = PocketEPUBContentsRow.rows(manifest.tableOfContents.isEmpty ? manifest.readingOrder : manifest.tableOfContents)
            reader.delegate = self
            navigator = reader
            if let local, first != nil, local.modified == restore?.modified,
               case .success(let serverProgression) = remoteResult,
               local.modified > (serverProgression?.modified ?? .distantPast) {
                pending = local
                scheduleSave()
            }
        } catch where !(error is CancellationError) && !Task.isCancelled {
            self.error = "请检查 Komga 连接后重试。"
        } catch {}
    }

    private nonisolated static func existingProgress(_ access: KomgaEPUBAccess) async -> Result<KomgaEPUBProgression?, any Error> {
        do { return .success(try await access.progression()) }
        catch { return .failure(error) }
    }

    func open(_ link: EPUBLink, animated: Bool) async {
        _ = await navigator?.go(to: link, options: .init(animated: animated))
    }

    func turn(forward: Bool, animated: Bool) async {
        if forward { _ = await navigator?.goForward(options: .init(animated: animated)) }
        else { _ = await navigator?.goBackward(options: .init(animated: animated)) }
    }

    func submitPreferences(_ preferences: EPUBPreferences) {
        requestedPreferences = preferences
        guard let navigator else { return }
        reflowStarted = .now
        navigator.submitPreferences(preferences)
    }

    func navigator(_ navigator: any VisualNavigator, didTapAt point: CGPoint) {
        guard let view = self.navigator?.viewIfLoaded, view.bounds.width > 0,
              (0.25...0.75).contains(point.x / view.bounds.width) else { return }
        controlsVisible.toggle()
    }

    func navigator(_ navigator: any Navigator, presentError error: NavigatorError) {
        self.error = "这本电子书的内容暂时无法显示。"
    }

    func navigator(_ navigator: any Navigator, didFailToLoadResourceAt href: RelativeURL, withError error: ReadError) {
        let visible = navigator.currentLocation?.href.removingFragment().normalized ?? initialResource
        guard visible == href.anyURL.removingFragment().normalized else { return }
        self.error = "当前章节加载失败，请检查网络后重试。"
    }

    func navigator(_ navigator: any Navigator, locationDidChange locator: Locator) {
        guard let access, let device,
              let href = PocketEPUBPublication.relativePath(locator.href.removingFragment().string, access: access),
              let section = PocketEPUBPublication.fraction(locator.locations.progression) else { return }

        let total = PocketEPUBPublication.fraction(locator.locations.totalProgression)
        let location = KomgaEPUBLocator(
            href: href, type: locator.mediaType.string, title: locator.title,
            locations: .init(fragments: locator.locations.fragments, position: locator.locations.position,
                             progression: section, totalProgression: total)
        )
        if let total { progress = total }
        guard let previous = lastLocation else {
            lastLocation = location
            return
        }
        let movement = abs((previous.locations.progression ?? 0) - section)
        if previous.href == href {
            if let reflowStarted, reflowStarted.duration(to: .now) < .seconds(1), movement < 0.03 {
                lastLocation = location
                return
            }
            guard movement >= 0.001 else { return }
        }
        lastLocation = location
        let checkpoint = KomgaEPUBProgression(modified: .now, device: device, locator: location)
        storeLocal(checkpoint)
        if let total { onProgressChange(total) }
        pending = checkpoint
        scheduleSave()
    }

    func flushProgress() {
        saveDelay?.cancel()
        saveDelay = nil
        flushRequested = true
        saveProgress()
    }

    private func storeLocal(_ progression: KomgaEPUBProgression) {
        guard let locationKey, let data = try? JSONEncoder().encode(progression) else { return }
        UserDefaults.standard.set(data, forKey: locationKey)
    }

    private func scheduleSave() {
        guard pending != nil, saveDelay == nil, !writing else { return }
        saveDelay = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self else { return }
            saveDelay = nil
            saveProgress()
        }
    }

    private func saveProgress() {
        guard !writing, let access, let payload = pending else { return }
        pending = nil
        flushRequested = false
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PocketEPUBReadOnly") { return }
        #endif
        writing = true
        Task {
            var failed = false
            do {
                try await access.saveProgression(payload)
            } catch KomgaEPUBError.progressConflict {
                if let remote = try? await access.progression(), remote.modified >= payload.modified, pending == nil {
                    storeLocal(remote)
                }
            } catch {
                pending = pending ?? payload
                failed = true
            }
            writing = false
            if !failed {
                if flushRequested { saveProgress() }
                else { scheduleSave() }
            }
        }
    }
}

private enum PocketEPUBPublication {
    enum Error: Swift.Error { case invalidManifest }

    static func manifest(_ data: Data, access: KomgaEPUBAccess) throws -> Manifest {
        var manifest = try Manifest(jsonData: data)
        guard manifest.conforms(to: .epub) else { throw Error.invalidManifest }
        let readingOrder = manifest.readingOrder.compactMap { link($0, access: access) }
        guard readingOrder.count == manifest.readingOrder.count else { throw Error.invalidManifest }
        let contents = manifest.tableOfContents.compactMap { link($0, access: access) }
        manifest.links = []
        manifest.readingOrder = readingOrder
        manifest.resources = manifest.resources.compactMap { link($0, access: access) }
        manifest.subcollections = [:]
        manifest.tableOfContents = contents
        return manifest
    }

    static func open(manifest: Manifest, positions: [KomgaEPUBLocator], access: KomgaEPUBAccess) -> Publication {
        let readingOrder = manifest.readingOrder.map { $0.url().removingFragment().normalized }
        let readingURLs = Set(readingOrder)
        let locators = positions.compactMap { navigatorLocator($0, in: readingURLs, access: access) }
        let groups = Dictionary(grouping: locators) { $0.href.removingFragment().normalized }
        let positionsByReadingOrder = readingOrder.map { groups[$0] ?? [] }
        return Publication(manifest: manifest, container: PocketEPUBContainer(access: access), servicesBuilder: .init(setup: {
            if !locators.isEmpty {
                $0.setPositionsServiceFactory(InMemoryPositionsService.makeFactory(positionsByReadingOrder: positionsByReadingOrder))
            }
        }))
    }

    static func navigatorLocator(_ locator: KomgaEPUBLocator, in manifest: Manifest, access: KomgaEPUBAccess) -> Locator? {
        navigatorLocator(locator, in: Set(manifest.readingOrder.map { $0.url().removingFragment().normalized }), access: access)
    }

    private static func navigatorLocator(_ locator: KomgaEPUBLocator, in readingOrder: Set<AnyURL>, access: KomgaEPUBAccess) -> Locator? {
        guard let path = relativePath(locator.href, access: access), let href = AnyURL(string: path),
              let mediaType = MediaType(locator.type),
              readingOrder.contains(href.removingFragment().normalized) else { return nil }
        return Locator(href: href, mediaType: mediaType, title: locator.title,
                       locations: .init(fragments: locator.locations.fragments ?? [],
                                        progression: fraction(locator.locations.progression),
                                        totalProgression: fraction(locator.locations.totalProgression),
                                        position: locator.locations.position))
    }

    static func relativePath(_ href: String, access: KomgaEPUBAccess) -> String? {
        guard !href.isEmpty else { return nil }
        if let absolute = URL(string: href), absolute.scheme != nil || href.hasPrefix("/") {
            let resolved = URL(string: href, relativeTo: access.resourceRoot)?.absoluteURL ?? absolute
            return access.relativeResource(for: resolved)
        }
        return access.resourceURL(for: href).flatMap { access.relativeResource(for: $0) }
    }

    static func fraction(_ value: Double?) -> Double? {
        value.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
    }

    private static func link(_ link: EPUBLink, access: KomgaEPUBAccess) -> EPUBLink? {
        guard !link.templated, let href = relativePath(link.href, access: access) else { return nil }
        var result = link
        result.href = href
        result.children = link.children.compactMap { Self.link($0, access: access) }
        result.alternates = link.alternates.compactMap { Self.link($0, access: access) }
        return result
    }
}

private struct PocketEPUBContainer: Container {
    let access: KomgaEPUBAccess
    let sourceURL: (any AbsoluteURL)? = nil
    let entries: Set<AnyURL> = []

    subscript(url: any URLConvertible) -> (any Resource)? {
        let path = url.anyURL.removingFragment().string
        guard let endpoint = access.resourceURL(for: path) else { return nil }
        let access = access
        return DataResource {
            do { return .success(try await access.data(for: endpoint).0) }
            catch { return .failure(ReadError.wrap(error) ?? .unsupportedOperation(error)) }
        }
    }
}
