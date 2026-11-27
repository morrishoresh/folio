import AppKit
import SwiftUI

/// What the sidebar selects: a whole album, or one folder inside it.
enum SidebarItem: Hashable {
    case album(UUID)
    case folder(UUID, String)

    var albumID: UUID {
        switch self { case .album(let id), .folder(let id, _): id }
    }

    var folder: String? {
        if case .folder(_, let path) = self { path } else { nil }
    }

    var raw: String {
        switch self {
        case .album(let id): "album|\(id.uuidString)"
        case .folder(let id, let path): "folder|\(id.uuidString)|\(path)"
        }
    }

    init?(raw: String) {
        let parts = raw.split(separator: "|", maxSplits: 2).map(String.init)
        guard parts.count >= 2, let id = UUID(uuidString: parts[1]) else { return nil }
        switch (parts[0], parts.count) {
        case ("album", _): self = .album(id)
        case ("folder", 3): self = .folder(id, parts[2])
        default: return nil
        }
    }
}

private struct SidebarNode: Identifiable, Hashable {
    let id: SidebarItem
    let album: Album
    let folder: FolderNode?
    let children: [SidebarNode]?

    static func album(_ a: Album, tree: [FolderNode]?) -> SidebarNode {
        SidebarNode(id: .album(a.id), album: a, folder: nil, children: nodes(a, tree ?? []))
    }

    private static func nodes(_ a: Album, _ folders: [FolderNode]) -> [SidebarNode]? {
        guard !folders.isEmpty else { return nil }
        return folders.map { SidebarNode(id: .folder(a.id, $0.path), album: a, folder: $0, children: nodes(a, $0.children)) }
    }
}

struct ContentView: View {
    @Environment(Library.self) private var library
    @SceneStorage("sidebarSelection") private var selectedRaw = ""
    @State private var editing: AlbumEditor.Target?
    @State private var subfolderParent: ParentFolder?

    /// Multiple albums and folders can be selected; stored as raw items separated by U+001F.
    private var selection: Binding<Set<SidebarItem>> {
        Binding(get: { Set(selectedRaw.split(separator: "\u{1F}").compactMap { SidebarItem(raw: String($0)) }) },
                set: { selectedRaw = $0.map(\.raw).sorted().joined(separator: "\u{1F}") })
    }

    private func select(_ item: SidebarItem) { selection.wrappedValue = [item] }

    private var groups: [String] {
        var seen = Set<String>()
        return library.albums.compactMap(\.group).filter { seen.insert($0).inserted }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                OutlineGroup(nodes(library.albums.filter { $0.group == nil }), children: \.children) { row($0) }
                ForEach(groups, id: \.self) { g in
                    Section(g) {
                        OutlineGroup(nodes(library.albums.filter { $0.group == g }), children: \.children) { row($0) }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 250)
            .overlay {
                if library.albums.isEmpty {
                    ContentUnavailableView {
                        Label("No Albums", systemImage: "photo.on.rectangle.angled")
                    } description: {
                        Text("Create an album from one or more folders.")
                    } actions: {
                        Button("New Album from Folder…", action: newFromFolder)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Menu {
                        Button("New Album…") { editing = .new(Album(name: "", folders: [])) }
                        Button("New Album from Folder…", action: newFromFolder)
                        Button("New Albums from Subfolders…", action: albumsFromSubfolders)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Spacer()
                }
                .padding(8)
            }
        } detail: {
            let items = selection.wrappedValue.filter { library.album($0.albumID) != nil }
            if !items.isEmpty {
                AlbumBrowser(items: items, onEdit: { editing = .existing($0) })
            } else {
                ContentUnavailableView("Select an Album", systemImage: "photo.stack")
            }
        }
        .sheet(item: $editing) { target in
            AlbumEditor(target: target) { saved in
                if case .new = target { library.add(saved) } else { library.update(saved) }
                select(.album(saved.id))
            }
        }
        .sheet(item: $subfolderParent) { parent in
            SubfolderAlbumsSheet(parent: parent.url) { firstNew in
                if let firstNew { select(.album(firstNew)) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .newAlbum)) { _ in
            editing = .new(Album(name: "", folders: []))
        }
        .onReceive(NotificationCenter.default.publisher(for: .newAlbumFromFolder)) { _ in newFromFolder() }
        .onReceive(NotificationCenter.default.publisher(for: .albumsFromSubfolders)) { _ in albumsFromSubfolders() }
    }

    private func nodes(_ albums: [Album]) -> [SidebarNode] {
        albums.map { SidebarNode.album($0, tree: library.trees[$0.id]) }
    }

    @ViewBuilder
    private func row(_ node: SidebarNode) -> some View {
        if let folder = node.folder {
            HStack {
                Label(folder.name, systemImage: "folder").lineLimit(1)
                Spacer()
                Text("\(folder.count)").foregroundStyle(.secondary).monospacedDigit()
            }
            .contextMenu { folderMenu(node.album, folder) }
        } else {
            AlbumRow(album: node.album)
                .contextMenu { albumMenu(node.album) }
        }
    }

    @ViewBuilder
    private func albumMenu(_ album: Album) -> some View {
        Button("Album Settings…") { editing = .existing(album) }
        Button("Rescan") { library.rescan(album) }
        Button("Show Folders in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(album.folders.map { URL(fileURLWithPath: $0) })
        }
        Divider()
        Button("Delete Album", role: .destructive) { library.delete(album.id) }
    }

    @ViewBuilder
    private func folderMenu(_ album: Album, _ folder: FolderNode) -> some View {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path)]) }
        Divider()
        Button("Ignore This Folder") {
            leaveFolder(album, folder.path)
            library.ignoreFolder(folder.path, in: album.id)
        }
        Button("Ignore Folders Named “\(folder.name)” in This Album") {
            leaveFolder(album, folder.path)
            library.ignoreFolderName(folder.name, in: album.id)
        }
        Button("Ignore Folders Named “\(folder.name)” in All Albums") {
            leaveFolder(album, folder.path)
            library.ignoreFolderName(folder.name, in: nil)
        }
    }

    /// Drops selected folders at or inside a folder about to be ignored; selects the album if nothing is left.
    private func leaveFolder(_ album: Album, _ path: String) {
        var items = selection.wrappedValue
        items = items.filter { item in
            guard item.albumID == album.id, let f = item.folder else { return true }
            return !(f == path || f.hasPrefix(path + "/"))
        }
        if items.isEmpty { items = [.album(album.id)] }
        if items != selection.wrappedValue { selection.wrappedValue = items }
    }

    private func newFromFolder() {
        let urls = FolderPicker.choose(multiple: true)
        guard let first = urls.first else { return }
        editing = .new(Album(name: first.lastPathComponent, folders: urls.map(\.path)))
    }

    private func albumsFromSubfolders() {
        subfolderParent = FolderPicker.choose(multiple: false, message: "Choose a folder; each of its subfolders becomes an album")
            .first.map(ParentFolder.init)
    }
}

private struct ParentFolder: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct AlbumRow: View {
    @Environment(Library.self) private var library
    let album: Album

    var body: some View {
        HStack {
            Label(album.name, systemImage: album.folders.count > 1 ? "folder.fill.badge.plus" : "photo.on.rectangle")
                .lineLimit(1)
            Spacer()
            if library.isScanning(album.id) {
                ProgressView().controlSize(.mini)
            } else if let n = library.photos[album.id]?.count {
                Text("\(n)").foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}
