import CryptoKit
import Foundation
import ImageIO

/// Fast header-only image pixel dimension and content-fingerprint probe used during off-main-thread
/// library discovery so UI shelf packing never reads files synchronously inside SwiftUI `body`.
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

    public static func modificationTimestamp(atPath path: String) -> Double? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let modDate = attrs[.modificationDate] as? Date
        else { return nil }
        return modDate.timeIntervalSince1970
    }

    /// Computes a deterministic SHA-256 hex content fingerprint for a local artwork file (or mtime tag
    /// for `.app` bundles), detecting any in-place replacement regardless of dimensions or mtime direction.
    public static func fileFingerprint(atPath path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue {
            let mtime = modificationTimestamp(atPath: path) ?? 0
            return "dir:\(Int64(mtime * 1000))"
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
