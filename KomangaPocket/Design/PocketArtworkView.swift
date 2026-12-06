import Combine
import SwiftUI
import UIKit

struct PocketCoverLoader: Sendable {
    let allowsNetwork: Bool
    let scope: PocketProgressScope
    let load: @MainActor @Sendable (String) async throws -> Data
}

struct PocketCoverWarmupEvent: Sendable {
    static let name = Notification.Name("PocketCoverWarmupEvent")
    let scope: PocketProgressScope
    let seriesID: String
}

private struct PocketCoverLoaderKey: EnvironmentKey {
    static let defaultValue: PocketCoverLoader? = nil
}

extension EnvironmentValues {
    var pocketCoverLoader: PocketCoverLoader? {
        get { self[PocketCoverLoaderKey.self] }
        set { self[PocketCoverLoaderKey.self] = newValue }
    }
}

struct PocketCover: View {
    let artwork: PocketArtwork?
    var allowsRetry = false
    var showLoadFeedback = true

    var body: some View {
        RoundedRectangle(cornerRadius: PocketRadius.cover)
            .fill(PocketTheme.subtle)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let artwork {
                    PocketArtworkView(
                        artwork: artwork, showsCoverFeedback: showLoadFeedback, allowsRetry: allowsRetry
                    )
                } else {
                    PocketCoverPlaceholder(kind: .empty)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: PocketRadius.cover))
            .accessibilityHidden(!allowsRetry)
    }
}

struct PocketArtworkView: View {
    private struct CoverRequest: Hashable {
        let artwork: PocketArtwork
        let allowsNetwork: Bool
        let revision: Int
    }

    private struct CoverFailure {
        let seriesID: String
        let canRetry: Bool
    }

    let artwork: PocketArtwork
    var contentMode: ContentMode = .fit
    var showsCoverFeedback = false
    var allowsRetry = false

    @Environment(\.pocketCoverLoader) private var coverLoader
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loadedCover: (seriesID: String, image: UIImage)?
    @State private var coverFailure: CoverFailure?
    @State private var coverRevision = 0

    var body: some View {
        ZStack {
            if let bitmap {
                Image(uiImage: bitmap)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .accessibilityHidden(true)
                    .transition(reduceMotion ? .identity : .opacity)
            } else if showsCoverFeedback, case .coverReference(let id) = artwork {
                if let coverFailure, coverFailure.seriesID == id {
                    if allowsRetry && coverFailure.canRetry && coverLoader?.allowsNetwork == true {
                        Button {
                            self.coverFailure = nil
                            coverRevision += 1
                        } label: {
                            PocketCoverPlaceholder(kind: .failed)
                        }
                        .buttonStyle(PocketPressStyle())
                        .accessibilityLabel("重试封面")
                    } else {
                        PocketCoverPlaceholder(kind: .failed)
                    }
                } else {
                    PocketCoverPlaceholder(kind: .loading)
                }
            } else {
                PocketCoverPlaceholder(kind: .empty)
            }
        }
        .task(id: CoverRequest(
            artwork: artwork, allowsNetwork: coverLoader?.allowsNetwork == true, revision: coverRevision
        )) { await fetchCover() }
        .onReceive(NotificationCenter.default.publisher(for: PocketCoverWarmupEvent.name)) { notification in
            guard case .coverReference(let id) = artwork, loadedCover?.seriesID != id,
                  let event = notification.object as? PocketCoverWarmupEvent,
                  event.scope == coverLoader?.scope, event.seriesID == id else { return }
            coverRevision += 1
        }
    }

    var bitmap: UIImage? {
        switch artwork {
        case .bytes(let data): UIImage(data: data)
        case .coverReference(let id): loadedCover?.seriesID == id ? loadedCover?.image : nil
        case .coverTile(let index): DemoAtlases.image(at: index, in: DemoAtlases.covers)
        case .pageTile(let index): DemoAtlases.image(at: index, in: DemoAtlases.pages)
        }
    }

    private func fetchCover() async {
        guard case .coverReference(let id) = artwork,
              loadedCover?.seriesID != id, let coverLoader else { return }
        do {
            let data = try await coverLoader.load(id)
            try Task.checkCancellation()
            guard let cover = UIImage(data: data) else {
                coverFailure = CoverFailure(seriesID: id, canRetry: false)
                return
            }
            withAnimation(showsCoverFeedback && !reduceMotion ? PocketMotion.reveal : nil) {
                loadedCover = (id, cover)
                coverFailure = nil
            }
        } catch {
            if !Task.isCancelled, !(error is CancellationError) {
                coverFailure = CoverFailure(seriesID: id, canRetry: true)
            }
        }
    }
}

private struct PocketCoverPlaceholder: View {
    enum Kind {
        case empty
        case loading
        case failed
    }

    let kind: Kind

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                PocketTheme.subtle
                if kind == .loading {
                    VStack(alignment: .leading, spacing: geometry.size.width * 0.06) {
                        RoundedRectangle(cornerRadius: PocketRadius.cover)
                            .fill(PocketTheme.paper.opacity(0.72))
                            .frame(height: geometry.size.height * 0.44)
                        ForEach([0.60, 0.37], id: \.self) { fraction in
                            Capsule()
                                .fill(PocketTheme.separator.opacity(0.7))
                                .frame(width: geometry.size.width * fraction, height: 3)
                        }
                    }
                    .frame(width: geometry.size.width * 0.68)
                } else {
                    Image(systemName: kind == .failed ? "photo.badge.exclamationmark" : "book.closed")
                        .font(.system(size: min(22, geometry.size.width * 0.28), weight: .regular))
                        .foregroundStyle(PocketTheme.quietInk)
                        .frame(width: min(46, geometry.size.width * 0.56), height: min(46, geometry.size.width * 0.56))
                        .background(PocketTheme.paper.opacity(0.7), in: .rect(cornerRadius: PocketRadius.tag))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

@MainActor
private enum DemoAtlases {
    static let covers = tiles(named: "DemoCovers", columns: 3, rows: 2)
    static let pages = tiles(named: "DemoPages", columns: 2, rows: 1)

    static func image(at index: Int, in images: [UIImage?]) -> UIImage? {
        images.indices.contains(index) ? images[index] : nil
    }

    private static func tiles(named name: String, columns: Int, rows: Int) -> [UIImage?] {
        guard let image = UIImage(named: name)?.cgImage else { return [] }
        return (0..<(columns * rows)).map { index in
            let column = index % columns
            let row = index / columns
            let left = image.width * column / columns
            let right = image.width * (column + 1) / columns
            let top = image.height * row / rows
            let bottom = image.height * (row + 1) / rows
            let rect = CGRect(x: CGFloat(left), y: CGFloat(top), width: CGFloat(right - left), height: CGFloat(bottom - top))
            return image.cropping(to: rect).map { UIImage(cgImage: $0) }
        }
    }
}
