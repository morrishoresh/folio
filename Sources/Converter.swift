import CoreGraphics
import Foundation
import ImageIO

/// Moves Picasa metadata (.picasa.ini and legacy IPTC-IIM) into standard XMP:
/// - tags → dc:subject (ImageIO also keeps IPTC Keywords in sync)
/// - captions → dc:description
/// - star → xmp:Rating 5
/// - named faces → MWG regions (mwg-rs:Regions), read by Lightroom, digiKam, Mylio, Picasa successors, exiftool
/// - Picasa albums → lr:hierarchicalSubject "Picasa Albums|<name>"
/// - rotation → EXIF orientation (embedded JPEG/PNG/TIFF only; then removed from .picasa.ini)
enum Converter {
    enum Mode: String, CaseIterable, Identifiable {
        case embed, sidecar
        var id: Self { self }
    }

    struct Options: Equatable {
        var mode = Mode.embed
        var keywords = true
        var captions = true
        var stars = true
        var faces = true
        var albums = true
        var rotation = true
        var backup = true
    }

    static let backupFolderName = ".folio-backup"
    static let albumRoot = "Picasa Albums"

    /// What is already stored as real XMP (not synthesized by ImageIO from IPTC/EXIF).
    struct XMPState {
        var subjects: Set<String> = []
        var hasDescription = false
        var rating: Int?
        var hasRegions = false
        var hierarchical: Set<String> = []

        init() {}
        init(_ md: CGImageMetadata) {
            subjects = Set(MetadataReader.stringArray(md, "dc:subject").map { $0.lowercased() })
            hasDescription = !((CGImageMetadataCopyStringValueWithPath(md, nil, "dc:description" as CFString) as String?) ?? "").isEmpty
            rating = (CGImageMetadataCopyStringValueWithPath(md, nil, "xmp:Rating" as CFString) as String?).flatMap { Int($0) }
            hasRegions = !MetadataReader.regions(md).isEmpty
            hierarchical = Set(MetadataReader.stringArray(md, "lr:hierarchicalSubject").map { $0.lowercased() })
        }
    }

    struct Analysis {
        let photo: Photo
        let inFile: XMPState
        let sidecarURL: URL
        let sidecar: CGImageMetadata?

        init(_ photo: Photo) {
            self.photo = photo
            inFile = MetadataReader.storedXMP(photo.url).map(XMPState.init) ?? XMPState()
            let existing = MetadataReader.sidecarURL(for: photo.url)
            sidecarURL = existing ?? photo.url.deletingPathExtension().appendingPathExtension("xmp")
            sidecar = existing.flatMap { try? Data(contentsOf: $0) }.flatMap { CGImageMetadataCreateFromXMPData($0 as CFData) }
        }

        var hasLegacyData: Bool {
            photo.picasa != nil || (photo.embedded.hasIIM && (!photo.embedded.keywords.isEmpty || photo.embedded.caption != nil))
        }
    }

    struct Plan {
        let photo: Photo
        let embed: Bool
        let sidecarURL: URL
        let existingSidecar: CGImageMetadata?
        var keywords: [String]?
        var caption: String?
        var rating: Int?
        var faces: [Face]?
        var hierarchical: [String]?
        var orientation: Int?

        var isEmpty: Bool {
            keywords == nil && caption == nil && rating == nil && faces == nil && hierarchical == nil && orientation == nil
        }
    }

    static func plan(_ a: Analysis, _ o: Options) -> Plan? {
        guard a.hasLegacyData else { return nil }
        let p = a.photo
        let ext = p.url.pathExtension.lowercased()
        let embed = o.mode == .embed && ImageTypes.embeddable.contains(ext)
        let state = embed ? a.inFile : (a.sidecar.map(XMPState.init) ?? XMPState())
        let picasa = p.picasa ?? PicasaEntry()
        var plan = Plan(photo: p, embed: embed, sidecarURL: a.sidecarURL, existingSidecar: embed ? nil : a.sidecar)

        if o.keywords {
            let stored = embed ? p.embedded.keywords : MetadataReader.stringArray(a.sidecar ?? CGImageMetadataCreateMutable(), "dc:subject")
            let all = Photo.union(stored + p.embedded.keywords, picasa.keywords)
            if !Set(all.map { $0.lowercased() }).isSubset(of: state.subjects) { plan.keywords = all }
        }
        if o.captions, !state.hasDescription, let c = p.caption, !c.isEmpty { plan.caption = c }
        if o.stars, picasa.starred, (state.rating ?? 0) == 0 { plan.rating = 5 }

        let rotation = rotationTarget(p, embed: embed, enabled: o.rotation)
        if let r = rotation { plan.orientation = r }
        if o.faces, !state.hasRegions, !picasa.faces.isEmpty {
            let turns = rotation != nil ? p.rotation : 0
            plan.faces = picasa.faces.map { Face(name: $0.name, rect: ImageLoader.rotate($0.rect, quarterTurns: turns)) }
        }
        if o.albums, !picasa.albums.isEmpty {
            let wanted = picasa.albums.map { "\(albumRoot)|\($0)" }
            if !Set(wanted.map { $0.lowercased() }).isSubset(of: state.hierarchical) {
                let existing = embed ? [] : MetadataReader.stringArray(a.sidecar ?? CGImageMetadataCreateMutable(), "lr:hierarchicalSubject")
                plan.hierarchical = Photo.union(existing, wanted)
            }
        }
        return plan.isEmpty ? nil : plan
    }

    /// New EXIF orientation combining the file's orientation with Picasa's rotation.
    /// Nil when there is no rotation, the target cannot carry it, or the orientation is mirrored.
    static func rotationTarget(_ p: Photo, embed: Bool, enabled: Bool) -> Int? {
        let ext = p.url.pathExtension.lowercased()
        guard enabled, p.rotation != 0, embed, !["heic", "heif", "hif"].contains(ext) else { return nil }
        let turns: [Int: Int] = [1: 0, 6: 1, 3: 2, 8: 3]
        guard let t = turns[p.embedded.orientation] else { return nil }
        let new = (t + p.rotation) % 4
        return turns.first { $0.value == new }!.key
    }

    // MARK: Writing

    struct ConversionError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func apply(_ plan: Plan, backup: Bool) throws {
        let packet = xmpPacket(plan)
        guard let md = CGImageMetadataCreateFromXMPData(Data(packet.utf8) as CFData) else {
            throw ConversionError(message: "Could not build XMP")
        }
        if plan.embed {
            try writeEmbedded(md, to: plan.photo.url, backup: backup)
            if plan.orientation != nil {
                let folder = plan.photo.url.deletingLastPathComponent()
                if backup { try backupIni(in: folder) }
                try Picasa.removeKey("rotate", forFile: plan.photo.url.lastPathComponent, in: folder)
            }
        } else {
            try writeSidecar(md, existing: plan.existingSidecar, to: plan.sidecarURL, backup: backup)
        }
    }

    private static func writeEmbedded(_ md: CGImageMetadata, to url: URL, backup: Bool) throws {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(src) else {
            throw ConversionError(message: "Unreadable image")
        }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, type, 1, nil) else {
            throw ConversionError(message: "Format cannot be written")
        }
        var err: Unmanaged<CFError>?
        let opts = [kCGImageDestinationMetadata: md, kCGImageDestinationMergeMetadata: true] as CFDictionary
        guard CGImageDestinationCopyImageSource(dst, src, opts, &err) else {
            throw ConversionError(message: (err?.takeRetainedValue()).map { "\($0)" } ?? "Metadata write failed")
        }
        // Sanity check: the rewritten file must decode to an image of the same size.
        guard let check = CGImageSourceCreateWithData(out, nil), CGImageSourceGetCount(check) > 0,
              let a = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let b = CGImageSourceCopyPropertiesAtIndex(check, 0, nil) as? [CFString: Any],
              a[kCGImagePropertyPixelWidth] as? Int == b[kCGImagePropertyPixelWidth] as? Int,
              a[kCGImagePropertyPixelHeight] as? Int == b[kCGImagePropertyPixelHeight] as? Int
        else { throw ConversionError(message: "Rewritten file failed verification; original left unchanged") }

        if backup { try backupFile(url) }
        try replace(url, with: out as Data)
    }

    private static func writeSidecar(_ md: CGImageMetadata, existing: CGImageMetadata?, to url: URL, backup: Bool) throws {
        var result: CGImageMetadata = md
        if let existing, let merged = CGImageMetadataCreateMutableCopy(existing) {
            for (ns, prefix) in namespaces {
                CGImageMetadataRegisterNamespaceForPrefix(merged, ns as CFString, prefix as CFString, nil)
            }
            CGImageMetadataEnumerateTagsUsingBlock(md, nil, nil) { path, tag in
                CGImageMetadataSetTagWithPath(merged, nil, path, tag)
                return true
            }
            result = merged
        }
        guard let data = CGImageMetadataCreateXMPData(result, nil) as Data? else {
            throw ConversionError(message: "Could not serialize XMP")
        }
        if FileManager.default.fileExists(atPath: url.path) {
            if backup { try backupFile(url) }
            try replace(url, with: data)
        } else {
            try data.write(to: url, options: .atomic)
        }
    }

    /// Atomically replaces the file's contents, keeping its dates and permissions.
    private static func replace(_ url: URL, with data: Data) throws {
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).folio-tmp")
        try data.write(to: tmp)
        do {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        var keep: [FileAttributeKey: Any] = [:]
        for k in [FileAttributeKey.modificationDate, .creationDate, .posixPermissions] { keep[k] = attrs[k] }
        try? fm.setAttributes(keep, ofItemAtPath: url.path)
    }

    /// Copies the file into `.folio-backup` next to it, unless an earlier backup (the true original) exists.
    private static func backupFile(_ url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent().appendingPathComponent(backupFolderName, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        if !fm.fileExists(atPath: dest.path) { try fm.copyItem(at: url, to: dest) }
    }

    private static func backupIni(in folder: URL) throws {
        for url in Picasa.iniURLs(in: folder) { try backupFile(url) }
    }

    // MARK: XMP

    private static let namespaces: [(String, String)] = [
        ("http://purl.org/dc/elements/1.1/", "dc"),
        ("http://ns.adobe.com/xap/1.0/", "xmp"),
        ("http://ns.adobe.com/tiff/1.0/", "tiff"),
        ("http://ns.adobe.com/lightroom/1.0/", "lr"),
        ("http://www.metadataworkinggroup.com/schemas/regions/", "mwg-rs"),
        ("http://ns.adobe.com/xap/1.0/sType/Dimensions#", "stDim"),
        ("http://ns.adobe.com/xmp/sType/Area#", "stArea"),
    ]

    static func xmpPacket(_ plan: Plan) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        func bag(_ items: [String]) -> String {
            "<rdf:Bag>" + items.map { "<rdf:li>\(esc($0))</rdf:li>" }.joined() + "</rdf:Bag>"
        }
        let ns = namespaces.map { " xmlns:\($0.1)=\"\($0.0)\"" }.joined()
        var body = ""
        if let k = plan.keywords { body += "<dc:subject>\(bag(k))</dc:subject>\n" }
        if let c = plan.caption {
            body += "<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">\(esc(c))</rdf:li></rdf:Alt></dc:description>\n"
        }
        if let r = plan.rating { body += "<xmp:Rating>\(r)</xmp:Rating>\n" }
        if let h = plan.hierarchical { body += "<lr:hierarchicalSubject>\(bag(h))</lr:hierarchicalSubject>\n" }
        if let o = plan.orientation { body += "<tiff:Orientation>\(o)</tiff:Orientation>\n" }
        if let faces = plan.faces {
            // Dimensions of the image as displayed, after orientation.
            let e = plan.photo.embedded
            let o = plan.orientation ?? e.orientation
            let (w, h) = o >= 5 ? (e.pixelHeight, e.pixelWidth) : (e.pixelWidth, e.pixelHeight)
            let regions = faces.map { f in
                """
                <rdf:li><rdf:Description mwg-rs:Name="\(esc(f.name))" mwg-rs:Type="Face">\
                <mwg-rs:Area stArea:x="\(f.rect.midX)" stArea:y="\(f.rect.midY)" stArea:w="\(f.rect.width)" \
                stArea:h="\(f.rect.height)" stArea:unit="normalized"/></rdf:Description></rdf:li>
                """
            }.joined()
            body += """
            <mwg-rs:Regions rdf:parseType="Resource">\
            <mwg-rs:AppliedToDimensions stDim:w="\(w)" stDim:h="\(h)" stDim:unit="pixel"/>\
            <mwg-rs:RegionList><rdf:Bag>\(regions)</rdf:Bag></mwg-rs:RegionList></mwg-rs:Regions>

            """
        }
        return """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about=""\(ns)>
        \(body)</rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }
}
