import AppKit
import SwiftUI

struct AlbumEditor: View {
    enum Target: Identifiable {
        case new(Album), existing(Album)
        var id: UUID { album.id }
        var album: Album { switch self { case .new(let a), .existing(let a): a } }
    }

    let target: Target
    let onSave: (Album) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var album: Album

    init(target: Target, onSave: @escaping (Album) -> Void) {
        self.target = target
        self.onSave = onSave
        _album = State(initialValue: target.album)
    }

    private var groupBinding: Binding<String> {
        Binding(get: { album.group ?? "" }, set: { album.group = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 })
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $album.name)
                TextField("Sidebar group", text: groupBinding, prompt: Text("None"))
            }
            Section("Folders") {
                ForEach(album.folders, id: \.self) { path in
                    PathRow(path: path) { album.folders.removeAll { $0 == path } }
                }
                Button("Add Folder…") {
                    for url in FolderPicker.choose(multiple: true, prompt: "Add") where !album.folders.contains(url.path) {
                        album.folders.append(url.path)
                        if album.name.isEmpty { album.name = url.lastPathComponent }
                    }
                }
                Toggle("Include subfolders", isOn: $album.includeSubfolders)
            }
            Section {
                ListField(title: "Ignore folders named", items: $album.ignoredFolderNames, prompt: "foo, Thumbs, tmp*")
                ForEach(album.ignoredFolderPaths, id: \.self) { path in
                    PathRow(path: path, icon: "eye.slash") { album.ignoredFolderPaths.removeAll { $0 == path } }
                }
                Button("Ignore a Specific Folder…") {
                    let start = album.folders.first.map { URL(fileURLWithPath: $0) }
                    for url in FolderPicker.choose(multiple: true, prompt: "Ignore", message: "Choose folders to leave out of this album",
                                                   in: start) where !album.ignoredFolderPaths.contains(url.path) {
                        album.ignoredFolderPaths.append(url.path)
                    }
                }
            } header: {
                Text("Ignore Folders")
            } footer: {
                Text("Names are comma-separated and match at any depth, ignoring case; * and ? are wildcards. \"foo\" skips every folder named foo. You can also right-click a folder in the sidebar. Settings has rules for all albums.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Ignore File Types") {
                ListField(title: "Extensions", items: $album.ignoredExtensions, prompt: "png, gif",
                          normalize: IgnoreRules.normalizeExtension)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 620)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { onSave(album); dismiss() }
                    .disabled(album.name.trimmingCharacters(in: .whitespaces).isEmpty || album.folders.isEmpty)
            }
        }
    }
}

private struct PathRow: View {
    let path: String
    var icon = "folder"
    let remove: () -> Void

    var body: some View {
        HStack {
            Image(systemName: icon)
            Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .lineLimit(1).truncationMode(.middle)
                .help(path)
            Spacer()
            Button(action: remove) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
        }
    }
}

/// Creates one album per subfolder of a parent folder, grouped under the parent's name.
/// Subfolders that already are albums are moved into the group instead.
struct SubfolderAlbumsSheet: View {
    let parent: URL
    let onDone: (UUID?) -> Void

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var group: String
    @State private var ignoredNames: [String] = []
    @State private var ignoredExtensions: [String] = []
    @State private var includeSubfolders = true
    @State private var subfolders: [URL] = []
    @State private var excluded: Set<URL> = []

    init(parent: URL, onDone: @escaping (UUID?) -> Void) {
        self.parent = parent
        self.onDone = onDone
        _group = State(initialValue: parent.lastPathComponent)
    }

    private var rules: IgnoreRules {
        var a = Album(name: "", folders: [])
        a.ignoredFolderNames = ignoredNames
        return IgnoreRules(album: a, settings: library.settings)
    }

    private var shown: [URL] { subfolders.filter { !rules.ignoresFolder($0) } }
    private var existing: Set<String> { Set(library.albums.flatMap(\.folders)) }

    var body: some View {
        let shown = shown
        let chosen = shown.filter { !excluded.contains($0) }
        let creating = chosen.filter { !existing.contains($0.path) }
        let regrouping = chosen.filter { existing.contains($0.path) }
        Form {
            Section {
                LabeledContent("Parent folder", value: parent.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                TextField("Sidebar group", text: $group)
                Toggle("Include subfolders of each album", isOn: $includeSubfolders)
            }
            Section {
                ListField(title: "Ignore folders named", items: $ignoredNames, prompt: "foo, Thumbs, tmp*")
                ListField(title: "Ignore file types", items: $ignoredExtensions, prompt: "png, gif",
                          normalize: IgnoreRules.normalizeExtension)
            } header: {
                Text("Ignore (saved with each album)")
            } footer: {
                Text("Comma-separated. Folder names match at any depth, ignoring case; * and ? are wildcards.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Albums (\(creating.count) new, \(regrouping.count) existing)") {
                if shown.isEmpty { Text("No subfolders").foregroundStyle(.secondary) }
                ForEach(shown, id: \.self) { url in
                    let exists = existing.contains(url.path)
                    Toggle(isOn: Binding(get: { !excluded.contains(url) },
                                         set: { if $0 { excluded.remove(url) } else { excluded.insert(url) } })) {
                        HStack {
                            Text(url.lastPathComponent)
                            if exists { Text("existing album, moves into the group").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 620)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(creating.isEmpty ? "Group \(regrouping.count) Albums" : "Create \(creating.count) Albums") {
                    let trimmed = group.trimmingCharacters(in: .whitespaces)
                    let g = trimmed.isEmpty ? nil : trimmed
                    let new = creating.map { url in
                        var a = Album(name: url.lastPathComponent, folders: [url.path])
                        a.group = g
                        a.includeSubfolders = includeSubfolders
                        a.ignoredFolderNames = ignoredNames
                        a.ignoredExtensions = ignoredExtensions
                        return a
                    }
                    library.add(new)
                    let paths = Set(regrouping.map(\.path))
                    for var a in library.albums where a.folders.count == 1 && paths.contains(a.folders[0]) {
                        a.group = g
                        library.update(a)
                    }
                    onDone(new.first?.id)
                    dismiss()
                }
                .disabled(chosen.isEmpty)
            }
        }
        .task {
            let subs = (try? FileManager.default.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles]
            )) ?? []
            subfolders = subs.filter {
                let v = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                return v?.isDirectory == true && v?.isPackage != true
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
    }
}
