import Foundation

/// A folder in an album's hierarchy, built from the scanned photos (folders without images below them are left out).
struct FolderNode: Identifiable, Hashable {
    let path: String
    let name: String
    /// Photos in this folder and all folders below it.
    let count: Int
    let children: [FolderNode]

    var id: String { path }

    /// For a one-folder album, the root's subfolders (the album row stands for the root);
    /// for several folders, one node per root.
    static func build(roots: [String], photos: [Photo]) -> [FolderNode] {
        let roots = roots.map { URL(fileURLWithPath: $0).path }
        var counts: [String: Int] = [:]
        var children: [String: Set<String>] = [:]

        for photo in photos {
            var dir = photo.url.deletingLastPathComponent().path
            guard let root = roots.filter({ dir == $0 || dir.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count })
            else { continue }
            while true {
                counts[dir, default: 0] += 1
                if dir == root { break }
                let parent = (dir as NSString).deletingLastPathComponent
                children[parent, default: []].insert(dir)
                dir = parent
            }
        }

        func node(_ path: String) -> FolderNode {
            FolderNode(path: path, name: (path as NSString).lastPathComponent, count: counts[path] ?? 0,
                       children: sorted(children[path] ?? []).map(node))
        }
        func sorted(_ paths: Set<String>) -> [String] {
            paths.sorted { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
        }

        if roots.count == 1 { return node(roots[0]).children }
        return roots.filter { counts[$0] != nil }.map(node)
    }
}
