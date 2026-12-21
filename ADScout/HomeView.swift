import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    @State private var query = ""
    var goSearch: (String) -> Void

    /// Snapshots taken when Home appears (F6). The launch
    /// check and hit-clearing mutate the store's lists in
    /// the background; the screen renders these copies, so
    /// rows never shift under the user's finger mid-visit.
    /// Hits only ever gain rows within a session — a hit
    /// he has opened stays listed until the next launch,
    /// so coming back from its title never moves the list.
    @State private var shownHits: [Hit] = []
    @State private var shownContinue: [ContinueItem] = []
    /// Where focus lands in "New for you" when he pops
    /// back from a hit's title page (1.9).
    @AccessibilityFocusState private var focusedHit: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Movie or show title", text: $query)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled(false)
                        .accessibilityLabel("Search for a movie or show")
                        .onSubmit { submitSearch() }
                    Button("Search") {
                        submitSearch()
                    }
                    .accessibilityLabel("Search for \(query)")
                } header: {
                    Text("Find audio description")
                }

                Section {
                    NavigationLink {
                        PopularView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Popular with audio description")
                                .font(.headline)
                            Text("The most popular movies and shows that have AD, and where to hear it.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("Popular with audio description. Browse the most popular movies and shows that have audio description.")

                    NavigationLink {
                        NewlyDescribedView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Newly described")
                                .font(.headline)
                            Text("Movies and shows that just gained audio description, and where to hear it.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("Newly described. Browse movies and shows that just gained audio description.")

                    NavigationLink {
                        BrowseView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Browse by category")
                                .font(.headline)
                            Text("Every movie and show by genre — A to Z, newest, or most popular — plus a list confirmed to have audio description.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("Browse by category. Movies and shows by genre, with a list confirmed to have audio description.")

                    NavigationLink {
                        RecentlyViewedView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Recently viewed")
                                .font(.headline)
                            Text("The last titles you checked, with their verdicts — available even when your PC is off.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("Recently viewed. Re-open the last titles you checked, with their verdicts and when you last checked them.")

                    if player.current != nil {
                        Button {
                            player.showPlayer = true
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Now playing")
                                    .font(.headline)
                                Text(player.current?.episodeName ?? "")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityLabel("Now playing: \(player.current?.episodeName ?? ""). Open the player.")
                    }

                    NavigationLink {
                        VaultDownloadsView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Downloads")
                                .font(.headline)
                            Text("Audio Vault episodes saved on this iPhone and on your PC — play them right here.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("Downloads. Audio Vault episodes saved on this iPhone and on your PC.")
                }

                Section {
                    if shownHits.isEmpty {
                        Text("Nothing new yet. When a watchlist title gains audio description or lands on Audio Vault, it will show up here.")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("No new hits. Watchlist updates will appear here.")
                    } else {
                        ForEach(shownHits) { hit in
                            NavigationLink(value: hit.ref) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hit.title)
                                        .font(.headline)
                                    Text(hit.reason)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityLabel("\(hit.title). \(hit.reason).")
                            .accessibilityFocused($focusedHit, equals: hit.ref.id)
                            .titleRowQuickActions(ref: hit.ref, store: store)
                            .titleRowSwipeActions(ref: hit.ref, store: store)
                        }
                    }
                } header: {
                    Text("New for you")
                }

                if !shownContinue.isEmpty {
                    Section {
                        ForEach(shownContinue) { item in
                            // Straight to the season's episode
                            // list (C2): the row already knows
                            // the show, season, and next episode.
                            NavigationLink(value: SeasonRoute(ref: item.ref, season: item.season)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.ref.title)
                                        .font(.headline)
                                    Text(nextEpisodeLine(item))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityLabel("\(item.line).")
                            .accessibilityHint("Double tap to open the episode list for season \(item.season)")
                        }
                    } header: {
                        Text("Continue watching")
                    }
                }

                if !store.watchlist.isEmpty {
                    Section {
                        Text("Watching \(store.watchlist.count) \(store.watchlist.count == 1 ? "title" : "titles") for AD news.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("AD Scout")
            .navigationDestination(for: TitleRef.self) { ref in
                TitleDetailView(ref: ref)
            }
            .navigationDestination(for: SeasonRoute.self) { route in
                SeasonDetailView(ref: route.ref, season: route.season)
            }
            .navigationDestination(isPresented: $player.showPlayer) {
                VaultNowPlayingView()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Label("Settings", systemImage: "gear")
                    }
                }
            }
            .onAppear {
                refreshSnapshots()
                restoreHitFocus()
            }
        }
    }

    /// Puts focus back on the hit whose title he opened
    /// last, when he pops back to Home (1.9). Runs after
    /// the snapshot refresh so the row is on screen.
    private func restoreHitFocus() {
        guard let id = store.lastOpenedTitleID,
              shownHits.contains(where: { $0.ref.id == id }) else { return }
        focusedHit = id
    }

    private func submitSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        goSearch(trimmed)
    }

    /// Refreshes the per-appearance snapshots. Hits merge
    /// rather than replace (F6): fresh hits are added, but
    /// a hit cleared by opening its title stays listed for
    /// the rest of the session so the rows below it never
    /// jump.
    private func refreshSnapshots() {
        let current = store.hits
        let currentIds = Set(current.map { $0.id })
        shownHits = current + shownHits.filter { !currentIds.contains($0.id) }
        shownContinue = store.continueWatching()
    }

    /// "Season 2, Episode 4: <name>" — the part of the
    /// continue item after the show's name.
    private func nextEpisodeLine(_ item: ContinueItem) -> String {
        var text = "Season \(item.season), Episode \(item.episode)"
        if let name = item.episodeName, !name.isEmpty { text += ": \(name)" }
        return text
    }
}
