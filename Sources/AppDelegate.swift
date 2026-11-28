import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launched = false
    private var launchedWithFiles = false

    /// Photos opened from Finder or dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        if !launched { launchedWithFiles = true }
        QuickViewer.open(urls)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        launched = true
        // Launched to view a photo: only the viewer, without the library window SwiftUI opens at launch.
        if launchedWithFiles {
            DispatchQueue.main.async { LibraryWindow.windows.forEach { $0.close() } }
        }
    }

    /// Clicking the Dock icon brings back the library window when only viewers are open.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard LibraryWindow.windows.isEmpty else { return true }
        LibraryWindow.show()
        return false
    }
}

/// The main window (albums and photos), as opposed to viewers of photos opened from Finder.
@MainActor
enum LibraryWindow {
    static let id = "main"
    /// Opens a new library window; set by LibraryCommands, which has SwiftUI's openWindow action.
    static var openNew: (() -> Void)?

    static var windows: [NSWindow] {
        NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix(id) == true }
    }

    static func show() {
        if let w = windows.first {
            w.makeKeyAndOrderFront(nil)
        } else {
            openNew?()
        }
        NSApp.activate()
    }
}

struct LibraryCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let _ = LibraryWindow.openNew = { [openWindow] in openWindow(id: LibraryWindow.id) }
        CommandGroup(before: .windowList) {
            Button("Library") { LibraryWindow.show() }
                .keyboardShortcut("l")
            Divider()
        }
    }
}

/// Which app Finder opens photos with.
@MainActor
enum DefaultViewer {
    /// Every image type Folio reads. Finder picks the app by a file's most specific type, so `public.image` alone is not enough.
    static var types: [UTType] {
        Set(ImageTypes.supported.compactMap { UTType(filenameExtension: $0) }.filter { !$0.isDynamic && $0.conforms(to: .image) })
            .sorted { $0.identifier < $1.identifier }
    }

    static var preview: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") }

    /// The app that opens JPEG files.
    static var current: URL? { NSWorkspace.shared.urlForApplication(toOpen: .jpeg) }

    static func isFolio(_ app: URL?) -> Bool {
        app.flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle.main.bundleIdentifier
    }

    /// Makes `app` open every image type; returns the types that could not be changed.
    static func set(_ app: URL) async -> [UTType] {
        var failed: [UTType] = []
        for t in types {
            do { try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: t) } catch { failed.append(t) }
        }
        return failed
    }
}
