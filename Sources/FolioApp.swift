import AppKit
import SwiftUI

@main
struct FolioApp: App {
    @State private var library = Library()

    var body: some Scene {
        WindowGroup("Folio", id: "main") {
            ContentView()
                .environment(library)
                .frame(minWidth: 800, minHeight: 500)
        }
        .commands {
            ViewerCommands()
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
