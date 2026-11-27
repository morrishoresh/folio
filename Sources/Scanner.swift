import Foundation

enum Scanner {
    /// Finds the album's images, honoring the ignore rules, and reads their metadata.
    /// Hidden files and folders (including Picasa's .picasaoriginals) and packages are always skipped.
    /// Metadata from `previous` is reused for files whose size, dates and sidecar are unchanged;
    /// .picasa.ini files are always re-read.
    static func scan(album: Album, settings: AppSettings, previous: [CachedPhoto],
                     progress: @escaping @Sendable (Int) -> Void) async -> [CachedPhoto] {
        let rules = IgnoreRules(album: album, settings: settings)
        let (files, sidecars) = collectFiles(album: album, rules: rules)
        if Task.isCancelled { return [] }

        var picasaByFolder: [URL: [String: PicasaEntry]] = [:]
        for folder in Set(files.map { $0.url.deletingLastPathComponent() }) {
            picasaByFolder[folder] = Picasa.load(folder: folder)
        }
        let cached = Dictionary(previous.map { ($0.photo.url.path, $0) }, uniquingKeysWith: { a, _ in a })

        let photos = await withTaskGroup(of: [CachedPhoto].self) { group in
            let chunkSize = 64
            var done = 0
            for start in stride(from: 0, to: files.count, by: chunkSize) {
                let chunk = files[start..<min(start + chunkSize, files.count)]
                group.addTask {
                    chunk.compactMap { f in
                        if Task.isCancelled { return nil }
                        let entry = picasaByFolder[f.url.deletingLastPathComponent()]?[f.url.lastPathComponent.lowercased()]
                        let sidecar = sidecarModified(f.url, sidecars)
                        if var c = cached[f.url.path], c.photo.modified == f.modified, c.photo.changed == f.changed,
                           c.size == f.size, c.sidecarModified == sidecar {
                            c.photo.picasa = entry
                            return c
                        }
                        let photo = Photo(url: f.url, modified: f.modified, changed: f.changed,
                                          embedded: MetadataReader.read(f.url), picasa: entry)
                        return CachedPhoto(photo: photo, size: f.size, sidecarModified: sidecar)
                    }
                }
            }
            var all: [CachedPhoto] = []
            for await batch in group {
                all += batch
                done += batch.count
                progress(done)
            }
            return all
        }
        return photos.sorted { ($0.photo.date, $0.photo.url.path) < ($1.photo.date, $1.photo.url.path) }
    }

    private struct File {
        let url: URL
        let modified: Date
        let changed: Date?
        let size: Int64
    }

    /// Modification date of the file's sidecar, matching MetadataReader.sidecarURL's candidates.
    private static func sidecarModified(_ url: URL, _ sidecars: [String: Date]) -> Date? {
        sidecars[url.deletingPathExtension().path.lowercased() + ".xmp"] ?? sidecars[url.path.lowercased() + ".xmp"]
    }

    /// Image files, plus the modification dates of .xmp sidecars keyed by lowercased path.
    private static func collectFiles(album: Album, rules: IgnoreRules) -> ([File], [String: Date]) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey,
                                      .attributeModificationDateKey, .fileSizeKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !album.includeSubfolders { options.insert(.skipsSubdirectoryDescendants) }

        var seen = Set<String>()
        var files: [File] = []
        var sidecars: [String: Date] = [:]
        for root in album.folders {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            guard let e = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: keys, options: options)
            else { continue }
            for case let url as URL in e {
                if Task.isCancelled { return ([], [:]) }
                let v = try? url.resourceValues(forKeys: Set(keys))
                if v?.isDirectory == true {
                    if rules.ignoresFolder(url) { e.skipDescendants() }
                    continue
                }
                guard v?.isRegularFile == true else { continue }
                let ext = url.pathExtension.lowercased()
                if ext == "xmp" {
                    sidecars[url.path.lowercased()] = v?.contentModificationDate ?? .distantPast
                    continue
                }
                guard ImageTypes.supported.contains(ext), !rules.ignoresExtension(ext),
                      seen.insert(url.path).inserted else { continue }
                files.append(File(url: url, modified: v?.contentModificationDate ?? .distantPast,
                                  changed: v?.attributeModificationDate, size: Int64(v?.fileSize ?? 0)))
            }
        }
        return (files, sidecars)
    }
}
