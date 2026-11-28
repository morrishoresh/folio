import AppKit
import SwiftUI

/// Photos opened from Finder (or dropped on the Dock icon), each request in its own viewer window.
@MainActor
enum QuickViewer {
    private static var windows: [QuickViewerWindow] = []

    static func open(_ urls: [URL]) {
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
        guard !files.isEmpty else { return }
        NSApp.activate()
        // Opening the photo a viewer already shows brings that viewer forward.
        if files.count == 1, let w = windows.first(where: { $0.model.current?.path == files[0].path }) {
            w.makeKeyAndOrderFront(nil)
            return
        }
        let w = QuickViewerWindow(opened: files)
        if let last = windows.last { w.setFrameTopLeftPoint(last.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY))) }
        windows.append(w)
        w.makeKeyAndOrderFront(nil)
    }

    fileprivate static func closed(_ w: QuickViewerWindow) {
        windows.removeAll { $0 === w }
    }
}

@MainActor @Observable
final class QuickViewerModel {
    var photos: [Photo]
    var current: URL?

    init(photo: Photo) {
        photos = [photo]
        current = photo.url
    }

    /// Opens the next (+1) or previous (-1) photo; returns false at either end.
    func step(_ delta: Int) -> Bool {
        guard let i = photos.firstIndex(where: { $0.url == current }), photos.indices.contains(i + delta) else { return false }
        current = photos[i + delta].url
        return true
    }

    /// Replaces the list, keeping the open photo.
    func setPhotos(_ new: [Photo]) {
        let path = current?.path
        photos = new.isEmpty ? photos : new
        current = photos.first { $0.url.path == path }?.url ?? photos.first?.url
    }
}

/// Window with no visible title bar, like CameraPeek's; the window buttons fade in and out with the control panel.
final class QuickViewerWindow: NSWindow {
    let model: QuickViewerModel
    private static let minimum = NSSize(width: 560, height: 360)

    init(opened: [URL]) {
        let first = FolderPhotos.photo(opened[0], picasa: Picasa.load(folder: opened[0].deletingLastPathComponent()))
        model = QuickViewerModel(photo: first)
        super.init(contentRect: Self.initialFrame(for: first), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        backgroundColor = .black
        minSize = Self.minimum
        title = first.name

        let host = NSHostingView(rootView: QuickViewerView(
            model: model,
            close: { [weak self] in self?.performClose(nil) },
            showChrome: { [weak self] in self?.setWindowButtonsVisible($0) },
            photoChanged: { [weak self] in self?.title = $0.name }
        ))
        // The window's size is the user's, not the content's.
        host.sizingOptions = []
        contentView = host
        initialFirstResponder = host
        setWindowButtonsVisible(false, animated: false)

        let model = model
        Task { model.setPhotos(await FolderPhotos.load(opened)) }
    }

    override func close() {
        super.close()
        QuickViewer.closed(self)
    }

    private func setWindowButtonsVisible(_ visible: Bool, animated: Bool = true) {
        guard let buttons = standardWindowButton(.closeButton)?.superview else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = animated ? 0.25 : 0
            buttons.animator().alphaValue = visible ? 1 : 0
        }
    }

    /// The photo at up to 75% of the screen, centered, never smaller than the minimum size.
    private static func initialFrame(for photo: Photo) -> NSRect {
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var size = photo.displaySize
        if size.width < 1 || size.height < 1 { size = CGSize(width: 4, height: 3) }
        let scale = min(screen.width * 0.75 / size.width, screen.height * 0.75 / size.height, 1)
        let w = max(minimum.width, (size.width * scale).rounded()), h = max(minimum.height, (size.height * scale).rounded())
        return NSRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h)
    }
}

/// The photos a viewer shows: the opened file and the other images in its folder, or only the opened files when there are several.
enum FolderPhotos {
    static func photo(_ url: URL, picasa: [String: PicasaEntry]?) -> Photo {
        let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .attributeModificationDateKey])
        return Photo(url: url, modified: v?.contentModificationDate ?? .distantPast, changed: v?.attributeModificationDate,
                     embedded: MetadataReader.read(url), picasa: picasa?[url.lastPathComponent.lowercased()])
    }

    static func load(_ opened: [URL]) async -> [Photo] {
        await Task.detached(priority: .userInitiated) {
            let urls = files(opened)
            var picasa: [URL: [String: PicasaEntry]] = [:]
            for folder in Set(urls.map { $0.deletingLastPathComponent() }) { picasa[folder] = Picasa.load(folder: folder) }
            var photos = [Photo?](repeating: nil, count: urls.count)
            photos.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let out = buf
                DispatchQueue.concurrentPerform(iterations: urls.count) { i in
                    out[i] = photo(urls[i], picasa: picasa[urls[i].deletingLastPathComponent()])
                }
            }
            return photos.compactMap { $0 }
        }.value
    }

    /// Sorted by name, as Finder lists them.
    private static func files(_ opened: [URL]) -> [URL] {
        var urls = opened
        if opened.count == 1 {
            let folder = opened[0].deletingLastPathComponent()
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                                      options: [.skipsHiddenFiles])) ?? []
            urls = items.filter {
                ImageTypes.supported.contains($0.pathExtension.lowercased())
                    && (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            }
            if !urls.contains(where: { $0.path == opened[0].path }) { urls.append(opened[0]) }
        }
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

struct QuickViewerView: View {
    @Bindable var model: QuickViewerModel
    let close: () -> Void
    /// Shows or hides the window buttons, together with the control panel.
    let showChrome: (Bool) -> Void
    let photoChanged: (Photo) -> Void

    @AppStorage("quickViewerShowsInfo") private var showInfo = false
    @AppStorage("viewerShowsFaces") private var showFaces = false
    @State private var zoom = ZoomController()
    /// Each slides in while the pointer is near its edge; T and C keep them shown.
    @State private var strip = HoverPanel()
    @State private var controls = HoverPanel()
    @FocusState private var focused: Bool

    private var photos: [Photo] { model.photos }
    private var index: Int { photos.firstIndex { $0.url == model.current } ?? 0 }
    private var photo: Photo { photos[index] }

    var body: some View {
        let _ = zoom.navigate = { [model] in model.step($0) }
        // The panels stay below the title bar (its top safe-area inset): clicks there go to the title bar.
        ZStack {
            PhotoCanvas(photo: photo, previous: neighbor(-1), next: neighbor(1), showFaces: showFaces, zoom: zoom)
                .ignoresSafeArea()
            SideArrows(hoverSide: zoom.hoverSide, canGoBack: index > 0, canGoForward: index < photos.count - 1) { zoom.go($0) }
                .ignoresSafeArea()
            if showInfo {
                InfoOverlay(photo: photo, top: ControlPanel.height + 8)
                    .ignoresSafeArea(edges: .bottom)
            }
            if photos.count > 1 {
                // Always present, so showing and hiding are both a slide and fade (not an insertion/removal).
                Filmstrip(photos: photos, current: $model.current)
                    .offset(y: strip.shown ? 0 : Filmstrip.height)
                    .opacity(strip.shown ? 1 : 0)
                    .allowsHitTesting(strip.shown)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea()
            }
            ControlPanel(photo: photo, position: "\(index + 1) of \(photos.count)", zoom: zoom,
                         canGoBack: index > 0, canGoForward: index < photos.count - 1,
                         stripPinned: strip.isPinned, toggleStrip: { strip.toggle() }, showInfo: $showInfo, showFaces: $showFaces)
                .offset(y: controls.shown ? 0 : -2 * ControlPanel.height)
                .opacity(controls.shown ? 1 : 0)
                .allowsHitTesting(controls.shown)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .animation(.easeInOut(duration: 0.25), value: strip.shown)
        .animation(.easeInOut(duration: 0.25), value: controls.shown)
        .animation(.easeInOut(duration: 0.25), value: showInfo)
        .onChange(of: zoom.pointerNearBottom) { _, near in strip.pointerNear(near) }
        .onChange(of: zoom.pointerNearTop) { _, near in controls.pointerNear(near) }
        .onChange(of: controls.shown) { _, shown in showChrome(shown) }
        .onChange(of: model.current, initial: true) { photoChanged(photo) }
        .task {
            // Show the controls briefly on opening, so they can be found.
            controls.pointerNear(true)
            try? await Task.sleep(for: .seconds(1.5))
            controls.pointerNear(zoom.pointerNearTop)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .focusedValue(\.viewerZoom, zoom)
        .onAppear { focused = true }
        // Arrows pan while zoomed in, and change photo otherwise.
        .onKeyPress(.leftArrow) { zoom.isZoomed ? pan(-0.15, 0) : go(-1) }
        .onKeyPress(.rightArrow) { zoom.isZoomed ? pan(0.15, 0) : go(1) }
        .onKeyPress(.upArrow) { zoom.isZoomed ? pan(0, -0.15) : .ignored }
        .onKeyPress(.downArrow) { zoom.isZoomed ? pan(0, 0.15) : .ignored }
        .onKeyPress(.escape) {
            if zoom.isZoomed { zoom.fit() } else { close() }
            return .handled
        }
        .onKeyPress(characters: .init(charactersIn: "iIfFtTcC+=-01")) { press in
            switch press.characters.lowercased() {
            case "i": showInfo.toggle()
            case "f": showFaces.toggle()
            case "t": strip.toggle()
            case "c": controls.toggle()
            case "+", "=": zoom.zoomIn()
            case "-": zoom.zoomOut()
            case "0": zoom.fit()
            case "1": zoom.actualSize()
            default: return .ignored
            }
            return .handled
        }
    }

    private func neighbor(_ delta: Int) -> Photo? {
        photos.indices.contains(index + delta) ? photos[index + delta] : nil
    }

    private func go(_ delta: Int) -> KeyPress.Result {
        if photos.indices.contains(index + delta) { zoom.go(delta) }
        return .handled
    }

    private func pan(_ x: CGFloat, _ y: CGFloat) -> KeyPress.Result {
        zoom.pan(x: x, y: y)
        return .handled
    }
}

/// The quick viewer's controls, in a HUD panel over the top of the photo styled like the thumbnail strip.
private struct ControlPanel: View {
    let photo: Photo
    let position: String
    let zoom: ZoomController
    let canGoBack: Bool
    let canGoForward: Bool
    let stripPinned: Bool
    let toggleStrip: () -> Void
    @Binding var showInfo: Bool
    @Binding var showFaces: Bool

    static let margin: CGFloat = 4
    /// Panel plus its gap to the title bar.
    static let height: CGFloat = 44 + margin

    var body: some View {
        HStack(spacing: 2) {
            HUDButton(symbol: "chevron.left", help: "Previous photo (←)") { zoom.go(-1) }.disabled(!canGoBack)
            HUDButton(symbol: "chevron.right", help: "Next photo (→)") { zoom.go(1) }.disabled(!canGoForward)
            separator
            HUDButton(symbol: "minus.magnifyingglass", help: "Zoom out (−)") { zoom.zoomOut() }
            Button { zoom.fit() } label: {
                Text("\(zoom.percent)%").monospacedDigit().frame(minWidth: 44)
            }
            .buttonStyle(HUDButtonStyle())
            .help("Fit to window (0); actual size is 1")
            HUDButton(symbol: "plus.magnifyingglass", help: "Zoom in (+)") { zoom.zoomIn() }
            separator
            VStack(spacing: 0) {
                Text(photo.name).font(.system(size: 13, weight: .medium))
                Text(position).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(minWidth: 60, maxWidth: 280)
            .padding(.horizontal, 6)
            .help(photo.url.path)
            separator
            HUDButton(symbol: "rectangle.bottomthird.inset.filled", help: "Keep the thumbnails shown (T)", isOn: stripPinned,
                      action: toggleStrip)
            HUDButton(symbol: "person.crop.square", help: "Show face names (F)", isOn: showFaces) { showFaces.toggle() }
            HUDButton(symbol: "info.circle", help: "Show info (I)", isOn: showInfo) { showInfo.toggle() }
            HUDButton(symbol: "folder", help: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([photo.url]) }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
        .environment(\.colorScheme, .dark)
        .padding(.top, Self.margin)
        .padding(.horizontal, Filmstrip.margin)
    }

    private var separator: some View {
        Divider().frame(height: 22).padding(.horizontal, 4)
    }
}

private struct HUDButton: View {
    let symbol: String
    let help: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 30)
        }
        .buttonStyle(HUDButtonStyle(isOn: isOn))
        .help(help)
    }
}

private struct HUDButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        HUDButtonBody(configuration: configuration, isOn: isOn)
    }
}

private struct HUDButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isOn: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .foregroundStyle(.primary)
            .frame(height: 30)
            .padding(.horizontal, 2)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(fill)))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.35)
            .onHover { hovering = $0 }
    }

    private var fill: Double {
        guard isEnabled else { return 0 }
        if configuration.isPressed { return 0.28 }
        return (isOn ? 0.2 : 0) + (hovering ? 0.1 : 0)
    }
}
