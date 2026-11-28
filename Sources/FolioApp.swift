import AppKit
import SwiftUI

@main
struct FolioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var library = Library()

    var body: some Scene {
        WindowGroup("Folio", id: LibraryWindow.id) {
            ContentView()
                .environment(library)
                .frame(minWidth: 800, minHeight: 500)
        }
        .commands {
            ViewerCommands()
            LibraryCommands()
            CommandGroup(replacing: .newItem) {
                Button("New Album…") { NotificationCenter.default.post(name: .newAlbum, object: nil) }
                    .keyboardShortcut("n")
                Button("New Album from Folder…") { NotificationCenter.default.post(name: .newAlbumFromFolder, object: nil) }
                    .keyboardShortcut("o")
                Button("New Albums from Subfolders…") { NotificationCenter.default.post(name: .albumsFromSubfolders, object: nil) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(library)
        }
    }
}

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
