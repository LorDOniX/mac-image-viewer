import AppKit
import ImageIO
import UniformTypeIdentifiers

public final class LoadedImage: NSObject {
    public let bitmap: CGImage
    public let size: NSSize
    public let details: String
    public let fileType: String
    private let metadata: [String: Any]
    public var metadataProperties: [String: Any] { metadata }
    public var cost: Int { bitmap.bytesPerRow * bitmap.height }
    public var decodedPixelSize: Int { max(bitmap.width, bitmap.height) }
    public func satisfies(pixelLimit: Int) -> Bool {
        decodedPixelSize >= min(pixelLimit, Int(max(size.width, size.height)))
    }

    public func metadataJSON() throws -> String { try MetadataJSON.encode(metadata) }

    public convenience init(url: URL, maxPixelSize: Int? = 6000, preferEmbeddedThumbnail: Bool = false) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw NSError(domain: "ImageViewer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Soubor nelze přečíst jako obrázek."])
        }
        let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        try self.init(source: source, name: url.lastPathComponent, bytes: bytes,
                      maxPixelSize: maxPixelSize, preferEmbeddedThumbnail: preferEmbeddedThumbnail)
    }

    public convenience init(clipboardData: Data) throws {
        guard let source = CGImageSourceCreateWithData(clipboardData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw NSError(domain: "ImageViewer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Data ze schránky nelze přečíst jako obrázek."])
        }
        try self.init(source: source, name: "Obrázek ze schránky", bytes: clipboardData.count,
                      maxPixelSize: nil, preferEmbeddedThumbnail: false)
    }

    private init(source: CGImageSource, name: String, bytes: Int?, maxPixelSize: Int?,
                 preferEmbeddedThumbnail: Bool) throws {
        let identifier = CGImageSourceGetType(source) as String? ?? ""
        let names = ["public.jpeg": "JPEG", "public.png": "PNG", "public.tiff": "TIFF",
                     "public.heic": "HEIC", "public.heif": "HEIF", "org.webmproject.webp": "WebP",
                     "com.microsoft.bmp": "BMP", "com.compuserve.gif": "GIF"]
        fileType = names[identifier] ?? UTType(identifier)?.preferredFilenameExtension?.uppercased() ?? identifier
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        metadata = properties
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: !preferEmbeddedThumbnail || maxPixelSize == nil,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize ?? max(
                (properties[kCGImagePropertyPixelWidth as String] as? Int) ?? 1,
                (properties[kCGImagePropertyPixelHeight as String] as? Int) ?? 1),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw NSError(domain: "ImageViewer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Obrázek je poškozený nebo jeho formát není podporovaný."])
        }
        self.bitmap = bitmap
        let width = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue ?? Double(bitmap.width)
        let height = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue ?? Double(bitmap.height)
        let orientation = (properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        self.size = (5...8).contains(orientation) ? NSSize(width: height, height: width) : NSSize(width: width, height: height)
        var lines = [name, "", "Rozměry: \(Int(width)) × \(Int(height)) px"]
        if let bytes {
            lines.append("Velikost: \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))")
        }
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        func add(_ label: String, _ value: Any?) {
            if let value { lines.append("\(label): \(value)") }
        }
        add("Pořízeno", exif[kCGImagePropertyExifDateTimeOriginal as String])
        add("Výrobce", tiff[kCGImagePropertyTIFFMake as String])
        add("Fotoaparát", tiff[kCGImagePropertyTIFFModel as String])
        add("Objektiv", exif[kCGImagePropertyExifLensModel as String])
        if let time = exif[kCGImagePropertyExifExposureTime as String] as? Double, time > 0 {
            add("Čas", time < 1 ? "1/\(Int((1 / time).rounded())) s" : "\(time) s")
        }
        if let f = exif[kCGImagePropertyExifFNumber as String] { add("Clona", "f/\(f)") }
        if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber] {
            add("ISO", iso.map { $0.stringValue }.joined(separator: ", "))
        }
        if let focal = exif[kCGImagePropertyExifFocalLength as String] { add("Ohnisko", "\(focal) mm") }
        if exif.isEmpty { lines.append("\nObrázek neobsahuje EXIF.") }
        lines += ["", "VŠECHNA METADATA", ""]
        func flatten(_ dictionary: [String: Any], indent: String = "") {
            for key in dictionary.keys.sorted() {
                guard let value = dictionary[key] else { continue }
                if let nested = value as? [String: Any] {
                    lines.append("\(indent)\(key)")
                    flatten(nested, indent: indent + "  ")
                } else if !(value is Data) {
                    lines.append("\(indent)\(key): \(value)")
                }
            }
        }
        flatten(properties)
        details = lines.joined(separator: "\n")
    }
}
