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
        /// A small copy of `image`, for the blurred backdrop.
        let backdrop: CGImage?
        static func == (a: Slide, b: Slide) -> Bool { a.index == b.index && a.image === b.image }
    }

    @State private var slide: Slide?
    /// The outgoing slide, kept underneath while `fade` animates from 0 to 1.
    @State private var previous: Slide?
    @State private var fade = 1.0
    @State private var paused = false
    @State private var showHelp = true
    @State private var finished = false
    /// The pause or play symbol shown briefly in the middle when pausing or resuming.
    @State private var flash: String?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let slide {
                AmbientBackdrop(id: photos[slide.index].url, image: slide.backdrop)
                    .ignoresSafeArea()
            }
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
            // Lifts the photo off the backdrop.
            .shadow(color: .black.opacity(0.6), radius: 30, y: 8)
            .ignoresSafeArea()
            if settings.showCaption, let slide, let caption = photos[slide.index].caption {
                CaptionBand(caption: caption)
                    .id(slide.index)
                    .transition(.opacity)
            }
            VStack {
                if showHelp {
                    KeyHints()
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                Spacer()
                if paused || finished {
                    Label(finished ? "End of slideshow" : "Paused", systemImage: finished ? "stop.fill" : "pause.fill")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .environment(\.colorScheme, .dark)
                        .transition(.opacity)
                        .padding(.bottom, settings.showCaption ? 110 : 40)
                }
            }
            .foregroundStyle(.white)
            .padding(.top, 30)
            if let flash {
                Image(systemName: flash)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 110, height: 110)
                    .background(.ultraThinMaterial, in: Circle())
                    .environment(\.colorScheme, .dark)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: paused || finished)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(.space) { togglePause(); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onTapGesture { togglePause() }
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

    private func togglePause() {
        paused.toggle()
        finished = false
        let symbol = paused ? "pause.fill" : "play.fill"
        withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { flash = symbol }
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            if flash == symbol { withAnimation(.easeOut(duration: 0.3)) { flash = nil } }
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
        let next = Slide(index: i, image: image, backdrop: image.flatMap { Self.small($0) })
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

    /// `image` at most 256 pixels on its long side: blurring the full screen-sized image would cost far more.
    private static func small(_ image: CGImage) -> CGImage? {
        let scale = min(1, 256 / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// The keys, as key caps, shown for a few seconds when the slideshow starts.
private struct KeyHints: View {
    var body: some View {
        HStack(spacing: 18) {
            hint(["Space"], "Pause")
            hint(["←", "→"], "Previous / next")
            hint(["Esc"], "Exit")
        }
        .font(.callout)
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    private func hint(_ keys: [String], _ label: String) -> some View {
        HStack(spacing: 6) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .frame(minWidth: 22, minHeight: 20)
                    .padding(.horizontal, key.count > 1 ? 5 : 0)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(0.15)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
            }
            Text(label).foregroundStyle(.white.opacity(0.85))
        }
    }
}

/// The caption over a dark gradient rising from the bottom edge, so it reads on any photo without a box.
private struct CaptionBand: View {
    let caption: String

    var body: some View {
        VStack {
            Spacer()
            Text(caption)
                .font(.title2.weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
                .padding(.horizontal, 60)
                .padding(.top, 60)
                .padding(.bottom, 44)
                .frame(maxWidth: .infinity)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
