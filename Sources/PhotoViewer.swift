import AppKit
import SwiftUI

struct PhotoViewer: View {
    let photos: [Photo]
    @Binding var current: URL?
    let onSlideshow: (URL) -> Void

    @AppStorage("viewerShowsInfo") private var showInfo = true
    @State private var zoom = ZoomController()
    /// The thumbnail strip slides in when the pointer nears the bottom edge and out after it leaves,
    /// unless brought in with T (pinned) until T is pressed again.
    @State private var strip = HoverPanel()
    @FocusState private var focused: Bool

    private var index: Int { photos.firstIndex { $0.url == current } ?? 0 }
    private var photo: Photo { photos[index] }

    var body: some View {
        // Refreshed on every update, so swiping uses the current photo list (not observed, so no update loop).
        // `current` is read when called (it is a binding), so held-down arrow keys keep advancing.
        let _ = zoom.navigate = { [photos, _current] delta in
            guard let i = photos.firstIndex(where: { $0.url == _current.wrappedValue }), photos.indices.contains(i + delta)
            else { return false }
            _current.wrappedValue = photos[i + delta].url
            return true
        }
        ZStack(alignment: .bottom) {
            PhotoCanvas(photo: photo, previous: neighbor(-1), next: neighbor(1), zoom: zoom, ambient: true)
            SideArrows(hoverSide: zoom.hoverSide, canGoBack: index > 0, canGoForward: index < photos.count - 1) { zoom.go($0) }
            InfoOverlay(photo: photo, top: Filmstrip.margin, shown: showInfo)
            if photos.count > 1 {
                // Always present, so showing and hiding are both a slide and fade (not an insertion/removal).
                Filmstrip(photos: photos, current: $current)
                    .offset(y: strip.shown ? 0 : Filmstrip.height)
                    .opacity(strip.shown ? 1 : 0)
                    .allowsHitTesting(strip.shown)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: strip.shown)
        .animation(.easeInOut(duration: 0.25), value: showInfo)
        .onChange(of: zoom.pointerNearBottom) { _, near in strip.pointerNear(near) }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .focusedSceneValue(\.viewerZoom, zoom)
        .onAppear { focused = true }
        // Arrows pan while zoomed in, and change photo otherwise.
        .onKeyPress(.leftArrow) { zoom.isZoomed ? pan(-0.15, 0) : go(-1) }
        .onKeyPress(.rightArrow) { zoom.isZoomed ? pan(0.15, 0) : go(1) }
        .onKeyPress(.upArrow) { zoom.isZoomed ? pan(0, -0.15) : .ignored }
        .onKeyPress(.downArrow) { zoom.isZoomed ? pan(0, 0.15) : .ignored }
        .onKeyPress(.escape) { current = nil; return .handled }
        .onKeyPress(.return) { current = nil; return .handled }
        .onKeyPress(characters: .init(charactersIn: "iItT+=-01")) { press in
            switch press.characters.lowercased() {
            case "i": showInfo.toggle()
            case "t": strip.toggle()
            case "+", "=": zoom.zoomIn()
            case "-": zoom.zoomOut()
            case "0": zoom.fit()
            case "1": zoom.actualSize()
            default: return .ignored
            }
            return .handled
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { current = nil } label: { Label("Back to Grid", systemImage: "square.grid.2x2") }
                    .help("Back to grid (Esc)")
                Button { _ = go(-1) } label: { Label("Previous", systemImage: "chevron.left") }
                    .disabled(index == 0)
                Button { _ = go(1) } label: { Label("Next", systemImage: "chevron.right") }
                    .disabled(index == photos.count - 1)
            }
            // Glass groups (macOS 26+): zoom out · size · zoom in together; thumbnails and info each on their own.
            ToolbarGap()
            ToolbarItemGroup {
                Button { zoom.zoomOut() } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                    .help("Zoom out (−)")
                Button { zoom.fit() } label: { Text("\(zoom.percent)%").monospacedDigit().frame(minWidth: 44) }
                    .help("Fit to window (0); actual size is 1")
                Button { zoom.zoomIn() } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                    .help("Zoom in (+)")
            }
            ToolbarGap()
            ToolbarItem {
                Toggle(isOn: Binding(get: { strip.isPinned }, set: { _ in strip.toggle() })) {
                    Label("Thumbnails", systemImage: "rectangle.bottomthird.inset.filled")
                }
                .help("Keep the thumbnails shown (T); otherwise they appear when the pointer nears the bottom")
            }
            ToolbarGap()
            ToolbarItem {
                Toggle(isOn: $showInfo) { Label("Info", systemImage: "info.circle") }
                    .help("Show info (I)")
            }
            ToolbarGap()
        }
    }

    private func neighbor(_ delta: Int) -> Photo? {
        photos.indices.contains(index + delta) ? photos[index + delta] : nil
    }

    /// Keys and toolbar buttons: the neighbor slides in.
    private func go(_ delta: Int) -> KeyPress.Result {
        if photos.indices.contains(index + delta) { zoom.go(delta) }
        return .handled
    }

    private func pan(_ x: CGFloat, _ y: CGFloat) -> KeyPress.Result {
        zoom.pan(x: x, y: y)
        return .handled
    }

}

/// A panel that slides in while the pointer is near its edge and out 0.5 s after it leaves,
/// unless brought in with `toggle()` (pinned) until toggled again.
@MainActor @Observable
final class HoverPanel {
    private(set) var shown = false
    private(set) var pinned = false
    @ObservationIgnored private var hide: Task<Void, Never>?

    var isPinned: Bool { shown && pinned }

    func pointerNear(_ near: Bool) {
        near ? reveal() : scheduleHide()
    }

    private func reveal() {
        hide?.cancel()
        hide = nil
        if !shown { shown = true }
    }

    private func scheduleHide() {
        guard shown, !pinned, hide == nil else { return }
        hide = Task {
            try? await Task.sleep(for: .seconds(0.5))
            guard !Task.isCancelled else { return }
            shown = false
            hide = nil
        }
    }

    /// Brings the panel in and keeps it, or sends it away.
    func toggle() {
        hide?.cancel()
        hide = nil
        shown.toggle()
        pinned = shown
    }
}

/// Round previous/next buttons on a translucent background, shown while the pointer is near that edge.
struct SideArrows: View {
    let hoverSide: Int
    let canGoBack: Bool
    let canGoForward: Bool
    let go: (Int) -> Void

    var body: some View {
        HStack {
            if hoverSide == -1 && canGoBack { arrow("chevron.left", -1) }
            Spacer()
            if hoverSide == 1 && canGoForward { arrow("chevron.right", 1) }
        }
        .padding(.horizontal, 20)
        .frame(maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.15), value: hoverSide)
    }

    private func arrow(_ symbol: String, _ delta: Int) -> some View {
        Button { go(delta) } label: {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Circle().fill(.black.opacity(0.35)))
                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(delta < 0 ? "Previous photo (←)" : "Next photo (→)")
        .transition(.opacity)
    }
}

/// Loads the photo progressively (cached thumbnail, screen-sized, then full resolution once zoomed in far enough).
struct PhotoCanvas: View {
    let photo: Photo
    let previous: Photo?
    let next: Photo?
    let zoom: ZoomController
    /// Shows the photo over a blurred, dimmed copy of itself instead of black.
    var ambient = false
    /// The image is tagged with its photo, so a new photo never shows the previous one's image.
    @State private var loaded: (url: URL, image: CGImage)?
    @State private var shownURL: URL?
    /// Screen-sized images of the neighbors, shown beside the photo while dragging or sliding.
    @State private var neighborImages: [URL: CGImage] = [:]

    static var screenPixels: Int {
        let s = NSScreen.main.map { $0.frame.size.applying(.init(scaleX: $0.backingScaleFactor, y: $0.backingScaleFactor)) }
        return Int(max(s?.width ?? 2560, s?.height ?? 1600))
    }

    private var pixelSize: CGSize { photo.displaySize }

    private func neighborImage(_ p: Photo?) -> NeighborImage? {
        p.map { NeighborImage(id: $0.url, image: neighborImages[$0.url]
            ?? ImageLoader.shared.cached($0.url, maxPixel: Self.screenPixels, rotation: $0.rotation)) }
    }

    var body: some View {
        ZoomableImage(photoID: photo.url, image: loaded?.url == photo.url ? loaded?.image : nil, pixelSize: pixelSize,
                      previous: neighborImage(previous),
                      next: neighborImage(next), controller: zoom, backdrop: ambient)
            .background {
                if ambient {
                    AmbientBackdrop(id: photo.url, image: [256, 384, 512].lazy.compactMap {
                        ImageLoader.shared.cached(photo.url, maxPixel: $0, rotation: photo.rotation)
                    }.first ?? loaded.flatMap { $0.url == photo.url ? $0.image : nil })
                }
            }
            .task(id: "\(previous?.url.path ?? "")|\(next?.url.path ?? "")") {
                var images: [URL: CGImage] = [:]
                for p in [previous, next].compactMap({ $0 }) {
                    if let img = await ImageLoader.shared.image(p.url, maxPixel: Self.screenPixels, rotation: p.rotation) {
                        images[p.url] = img
                    }
                }
                guard !Task.isCancelled else { return }
                neighborImages = images
            }
            .task(id: photo.url) {
                let url = photo.url
                if shownURL != url, let thumb = [512, 384, 256].lazy.compactMap({
                    ImageLoader.shared.cached(url, maxPixel: $0, rotation: photo.rotation)
                }).first {
                    loaded = (url, thumb)
                }
                if let img = await ImageLoader.shared.image(url, maxPixel: Self.screenPixels, rotation: photo.rotation),
                   !Task.isCancelled {
                    loaded = (url, img)
                    shownURL = url
                }
            }
            .task(id: "\(photo.url.path)|\(zoom.fullResolutionFor == photo.url)") {
                guard zoom.fullResolutionFor == photo.url else { return }
                let full = Int(max(pixelSize.width, pixelSize.height))
                guard full > Self.screenPixels,
                      let img = await ImageLoader.shared.image(photo.url, maxPixel: full, rotation: photo.rotation),
                      !Task.isCancelled, shownURL == photo.url else { return }
                loaded = (photo.url, img)
            }
    }
}

/// The photo, much enlarged, blurred and dimmed, with darker edges: the photo's colors around it instead of black.
/// Crossfades when the photo changes.
struct AmbientBackdrop: View {
    let id: URL
    let image: CGImage?

    var body: some View {
        Color.black
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 60, opaque: true)
                        .saturation(1.2)
                        .opacity(0.5)
                        .id(id)
                        .transition(.opacity)
                }
            }
            .overlay {
                GeometryReader { geo in
                    RadialGradient(colors: [.clear, .black.opacity(0.65)], center: .center,
                                   startRadius: min(geo.size.width, geo.size.height) * 0.3,
                                   endRadius: max(geo.size.width, geo.size.height) * 0.75)
                }
            }
            .clipped()
            .animation(.easeInOut(duration: 0.4), value: id)
            .allowsHitTesting(false)
    }
}

/// Thumbnails in a floating HUD panel over the bottom of the photo, styled after AppSwitcher's ⌘⇥ panel:
/// rounded HUD material, aspect-fit thumbnails, the selected one larger on a soft highlight with its name underneath.
/// The selection follows the pointer (resting on the open photo otherwise); clicking opens that photo.
struct Filmstrip: View {
    let photos: [Photo]
    @Binding var current: URL?
    @State private var hovered: URL?
    @State private var scroller = StripScroller()
    /// Pointer x in the strip's visible area, while over it.
    @State private var pointerX: CGFloat?

    static let cell = CGSize(width: 96, height: 72)
    static let selectedScale: CGFloat = 1.45
    /// Wide enough that the enlarged selection (and its highlight) barely overlaps its neighbors.
    static let spacing: CGFloat = 44
    static let margin: CGFloat = 16
    static let cornerRadius: CGFloat = 20
    static let labelHeight: CGFloat = 20
    /// Pointer within this distance of either end of the strip scrolls it, faster nearer the end.
    static let edgeZone: CGFloat = 70
    static let maxScrollSpeed: CGFloat = 900
    static var sidePadding: CGFloat { margin + (large.width - cell.width) / 2 }
    static var large: CGSize { CGSize(width: cell.width * selectedScale, height: cell.height * selectedScale) }
    /// Total height including the gap below the panel, for the pointer reveal zone.
    static var height: CGFloat { margin * 2 + large.height + 8 + labelHeight + margin }

    private var selected: URL? { hovered ?? current }

    /// Width of all thumbnails, with room at both ends for the enlarged one.
    private var contentWidth: CGFloat {
        CGFloat(photos.count) * (Self.cell.width + Self.spacing) - Self.spacing + Self.large.width - Self.cell.width + 2 * Self.margin
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    // Fixed slots: the selected thumbnail grows over the spacing, so the row never shifts under the pointer.
                    LazyHStack(spacing: Self.spacing) {
                        ForEach(photos) { p in
                            StripCell(photo: p, isSelected: p.url == selected, isOpen: p.url == current)
                                .frame(width: Self.cell.width, height: Self.large.height + 8)
                                .zIndex(p.url == selected ? 1 : 0)
                                .id(p.url)
                                .onTapGesture { current = p.url }
                        }
                    }
                    .padding(.horizontal, Self.sidePadding)
                    .background(EnclosingScrollViewFinder { scroller.scrollView = $0 })
                }
                // Hover is tracked for the whole strip, not per thumbnail: when the row scrolls under a resting
                // pointer, per-thumbnail hover would not update.
                .onContinuousHover { phase in
                    if case .active(let p) = phase { pointerX = p.x } else { pointerX = nil }
                    pointerMoved(width: geo.size.width)
                }
                .onAppear {
                    scroller.onScroll = { pointerMoved(width: geo.size.width, scrolling: true) }
                    proxy.scrollTo(current, anchor: .center)
                }
                .onDisappear { scroller.setSpeed(0) }
                .onChange(of: current) { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(current, anchor: .center) } }
            }
            }
            .frame(height: Self.large.height + 8)
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(height: Self.labelHeight)
                .padding(.horizontal, Self.margin)
        }
        .padding(.vertical, Self.margin)
        .frame(maxWidth: contentWidth)
        // SwiftUI material rather than an AppKit visual-effect view, so it animates with the panel.
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Self.cornerRadius))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
        .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, Self.margin)
        .padding(.bottom, Self.margin)
        .animation(.easeOut(duration: 0.12), value: selected)
    }

    /// Selects the thumbnail under the pointer and sets the edge-scrolling speed.
    private func pointerMoved(width: CGFloat, scrolling: Bool = false) {
        guard let x = pointerX else {
            hovered = nil
            scroller.setSpeed(0)
            return
        }
        let stride = Self.cell.width + Self.spacing
        let i = Int(((x + scroller.offset - Self.sidePadding - Self.cell.width / 2) / stride).rounded())
        let url = photos[min(max(i, 0), photos.count - 1)].url
        if hovered != url { hovered = url }
        guard !scrolling else { return }
        let zone = Self.edgeZone
        let left = max(0, (zone - x) / zone), right = max(0, (x - (width - zone)) / zone)
        scroller.setSpeed(Self.maxScrollSpeed * (right * right - left * left))
    }

    private var label: String {
        guard let p = photos.first(where: { $0.url == selected }) else { return "" }
        return p.caption.map { "\($0) — \(p.name)" } ?? p.name
    }
}

private struct StripCell: View {
    let photo: Photo
    let isSelected: Bool
    let isOpen: Bool
    @State private var image: CGImage?

    var body: some View {
        let box = isSelected ? Filmstrip.large : Filmstrip.cell
        ZStack {
            if isSelected {
                // AppSwitcher's selection: label color at 18% on a rounded rectangle.
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.primary.opacity(0.18))
                    .frame(width: box.width + 12, height: box.height + 8)
            }
            Group {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay {
                            if isOpen {
                                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2)
                            }
                        }
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
                }
            }
            .frame(maxWidth: box.width, maxHeight: box.height)
            .opacity(isSelected || isOpen ? 1 : 0.85)
        }
        .frame(width: box.width + 12, height: box.height + 8)
        .contentShape(Rectangle())
        .task(id: photo.url) {
            image = ImageLoader.shared.cachedThumbnail(photo, maxPixel: 256)
            if image == nil { image = await ImageLoader.shared.thumbnail(photo, maxPixel: 256) }
        }
    }
}

/// Scrolls the strip's underlying NSScrollView continuously while the pointer rests near either end.
@MainActor
private final class StripScroller {
    weak var scrollView: NSScrollView?
    var onScroll: (() -> Void)?
    private var speed: CGFloat = 0
    private var task: Task<Void, Never>?

    var offset: CGFloat { scrollView?.contentView.bounds.origin.x ?? 0 }

    /// Points per second; negative scrolls left, 0 stops.
    func setSpeed(_ s: CGFloat) {
        speed = s
        if s == 0 {
            task?.cancel()
            task = nil
            return
        }
        guard task == nil else { return }
        task = Task { @MainActor [weak self] in
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, let sv = self.scrollView, let doc = sv.documentView else { return }
                let now = Date()
                let dt = now.timeIntervalSince(last)
                last = now
                let clip = sv.contentView
                let maxX = max(0, doc.frame.width - clip.bounds.width)
                var origin = clip.bounds.origin
                let x = min(max(0, origin.x + self.speed * dt), maxX)
                guard x != origin.x else { continue }
                origin.x = x
                clip.scroll(to: origin)
                sv.reflectScrolledClipView(clip)
                self.onScroll?()
            }
        }
    }
}

/// Hands over the AppKit scroll view that backs the SwiftUI ScrollView this is placed in.
private struct EnclosingScrollViewFinder: NSViewRepresentable {
    let found: (NSScrollView) -> Void

    func makeNSView(context: Context) -> FinderView {
        let v = FinderView()
        v.found = found
        return v
    }

    func updateNSView(_ v: FinderView, context: Context) {
        v.found = found
        v.report()
    }

    final class FinderView: NSView {
        var found: ((NSScrollView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }
        func report() {
            if let sv = enclosingScrollView { found?(sv) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}


/// The info panel as a translucent layer over the right side of the photo.
/// Always present, so hiding it slides and fades it out too: an AppKit-backed Form is removed without its transition.
struct InfoOverlay: View {
    let photo: Photo
    /// Gap above the panel.
    let top: CGFloat
    let shown: Bool

    var body: some View {
        InfoPanel(photo: photo)
            .scrollContentBackground(.hidden)
            .frame(width: 320)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Filmstrip.cornerRadius))
            .clipShape(RoundedRectangle(cornerRadius: Filmstrip.cornerRadius))
            .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
            .environment(\.colorScheme, .dark)
            .padding(.top, top)
            .padding([.trailing, .bottom], Filmstrip.margin)
            .offset(x: shown ? 0 : 320 + Filmstrip.margin)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }
}

struct InfoPanel: View {
    let photo: Photo
    @State private var details: PhotoDetails?

    var body: some View {
        Form {
            Section {
                LabeledContent("Name", value: photo.name)
                if photo.embedded.captureDate == nil {
                    LabeledContent("Modified", value: photo.date.formatted(date: .abbreviated, time: .shortened))
                }
                LabeledContent("Folder") {
                    Button(photo.url.deletingLastPathComponent().lastPathComponent) {
                        NSWorkspace.shared.activateFileViewerSelecting([photo.url])
                    }
                    .buttonStyle(.link)
                    .help(photo.url.deletingLastPathComponent().path)
                }
                LabeledContent("Rating") {
                    if photo.rating > 0 {
                        Text(String(repeating: "★", count: min(photo.rating, 5))).foregroundStyle(.yellow)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
            }
            if let c = photo.caption {
                Section("Caption") { Text(c).textSelection(.enabled) }
            }
            if !photo.keywords.isEmpty {
                Section("Tags") { Text(photo.keywords.joined(separator: ", ")).textSelection(.enabled) }
            }
            if !photo.people.isEmpty {
                Section("People") { Text(photo.people.joined(separator: ", ")) }
            }
            if let d = details {
                rows("Camera", d.camera)
                rows("Exposure", d.exposure)
                rows("File", d.file)
                if !d.location.isEmpty {
                    Section("Location") {
                        ForEach(d.location, id: \.label) { LabeledContent($0.label, value: $0.value) }
                        if let url = d.mapsURL {
                            Button("Open in Maps") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
            }
            if let p = photo.picasa {
                Section("Picasa (.picasa.ini)") {
                    if p.starred { LabeledContent("Star", value: "Yes") }
                    if !p.keywords.isEmpty { LabeledContent("Tags", value: p.keywords.joined(separator: ", ")) }
                    if !p.faces.isEmpty { LabeledContent("Faces", value: p.faces.map(\.name).joined(separator: ", ")) }
                    if !p.albums.isEmpty { LabeledContent("Albums", value: p.albums.joined(separator: ", ")) }
                    if p.rotation != 0 { LabeledContent("Rotation", value: "\(p.rotation * 90)° clockwise") }
                }
            }
            if let s = photo.embedded.sidecar {
                Section("Sidecar") { Text(s.lastPathComponent) }
            }
        }
        .formStyle(.grouped)
        .task(id: photo.url) {
            let url = photo.url
            details = await Task.detached(priority: .userInitiated) { PhotoDetails(url) }.value
        }
    }

    @ViewBuilder
    private func rows(_ title: String, _ rows: [PhotoDetails.Row]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows, id: \.label) { LabeledContent($0.label, value: $0.value).textSelection(.enabled) }
            }
        }
    }
}
