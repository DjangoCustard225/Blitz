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
    /// such a copy to a temporary folder, which goes once the app is installed.
    static func claim(_ file: URL) -> URL {
        let inbox = URL.documentsDirectory.appending(path: "Inbox")
        guard file.deletingLastPathComponent().resolvingSymlinksInPath().path == inbox.resolvingSymlinksInPath().path
        else { return file }
        return (try? IncomingFile.move(file, name: file.lastPathComponent)) ?? file
    }
}

/// Blitz's own copies of IPAs waiting to be installed. Each has a folder of its own, so apps
/// with the same name can wait side by side.
enum IncomingFile {
    private static var folder: URL { URL.temporaryDirectory.appending(path: "incoming") }

    static func move(_ file: URL, name: String) throws -> URL {
        let files = FileManager.default
        let home = folder.appending(path: UUID().uuidString)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        let moved = home.appending(path: name)
        try files.moveItem(at: file, to: moved)
        return moved
    }

    /// Deletes a copy that is no longer needed. Files the user picked are left alone.
    static func release(_ file: URL) {
        let home = file.deletingLastPathComponent()
        guard home.deletingLastPathComponent().path == folder.path else { return }
        try? FileManager.default.removeItem(at: home)
    }

    /// Deletes copies left by a queue that was cut short.
    static func releaseAll() {
        try? FileManager.default.removeItem(at: folder)
    }
}
