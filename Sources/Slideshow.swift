import AppKit
import SwiftUI

/// The slideshow window: borderless, so it can become key (borderless windows cannot by default).
private final class SlideshowPanel: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Slideshow covering the whole screen, menu bar and Dock included.
///
/// It is a borderless window above the menu bar rather than a native full-screen Space: in full screen the
/// menu bar and window buttons can stay visible, depending on the menu bar setting. It hides while another
/// app is active, so it never covers that app.
@MainActor
enum SlideshowWindow {
    private static var window: NSWindow?
    private static var observers: [NSObjectProtocol] = []

    static func show(photos: [Photo], startIndex: Int, settings: SlideshowSettings) {
        guard !photos.isEmpty else { return }
        close()

        var order = Array(photos.indices)
        if settings.shuffle {
            order.shuffle()
            if let i = order.firstIndex(of: startIndex) { order.swapAt(0, i) }
        } else {
            order = Array(order[startIndex...] + order[..<startIndex])
        }

        let screen = NSApp.keyWindow?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        let w = SlideshowPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.setFrame(screen.frame, display: false)
        w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        w.hidesOnDeactivate = true
        // Appear on the current Space, including a Space where Folio's window is in full screen.
        w.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        w.backgroundColor = .black
        w.isOpaque = true
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: SlideshowView(
            photos: order.map { photos[$0] }, settings: settings,
            maxPixel: Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor),
            close: { close() }
        ))
        window = w
        observers = [
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { cleanUp() }
            },
            // Resolution or arrangement changed: cover the screen again.
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                                   queue: .main) { _ in
                MainActor.assumeIsolated {
                    if let w = window, let s = w.screen { w.setFrame(s.frame, display: true) }
                }
            },
        ]
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    static func close() {
        window?.close()
    }

    private static func cleanUp() {
        NSCursor.setHiddenUntilMouseMoves(false)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        window = nil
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
