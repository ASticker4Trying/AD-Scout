import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    @EnvironmentObject private var vaultSession: VaultSessionMonitor
    @State private var query = ""
    /// The "New in the Vault" rows (2.7.5): the newest
    /// additions to his own library, loaded on appear.
    @State private var newInVault: [VaultLibraryItem] = []
    var goSearch: (String) -> Void
    var goLibrary: () -> Void = {}

    /// Snapshots taken when Home appears (F6). The launch
    /// check and hit-clearing mutate the store's lists in
    /// the background; the screen renders these copies, so
    /// rows never shift under the user's finger mid-visit.
    /// Hits only ever gain rows within a session — a hit
    /// he has opened stays listed until the next launch,
    /// so coming back from its title never moves the list.
    @State private var shownHits: [Hit] = []
    @State private var shownContinue: [ContinueItem] = []
    @State private var pickedForYou: [RecommendationItem] = []
    @State private var newEpisodeRows: [NewEpisodeRow] = []
    /// Where focus lands in "New for you" when he pops
    /// back from a hit's title page (1.9).
    @AccessibilityFocusState private var focusedHit: String?

    var body: some View {
        NavigationStack {
            List {
                // The expired-session banner (2.7.5):
                // shown only while the health check says
                // the Vault sign-in is dead — never when
                // healthy — and the button opens the vault
                // browser for a fresh sign-in.
                if vaultSession.state == .expired {
                    Section {
                        Text("Your Audio Vault sign-in has expired")
                            .font(.headline)
                        Text("Vault downloads and sends won't work until you sign in again.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        NavigationLink {
                            VaultBrowserView(startURL: VaultSessionMonitor.vaultHome,
                                             context: VaultContext(title: "Audio Vault", type: "movie", season: nil, label: "", tmdbId: nil))
                        } label: {
                            Label("Sign in to Audio Vault again", systemImage: "person.crop.circle.badge.exclamationmark")
                        }
                        .accessibilityLabel("Sign in to Audio Vault again")
                    }
                }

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
                    DictationButton(text: $query, accessibilityName: "Dictate a movie or show title") {
                        submitSearch()
                    }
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

                    NavigationLink {
                        SurpriseView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Surprise me")
                                .font(.headline)
                            Text("Deal a random movie from your Audio Vault library, by runtime and genre.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("Surprise me. Deal a random movie from your Audio Vault library.")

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

                    Button {
                        goLibrary()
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

                // "New in the Vault" (2.7.5): the most
                // recent additions to his own vault
                // library. The bridge's library index
                // stamps every item with addedAt (epoch
                // milliseconds, written when the vault job
                // landed it); newest first, top ten. A
                // title with a TMDB id opens its title
                // page, like tapping it anywhere else; one
                // without goes to the Library.
                if !newInVault.isEmpty {
                    Section("New in the Vault") {
                        ForEach(newInVault) { item in
                            if let tmdbId = item.tmdbId, tmdbId > 0 {
                                NavigationLink(value: TitleRef(tmdbId: tmdbId, type: item.type, title: item.title)) {
                                    newInVaultRow(item)
                                }
                            } else {
                                Button {
                                    goLibrary()
                                } label: {
                                    newInVaultRow(item)
                                }
                                .accessibilityLabel("\(item.title). In the Vault. Opens the Library.")
                            }
                        }
                    }
                }

                if !shownContinue.isEmpty {
                    Section {
                        // A poster rail now (2.7): the same
                        // links, in the same order, with the
                        // same labels and hints — only the
                        // label's face changed, from text
                        // rows to poster cards.
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(shownContinue) { item in
                                    // Straight to the season's episode
                                    // list (C2): the card already knows
                                    // the show, season, and next episode.
                                    NavigationLink(value: SeasonRoute(ref: item.ref, season: item.season)) {
                                        PosterCard(title: item.ref.title,
                                                   path: item.ref.posterPath,
                                                   meta: nextEpisodeLine(item))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(item.line).")
                                    .accessibilityHint("Double tap to open the episode list for season \(item.season)")
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                    } header: {
                        Text("Continue watching")
                    }
                }

                if !newEpisodeRows.isEmpty {
                    Section("New episodes") {
                        ForEach(newEpisodeRows) { row in
                            NavigationLink(value: row.ref) {
                                // A backdrop card leads the
                                // row (2.7): artwork from the
                                // cached verdict when there is
                                // one, a designed study
                                // otherwise. Decoration only;
                                // the label is unchanged.
                                HStack(alignment: .top, spacing: 12) {
                                    PosterImage(path: store.cachedVerdict(tmdbId: row.ref.tmdbId, type: row.ref.type)?.backdropPath
                                                        ?? store.cachedVerdict(tmdbId: row.ref.tmdbId, type: row.ref.type)?.posterPath,
                                                title: row.ref.title, aspect: 16.0 / 9.0,
                                                width: 74, placeholderText: .initials)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row.ref.title)
                                            .font(.headline)
                                        Text(row.line)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityLabel("\(row.ref.title). \(row.line).")
                        }
                    }
                }

                if !pickedForYou.isEmpty {
                    Section("Picked for you") {
                        // Poster rail (2.7), same treatment
                        // as Continue watching: same links,
                        // same order, same labels. These are
                        // AD-confirmed picks, so their posters
                        // wear the gold AD badge.
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(pickedForYou) { item in
                                    NavigationLink(value: item.ref) {
                                        PosterCard(title: item.title,
                                                   path: item.posterPath,
                                                   meta: pickLine(item),
                                                   badge: true)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(item.title). \(pickLine(item)).")
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                    }
                }

                if !store.watchlist.isEmpty {
                    Section {
                        Text("Watching \(store.watchlist.count) \(store.watchlist.count == 1 ? "title" : "titles") for AD news.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .yapScreen()
            .task {
                await loadNetflixRows()
            }
            .navigationTitle("Yapbuster")
            .navigationDestination(for: TitleRef.self) { ref in
                TitleDetailView(ref: ref)
            }
            .navigationDestination(for: SeasonRoute.self) { route in
                SeasonDetailView(ref: route.ref, season: route.season)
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
                refreshOnAppear()
                restoreHitFocus()
            }
            .onChange(of: store.lastOpenedTitleID) { _, newValue in
                // A title just opened from here (2.6):
                // release this screen's focus anchor so
                // VoiceOver can't be pulled back to the
                // covered list. restoreHitFocus re-anchors
                // when he pops back.
                if newValue != nil { focusedHit = nil }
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

    /// One "New in the Vault" row (2.7.5): the title, its
    /// AD verdict when the verdict cache has one (a
    /// cached title verdict carries the full wording),
    /// and when the bridge added it.
    @ViewBuilder
    private func newInVaultRow(_ item: VaultLibraryItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(newInVaultVerdictLine(item))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if item.addedAt > 0 {
                Text("Added \(newInVaultAddedDate(item).formatted(date: .abbreviated, time: .omitted))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func newInVaultVerdictLine(_ item: VaultLibraryItem) -> String {
        if let tmdbId = item.tmdbId,
           let verdict = store.cachedVerdict(tmdbId: tmdbId, type: item.type) {
            return verdict.summaryLine
        }
        return "On Audio Vault"
    }

    /// The bridge stamps addedAt in epoch milliseconds
    /// (its index is JavaScript-side); anything small
    /// enough to be seconds is read as seconds.
    private func newInVaultAddedDate(_ item: VaultLibraryItem) -> Date {
        item.addedAt > 1e11
            ? Date(timeIntervalSince1970: item.addedAt / 1000)
            : Date(timeIntervalSince1970: item.addedAt)
    }

    /// Loads the "New in the Vault" rows (2.7.5) from the
    /// bridge library and files the fresh copy into the
    /// store's on-device cache on the way.
    private func loadNewInVault() async {
        guard let library = try? await store.client.vaultLibrary() else { return }
        store.noteVaultLibrary(library)
        newInVault = Array(library.sorted { $0.addedAt > $1.addedAt }.prefix(10))
    }

    /// Refreshes the per-appearance snapshots. Hits merge
    /// rather than replace (F6): fresh hits are added, but
    /// a hit cleared by opening its title stays listed for
    /// the rest of the session so the rows below it never
    /// jump.
    private func pickLine(_ item: RecommendationItem) -> String {
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        parts.append(item.type == "tv" ? "Show" : "Movie")
        if !item.services.isEmpty {
            parts.append("Audio description on " + item.services.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }

    /// The Netflix rows (2.4): "Picked for you" seeded by
    /// what he has actually watched, and "New episodes"
    /// for in-progress shows whose latest episode aired
    /// in the last three weeks and isn't watched yet.
    private func loadNetflixRows() async {
        let excluded = Set(store.watched.map { "\($0.type)-\($0.tmdbId)" }
                           + store.watchlist.map { "\($0.type)-\($0.tmdbId)" })
        var seen = Set<String>()
        var picks: [RecommendationItem] = []
        for seed in store.watched.prefix(3) {
            if let items = try? await store.client.recommendations(tmdbId: seed.tmdbId, type: seed.type) {
                for item in items {
                    let key = "\(item.type)-\(item.tmdbId)"
                    if seen.insert(key).inserted && !excluded.contains(key) {
                        picks.append(item)
                    }
                }
            }
        }
        pickedForYou = Array(picks.prefix(10))

        let inProgress = store.watched.filter { $0.type == "tv" && $0.hasAnyProgress }
        guard !inProgress.isEmpty,
              let updates = try? await store.client.showUpdates(ids: inProgress.map { $0.tmdbId })
        else { return }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        let dayFmt = DateFormatter()
        dayFmt.dateStyle = .medium
        let cutoff = Calendar.current.date(byAdding: .day, value: -21, to: Date()) ?? Date()
        var rows: [NewEpisodeRow] = []
        for update in updates {
            guard let entry = inProgress.first(where: { $0.tmdbId == update.tmdbId }),
                  let season = update.lastSeason, let episode = update.lastEpisode,
                  let dateText = update.lastAirDate, let aired = fmt.date(from: dateText),
                  aired >= cutoff else { continue }
            let progress = entry.seasonProgress.first(where: { $0.season == season })
            let already = progress?.isWatched == true || (progress?.watchedEpisodes.contains(episode) ?? false)
            if already { continue }
            var line = "Season \(season), Episode \(episode)"
            if let name = update.lastName, !name.isEmpty { line += ": \(name)" }
            line += " — aired \(dayFmt.string(from: aired))"
            rows.append(NewEpisodeRow(ref: entry.ref, line: line))
        }
        newEpisodeRows = rows
    }

    /// Every appearance (2.5): snapshots plus a
    /// refresh of the Netflix rows, so Picked for you
    /// and New episodes don't sit stale all session.
    private func refreshOnAppear() {
        refreshSnapshots()
        Task { await loadNetflixRows() }
        Task { await loadNewInVault() }
    }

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
