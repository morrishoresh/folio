import Foundation
import Observation

/// Albums and settings (persisted as JSON) plus the scanned photos of each album (in memory).
@MainActor @Observable
final class Library {
    private(set) var albums: [Album] = []
    var settings = AppSettings() {
        didSet {
            guard settings != oldValue else { return }
            save()
            if settings.thumbnailCacheLimitMB != oldValue.thumbnailCacheLimitMB { scheduleTrim(after: 2) }
            if settings.ignoredFolderNames != oldValue.ignoredFolderNames
                || settings.ignoredExtensions != oldValue.ignoredExtensions {
                for id in photos.keys { if let a = album(id) { rescan(a) } }
            }
        }
    }
    private(set) var photos: [UUID: [Photo]] = [:]
    /// Folder hierarchy of each scanned album, built from its photos.
    private(set) var trees: [UUID: [FolderNode]] = [:]
    private(set) var scanProgress: [UUID: Int] = [:]
    @ObservationIgnored private var scans: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var cached: [UUID: [CachedPhoto]] = [:]
    @ObservationIgnored private var trimTask: Task<Void, Never>?
    @ObservationIgnored private var scanned: Set<UUID> = []
    @ObservationIgnored private var loadAllTask: Task<Void, Never>?

    private struct Stored: Codable {
        var albums: [Album]
        var settings: AppSettings
    }

    private static let fileURL = AppFolders.support.appendingPathComponent("library.json")

    init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            albums = stored.albums
            settings = stored.settings
        }
        scheduleTrim(after: 10)
        Task { await loadCachedScans() }
    }

    /// Reads every album's cached scan (no folder access) so the sidebar can show folder trees at once.
    private func loadCachedScans() async {
        for a in albums where cached[a.id] == nil {
            let id = a.id
            let fromDisk = await Task.detached(priority: .utility) { ScanCache.load(id) }.value
            guard cached[id] == nil, let fromDisk else { continue }
            cached[id] = fromDisk
            if photos[id] == nil { setPhotos(id, fromDisk.map(\.photo)) }
        }
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(Stored(albums: albums, settings: settings)) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
    }

    func album(_ id: UUID?) -> Album? { albums.first { $0.id == id } }
    func isScanning(_ id: UUID) -> Bool { scanProgress[id] != nil }

    func add(_ album: Album) {
        add([album])
    }

    func add(_ new: [Album]) {
        albums += new
        save()
        for a in new { rescan(a) }
    }

    /// Ignores one folder (and everything below it) in an album.
    func ignoreFolder(_ path: String, in albumID: UUID) {
        guard var a = album(albumID), !a.ignoredFolderPaths.contains(path) else { return }
        a.ignoredFolderPaths.append(path)
        // Hide its photos at once; the rescan confirms.
        if let current = photos[albumID] {
            setPhotos(albumID, current.filter { !$0.url.path.hasPrefix(path + "/") })
        }
        update(a)
    }

    /// Ignores every folder with this name, in one album or (nil) in all albums.
    func ignoreFolderName(_ name: String, in albumID: UUID?) {
        if let albumID {
            guard var a = album(albumID), !a.ignoredFolderNames.contains(where: { $0.lowercased() == name.lowercased() })
            else { return }
            a.ignoredFolderNames.append(name)
            update(a)
        } else if !settings.ignoredFolderNames.contains(where: { $0.lowercased() == name.lowercased() }) {
            settings.ignoredFolderNames.append(name)
        }
    }

    private func setPhotos(_ id: UUID, _ list: [Photo]?) {
        photos[id] = list
        trees[id] = list.flatMap { l in album(id).map { FolderNode.build(roots: $0.folders, photos: l) } }
    }

    func update(_ album: Album) {
        guard let i = albums.firstIndex(where: { $0.id == album.id }) else { return }
        let old = albums[i]
        albums[i] = album
        save()
        if album.scansDifferently(from: old) { rescan(album) }
    }

    func delete(_ id: UUID) {
        scans[id]?.cancel()
        scans[id] = nil
        scanProgress[id] = nil
        albums.removeAll { $0.id == id }
        setPhotos(id, nil)
        cached[id] = nil
        ScanCache.delete(id)
        save()
        scheduleTrim(after: 5)
    }

    func move(from: IndexSet, to: Int) {
        albums.move(fromOffsets: from, toOffset: to)
        save()
    }

    /// Checks every album against its folders, one album at a time (for searching all albums).
    /// Cached scans are already in memory, so searching does not wait for this.
    func loadAll() {
        guard loadAllTask == nil else { return }
        loadAllTask = Task {
            for a in albums where !scanned.contains(a.id) {
                guard album(a.id) != nil else { continue }
                if scans[a.id] == nil { rescan(a) }
                await scans[a.id]?.value
            }
            loadAllTask = nil
        }
    }

    /// Scans the album once per session (cached scans loaded at launch still get checked against the folders).
    func loadIfNeeded(_ album: Album) {
        if !scanned.contains(album.id) && scans[album.id] == nil { rescan(album) }
    }

    /// Shows the album's cached scan at once (first time only), then rescans the folders,
    /// re-reading only files that changed since the cached scan.
    func rescan(_ album: Album) {
        let id = album.id
        scans[id]?.cancel()
        scanProgress[id] = 0
        scanned.insert(id)
        let settings = settings
        let firstLoad = cached[id] == nil
        scans[id] = Task {
            if firstLoad {
                let fromDisk = await Task.detached { ScanCache.load(id) ?? [] }.value
                guard !Task.isCancelled else { return }
                cached[id] = fromDisk
                if photos[id] == nil, !fromDisk.isEmpty { setPhotos(id, fromDisk.map(\.photo)) }
            }
            let result = await Scanner.scan(album: album, settings: settings, previous: cached[id] ?? []) { n in
                Task { @MainActor in
                    if self.scanProgress[id] != nil { self.scanProgress[id] = n }
                }
            }
            guard !Task.isCancelled else { return }
            cached[id] = result
            setPhotos(id, result.map(\.photo))
            scanProgress[id] = nil
            scans[id] = nil
            await Task.detached(priority: .utility) { ScanCache.save(result, for: id) }.value
            scheduleTrim(after: 30)
        }
    }

    /// Trims the cache after a quiet period; a newer request replaces a pending one.
    private func scheduleTrim(after seconds: Double) {
        trimTask?.cancel()
        trimTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            let albums = Set(albums.map(\.id))
            let loaded = cached.mapValues { $0.map(\.photo) }
            let limit = Int64(settings.thumbnailCacheLimitMB) * 1_048_576
            _ = await Task.detached(priority: .background) {
                CacheStore.trim(albums: albums, loaded: loaded, limitBytes: limit)
            }.value
        }
    }

    /// Deletes the on-disk cache. Scans kept in memory are reused for the next save.
    func clearCache() {
        CacheStore.clear()
        ImageLoader.shared.clearMemory()
    }
}
