import CoreGraphics
import Foundation
import ImageIO

enum MetadataReader {
    private static let exifDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }()

    static func read(_ url: URL) -> EmbeddedMetadata {
        var m = EmbeddedMetadata()
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts) else { return m }

        if let p = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [CFString: Any] {
            m.pixelWidth = p[kCGImagePropertyPixelWidth] as? Int ?? 0
            m.pixelHeight = p[kCGImagePropertyPixelHeight] as? Int ?? 0
            m.orientation = p[kCGImagePropertyOrientation] as? Int ?? 1
            let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any]
            let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            if let s = exif?[kCGImagePropertyExifDateTimeOriginal] as? String ?? tiff?[kCGImagePropertyTIFFDateTime] as? String {
                m.captureDate = exifDate.date(from: s)
            }
        }
        if let md = CGImageSourceCopyMetadataAtIndex(src, 0, nil) {
            apply(md, to: &m)
            m.hasIIM = (CGImageMetadataCopyStringValueWithPath(md, nil, "iio:hasIIM" as CFString) as String?)?
                .lowercased() == "true"
        }
        if let side = sidecarURL(for: url), let data = try? Data(contentsOf: side),
           let md = CGImageMetadataCreateFromXMPData(data as CFData) {
            m.sidecar = side
            var s = EmbeddedMetadata()
            apply(md, to: &s)
            m.keywords = Photo.union(m.keywords, s.keywords)
            if m.caption == nil { m.caption = s.caption }
            if let r = s.rating { m.rating = r }
            if m.faces.isEmpty { m.faces = s.faces }
        }
        return m
    }

    /// Adobe-style `name.xmp`, or darktable-style `name.ext.xmp`.
    static func sidecarURL(for url: URL) -> URL? {
        let fm = FileManager.default
        let candidates = [
            url.deletingPathExtension().appendingPathExtension("xmp"),
            url.deletingPathExtension().appendingPathExtension("XMP"),
            url.appendingPathExtension("xmp"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    static func apply(_ md: CGImageMetadata, to m: inout EmbeddedMetadata) {
        m.keywords = stringArray(md, "dc:subject")
        if let d = CGImageMetadataCopyStringValueWithPath(md, nil, "dc:description" as CFString) as String?,
           !d.isEmpty {
            m.caption = d
        }
        if let r = CGImageMetadataCopyStringValueWithPath(md, nil, "xmp:Rating" as CFString) as String? {
            m.rating = Int(r) ?? Double(r).map { Int($0) }
        }
        m.faces = regions(md)
    }

    static func stringArray(_ md: CGImageMetadata, _ path: String) -> [String] {
        guard let tag = CGImageMetadataCopyTagWithPath(md, nil, path as CFString),
              let value = CGImageMetadataTagCopyValue(tag) else { return [] }
        if let s = value as? String { return [s] }
        guard let items = value as? [CGImageMetadataTag] else { return [] }
        return items.compactMap { CGImageMetadataTagCopyValue($0) as? String }
    }

    /// MWG face regions (mwg-rs:Regions), converted from center-based to top-left rects.
    static func regions(_ md: CGImageMetadata) -> [Face] {
        var names: [Int: String] = [:]
        var area: [Int: [String: Double]] = [:]
        var types: [Int: String] = [:]
        let opts = [kCGImageMetadataEnumerateRecursively: true] as CFDictionary
        CGImageMetadataEnumerateTagsUsingBlock(md, nil, opts) { path, tag in
            let p = path as String
            guard p.hasPrefix("mwg-rs:Regions.RegionList["),
                  let close = p.firstIndex(of: "]"),
                  let i = Int(p[p.index(p.startIndex, offsetBy: "mwg-rs:Regions.RegionList[".count)..<close])
            else { return true }
            let rest = p[p.index(after: close)...]
            let value = CGImageMetadataTagCopyValue(tag)
            switch rest {
            case ".Name": names[i] = value as? String
            case ".Type": types[i] = value as? String
            case ".Area.x", ".Area.y", ".Area.w", ".Area.h":
                if let s = value as? String, let d = Double(s) { area[i, default: [:]][String(rest.suffix(1))] = d }
            default: break
            }
            return true
        }
        return names.keys.sorted().compactMap { i in
            guard let name = names[i], !name.isEmpty, types[i].map({ $0 == "Face" }) ?? true,
                  let a = area[i], let x = a["x"], let y = a["y"], let w = a["w"], let h = a["h"] else { return nil }
            return Face(name: name, rect: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h))
        }
    }

    /// The XMP packet actually stored in the file, as opposed to the merged view
    /// ImageIO synthesizes from EXIF, IPTC and XMP.
    static func storedXMP(_ url: URL) -> CGImageMetadata? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped),
              let start = data.range(of: Data("<x:xmpmeta".utf8)),
              let end = data.range(of: Data("</x:xmpmeta>".utf8), in: start.upperBound..<data.endIndex)
        else { return nil }
        return CGImageMetadataCreateFromXMPData(data[start.lowerBound..<end.upperBound] as CFData)
    }
}
