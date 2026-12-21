import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection = 0

    var body: some View {
        TabView(selection: $selection) {
            HomeView(goSearch: { query in
                store.pendingSearch = query
                selection = 1
            })
            .tabItem { Label("Home", systemImage: "house") }
            .tag(0)
            .badge(store.hits.count)

            SearchView()
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
                .tag(1)

            WatchlistView()
                .tabItem { Label("Watchlist", systemImage: "eye") }
                .tag(2)
                .badge(store.watchlist.count)

            WatchedView()
                .tabItem { Label("Watched", systemImage: "checkmark.circle") }
                .tag(3)

            // The vault Downloads screen became the
            // Library tab (2.2.1); Settings moved behind
            // gear buttons on Home and Library — five tabs
            // is the iPhone's comfortable limit, and a
            // sixth would have collapsed into a More tab.
            NavigationStack {
                VaultDownloadsView()
                    .navigationDestination(isPresented: $player.showPlayer) {
                        VaultNowPlayingView()
                    }
            }
            .tabItem { Label("Library", systemImage: "arrow.down.circle") }
            .tag(4)
        }
        .task {
            player.attach(store: store)
            // Launch check: refresh the watchlist once per
            // opening so Home's "New for you" is current.
            guard !store.didLaunchCheck else { return }
            store.didLaunchCheck = true
            if store.backgroundChecks {
                // Asking is idempotent, and the 1.6
                // default can turn checks on without a
                // visit to Settings, where the ask used to
                // live.
                BackgroundCheck.requestNotificationPermission()
                BackgroundCheck.schedule()
            }
            // One-time seed titles (1.6), resolved before
            // the check so a seeded title gets its silent
            // baseline from the same pass.
            await store.seedWatchlistIfNeeded()
            let fresh = await store.checkWatchlist()
            if !fresh.isEmpty {
                Announce.post("\(fresh.count) new \(fresh.count == 1 ? "hit" : "hits"). See New for you on Home.")
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Saves are coalesced on a timer (1.9); land
            // any pending write before the process can be
            // suspended.
            if phase == .background {
                store.flushPendingSave()
            }
        }
    }
}
