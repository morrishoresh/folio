import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AppFolders {
    static let support: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Folio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    static let cache = support.appendingPathComponent("Cache", isDirectory: true)
}

/// A scanned photo plus the file stamps that tell whether its cached metadata is still valid.
struct CachedPhoto: Codable {
    var photo: Photo
    var size: Int64
    var sidecarModified: Date?
}

/// Last scan result of each album, so albums show at once and only changed files are re-read.
enum ScanCache {
    private static let dir = AppFolders.cache.appendingPathComponent("albums", isDirectory: true)

    private static func file(_ id: UUID) -> URL { dir.appendingPathComponent("\(id.uuidString).plist") }

    static func load(_ id: UUID) -> [CachedPhoto]? {
        guard let data = try? Data(contentsOf: file(id)) else { return nil }
        return try? PropertyListDecoder().decode([CachedPhoto].self, from: data)
    }

    static func save(_ entries: [CachedPhoto], for id: UUID) {
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        guard let data = try? enc.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: file(id), options: .atomic)
    }

    static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
    }
}

/// Grid thumbnails on disk, keyed by path, file stamps and Picasa rotation.
enum ThumbnailCache {
    static let pixelSize = 512
    /// Off in Folio Viewer, which leaves Folio's cache alone.
    nonisolated(unsafe) static var isEnabled = true
    static let directory = AppFolders.cache.appendingPathComponent("thumbnails", isDirectory: true)

    static func file(for p: Photo) -> URL {
        let key = "\(p.url.path)|\(p.modified.timeIntervalSinceReferenceDate)|\(p.changed?.timeIntervalSinceReferenceDate ?? 0)|\(p.rotation)"
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(String(hash.prefix(2)), isDirectory: true)
            .appendingPathComponent(hash + ".jpg")
    }

    static func read(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        markUsed(url)
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// The modification date records last use, for trimming least recently used thumbnails.
    /// Updated at most once a day per file.
    private static func markUsed(_ url: URL) {
        let fm = FileManager.default
        guard let d = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              d.timeIntervalSinceNow < -86_400 else { return }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    static func write(_ image: CGImage, to url: URL) {
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (data as Data).write(to: url, options: .atomic)
    }
}

enum CacheStore {
    struct TrimResult {
        var files = 0
        var bytes: Int64 = 0
    }

    /// Removes scans of deleted albums, thumbnails not used by any photo in `albums`,
    /// then least recently used thumbnails until the rest fits in `limitBytes` (0 = no limit).
    /// `loaded` holds in-memory scans; other albums' scans are read from disk.
    static func trim(albums: Set<UUID>, loaded: [UUID: [Photo]], limitBytes: Int64) -> TrimResult {
        let fm = FileManager.default
        var result = TrimResult()
        func remove(_ url: URL, _ size: Int64) {
            if (try? fm.removeItem(at: url)) != nil { result.files += 1; result.bytes += size }
        }

        let scansDir = AppFolders.cache.appendingPathComponent("albums", isDirectory: true)
        for url in (try? fm.contentsOfDirectory(at: scansDir, includingPropertiesForKeys: [.fileSizeKey])) ?? [] {
            if UUID(uuidString: url.deletingPathExtension().lastPathComponent).map({ albums.contains($0) }) != true {
                remove(url, Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
            }
        }

        var used = Set<String>()
        for id in albums {
            guard let photos = loaded[id] ?? ScanCache.load(id)?.map(\.photo) else { continue }
            for p in photos { used.insert(ThumbnailCache.file(for: p).lastPathComponent) }
        }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .contentModificationDateKey]
        guard let e = fm.enumerator(at: ThumbnailCache.directory, includingPropertiesForKeys: Array(keys)) else { return result }
        var kept: [(url: URL, size: Int64, used: Date)] = []
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            let size = Int64(v.totalFileAllocatedSize ?? 0)
            if used.contains(url.lastPathComponent) {
                kept.append((url, size, v.contentModificationDate ?? .distantPast))
            } else {
                remove(url, size)
            }
        }

        var total = kept.reduce(0) { $0 + $1.size }
        guard limitBytes > 0, total > limitBytes else { return result }
        // Trim to 90% of the limit so the next few thumbnails don't trigger another trim.
        for t in kept.sorted(by: { $0.used < $1.used }) where total > limitBytes * 9 / 10 {
            remove(t.url, t.size)
            total -= t.size
        }
        return result
    }

    static func size() -> Int64 {
        guard let e = FileManager.default.enumerator(at: AppFolders.cache, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    static func clear() {
        try? FileManager.default.removeItem(at: AppFolders.cache)
    }
}
