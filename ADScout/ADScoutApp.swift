import SwiftUI

@main
struct ADScoutApp: App {
    @StateObject private var store = ScoutStore()
    @StateObject private var player = VaultPlayer()
    @StateObject private var downloads = VaultDownloadCenter()

    init() {
        BackgroundCheck.registerHandler()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(player)
                .environmentObject(downloads)
        }
    }
}
