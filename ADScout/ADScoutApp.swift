import SwiftUI

@main
struct ADScoutApp: App {
    @StateObject private var store = ScoutStore()

    init() {
        BackgroundCheck.registerHandler()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
        }
    }
}
