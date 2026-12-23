import SwiftUI

extension EnvironmentValues {
    /// Goes up when an IPA is shared to Blitz: sheets close, as they would cover the install.
    @Entry var sharedFiles = 0
}

/// An IPA opened from another app's share sheet.
@MainActor
enum SharedFile {
    /// Something covers the main screen, so an alert there couldn't appear yet.
    static var covered: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .compactMap { $0.rootViewController?.presentedViewController }
            .contains { !($0 is UISearchController) }
    }

    /// iOS copies files it can't open in place to Documents/Inbox and leaves them there. Move
    /// such a copy to the temporary folder, replacing the last one, and empty the Inbox.
    static func claim(_ file: URL) -> URL {
        let files = FileManager.default
        let inbox = URL.documentsDirectory.appending(path: "Inbox")
        guard file.deletingLastPathComponent().resolvingSymlinksInPath().path == inbox.resolvingSymlinksInPath().path
        else { return file }
        let folder = files.temporaryDirectory.appending(path: "shared")
        let moved = folder.appending(path: file.lastPathComponent)
        try? files.removeItem(at: folder)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.moveItem(at: file, to: moved)
        } catch { return file }
        for left in (try? files.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [] {
            try? files.removeItem(at: left)
        }
        return moved
    }
}
