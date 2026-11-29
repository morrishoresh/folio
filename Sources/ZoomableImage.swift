import AppKit
import Observation
import SwiftUI

/// Commands and state shared between the photo viewer, its toolbar/menus and the AppKit zoom view.
@MainActor @Observable
final class ZoomController {
    @ObservationIgnored weak var view: ZoomScrollView?
    /// True when magnified beyond fitting the window.
    private(set) var isZoomed = false
    /// Magnification relative to the image's actual pixels.
    private(set) var percent = 100
    /// The photo whose current magnification needs more pixels than its loaded image has.
    private(set) var fullResolutionFor: URL?
    /// The pointer is over the photo, within `revealZone` of its bottom edge.
    private(set) var pointerNearBottom = false
    /// Covers the thumbnail panel (about 180 pt including its gap to the edge).
    static let revealZone: CGFloat = 190
    /// The pointer is over the photo, within `topRevealZone` of its top edge.
    private(set) var pointerNearTop = false
    /// Covers the quick viewer's title bar and the control panel below it.
    static let topRevealZone: CGFloat = 100
    /// Dragging within this distance of the top edge moves the window instead of panning or swiping (0: off).
    @ObservationIgnored var windowDragZone: CGFloat = 0

    /// The pointer is near the left (-1) or right (1) edge, in the middle band of the photo; 0 otherwise.
    private(set) var hoverSide = 0
    static let sideZone: CGFloat = 110

    fileprivate func setPointerNearBottom(_ near: Bool) {
        if pointerNearBottom != near { pointerNearBottom = near }
    }

    fileprivate func setPointerNearTop(_ near: Bool) {
        if pointerNearTop != near { pointerNearTop = near }
    }

    fileprivate func setHoverSide(_ side: Int) {
        if hoverSide != side { hoverSide = side }
    }

    /// Animated move to the next (+1) or previous (-1) photo: the neighbor slides in.
    func go(_ delta: Int) {
        if let view { view.slide(delta) } else { _ = navigate?(delta) }
    }

    func zoomIn() { view?.zoom(by: 1.25) }
    func zoomOut() { view?.zoom(by: 1 / 1.25) }
    func fit() { view?.fitToWindow(animated: true) }
    func actualSize() { view?.setZoom(1, at: nil, animated: true) }
    func pan(x: CGFloat, y: CGFloat) { view?.pan(byFraction: CGSize(width: x, height: y)) }
    /// Opens the next (+1) or previous (-1) photo; returns false at either end. Set by the viewer.
    @ObservationIgnored var navigate: ((Int) -> Bool)?

    fileprivate func update(isZoomed: Bool, percent: Int, needsMorePixelsFor photo: URL?) {
        if self.isZoomed != isZoomed { self.isZoomed = isZoomed }
        if self.percent != percent { self.percent = percent }
        if let photo, fullResolutionFor != photo { fullResolutionFor = photo }
    }
}

struct ViewerZoomKey: FocusedValueKey {
    typealias Value = ZoomController
}

extension FocusedValues {
    var viewerZoom: ZoomController? {
        get { self[ViewerZoomKey.self] }
        set { self[ViewerZoomKey.self] = newValue }
    }
}

/// The photo in a zoomable, pannable AppKit scroll view.
/// Zoom commands in the View menu, active while a photo is open.
struct ViewerCommands: Commands {
    @FocusedValue(\.viewerZoom) private var zoom

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Divider()
            Button("Zoom In") { zoom?.zoomIn() }
                .keyboardShortcut("+")
                .disabled(zoom == nil)
            Button("Zoom Out") { zoom?.zoomOut() }
                .keyboardShortcut("-")
                .disabled(zoom == nil)
            Button("Zoom to Fit") { zoom?.fit() }
                .keyboardShortcut("0")
                .disabled(zoom == nil)
            Button("Actual Size") { zoom?.actualSize() }
                .keyboardShortcut("1")
                .disabled(zoom == nil)
            Divider()
        }
    }
}

struct ZoomableImage: NSViewRepresentable {
    let photoID: URL
    let image: CGImage?
    /// Size of the full-resolution image as displayed (after orientation and Picasa rotation), in pixels.
    let pixelSize: CGSize
    let faces: [Face]
    /// Screen-sized images of the previous and next photos, shown beside this one while dragging or sliding.
    let previous: NeighborImage?
    let next: NeighborImage?
    let controller: ZoomController

    func makeNSView(context: Context) -> ZoomScrollView {
        let v = ZoomScrollView()
        v.controller = controller
        controller.view = v
        return v
    }

    func updateNSView(_ v: ZoomScrollView, context: Context) {
        v.controller = controller
        controller.view = v
        v.show(photoID: photoID, image: image, pixelSize: pixelSize, faces: faces, previous: previous, next: next)
    }
}

struct NeighborImage {
    let id: URL
    let image: CGImage?
}

/// Keeps the image centered when it is smaller than the window.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let doc = documentView else { return r }
        if r.width > doc.frame.width { r.origin.x = (doc.frame.width - r.width) / 2 }
        if r.height > doc.frame.height { r.origin.y = (doc.frame.height - r.height) / 2 }
        return r
    }
}

final class ZoomScrollView: NSScrollView {
    weak var controller: ZoomController?
    private let canvas = ImageCanvas()
    private var photoID: URL?
    private var loadedPixels: CGFloat = 0
    /// While true, window resizes keep the image fitted. Scroll bars are hidden then: there is nothing
    /// to scroll, and a rounding-error scroll bar would otherwise shrink the space the image is fitted into.
    private var fitMode = true {
        didSet {
            guard fitMode != oldValue else { return }
            hasHorizontalScroller = !fitMode
            hasVerticalScroller = !fitMode
        }
    }

    init() {
        super.init(frame: .zero)
        contentView = CenteringClipView()
        documentView = canvas
        drawsBackground = true
        backgroundColor = .black
        hasHorizontalScroller = false
        hasVerticalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        allowsMagnification = true
        usesPredominantAxisScrolling = false
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewChanged), name: NSView.boundsDidChangeNotification,
                                               object: contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(viewChanged), name: NSScrollView.didEndLiveMagnifyNotification,
                                               object: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    // The pointer position is tracked here, in AppKit: SwiftUI hover does not see the pointer over this view.
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let p = convert(event.locationInWindow, from: nil)
        let fromBottom = isFlipped ? bounds.height - p.y : p.y
        controller?.setPointerNearBottom(fromBottom < ZoomController.revealZone)
        controller?.setPointerNearTop(bounds.height - fromBottom < ZoomController.topRevealZone)
        // Arrows appear near the left and right edges, in the middle half of the height.
        let middle = fromBottom > bounds.height * 0.25 && fromBottom < bounds.height * 0.75
        let zone = ZoomController.sideZone
        controller?.setHoverSide(!middle ? 0 : p.x < zone ? -1 : p.x > bounds.width - zone ? 1 : 0)
    }

    /// The event is within the controller's `windowDragZone` of the top edge.
    func isInWindowDragZone(_ event: NSEvent) -> Bool {
        guard let zone = controller?.windowDragZone, zone > 0 else { return false }
        let p = convert(event.locationInWindow, from: nil)
        return (isFlipped ? p.y : bounds.height - p.y) < zone
    }

    // Clicks on the background around a fitted image land here, not on the canvas.
    override func mouseDown(with event: NSEvent) {
        if isInWindowDragZone(event) { window?.performDrag(with: event) } else { super.mouseDown(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        controller?.setPointerNearBottom(false)
        controller?.setPointerNearTop(false)
        controller?.setHoverSide(0)
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    /// Physical panel pixels per point. On a scaled ("looks like") resolution this differs from the backing
    /// scale: a 4K panel at "looks like 3008×1692" renders at 2× and shrinks to 3840 pixels, 1.277 per point.
    private var physicalScale: CGFloat {
        guard let screen = window?.screen ?? NSScreen.main else { return scale }
        return Self.physicalPixelsPerPoint(screen)
    }

    static func physicalPixelsPerPoint(_ screen: NSScreen) -> CGFloat {
        let nativeFlag: UInt32 = 0x0200_0000   // kDisplayModeNativeFlag (IOKit/graphics/IOGraphicsTypes.h)
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let modes = CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary)
                as? [CGDisplayMode],
              let native = modes.first(where: { $0.ioFlags & nativeFlag != 0 }), screen.frame.width > 0
        else { return screen.backingScaleFactor }
        return CGFloat(native.pixelWidth) / screen.frame.width
    }

    /// Size of the full-resolution image as displayed, in pixels.
    private var pixelSize = CGSize(width: 1, height: 1)

    /// One document point per physical screen pixel's worth of image at magnification 1,
    /// so 100% (Actual Size) shows one image pixel per pixel of the panel.
    private func sizeCanvas() {
        let p = physicalScale
        canvas.frame = NSRect(x: 0, y: 0, width: pixelSize.width / p, height: pixelSize.height / p)
    }

    // The window moved to a display with a different pixel density.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rescaleForScreen()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(rescaleForScreen),
                                                   name: NSWindow.didChangeScreenNotification, object: window)
        }
        rescaleForScreen()
    }

    @objc private func rescaleForScreen() {
        guard photoID != nil else { return }
        let old = canvas.frame.width
        sizeCanvas()
        guard old > 0, abs(canvas.frame.width - old) > 0.5 else { return }
        updateLimits()
        // Keep the same on-screen size, or stay fitted.
        magnification = fitMode ? fitMagnification : magnification * old / canvas.frame.width
        reportState()
    }

    func show(photoID: URL, image: CGImage?, pixelSize: CGSize, faces: [Face], previous: NeighborImage?, next: NeighborImage?) {
        canvas.faces = faces
        var image = image
        let changed = self.photoID != photoID
        if changed {
            // The opened photo was a neighbor: start from its screen-sized image (sharper than a cached
            // thumbnail, and never black), which is what just slid in.
            let neighbor = [canvas.previous, canvas.next].compactMap { $0 }.first { $0.id == photoID }?.image
            if let n = neighbor, image.map({ $0.width < n.width }) ?? true { image = n }
            let slid = canvas.didSlide
            canvas.didSlide = false
            canvas.resetSwipe()
            if !slid && self.photoID != nil { canvas.crossfade() }
            self.photoID = photoID
            loadedPixels = 0
            self.pixelSize = pixelSize.width > 0 ? pixelSize : CGSize(width: image?.width ?? 1, height: image?.height ?? 1)
            sizeCanvas()
            fitMode = true
            updateLimits()
            magnification = fitMagnification
        }
        // Never replace an image with a smaller one (e.g. a cached thumbnail arriving after the neighbor's image).
        let pixels = CGFloat(max(image?.width ?? 0, image?.height ?? 0))
        if changed || (image != nil && canvas.image !== image && pixels >= loadedPixels) {
            canvas.image = image
            loadedPixels = pixels
        }
        canvas.setNeighbors(previous: previous, next: next)
        reportState()
    }

    /// Slides the neighbor in, then opens it; springs back at either end.
    func slide(_ delta: Int) {
        canvas.slide(delta) { [weak self] in self?.controller?.navigate?(delta) ?? false }
    }

    // MARK: Zoom

    private var fitMagnification: CGFloat {
        let doc = canvas.frame.size, box = fitMode ? bounds.size : contentView.frame.size
        guard doc.width > 0, doc.height > 0, box.width > 0, box.height > 0 else { return 1 }
        return min(box.width / doc.width, box.height / doc.height)
    }

    /// NSScrollView throws when the minimum would exceed the maximum, even for a moment, so the limit that
    /// keeps them ordered is set first (a small image fits at a magnification above the previous maximum).
    private func updateLimits() {
        let low = fitMagnification, high = max(low * 2, 8)
        if low > maxMagnification {
            maxMagnification = high
            minMagnification = low
        } else {
            minMagnification = low
            maxMagnification = high
        }
    }

    override func layout() {
        super.layout()
        refit()
    }

    // Scrollers that take space (when "always show scroll bars" is on) appear and hide here.
    override func tile() {
        super.tile()
        refit()
    }

    private func refit() {
        updateLimits()
        if fitMode && abs(magnification - fitMagnification) > 0.0001 {
            magnification = fitMagnification
            contentView.scroll(to: contentView.constrainBoundsRect(contentView.bounds).origin)
        }
        reportState()
    }

    func fitToWindow(animated: Bool) {
        fitMode = true
        setMagnification(fitMagnification, center: nil, animated: animated)
    }

    func zoom(by factor: CGFloat) {
        setZoom(magnification * factor, at: nil, animated: true)
    }

    /// Zooms to `value`, keeping `point` (in document coordinates; default: the visible center) in place.
    func setZoom(_ value: CGFloat, at point: NSPoint?, animated: Bool) {
        let target = min(max(value, minMagnification), maxMagnification)
        fitMode = abs(target - fitMagnification) < 0.001
        setMagnification(target, center: point, animated: animated)
    }

    private func setMagnification(_ value: CGFloat, center: NSPoint?, animated: Bool) {
        let c = center ?? NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                animator().setMagnification(value, centeredAt: c)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.reportState() }
            }
        } else {
            setMagnification(value, centeredAt: c)
            reportState()
        }
    }

    func pan(byFraction f: CGSize) {
        let b = contentView.bounds
        var origin = b.origin
        origin.x += f.width * b.width
        origin.y += f.height * b.height
        contentView.animator().setBoundsOrigin(contentView.constrainBoundsRect(NSRect(origin: origin, size: b.size)).origin)
        reflectScrolledClipView(contentView)
    }

    /// Double-click / smart zoom: fit ↔ actual size (or twice the fit, for images smaller than the window).
    func toggleZoom(at point: NSPoint) {
        if fitMode || magnification <= fitMagnification * 1.01 {
            setZoom(max(1, fitMagnification * 2), at: point, animated: true)
        } else {
            fitToWindow(animated: true)
        }
    }

    override func smartMagnify(with event: NSEvent) {
        toggleZoom(at: canvas.convert(event.locationInWindow, from: nil))
    }

    override func magnify(with event: NSEvent) {
        fitMode = false
        super.magnify(with: event)
        if event.phase == .ended || event.phase == .cancelled {
            // Snap back to the window size when pinched close to it.
            if magnification < fitMagnification * 1.08 { fitToWindow(animated: true) }
        }
        reportState()
    }

    override func scrollWheel(with event: NSEvent) {
        // A mouse wheel zooms at the pointer; ⇧ + wheel pans instead. Trackpad and Magic Mouse scrolling
        // pans, and zooms with ⌘ or ⌥. They are told apart by gesture phases, which only trackpad and Magic Mouse
        // scrolls have: smooth-scrolling mouse drivers (Logi Options+) make wheel deltas precise too.
        let flags = event.modifierFlags
        let isGesture = !event.phase.isEmpty || !event.momentumPhase.isEmpty
        let mouseWheel = !isGesture && !flags.contains(.shift)
        if mouseWheel || flags.contains(.command) || flags.contains(.option) {
            // Wheel away from you (or fingers up) zooms in, whatever the natural-scrolling setting.
            let dy = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
            let delta = event.hasPreciseScrollingDeltas ? dy * 0.01 : dy * 0.1
            setZoom(magnification * exp(delta), at: canvas.convert(event.locationInWindow, from: nil), animated: false)
        } else {
            super.scrollWheel(with: event)
        }
    }

    @objc private func viewChanged() {
        canvas.layoutNeighbors()
        reportState()
    }

    private func reportState() {
        let zoomed = magnification > fitMagnification * 1.001
        canvas.magnification = magnification
        canvas.isZoomed = zoomed
        let neededPixels = max(canvas.frame.width, canvas.frame.height) * scale * magnification
        let needsMore = loadedPixels > 0 && neededPixels > loadedPixels * 1.05
        controller?.update(isZoomed: zoomed, percent: Int((magnification * 100).rounded()),
                           needsMorePixelsFor: needsMore ? photoID : nil)
    }
}

/// Shows the image (as layer contents, so zooming stays sharp) with a face-box overlay; drag pans, double-click zooms.
private final class ImageCanvas: NSView {
    var image: CGImage? {
        didSet { withoutAnimation { imageLayer.contents = image } }
    }
    var faces: [Face] {
        get { overlay.faces }
        set { overlay.faces = newValue }
    }
    var magnification: CGFloat {
        get { overlay.magnification }
        set {
            overlay.magnification = newValue
            layoutNeighbors()
        }
    }
    var isZoomed = false { didSet { if isZoomed != oldValue { window?.invalidateCursorRects(for: self) } } }
    private(set) var previous: NeighborImage?
    private(set) var next: NeighborImage?
    /// Set when a slide opened the new photo, so it appears without a crossfade.
    var didSlide = false

    /// The image and its neighbors move together in `strip` while dragging or sliding, without moving the view.
    private let strip = CALayer()
    private let imageLayer = CALayer()
    private let previousLayer = CALayer()
    private let nextLayer = CALayer()
    private let overlay = FacesOverlay()
    private var dragStart: (point: NSPoint, origin: NSPoint)?
    /// While fitted, a horizontal drag is a swipe to the next or previous photo.
    private var swiping = false
    /// Opens the photo of a slide still running when another starts (held-down arrow keys).
    private var pendingSlide: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for l in [imageLayer, previousLayer, nextLayer] {
            l.contentsGravity = .resize
            l.minificationFilter = .trilinear
            strip.addSublayer(l)
        }
        strip.zPosition = -1
        layer?.addSublayer(strip)
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func layout() {
        super.layout()
        withoutAnimation {
            strip.frame = bounds
            imageLayer.frame = bounds
        }
        layoutNeighbors()
    }

    private func withoutAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    // MARK: Neighbors

    func setNeighbors(previous: NeighborImage?, next: NeighborImage?) {
        self.previous = previous
        self.next = next
        withoutAnimation {
            previousLayer.contents = previous?.image
            nextLayer.contents = next?.image
        }
        layoutNeighbors()
    }

    /// The visible area, in document coordinates (larger than the image when it is letterboxed).
    private var page: NSRect { (superview as? NSClipView)?.bounds ?? bounds }
    /// 30 pt on screen between the photo and its neighbors.
    private var gap: CGFloat { 30 / max(magnification, 0.01) }

    /// Each neighbor fitted into a window-sized page just outside the visible area.
    func layoutNeighbors() {
        let page = page
        withoutAnimation {
            previousLayer.frame = fitted(previous?.image, in: page.offsetBy(dx: -(page.width + gap), dy: 0))
            nextLayer.frame = fitted(next?.image, in: page.offsetBy(dx: page.width + gap, dy: 0))
        }
    }

    private func fitted(_ image: CGImage?, in r: NSRect) -> NSRect {
        guard let image, image.width > 0, image.height > 0 else { return .zero }
        let s = min(r.width / CGFloat(image.width), r.height / CGFloat(image.height))
        let w = CGFloat(image.width) * s, h = CGFloat(image.height) * s
        return NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
    }

    // MARK: Navigation animation

    /// Slides the strip one page so the neighbor fills the window, then calls `navigate`; springs back if it fails.
    func slide(_ direction: Int, navigate: @escaping () -> Bool) {
        finishPendingSlide()
        // No photo on that side (first or last): just settle back instead of sliding out and back.
        guard hasNeighbor(direction) else {
            springBack()
            return
        }
        layoutNeighbors()
        let target = -CGFloat(direction) * (page.width + gap)
        var done = false
        let complete = { [weak self] in
            guard !done, let self else { return }
            done = true
            self.pendingSlide = nil
            self.didSlide = true
            if !navigate() {
                self.didSlide = false
                self.springBack()
            }
        }
        pendingSlide = complete
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.22)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { complete() } }
        strip.transform = CATransform3DMakeTranslation(target, 0, 0)
        CATransaction.commit()
    }

    private func finishPendingSlide() {
        guard let pending = pendingSlide else { return }
        strip.removeAllAnimations()
        pending()
    }

    private func springBack() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        strip.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    private func hasNeighbor(_ direction: Int) -> Bool {
        (direction > 0 ? next : previous) != nil
    }

    func resetSwipe() {
        withoutAnimation { strip.transform = CATransform3DIdentity }
    }

    /// Jumps (not to a neighbor) fade the new photo in.
    func crossfade() {
        let t = CATransition()
        t.type = .fade
        t.duration = 0.2
        imageLayer.add(t, forKey: "crossfade")
    }

    // MARK: Mouse

    override func resetCursorRects() {
        if isZoomed { addCursorRect(visibleRect, cursor: dragStart == nil ? .openHand : .closedHand) }
    }

    private var scrollView: ZoomScrollView? { enclosingScrollView as? ZoomScrollView }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            scrollView?.toggleZoom(at: convert(event.locationInWindow, from: nil))
            return
        }
        if let sv = scrollView, sv.isInWindowDragZone(event) {
            window?.performDrag(with: event)
            return
        }
        guard let clip = superview as? NSClipView else { return }
        finishPendingSlide()
        dragStart = (event.locationInWindow, clip.bounds.origin)
        swiping = !isZoomed
        if swiping { layoutNeighbors() }
        if isZoomed { NSCursor.closedHand.set() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let clip = superview as? NSClipView, let sv = scrollView else { return }
        let m = sv.magnification
        // Window y grows upwards; the flipped document grows downwards.
        let dx = (event.locationInWindow.x - start.point.x) / m
        let dy = (event.locationInWindow.y - start.point.y) / m
        if swiping {
            // The photo and its neighbors follow the pointer horizontally; toward a missing neighbor
            // (first or last photo) it moves a third as far, like scrolling past the end of a list.
            let resisted = hasNeighbor(dx < 0 ? 1 : -1) ? dx : dx / 3
            withoutAnimation { strip.transform = CATransform3DMakeTranslation(resisted, 0, 0) }
            return
        }
        let origin = NSPoint(x: start.origin.x - dx, y: start.origin.y + dy)
        clip.setBoundsOrigin(clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        sv.reflectScrolledClipView(clip)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStart = nil
            swiping = false
            window?.invalidateCursorRects(for: self)
        }
        guard swiping, let start = dragStart, let sv = scrollView else { return }
        let screenDX = event.locationInWindow.x - start.point.x
        let threshold = max(60, sv.bounds.width * 0.15)
        guard abs(screenDX) > threshold else {
            springBack()
            return
        }
        sv.slide(screenDX < 0 ? 1 : -1)   // drag left: next photo
    }
}

/// Named face boxes, with constant on-screen line width and label size whatever the zoom.
private final class FacesOverlay: NSView {
    var faces: [Face] = [] { didSet { if faces != oldValue { isHidden = faces.isEmpty; needsDisplay = true } } }
    var magnification: CGFloat = 1 { didSet { if magnification != oldValue && !faces.isEmpty { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let k = 1 / max(magnification, 0.01)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 11 * k), .foregroundColor: NSColor.black,
        ]
        for face in faces {
            let r = NSRect(x: face.rect.minX * bounds.width, y: face.rect.minY * bounds.height,
                           width: face.rect.width * bounds.width, height: face.rect.height * bounds.height)
            NSColor.systemYellow.setStroke()
            let path = NSBezierPath(rect: r)
            path.lineWidth = 2 * k
            path.stroke()
            let text = face.name as NSString
            let size = text.size(withAttributes: attrs)
            let label = NSRect(x: r.midX - size.width / 2 - 4 * k, y: r.maxY + 3 * k,
                               width: size.width + 8 * k, height: size.height + 2 * k)
            NSColor.systemYellow.setFill()
            NSBezierPath(roundedRect: label, xRadius: 3 * k, yRadius: 3 * k).fill()
            text.draw(at: NSPoint(x: label.minX + 4 * k, y: label.minY + k), withAttributes: attrs)
        }
    }
}
