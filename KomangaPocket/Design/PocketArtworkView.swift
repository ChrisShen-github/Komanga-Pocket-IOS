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

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(PocketTheme.subtle)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let artwork {
                    PocketArtworkView(artwork: artwork)
                } else {
                    Image(systemName: "book.closed")
                        .foregroundStyle(PocketTheme.quietInk)
                        .accessibilityHidden(true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
    }
}

struct PocketArtworkView: View {
    private struct CoverRequest: Hashable {
        let artwork: PocketArtwork
        let allowsNetwork: Bool
        let revision: Int
    }

    let artwork: PocketArtwork
    var contentMode: ContentMode = .fit

    @Environment(\.pocketCoverLoader) private var coverLoader
    @State private var loadedCover: (seriesID: String, image: UIImage)?
    @State private var coverRevision = 0

    var body: some View {
        Group {
            if let bitmap {
                Image(uiImage: bitmap)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(PocketTheme.quietInk)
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
        guard let data = try? await coverLoader.load(id), !Task.isCancelled,
              let cover = UIImage(data: data) else { return }
        loadedCover = (id, cover)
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
