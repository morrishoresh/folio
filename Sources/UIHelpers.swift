import AppKit
import SwiftUI

extension Notification.Name {
    static let newAlbum = Notification.Name("FolioNewAlbum")
    static let newAlbumFromFolder = Notification.Name("FolioNewAlbumFromFolder")
    static let albumsFromSubfolders = Notification.Name("FolioAlbumsFromSubfolders")
}

enum FolderPicker {
    @MainActor
    static func choose(multiple: Bool, prompt: String = "Choose", message: String? = nil, in directory: URL? = nil) -> [URL] {
        let panel = NSOpenPanel()
        panel.directoryURL = directory
        if let message { panel.message = message }
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = multiple
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.urls : []
    }
}

/// Edits a list of strings as one comma-separated field.
struct ListField: View {
    let title: String
    @Binding var items: [String]
    let prompt: String
    var normalize: (String) -> String = { $0.trimmingCharacters(in: .whitespaces) }
    @State private var text = ""

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .onAppear { text = items.joined(separator: ", ") }
            .onChange(of: text) { _, new in
                let parsed = new.split(separator: ",").map { normalize(String($0)) }.filter { !$0.isEmpty }
                if parsed != items { items = parsed }
            }
    }
}

/// Separates toolbar items into their own glass groups on macOS 26 and later (where adjacent items share one).
struct ToolbarGap: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed)
        }
    }
}
