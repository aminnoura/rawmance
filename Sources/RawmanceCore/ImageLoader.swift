import Foundation
import ImageIO
import CoreGraphics

public enum ImageLoader {
    /// Long side of the full-size image in pixels (from its header), nil if unknown.
    public static func nativeLongEdge(_ url: URL) -> Int? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
              max(w, h) > 0 else { return nil }
        return max(w, h)
    }

    /// Returns a downscaled image for `url`. For RAW files this uses the embedded JPEG preview
    /// when one is present (fast), and falls back to decoding the RAW data itself.
    public static func thumbnail(url: URL, maxPixel: Int, applyOrientation: Bool = true) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }

        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let nativeW = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let nativeH = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let nativeLong = max(nativeW, nativeH)
        let minExpected = nativeLong > 0 ? min(nativeLong, min(maxPixel, 640)) : min(maxPixel, 640)

        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: applyOrientation,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
           max(image.width, image.height) >= minExpected {
            return image
        }
        // Embedded preview missing or too small: decode the full image.
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
