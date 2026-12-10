import AppKit
import SwiftUI

enum SearchScope: Hashable {
    case selection, everywhere
}

enum InspectorPane: Hashable {
    case info, filters
}

/// Browses the photos of the albums and folders selected in the sidebar.
struct AlbumBrowser: View {
    let items: Set<SidebarItem>
    let onEdit: (Album) -> Void

    @Environment(Library.self) private var library
    @State private var search = ""
    @State private var searchScope = SearchScope.selection
    @State private var tagFilter: Set<String> = []
    @State private var peopleFilter: Set<String> = []
    @State private var starredOnly = false
    @State private var showInspector = false
    @State private var inspector = InspectorPane.filters
    @State private var selection: URL?
    @State private var viewing: URL?
    @State private var showConvert = false
    @AppStorage("thumbnailSize") private var thumbSize = 160.0
    @AppStorage("browseSubfolders") private var withSubfolders = true

    private var albums: [Album] {
        Set(items.map(\.albumID)).compactMap { library.album($0) }.sorted { $0.name < $1.name }
    }

    /// Photos of one album, or of one folder in it, with or without subfolders.
    private func photos(of album: Album, folder: String?) -> [Photo] {
        let all = library.photos[album.id] ?? []
        let roots = folder.map { [$0] } ?? album.folders.map { URL(fileURLWithPath: $0).path }
        if withSubfolders {
            guard folder != nil else { return all }
            return all.filter { p in roots.contains { p.url.path.hasPrefix($0 + "/") } }
        }
        let dirs = Set(roots)
        return all.filter { dirs.contains($0.url.deletingLastPathComponent().path) }
    }

    /// Union of the selected albums and folders, without duplicates, in date order.
    private var selectedPhotos: [Photo] {
        if items.count == 1, let item = items.first, let album = library.album(item.albumID) {
            return photos(of: album, folder: item.folder)
        }
        var seen = Set<URL>()
        var out: [Photo] = []
        for item in items {
            guard let album = library.album(item.albumID) else { continue }
            for p in photos(of: album, folder: item.folder) where seen.insert(p.url).inserted { out.append(p) }
        }
        return Self.byDate(out)
    }

    private var everyPhoto: [Photo] {
        var seen = Set<URL>()
        return Self.byDate(library.albums.flatMap { library.photos[$0.id] ?? [] }.filter { seen.insert($0.url).inserted })
    }

    private static func byDate(_ photos: [Photo]) -> [Photo] {
        photos.sorted { ($0.date, $0.url.path) < ($1.date, $1.url.path) }
    }

    private var isSearching: Bool {
        starredOnly || !tagFilter.isEmpty || !peopleFilter.isEmpty || !search.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func filter(_ photos: [Photo]) -> [Photo] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let tags = Set(tagFilter.map { $0.lowercased() })
        let people = Set(peopleFilter.map { $0.lowercased() })
        return photos.filter { p in
            if starredOnly && !p.isStarred { return false }
            if !tags.isEmpty && !tags.isSubset(of: Set(p.keywords.map { $0.lowercased() })) { return false }
            if !people.isEmpty && !people.isSubset(of: Set(p.people.map { $0.lowercased() })) { return false }
            if !q.isEmpty {
                let hay = ([p.name, p.caption ?? ""] + p.keywords + p.people + (p.picasa?.albums ?? []))
                    .joined(separator: "\n").lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    var body: some View {
        let selected = selectedPhotos
        let global = searchScope == .everywhere
        // Search and filters run over everything in "All Albums"; browsing without them shows the selection.
        let searchBase = global ? everyPhoto : selected
        let photos = isSearching ? filter(searchBase) : selected
        Group {
            if let v = viewing, photos.contains(where: { $0.url == v }) {
                PhotoViewer(photos: photos, current: Binding(get: { v }, set: { viewing = $0; selection = $0 ?? selection }),
                            onSlideshow: { startSlideshow(photos, at: $0) })
            } else if photos.isEmpty && !isSearching {
                if albums.contains(where: { library.isScanning($0.id) && (library.photos[$0.id] ?? []).isEmpty }) {
                    ProgressView("Scanning folders…")
                } else if !withSubfolders && albums.contains(where: { !(library.photos[$0.id] ?? []).isEmpty }) {
                    ContentUnavailableView {
                        Label("No Photos Directly Here", systemImage: "folder")
                    } description: {
                        Text("The photos are in subfolders.")
                    } actions: {
                        Button("Include Subfolders") { withSubfolders = true }
                    }
                } else {
                    ContentUnavailableView("No Photos", systemImage: "photo",
                                           description: Text("No images found in the selected folders."))
                }
            } else {
                PhotoGrid(photos: photos, size: thumbSize, selection: $selection, onInfo: { toggle(.info) }) { viewing = $0 }
                    .overlay {
                        if photos.isEmpty { ContentUnavailableView.search(text: search) }
                    }
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle(shown: photos.count, of: (isSearching ? searchBase : selected).count))
        .searchable(text: $search, placement: .toolbar, prompt: "Name, caption, tag, person")
        .searchScopes($searchScope) {
            Text("Selected Folders").tag(SearchScope.selection)
            Text("All Albums").tag(SearchScope.everywhere)
        }
        .inspector(isPresented: Binding(get: { showInspector && (viewing == nil || inspector == .filters) },
                                        set: { showInspector = $0 })) {
            Group {
                switch inspector {
                case .filters:
                    FilterPanel(photos: searchBase, scope: $searchScope, tags: $tagFilter, people: $peopleFilter, starredOnly: $starredOnly)
                case .info:
                    if let p = photos.first(where: { $0.url == selection }) {
                        InfoPanel(photo: p)
                    } else {
                        ContentUnavailableView("No Photo Selected", systemImage: "info.circle")
                    }
                }
            }
            .inspectorColumnWidth(min: 260, ideal: 320)
        }
        // Separate glass groups (macOS 26+): folder settings, thumbnail size, slideshow, more, and each inspector pane.
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $withSubfolders) { Label("Include Subfolders", systemImage: "square.stack.3d.down.right") }
                    .help(withSubfolders ? "Showing photos in subfolders too" : "Showing only photos directly in the selected folders")
                Button { if let a = albums.first { onEdit(a) } } label: { Label("Album Settings", systemImage: "slider.horizontal.3") }
                    .disabled(albums.count != 1)
                    .help(albums.count == 1 ? "Album folders and ignore rules" : "Select folders of a single album")
            }
            ToolbarGap()
            if viewing == nil {
                ToolbarItem {
                    Slider(value: $thumbSize, in: 80...400).frame(width: 100).help("Thumbnail size")
                }
                ToolbarGap()
            }
            ToolbarItem {
                Button { startSlideshow(photos, at: selection) } label: { Label("Slideshow", systemImage: "play.fill") }
                    .disabled(photos.isEmpty)
                    .help("Slideshow of the shown photos, starting at the selected one")
            }
            ToolbarGap()
            ToolbarItem {
                // The viewed photo in the photo viewer, the selected one in the grid.
                let shown = viewing ?? selection
                Button { if let shown { NSWorkspace.shared.activateFileViewerSelecting([shown]) } } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .disabled(shown == nil)
                .help("Show the photo in Finder")
            }
            ToolbarGap()
            ToolbarItem {
                Menu {
                    Button(albums.count == 1 ? "Rescan Album" : "Rescan \(albums.count) Albums") { albums.forEach(library.rescan) }
                    Divider()
                    Button("Convert Picasa Metadata in Selection…") { showConvert = true }
                        .disabled(selected.isEmpty)
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
            if viewing == nil {
                ToolbarGap()
                ToolbarItem {
                    // The photo viewer has its own info panel.
                    Toggle(isOn: paneBinding(.info)) { Label("Info", systemImage: "info.circle") }
                        .help("Info for the selected photo (I)")
                }
            }
            ToolbarGap()
            ToolbarItem {
                // Highlighted while the panel is open; the filled icon means a search or filter is active.
                Toggle(isOn: paneBinding(.filters)) {
                    Label("Filters", systemImage: isSearching ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .help(isSearching ? "Search scope, tags, people and stars (filters active)" : "Search scope, tags, people and stars")
            }
        }
        .sheet(isPresented: $showConvert) {
            ConvertView(photos: selected) { albums.forEach(library.rescan) }
        }
        .onAppear { albums.forEach(library.loadIfNeeded) }
        .onChange(of: items) {
            viewing = nil
            selection = nil
            albums.forEach(library.loadIfNeeded)
        }
        .onChange(of: searchScope) {
            if searchScope == .everywhere { library.loadAll() }
        }
    }

    private func paneBinding(_ pane: InspectorPane) -> Binding<Bool> {
        Binding(get: { showInspector && inspector == pane && (viewing == nil || pane == .filters) },
                set: { _ in toggle(pane) })
    }

    /// Shows the pane, switches to it if another pane is showing, or hides it if it already shows.
    private func toggle(_ pane: InspectorPane) {
        if showInspector && inspector == pane {
            showInspector = false
        } else {
            inspector = pane
            showInspector = true
        }
    }

    private var title: String {
        if items.count == 1, let item = items.first {
            return item.folder.map { ($0 as NSString).lastPathComponent } ?? library.album(item.albumID)?.name ?? ""
        }
        return "\(items.count) Selected"
    }

    private func subtitle(shown: Int, of total: Int) -> String {
        if isSearching && searchScope == .everywhere { return "\(shown) found in all albums" }
        if albums.contains(where: { library.isScanning($0.id) }) && total > 0 { return "Rescanning… \(shown) photos" }
        var prefix = ""
        if items.count == 1, items.first?.folder != nil, let a = albums.first { prefix = "\(a.name) · " }
        if items.count > 1 { prefix = albums.map(\.name).joined(separator: ", ") + " · " }
        return prefix + (shown == total ? "\(shown) photos" : "\(shown) of \(total) photos")
    }

    private func startSlideshow(_ photos: [Photo], at url: URL?) {
        let start = url.flatMap { u in photos.firstIndex { $0.url == u } } ?? 0
        SlideshowWindow.show(photos: photos, startIndex: start, settings: library.settings.slideshow)
    }
}

// MARK: - Grid

private struct PhotoGrid: View {
    let photos: [Photo]
    let size: Double
    @Binding var selection: URL?
    let onInfo: () -> Void
    let open: (URL) -> Void
    @FocusState private var focused: Bool

    private let spacing: CGFloat = 8

    private static var scrollerWidth: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    var body: some View {
        GeometryReader { geo in
            // Fixed cell width, with room for a legacy scroller kept whether or not it shows: flexible cells
            // narrowed by the scroller can make the grid short enough to hide it, widen again and show it,
            // looping until AppKit throws.
            let width = geo.size.width - Self.scrollerWidth
            let columns = max(1, Int((width - spacing) / (size + spacing)))
            let cell = max(1, ((width - spacing) / CGFloat(columns) - spacing).rounded(.down))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(cell), spacing: spacing), count: columns),
                              spacing: spacing) {
                        ForEach(photos) { photo in
                            Thumbnail(photo: photo, size: size, selected: selection == photo.url)
                                .id(photo.url)
                                .onTapGesture(count: 2) { open(photo.url) }
                                .simultaneousGesture(TapGesture().onEnded { selection = photo.url; focused = true })
                                .contextMenu {
                                    Button("Open") { open(photo.url) }
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([photo.url]) }
                                }
                        }
                    }
                    .padding(spacing)
                }
                .focusable()
                .focusEffectDisabled()
                .focused($focused)
                .onKeyPress(characters: .init(charactersIn: "iI")) { _ in
                    onInfo()
                    return .handled
                }
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .space]) { press in
                    guard !photos.isEmpty else { return .ignored }
                    let i = selection.flatMap { s in photos.firstIndex { $0.url == s } }
                    if press.key == .return || press.key == .space {
                        if let s = selection { open(s) }
                        return .handled
                    }
                    let step = switch press.key {
                    case .leftArrow: -1
                    case .rightArrow: 1
                    case .upArrow: -columns
                    default: columns
                    }
                    let next = i.map { min(max($0 + step, 0), photos.count - 1) } ?? 0
                    selection = photos[next].url
                    proxy.scrollTo(photos[next].url)
                    return .handled
                }
                .onAppear {
                    focused = true
                    if let s = selection { proxy.scrollTo(s, anchor: .center) }
                }
            }
        }
    }
}

private struct Thumbnail: View {
    let photo: Photo
    let size: Double
    let selected: Bool
    @State private var image: CGImage?
    @State private var hovering = false

    private var maxPixel: Int { Int((size * 2 / 128).rounded(.up) * 128) }
    private static let corner: CGFloat = 6

    /// The photo at its own shape, like a print on the grid: rounded corners, a soft shadow that deepens under the
    /// pointer, and a ring around the photo itself when selected.
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        ZStack {
            Color.clear
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
                    .overlay(alignment: .bottomTrailing) { star }
                    .overlay {
                        RoundedRectangle(cornerRadius: Self.corner + 3, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                            .padding(-4)
                            .opacity(selected ? 1 : 0)
                    }
                    .shadow(color: .black.opacity(hovering ? 0.45 : 0.3), radius: hovering ? 8 : 3, y: hovering ? 4 : 1.5)
                    .scaleEffect(hovering && !selected ? 1.02 : 1)
                    // Room between prints, and for the selection ring.
                    .padding(max(4, size * 0.04))
                    .transition(.opacity)
            } else {
                shape
                    .fill(Color.primary.opacity(0.06))
                    .overlay(Image(systemName: "photo").font(.system(size: size / 6)).foregroundStyle(.tertiary))
                    .padding(size / 8)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(.easeOut(duration: 0.2), value: image != nil)
        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(photo.caption ?? photo.name)
        .task(id: "\(photo.url.path)|\(maxPixel)") {
            image = ImageLoader.shared.cachedThumbnail(photo, maxPixel: maxPixel) ?? image
            image = await ImageLoader.shared.thumbnail(photo, maxPixel: maxPixel) ?? image
        }
    }

    /// Yellow star on a dark disc, legible on any photo.
    @ViewBuilder private var star: some View {
        if photo.isStarred {
            Image(systemName: "star.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.yellow)
                .frame(width: 18, height: 18)
                .background(Circle().fill(.black.opacity(0.45)))
                .padding(5)
        }
    }
}

// MARK: - Filters

private struct FilterPanel: View {
    let photos: [Photo]
    @Binding var scope: SearchScope
    @Binding var tags: Set<String>
    @Binding var people: Set<String>
    @Binding var starredOnly: Bool
    @State private var filter = ""

    var body: some View {
        let tagCounts = counts(photos.map(\.keywords))
        let peopleCounts = counts(photos.map(\.people))
        List {
            Section("Search In") {
                Picker("Search in", selection: $scope) {
                    Text("Selected").tag(SearchScope.selection)
                    Text("All Albums").tag(SearchScope.everywhere)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Toggle(isOn: $starredOnly) {
                Label("Starred or rated (\(photos.filter(\.isStarred).count))", systemImage: "star.fill")
            }
            TextField("Filter list", text: $filter).textFieldStyle(.roundedBorder)
            if !tags.isEmpty || !people.isEmpty || starredOnly {
                Button("Clear Filters") { tags = []; people = []; starredOnly = false }
            }
            section("People", peopleCounts, $people)
            section("Tags", tagCounts, $tags)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [(String, Int)], _ selected: Binding<Set<String>>) -> some View {
        let shown = items.filter { filter.isEmpty || $0.0.localizedCaseInsensitiveContains(filter) }
        Section("\(title) (\(items.count))") {
            if shown.isEmpty { Text("None").foregroundStyle(.secondary) }
            ForEach(shown, id: \.0) { name, count in
                Toggle(isOn: Binding(
                    get: { selected.wrappedValue.contains(name) },
                    set: { if $0 { selected.wrappedValue.insert(name) } else { selected.wrappedValue.remove(name) } }
                )) {
                    HStack {
                        Text(name).lineLimit(1)
                        Spacer()
                        Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
    }

    private func counts(_ lists: [[String]]) -> [(String, Int)] {
        var c: [String: (String, Int)] = [:]
        for list in lists {
            for s in list { c[s.lowercased(), default: (s, 0)].1 += 1 }
        }
        return c.values.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }
}
