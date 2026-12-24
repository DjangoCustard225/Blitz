import SwiftUI

@main
struct BlitzApp: App {
    init() {
        // Keep icons and screenshots between launches, so Discover draws them from disk.
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
        IncomingFile.releaseAll()
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
