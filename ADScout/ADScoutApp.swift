import SwiftUI

@main
struct ADScoutApp: App {
    @StateObject private var store = ScoutStore()
    @StateObject private var player = VaultPlayer()

    init() {
        BackgroundCheck.registerHandler()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(player)
        }
    }
}
