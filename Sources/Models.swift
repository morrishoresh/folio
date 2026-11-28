import CoreGraphics
import Darwin
import Foundation

/// A named set of folders whose images are shown together.
struct Album: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var folders: [String]
    var includeSubfolders = true
    /// Folder names (glob patterns allowed) skipped at any depth, in addition to the global ones.
    var ignoredFolderNames: [String] = []
    /// Specific folders skipped, with everything below them.
    var ignoredFolderPaths: [String] = []
    /// File extensions skipped, in addition to the global ones.
    var ignoredExtensions: [String] = []
    /// Sidebar group; albums made from subfolders are grouped under the parent folder's name.
    var group: String?

    init(name: String, folders: [String]) {
        self.name = name
        self.folders = folders
    }

    // Missing keys (albums saved by an older version) keep their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        folders = try c.decode([String].self, forKey: .folders)
        includeSubfolders = try c.decodeIfPresent(Bool.self, forKey: .includeSubfolders) ?? true
        ignoredFolderNames = try c.decodeIfPresent([String].self, forKey: .ignoredFolderNames) ?? []
        ignoredFolderPaths = try c.decodeIfPresent([String].self, forKey: .ignoredFolderPaths) ?? []
        ignoredExtensions = try c.decodeIfPresent([String].self, forKey: .ignoredExtensions) ?? []
        group = try c.decodeIfPresent(String.self, forKey: .group)
    }

    /// True when the change affects which files are scanned.
    func scansDifferently(from other: Album) -> Bool {
        folders != other.folders || includeSubfolders != other.includeSubfolders
            || ignoredFolderNames != other.ignoredFolderNames || ignoredFolderPaths != other.ignoredFolderPaths
            || ignoredExtensions != other.ignoredExtensions
    }
}

struct SlideshowSettings: Codable, Equatable {
    var interval: Double = 5
    var shuffle = false
    var loop = true
    var fade = true
    var showCaption = true
}

struct AppSettings: Codable, Equatable {
    var ignoredFolderNames: [String] = []
    var ignoredExtensions: [String] = []
    var slideshow = SlideshowSettings()
    /// Thumbnail cache size limit in MB; 0 means no limit.
    var thumbnailCacheLimitMB = 2048

    init() {}

    // Missing keys (settings saved by an older version) keep their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        ignoredFolderNames = try c.decodeIfPresent([String].self, forKey: .ignoredFolderNames) ?? d.ignoredFolderNames
        ignoredExtensions = try c.decodeIfPresent([String].self, forKey: .ignoredExtensions) ?? d.ignoredExtensions
        slideshow = try c.decodeIfPresent(SlideshowSettings.self, forKey: .slideshow) ?? d.slideshow
        thumbnailCacheLimitMB = try c.decodeIfPresent(Int.self, forKey: .thumbnailCacheLimitMB) ?? d.thumbnailCacheLimitMB
    }
}

enum ImageTypes {
    static let raw: Set<String> = [
        "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "dng", "raf", "orf",
        "rw2", "pef", "srw", "x3f", "3fr", "erf", "kdc", "mrw", "raw",
    ]
    static let supported: Set<String> = raw.union([
        "jpg", "jpeg", "jpe", "png", "gif", "heic", "heif", "hif", "tif", "tiff",
        "bmp", "webp", "avif", "jxl", "psd",
    ])
    /// Formats whose metadata ImageIO can rewrite in place without re-encoding pixels.
    static let embeddable: Set<String> = ["jpg", "jpeg", "jpe", "png", "tif", "tiff", "heic", "heif", "hif"]
}

struct IgnoreRules {
    let folderPatterns: [String]
    let folderPaths: Set<String>
    let extensions: Set<String>

    init(album: Album, settings: AppSettings) {
        folderPatterns = (settings.ignoredFolderNames + album.ignoredFolderNames)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        folderPaths = Set(album.ignoredFolderPaths.map { Self.normalizePath($0) })
        extensions = Set((settings.ignoredExtensions + album.ignoredExtensions).map(Self.normalizeExtension))
            .subtracting([""])
    }

    func ignoresFolder(named name: String) -> Bool {
        let lower = name.lowercased()
        return folderPatterns.contains { fnmatch($0, lower, 0) == 0 }
    }

    func ignoresFolder(_ url: URL) -> Bool {
        ignoresFolder(named: url.lastPathComponent) || folderPaths.contains(Self.normalizePath(url.path))
    }

    /// Paths compare case-insensitively, as on the default macOS volume format.
    static func normalizePath(_ path: String) -> String {
        URL(fileURLWithPath: path).path.lowercased()
    }

    func ignoresExtension(_ ext: String) -> Bool {
        extensions.contains(ext.lowercased())
    }

    static func normalizeExtension(_ s: String) -> String {
        var e = s.trimmingCharacters(in: .whitespaces).lowercased()
        while e.hasPrefix("*") || e.hasPrefix(".") { e.removeFirst() }
        return e
    }
}

/// A face rectangle in normalized coordinates (0...1, top-left origin) of the
/// EXIF-oriented image, before any Picasa rotation.
struct Face: Hashable, Codable {
    var name: String
    var rect: CGRect
}

/// Per-file data from a folder's .picasa.ini.
struct PicasaEntry: Hashable, Codable {
    var keywords: [String] = []
    var caption: String?
    var starred = false
    var faces: [Face] = []
    var albums: [String] = []
    /// Picasa's non-destructive rotation, in 90-degree clockwise turns.
    var rotation = 0

    var isEmpty: Bool {
        keywords.isEmpty && caption == nil && !starred && faces.isEmpty && albums.isEmpty && rotation == 0
    }
}

/// Metadata stored in the image file (and its XMP sidecar, if any).
struct EmbeddedMetadata: Hashable, Codable {
    var keywords: [String] = []
    var caption: String?
    var rating: Int?
    var faces: [Face] = []
    var captureDate: Date?
    var orientation = 1
    var pixelWidth = 0
    var pixelHeight = 0
    var hasIIM = false
    var sidecar: URL?
}

struct Photo: Identifiable, Hashable, Codable {
    let url: URL
    let modified: Date
    /// Status-change time. Changes on any rewrite, even when the converter restores the modification date.
    var changed: Date?
    var embedded: EmbeddedMetadata
    var picasa: PicasaEntry?

    var id: URL { url }
    static func == (a: Photo, b: Photo) -> Bool { a.url == b.url }
    func hash(into h: inout Hasher) { h.combine(url) }

    var name: String { url.lastPathComponent }
    var date: Date { embedded.captureDate ?? modified }

    var keywords: [String] { Self.union(embedded.keywords, picasa?.keywords ?? []) }
    var people: [String] { Self.union(embedded.faces.map(\.name), picasa?.faces.map(\.name) ?? []) }

    /// Faces positioned on the image as displayed, after Picasa's rotation.
    /// (Once the converter bakes the rotation into EXIF orientation, it removes it from .picasa.ini.)
    var displayFaces: [Face] {
        var seen = Set<String>()
        return (embedded.faces + (picasa?.faces ?? [])).compactMap { f in
            guard seen.insert(f.name.lowercased()).inserted else { return nil }
            return Face(name: f.name, rect: ImageLoader.rotate(f.rect, quarterTurns: rotation))
        }
    }

    var caption: String? {
        if let c = embedded.caption, !c.isEmpty { return c }
        return picasa?.caption
    }

    var rating: Int {
        max(embedded.rating ?? 0, picasa?.starred == true ? 5 : 0)
    }

    var isStarred: Bool { rating > 0 }
    var rotation: Int { picasa?.rotation ?? 0 }

    /// Full-resolution size as displayed: EXIF orientation 5–8 and odd Picasa rotations swap width and height.
    var displaySize: CGSize {
        var w = CGFloat(embedded.pixelWidth), h = CGFloat(embedded.pixelHeight)
        if embedded.orientation >= 5 { swap(&w, &h) }
        if rotation % 2 == 1 { swap(&w, &h) }
        return CGSize(width: w, height: h)
    }

    static func union(_ a: [String], _ b: [String]) -> [String] {
        var seen = Set<String>()
        return (a + b).filter { seen.insert($0.lowercased()).inserted }
    }
}
