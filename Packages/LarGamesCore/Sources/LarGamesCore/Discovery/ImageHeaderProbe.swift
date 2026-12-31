import Foundation
import ImageIO

/// Fast header-only image pixel dimension probe used during off-main-thread library discovery
/// so UI shelf packing never reads file headers synchronously inside SwiftUI `body`.
public enum ImageHeaderProbe: Sendable {
    public static func pixelDimensions(atPath path: String) -> (width: Int, height: Int)? {
        let url = URL(fileURLWithPath: path)
        if url.pathExtension.lowercased() == "app" {
            return (256, 256)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0
        else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        return (orientation >= 5 && orientation <= 8) ? (h, w) : (w, h)
    }
}
