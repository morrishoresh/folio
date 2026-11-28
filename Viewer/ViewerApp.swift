import AppKit
import SwiftUI

/// Folio Viewer: shows photos opened from Finder. A separate app inside Folio.app, so it never touches
/// Folio's windows, settings or cache, and Folio never touches it.
@main
struct FolioViewerApp: App {
    @NSApplicationDelegateAdaptor(ViewerDelegate.self) private var delegate

    var body: some Scene {
        // No windows of its own: viewers are opened by the delegate.
        Settings { EmptyView() }
            .commands {
                ViewerCommands()
                CommandGroup(replacing: .appSettings) {}
                CommandGroup(replacing: .newItem) {}
            }
    }
}

@MainActor
final class ViewerDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        ThumbnailCache.isEnabled = false
    }

    /// Photos opened from Finder or dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        QuickViewer.open(urls)
    }

    /// Launched without photos (opened directly): nothing to show.
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async {
            if !NSApp.windows.contains(where: { $0 is QuickViewerWindow }) { NSApp.terminate(nil) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
