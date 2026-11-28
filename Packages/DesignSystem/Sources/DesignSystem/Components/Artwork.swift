import SwiftUI

/// Artwork from a URL through `ImagePipeline`, filling its frame. Shows `placeholder` until loaded
/// (and when there's no URL or the load fails).
public struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    let maxPixelSize: Int
    let placeholder: Placeholder
    @State private var image: CGImage?
    @State private var loadedURL: URL?

    public init(url: URL?, maxPixelSize: Int, @ViewBuilder placeholder: () -> Placeholder) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        self.placeholder = placeholder()
    }

    public var body: some View {
        ZStack {
            if let image = currentImage {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                placeholder
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            if loadedURL != url { image = ImagePipeline.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) }
            guard image == nil || loadedURL != url else { return }
            let loaded = await ImagePipeline.shared.image(for: url, maxPixelSize: maxPixelSize)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                image = loaded
                loadedURL = url
            }
        }
    }

    /// A memory-cached image shows in the very first frame, without a placeholder flash.
    private var currentImage: CGImage? {
        if let image { return image }
        return url.flatMap { ImagePipeline.shared.cachedImage(for: $0, maxPixelSize: maxPixelSize) }
    }
}

public extension RemoteImage where Placeholder == ArtworkPlaceholder {
    init(url: URL?, maxPixelSize: Int, systemImage: String = "film") {
        self.init(url: url, maxPixelSize: maxPixelSize) { ArtworkPlaceholder(systemImage: systemImage) }
    }
}

/// A quiet tile for missing artwork.
public struct ArtworkPlaceholder: View {
    let systemImage: String

    public init(systemImage: String = "film") {
        self.systemImage = systemImage
    }

    public var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
        }
    }
}

/// A thin bar showing how much has been watched.
public struct WatchProgressBar: View {
    let fraction: Double

    public init(_ fraction: Double) {
        self.fraction = fraction
    }

    public var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.55))
                Capsule().fill(Theme.accent)
                    .frame(width: max(3, geometry.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel("\(Int((fraction * 100).rounded())) percent watched")
    }
}

/// A small label such as "4K", "Dolby Vision" or "Atmos".
public struct MediaBadge: View {
    let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.6), lineWidth: 1))
            .foregroundStyle(.secondary)
    }
}

/// The corner mark on a poster: unplayed (a dot), or a count of unwatched episodes.
public struct UnwatchedMark: View {
    let count: Int?

    public init(count: Int? = nil) {
        self.count = count
    }

    public var body: some View {
        Group {
            if let count, count > 0 {
                Text("\(count)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accent))
            } else {
                Circle().fill(Theme.accent).frame(width: 10, height: 10)
            }
        }
        .foregroundStyle(.black)
        .shadow(radius: 2)
        .accessibilityLabel(count.map { "\($0) unwatched" } ?? "Unwatched")
    }
}

/// A poster with its title underneath: the unit of every grid and row.
public struct PosterCard: View {
    let title: String
    let caption: String?
    let imageURL: URL?
    let progress: Double?
    let unwatched: Bool
    let unwatchedCount: Int?
    let aspectRatio: CGFloat
    let maxPixelSize: Int

    public init(title: String, caption: String?, imageURL: URL?, progress: Double? = nil, unwatched: Bool = false,
                unwatchedCount: Int? = nil, aspectRatio: CGFloat = Theme.posterAspectRatio, maxPixelSize: Int = 480) {
        self.title = title
        self.caption = caption
        self.imageURL = imageURL
        self.progress = progress
        self.unwatched = unwatched
        self.unwatchedCount = unwatchedCount
        self.aspectRatio = aspectRatio
        self.maxPixelSize = maxPixelSize
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(aspectRatio, contentMode: .fit)
                .overlay { RemoteImage(url: imageURL, maxPixelSize: maxPixelSize) }
                .overlay(alignment: .topTrailing) {
                    if unwatched { UnwatchedMark(count: unwatchedCount).padding(6) }
                }
                .overlay(alignment: .bottom) {
                    if let progress { WatchProgressBar(progress).padding(6) }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium)).lineLimit(1)
                if let caption {
                    Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
