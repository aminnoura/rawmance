import AppKit
import SwiftUI
import RawmanceCore

/// Thumbnails are loaded lazily as cards scroll into view and cached in memory,
/// so a scan of thousands of files doesn't hold thousands of images.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 400
        // Limit by memory, not just count: a 2000 px preview is ~10 MB, a grid thumbnail ~0.6 MB.
        c.totalCostLimit = 256 * 1024 * 1024
        return c
    }()

    private func key(_ url: URL, _ maxPixel: Int) -> NSString {
        // Include the modification date so re-exported (edited) files don't show a stale image.
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(url.path)#\(maxPixel)#\(mod)" as NSString
    }

    /// Already-loaded image, without waiting (no spinner frame when it is there).
    func cached(for url: URL, maxPixel: Int) -> NSImage? { cache.object(forKey: key(url, maxPixel)) }

    func image(for url: URL, maxPixel: Int) async -> NSImage? {
        let key = key(url, maxPixel)
        if let cached = cache.object(forKey: key) { return cached }
        let cg = await Task.detached(priority: .userInitiated) {
            autoreleasepool { ImageLoader.thumbnail(url: url, maxPixel: maxPixel) }
        }.value
        guard let cg else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }
}

struct ThumbnailView: View {
    let url: URL
    var maxPixel: Int = 400
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else if failed {
                Image(systemName: "photo.badge.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: "\(url.path)#\(maxPixel)") {
            image = nil
            failed = false
            image = await ThumbnailCache.shared.image(for: url, maxPixel: maxPixel)
            failed = image == nil
        }
    }
}
