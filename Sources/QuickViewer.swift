import AppKit
import SwiftUI

/// Photos opened from Finder, all in one viewer window: opening more while it is open shows them in it.
@MainActor
enum QuickViewer {
    private static var window: QuickViewerWindow?

    static func open(_ urls: [URL]) {
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
        guard !files.isEmpty else { return }
        Backdrop.install()
        activate()
        if let w = window {
            w.show(files)
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
            return
        }
        let w = QuickViewerWindow(opened: files)
        window = w
        Task { await w.present() }
    }

    /// Folio Viewer has no Dock icon (LSUIElement), so it is not activated when Finder opens a photo,
    /// and `NSApp.activate()` only asks the active app to yield, which Finder does not.
    static func activate() {
        NSApp.activate(ignoringOtherApps: true)
    }

    fileprivate static func closed(_ w: QuickViewerWindow) {
        if window === w { window = nil }
    }
}

/// The backdrop's look, set in the viewer's settings and kept across launches.
@MainActor @Observable
final class BackdropStyle {
    static let shared = BackdropStyle()

    /// How much of the desktop shows through the black tint: 0 opaque, 1 no tint.
    var transparency: Double { didSet { changed() } }
    /// Blur radius of the desktop and windows behind, in points.
    var blur: Double { didSet { changed() } }

    static let maxBlur: Double = 40
    private static let defaults: [String: Double] = ["backdropTransparency": 0.7, "backdropBlur": 0]

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: Self.defaults)
        transparency = d.double(forKey: "backdropTransparency")
        blur = d.double(forKey: "backdropBlur")
    }

    var isDefault: Bool {
        transparency == Self.defaults["backdropTransparency"] && blur == Self.defaults["backdropBlur"]
    }

    func reset() {
        transparency = Self.defaults["backdropTransparency"]!
        blur = Self.defaults["backdropBlur"]!
    }

    private func changed() {
        let d = UserDefaults.standard
        d.set(transparency, forKey: "backdropTransparency")
        d.set(blur, forKey: "backdropBlur")
        Backdrop.restyle()
    }
}

/// Covers the desktop and other windows on every screen while a viewer is the main window, as if seen
/// through a sheet of tinted glass: a tint (`BackdropStyle`), optionally blurred, with a faint reflection across it.
/// Click-through, so clicking another window or the desktop switches to it (and the backdrop fades out).
@MainActor
private enum Backdrop {
    private static var windows: [NSWindow] = []
    private static var installed = false
    private static var pending = false
    private static var visible = false

    static func install() {
        guard !installed else { return }
        installed = true
        // Main, not key: the settings popover takes key status while the viewer stays main.
        let names: [Notification.Name] = [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
                                          NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification,
                                          NSApplication.didResignActiveNotification, NSApplication.didBecomeActiveNotification,
                                          NSApplication.didChangeScreenParametersNotification]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { scheduleUpdate() }
            }
        }
        // A click on the desktop can go to Finder without activating it, leaving the viewer active
        // and the backdrop up. A click any other app receives therefore activates that app.
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { _ in
            MainActor.assumeIsolated { activateClickedApp() }
        }
    }

    /// Activates the app owning the frontmost window under the pointer. `NSApp.deactivate()` does not:
    /// the viewer stays active.
    private static func activateClickedApp() {
        guard NSApp.isActive,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return }
        // Window bounds have their origin at the top left of the primary screen.
        let mouse = NSEvent.mouseLocation
        let point = CGPoint(x: mouse.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - mouse.y)
        let me = ProcessInfo.processInfo.processIdentifier
        let backdrop = Set(windows.map(\.windowNumber))
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  (info[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(point) else { continue }
            if pid == me {
                // The monitor also sees some clicks on the viewer's own windows.
                if let number = info[kCGWindowNumber as String] as? Int, backdrop.contains(number) { continue }
                return
            }
            // Not an app: the cursor and other Window Server windows.
            guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
            NSApp.yieldActivation(to: app)
            app.activate(from: .current, options: [])
            return
        }
    }

    /// Coalesced, so moving main status between two viewers does not flash the backdrop out and in.
    private static func scheduleUpdate() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async {
            pending = false
            update()
        }
    }

    private static func update() {
        guard NSApp.isActive, let viewer = NSApp.mainWindow as? QuickViewerWindow, viewer.isVisible,
              !viewer.styleMask.contains(.fullScreen) else {
            fadeOut()
            return
        }
        let screens = NSScreen.screens
        while windows.count < screens.count { windows.append(makeWindow()) }
        for (w, screen) in zip(windows, screens) {
            w.setFrame(screen.frame, display: false)
            w.order(.below, relativeTo: viewer.windowNumber)
        }
        for w in windows.dropFirst(screens.count) { w.orderOut(nil) }
        visible = true
        restyle()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            for w in windows { w.animator().alphaValue = 1 }
        }
    }

    /// Ordered out once faded, so the blur (which window alpha does not fade) does not stay behind.
    private static func fadeOut() {
        guard visible else { return }
        visible = false
        for w in windows { setBlur(0, of: w) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            for w in windows { w.animator().alphaValue = 0 }
        }, completionHandler: {
            MainActor.assumeIsolated {
                guard !visible else { return }
                for w in windows { w.orderOut(nil) }
            }
        })
    }

    /// Applies the current `BackdropStyle`.
    static func restyle() {
        let style = BackdropStyle.shared
        let tint = NSColor(white: 0, alpha: 1 - style.transparency).cgColor
        for w in windows {
            w.contentView?.layer?.backgroundColor = tint
            if visible { setBlur(style.blur, of: w) }
        }
    }

    private typealias SetBlur = @convention(c) (Int32, Int, Int32) -> Int32
    private typealias Connection = @convention(c) () -> Int32
    /// Private CoreGraphics calls that blur what is behind a window (none in the public API take a radius).
    private static let blurFunctions: (SetBlur, Connection)? = {
        guard let set = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSSetWindowBackgroundBlurRadius"),
              let conn = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSDefaultConnectionForThread") else { return nil }
        return (unsafeBitCast(set, to: SetBlur.self), unsafeBitCast(conn, to: Connection.self))
    }()

    private static func setBlur(_ radius: Double, of w: NSWindow) {
        guard let (set, conn) = blurFunctions, w.windowNumber > 0 else { return }
        _ = set(conn(), w.windowNumber, Int32(radius.rounded()))
    }

    private static func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.hasShadow = false
        w.backgroundColor = .clear
        let glass = NSView()
        glass.wantsLayer = true
        // Reflection: a soft diagonal sheen, brightest at the top left, plus a fainter band lower down.
        let sheen = CAGradientLayer()
        sheen.startPoint = CGPoint(x: 0, y: 1)
        sheen.endPoint = CGPoint(x: 1, y: 0)
        sheen.colors = [0.07, 0.02, 0, 0, 0.035, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
        sheen.locations = [0, 0.3, 0.45, 0.6, 0.72, 0.85]
        sheen.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        glass.layer?.addSublayer(sheen)
        w.contentView = glass
        sheen.frame = glass.bounds
        w.ignoresMouseEvents = true
        w.isExcludedFromWindowsMenu = true
        w.alphaValue = 0
        w.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        return w
    }
}

@MainActor @Observable
final class QuickViewerModel {
    var photos: [Photo]
    var current: URL?
    /// Set from entering full screen until leaving it.
    var isFullScreen = false

    init(opened: [URL], first: Photo) {
        photos = [first]
        current = first.url
        open(opened, first: first)
    }

    /// Opens the next (+1) or previous (-1) photo; returns false at either end.
    func step(_ delta: Int) -> Bool {
        guard let i = photos.firstIndex(where: { $0.url == current }), photos.indices.contains(i + delta) else { return false }
        current = photos[i + delta].url
        return true
    }

    /// Shows `first` at once, then the photos `FolderPhotos.load` finds for `opened`
    /// (unless something else was opened meanwhile).
    func open(_ opened: [URL], first: Photo) {
        photos = [first]
        current = first.url
        loads += 1
        let load = loads
        Task {
            let found = await FolderPhotos.load(opened)
            if load == loads { setPhotos(found) }
        }
    }

    @ObservationIgnored private var loads = 0

    /// Replaces the list, keeping the open photo.
    func setPhotos(_ new: [Photo]) {
        let path = current?.path
        photos = new.isEmpty ? photos : new
        current = photos.first { $0.url.path == path }?.url ?? photos.first?.url
    }
}

/// Window without a title bar, so its corners are square. The window buttons are in the control panel,
/// which also moves the window when dragged.
final class QuickViewerWindow: NSWindow, NSWindowDelegate {
    let model: QuickViewerModel
    /// Room for the control panel with the photo name at its narrowest, and for the thumbnail strip below it.
    private static let minimum = NSSize(width: ControlPanel.minWidth, height: (ControlPanel.height + Filmstrip.height + 40).rounded())

    init(opened: [URL]) {
        let first = FolderPhotos.photo(opened[0], picasa: Picasa.load(folder: opened[0].deletingLastPathComponent()))
        model = QuickViewerModel(opened: opened, first: first)
        super.init(contentRect: Self.initialFrame(for: first), styleMask: [.borderless, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        hasShadow = true
        collectionBehavior = [.fullScreenPrimary]
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        delegate = self
        backgroundColor = .black
        minSize = Self.minimum
        title = first.name

        let host = NSHostingView(rootView: QuickViewerView(
            model: model,
            window: WindowActions(close: { [weak self] in self?.performClose(nil) },
                                  minimize: { [weak self] in self?.performMiniaturize(nil) },
                                  toggleFullScreen: { [weak self] in self?.toggleFullScreen(nil) }),
            photoChanged: { [weak self] in self?.photoChanged($0) }
        ))
        // The window's size is the user's, not the content's.
        host.sizingOptions = []
        contentView = host
        initialFirstResponder = host

        sizedFor = first.url
        NotificationCenter.default.addObserver(self, selector: #selector(didEndLiveResize),
                                               name: NSWindow.didEndLiveResizeNotification, object: self)
    }

    /// Shows newly opened photos in this window: a photo already in its list is switched to,
    /// anything else replaces the list.
    func show(_ opened: [URL]) {
        if opened.count == 1, let p = model.photos.first(where: { $0.url.path == opened[0].path }) {
            model.current = p.url
            return
        }
        model.open(opened, first: FolderPhotos.photo(opened[0], picasa: Picasa.load(folder: opened[0].deletingLastPathComponent())))
    }

    // Borderless windows cannot become key, and have no buttons for ⌘W and ⌘M to press.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func performClose(_ sender: Any?) { close() }
    override func performMiniaturize(_ sender: Any?) { miniaturize(sender) }

    /// The photo the window is sized for.
    private var sizedFor: URL?
    /// The user's resizing, relative to the size `fittedSize` gives.
    private var sizeFactor: CGFloat = 1

    private func photoChanged(_ photo: Photo) {
        title = photo.name
        guard photo.url != sizedFor else { return }
        sizedFor = photo.url
        guard isVisible, !styleMask.contains(.fullScreen) else { return }
        // Same center, new size, kept on the screen.
        let size = Self.fittedSize(for: photo, on: screen, factor: sizeFactor)
        let target = constrainFrameRect(NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                               width: size.width, height: size.height), to: screen)
        animatingFrame += 1
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in self?.animatingFrame -= 1 })
    }

    /// Frame animations running. AppKit runs them as live resizes too, but they are not the user's.
    private var animatingFrame = 0

    /// The frame when the current resize began.
    private var resizeStart: NSRect = .zero

    func windowWillStartLiveResize(_ notification: Notification) { resizeStart = frame }

    /// Borderless windows ignore `minSize` when resized by hand, so the size is set here (see `shapedSize`).
    /// Not `setFrame(_:display:)`: overriding it makes the animated resize on switching photos loop through
    /// SwiftUI's constraint updates until AppKit throws.
    func windowWillResize(_ sender: NSWindow, to proposed: NSSize) -> NSSize {
        guard animatingFrame == 0, resizeStart.width > 0, resizeStart.height > 0 else { return proposed }
        let shape = Self.shape(of: model.photos.first { $0.url == sizedFor })
        // Whichever side the drag has changed more since it began sets the scale.
        let dw = abs(proposed.width - resizeStart.width) / resizeStart.width
        let dh = abs(proposed.height - resizeStart.height) / resizeStart.height
        let scale = dw >= dh ? proposed.width / shape.width : proposed.height / shape.height
        return Self.shapedSize(shape, scale: scale, on: screen)
    }

    /// Resizing by hand sets how much larger or smaller than the default every photo is shown.
    @objc private func didEndLiveResize() {
        guard let photo = model.photos.first(where: { $0.url == sizedFor }) else { return }
        let base = Self.fittedSize(for: photo, on: screen, factor: 1)
        sizeFactor = max(frame.width / base.width, frame.height / base.height)
    }

    func windowWillEnterFullScreen(_ notification: Notification) { model.isFullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { model.isFullScreen = false }

    /// In full screen the menu bar never shows, so nothing covers the top of the photo.
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = [])
        -> NSApplication.PresentationOptions {
        [.fullScreen, .hideDock, .hideMenuBar]
    }

    override func close() {
        super.close()
        QuickViewer.closed(self)
    }

    /// Shows the window once the photo is decoded, growing from 92% while fading in.
    func present() async {
        let p = model.photos[0]
        _ = await ImageLoader.shared.image(p.url, maxPixel: PhotoCanvas.screenPixels, rotation: p.rotation)
        let target = frame
        alphaValue = 0
        setFrame(target.insetBy(dx: target.width * 0.04, dy: target.height * 0.04), display: false)
        QuickViewer.activate()
        makeKeyAndOrderFront(nil)
        animatingFrame += 1
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(target, display: true)
            animator().alphaValue = 1
        }, completionHandler: { [weak self] in self?.animatingFrame -= 1 })
    }

    /// The photo at up to 75% of the screen, centered on the whole screen (not the area left by the
    /// menu bar and Dock), moved only as far as needed to stay clear of them; never smaller than the minimum size.
    private static func initialFrame(for photo: Photo) -> NSRect {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let full = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = screen?.visibleFrame ?? full
        let size = fittedSize(for: photo, on: screen, factor: 1)
        let x = min(max(full.midX - size.width / 2, visible.minX), visible.maxX - size.width)
        let y = min(max(full.midY - size.height / 2, visible.minY), visible.maxY - size.height)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The photo's shape at up to 75% of the screen, whatever its pixel size, times `factor`.
    private static func fittedSize(for photo: Photo, on screen: NSScreen?, factor: CGFloat) -> NSSize {
        let shape = shape(of: photo)
        let visible = visibleSize(of: screen)
        let scale = min(visible.width * 0.75 / shape.width, visible.height * 0.75 / shape.height) * factor
        return shapedSize(shape, scale: scale, on: screen)
    }

    private static func shape(of photo: Photo?) -> CGSize {
        let size = photo?.displaySize ?? .zero
        return size.width < 1 || size.height < 1 ? CGSize(width: 4, height: 3) : size
    }

    private static func visibleSize(of screen: NSScreen?) -> NSSize {
        (screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
    }

    /// `shape` times `scale`, within the screen and never below the minimum size, so switching photos and
    /// resizing by hand give the same window. Only a shape whose minimum does not fit on the screen is given up,
    /// by limiting the side that is too long.
    private static func shapedSize(_ shape: CGSize, scale: CGFloat, on screen: NSScreen?) -> NSSize {
        let visible = visibleSize(of: screen)
        // At most the screen, at least the minimum size; when both cannot hold, the minimum wins.
        var scale = min(scale, visible.width / shape.width, visible.height / shape.height)
        scale = max(scale, minimum.width / shape.width, minimum.height / shape.height)
        return NSSize(width: min(max(minimum.width, visible.width), (shape.width * scale).rounded()),
                      height: min(max(minimum.height, visible.height), (shape.height * scale).rounded()))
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

struct WindowActions {
    let close: () -> Void
    let minimize: () -> Void
    let toggleFullScreen: () -> Void
}

struct QuickViewerView: View {
    @Bindable var model: QuickViewerModel
    let window: WindowActions
    let photoChanged: (Photo) -> Void

    @AppStorage("quickViewerShowsInfo") private var showInfo = false
    @State private var zoom = ZoomController()
    /// Each slides in while the pointer is near its edge; T and C keep them shown.
    @State private var strip = HoverPanel()
    @State private var controls = HoverPanel()
    @State private var showSettings = false
    @FocusState private var focused: Bool

    private var photos: [Photo] { model.photos }
    private var index: Int { photos.firstIndex { $0.url == model.current } ?? 0 }
    private var photo: Photo { photos[index] }

    var body: some View {
        let _ = zoom.navigate = { [model] in model.step($0) }
        // A full-screen window cannot be moved, so the top of the photo pans and swipes like the rest.
        let _ = zoom.windowDragZone = model.isFullScreen ? 0 : ZoomController.topRevealZone
        ZStack {
            PhotoCanvas(photo: photo, previous: neighbor(-1), next: neighbor(1), zoom: zoom)
            SideArrows(hoverSide: zoom.hoverSide, canGoBack: index > 0, canGoForward: index < photos.count - 1) { zoom.go($0) }
            InfoOverlay(photo: photo, top: ControlPanel.height + 8, shown: showInfo)
            if photos.count > 1 {
                // Always present, so showing and hiding are both a slide and fade (not an insertion/removal).
                Filmstrip(photos: photos, current: $model.current)
                    .offset(y: strip.shown ? 0 : Filmstrip.height)
                    .opacity(strip.shown ? 1 : 0)
                    .allowsHitTesting(strip.shown)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            ControlPanel(window: window, photo: photo, position: "\(index + 1) of \(photos.count)", zoom: zoom,
                         canGoBack: index > 0, canGoForward: index < photos.count - 1,
                         stripPinned: strip.isPinned, toggleStrip: { strip.toggle() }, showInfo: $showInfo,
                         showSettings: $showSettings)
                .offset(y: controls.shown ? 0 : -2 * ControlPanel.height)
                .opacity(controls.shown ? 1 : 0)
                .allowsHitTesting(controls.shown)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.25), value: strip.shown)
        .animation(.easeInOut(duration: 0.25), value: controls.shown)
        .animation(.easeInOut(duration: 0.25), value: showInfo)
        .onChange(of: zoom.pointerNearBottom) { _, near in strip.pointerNear(near) }
        // The panel stays while its settings popover is open (the pointer is then over the popover).
        .onChange(of: zoom.pointerNearTop) { _, near in controls.pointerNear(near || showSettings) }
        .onChange(of: showSettings) { _, open in controls.pointerNear(open || zoom.pointerNearTop) }
        .onChange(of: model.current, initial: true) { photoChanged(photo) }
        .task {
            // Show the controls briefly on opening, so they can be found.
            controls.pointerNear(true)
            try? await Task.sleep(for: .seconds(1.5))
            controls.pointerNear(zoom.pointerNearTop || showSettings)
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
            if zoom.isZoomed { zoom.fit() } else { window.close() }
            return .handled
        }
        .onKeyPress(characters: .init(charactersIn: "iItTcC+=-01")) { press in
            switch press.characters.lowercased() {
            case "i": showInfo.toggle()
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
    let window: WindowActions
    let photo: Photo
    let position: String
    let zoom: ZoomController
    let canGoBack: Bool
    let canGoForward: Bool
    let stripPinned: Bool
    let toggleStrip: () -> Void
    @Binding var showInfo: Bool
    @Binding var showSettings: Bool

    static let margin: CGFloat = 10
    /// Panel plus its gap to the top edge.
    static let height: CGFloat = 44 + margin
    /// Every button at full size and the name at its minimum width, plus the gaps to the window's sides.
    static let minWidth: CGFloat = 726

    var body: some View {
        HStack(spacing: 2) {
            WindowButtons(actions: window)
            separator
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
            HUDButton(symbol: "info.circle", help: "Show info (I)", isOn: showInfo) { showInfo.toggle() }
            separator
            HUDButton(symbol: "folder", help: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([photo.url]) }
            OpenWithButton(file: photo.url)
            HUDButton(symbol: "gearshape", help: "Settings", isOn: showSettings) { showSettings.toggle() }
                .popover(isPresented: $showSettings, arrowEdge: .bottom) { ViewerSettings(file: photo.url) }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .background(WindowDragArea())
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

/// Opens the photo in the app chosen in settings (named on the button); the chevron lists every app that opens it.
private struct OpenWithButton: View {
    let file: URL
    @AppStorage(OpenWith.defaultsKey) private var preferredID = ""
    @State private var anchor = MenuAnchor()

    var body: some View {
        let app = OpenWith.preferred(preferredID)
        HStack(spacing: 0) {
            Button { if let app { OpenWith.open(file, in: app) } } label: {
                HStack(spacing: 5) {
                    if let app { Image(nsImage: app.icon) }
                    Text(app?.name ?? "Open With").font(.system(size: 12, weight: .medium))
                        .lineLimit(1).truncationMode(.tail)
                        // As wide as the name, up to 90 pt.
                        .frame(maxWidth: 90).fixedSize()
                }
                .padding(.horizontal, 4)
            }
            .buttonStyle(HUDButtonStyle())
            .help(app.map { "Open in \($0.name)" } ?? "")
            .disabled(app == nil)
            Button { showMenu(app) } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).frame(width: 16)
            }
            .buttonStyle(HUDButtonStyle())
            .help("Open in another app")
        }
        .background(MenuAnchorView(anchor: anchor))
    }

    private func showMenu(_ preferred: OpenWith.App?) {
        let menu = NSMenu()
        let apps = OpenWith.apps(for: file)
        for app in apps {
            let item = ActionMenuItem(app.name, image: app.icon) { OpenWith.open(file, in: app) }
            item.state = app.id == preferred?.id ? .on : .off
            menu.addItem(item)
        }
        if apps.isEmpty {
            let item = NSMenuItem(title: "No apps open this file", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        anchor.popUp(menu)
    }
}

/// The backdrop's look, applied as the sliders move, and the Open button's app.
private struct ViewerSettings: View {
    let file: URL
    @Bindable private var style = BackdropStyle.shared
    @AppStorage(OpenWith.defaultsKey) private var preferredID = ""
    @State private var apps: [OpenWith.App] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Background").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                row("Transparency", $style.transparency, in: 0...1, value: "\(Int((style.transparency * 100).rounded()))%")
                row("Blur", $style.blur, in: 0...BackdropStyle.maxBlur, value: "\(Int(style.blur.rounded())) pt")
            }
            HStack {
                Spacer()
                Button("Reset") { style.reset() }.disabled(style.isDefault)
            }
            Divider()
            Text("Open With").font(.headline)
            Picker("Default app", selection: selectedApp) {
                ForEach(apps) { app in
                    Label { Text(app.name) } icon: { Image(nsImage: app.icon) }.tag(app.id)
                }
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { apps = appList }
    }

    /// The chosen app (Preview until one is chosen).
    private var selectedApp: Binding<String> {
        Binding(get: { OpenWith.preferred(preferredID)?.id ?? "" }, set: { preferredID = $0 })
    }

    /// The apps that open the shown photo, plus the chosen one if it does not.
    private var appList: [OpenWith.App] {
        var list = OpenWith.apps(for: file)
        if let chosen = OpenWith.preferred(preferredID), !list.contains(where: { $0.id == chosen.id }) {
            list.append(chosen)
            list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return list
    }

    private func row(_ label: String, _ binding: Binding<Double>, in range: ClosedRange<Double>, value: String) -> some View {
        GridRow {
            Text(label)
            Slider(value: binding, in: range)
            Text(value).monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
        }
    }
}

/// Close, minimize and full screen, drawn like the standard window buttons (symbols appear on hover).
private struct WindowButtons: View {
    let actions: WindowActions
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            light(Color(red: 1, green: 0.37, blue: 0.34), "xmark", "Close (⌘W)", actions.close)
            light(Color(red: 1, green: 0.74, blue: 0.18), "minus", "Minimize (⌘M)", actions.minimize)
            light(Color(red: 0.16, green: 0.79, blue: 0.25), "arrow.up.left.and.arrow.down.right", "Full screen (⌃⌘F)",
                  actions.toggleFullScreen)
        }
        .padding(.horizontal, 6)
        .frame(height: 30)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private func light(_ color: Color, _ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 12, height: 12)
                .overlay {
                    if hovering {
                        Image(systemName: symbol).font(.system(size: 7, weight: .bold)).foregroundStyle(.black.opacity(0.6))
                    }
                }
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Moves the window when dragged; placed behind the control panel's buttons.
private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ v: DragView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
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
