import AppKit
import SwiftUI

/// Full-screen slideshow in its own window.
@MainActor
enum SlideshowWindow {
    private static var window: NSWindow?
    private static var closeObserver: NSObjectProtocol?
    private static var exitObserver: NSObjectProtocol?

    static func show(photos: [Photo], startIndex: Int, settings: SlideshowSettings) {
        guard !photos.isEmpty else { return }
        window?.close()

        var order = Array(photos.indices)
        if settings.shuffle {
            order.shuffle()
            if let i = order.firstIndex(of: startIndex) { order.swapAt(0, i) }
        } else {
            order = Array(order[startIndex...] + order[..<startIndex])
        }

        let screen = NSScreen.main ?? NSScreen.screens[0]
        let w = NSWindow(contentRect: screen.frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false, screen: screen)
        w.title = "Slideshow"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.backgroundColor = .black
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.fullScreenPrimary]
        w.contentView = NSHostingView(rootView: SlideshowView(
            photos: order.map { photos[$0] }, settings: settings, maxPixel: Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor),
            close: { close() }
        ))
        window = w
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated {
                NSCursor.setHiddenUntilMouseMoves(false)
                if let o = closeObserver { NotificationCenter.default.removeObserver(o) }
                closeObserver = nil
                window = nil
            }
        }
        w.makeKeyAndOrderFront(nil)
        w.toggleFullScreen(nil)
    }

    static func close() {
        guard let w = window else { return }
        if w.styleMask.contains(.fullScreen) {
            // Leave full screen first so the window's Space animates away instead of leaving a black Space.
            exitObserver = NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated {
                    if let o = exitObserver { NotificationCenter.default.removeObserver(o) }
                    exitObserver = nil
                    window?.close()
                }
            }
            w.toggleFullScreen(nil)
        } else {
            w.close()
        }
    }
}

private struct SlideshowView: View {
    let photos: [Photo]
    let settings: SlideshowSettings
    let maxPixel: Int
    let close: () -> Void

    private struct Slide: Equatable {
        let index: Int
        let image: CGImage?
        static func == (a: Slide, b: Slide) -> Bool { a.index == b.index && a.image === b.image }
    }

    @State private var slide: Slide?
    /// The outgoing slide, kept underneath while `fade` animates from 0 to 1.
    @State private var previous: Slide?
    @State private var fade = 1.0
    @State private var paused = false
    @State private var showHelp = true
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // Additive crossfade: outgoing at (1 - fade) plus incoming at fade always sums to full
            // brightness over the black background, so there is no dip to dark halfway through.
            ZStack {
                if let previous, let image = previous.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .opacity(1 - fade)
                }
                if let slide, let image = slide.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .opacity(fade)
                        .blendMode(.plusLighter)
                }
            }
            .compositingGroup()
            .ignoresSafeArea()
            VStack {
                if showHelp {
                    Text("Space pause  ·  ← → previous / next  ·  Esc exit")
                        .padding(8)
                        .background(.black.opacity(0.6), in: Capsule())
                        .transition(.opacity)
                }
                Spacer()
                if paused || finished {
                    Label(finished ? "End of slideshow" : "Paused", systemImage: finished ? "stop.fill" : "pause.fill")
                        .padding(8)
                        .background(.black.opacity(0.6), in: Capsule())
                }
                if settings.showCaption, let slide, let caption = photos[slide.index].caption {
                    Text(caption)
                        .font(.title2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.bottom, 30)
                        .id(slide.index)
                        .transition(.opacity)
                }
            }
            .foregroundStyle(.white)
            .padding(.top, 30)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(.space) { paused.toggle(); finished = false; return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onTapGesture { paused.toggle() }
        .task { await show(0) }
        .task {
            try? await Task.sleep(for: .seconds(3))
            withAnimation { showHelp = false }
        }
        // Restarts whenever the slide or pause state changes, so manual navigation resets the timer.
        .task(id: "\(slide?.index ?? -1)|\(paused)") {
            guard slide != nil, !paused else { return }
            try? await Task.sleep(for: .seconds(settings.interval))
            guard !Task.isCancelled, let i = slide?.index else { return }
            if i + 1 < photos.count || settings.loop {
                await show((i + 1) % photos.count)
            } else {
                finished = true
                paused = true
            }
        }
    }

    private func step(_ delta: Int) {
        guard let i = slide?.index else { return }
        finished = false
        Task { await show((i + delta + photos.count) % photos.count) }
    }

    private func show(_ i: Int) async {
        let p = photos[i]
        let image = await ImageLoader.shared.image(p.url, maxPixel: maxPixel, rotation: p.rotation)
        NSCursor.setHiddenUntilMouseMoves(true)
        let duration = 0.8
        let next = Slide(index: i, image: image)
        if settings.fade, slide != nil {
            previous = slide
            fade = 0
            slide = next
            withAnimation(.easeInOut(duration: duration)) { fade = 1 }
            Task {
                try? await Task.sleep(for: .seconds(duration))
                if slide == next { previous = nil }
            }
        } else {
            previous = nil
            fade = 1
            slide = next
        }
        let n = photos[(i + 1) % photos.count]
        Task { _ = await ImageLoader.shared.image(n.url, maxPixel: maxPixel, rotation: n.rotation) }
    }
}
