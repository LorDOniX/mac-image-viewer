import Foundation
import ImageIO

public enum GalleryOrder: Int, CaseIterable {
    case name, captureDate, fileSize

    public func sorted(_ files: [URL], cancelled: () -> Bool = { false }) -> [URL] {
        switch self {
        case .name:
            return files.sorted(by: ImageFolder.namePrecedes)
        case .fileSize:
            return ordered(files, cancelled: cancelled) { url in
                try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            }
        case .captureDate:
            return ordered(files, cancelled: cancelled) { url -> String? in
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [String: Any],
                      let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
                else { return nil }
                // EXIF timestamps use a fixed-width year:month:day hour:minute:second format.
                return exif[kCGImagePropertyExifDateTimeOriginal as String] as? String
            }
        }
    }

    private func ordered<T: Comparable>(_ files: [URL], cancelled: () -> Bool, key: (URL) -> T?) -> [URL] {
        var keys: [URL: T] = [:]
        for url in files {
            if cancelled() { return [] }
            keys[url] = autoreleasepool { key(url) }
        }
        return files.sorted { left, right in
            switch (keys[left], keys[right]) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return ImageFolder.namePrecedes(left, right)
            }
        }
    }

    public static func matching(_ query: String, in files: [URL]) -> [URL] {
        guard !query.isEmpty else { return files }
        return files.filter { $0.lastPathComponent.localizedStandardContains(query) }
    }
}
