import SwiftUI

/// Builds player queues from downloaded vault items, local
/// or PC — shared by the Downloads screen and title pages.
enum VaultQueueBuilder {
    /// Episode number for watched sync (2.3): parsed
    /// from the vault's "S04E01"-style name when present,
    /// else the episode's place in the list.
    static func episodeNumber(name: String, fallback: Int) -> Int {
        let pattern = #"(?i)S\d{1,2}E(\d{1,3})"#
        if let range = name.range(of: pattern, options: .regularExpression),
           let value = Int(name[range].split(separator: "E").last ?? "") {
            return value
        }
        // The regex above matched on the whole SxxEyy token;
        // extract the digits after E directly to be safe.
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
           match.numberOfRanges > 1,
           let r = Range(match.range(at: 1), in: name),
           let value = Int(name[r]) {
            return value
        }
        return fallback
    }

    static func itemTitle(title: String, season: Int?, label: String) -> String {
        var text = title
        if let season { text += " — Season \(season)" }
        else if !label.isEmpty { text += " — \(label)" }
        return text
    }

    static func localQueue(store: ScoutStore, item: VaultLocalItem) -> [VaultPlayable] {
        let show = itemTitle(title: item.title, season: item.season, label: item.label)
        return item.episodes.enumerated().map { ix, ep in
            VaultPlayable(
                positionKey: "local:\(item.id):\(ep.file)",
                showTitle: show,
                episodeName: ep.name,
                url: store.vaultLocalFileURL(item: item, episode: ep),
                tmdbId: item.tmdbId ?? 0,
                rawTitle: item.title,
                mediaType: item.type,
                season: item.season,
                episodeNumber: episodeNumber(name: ep.name, fallback: ix + 1),
                seasonEpisodeCount: item.episodes.count
            )
        }
    }

    static func pcQueue(store: ScoutStore, item: VaultLibraryItem) -> [VaultPlayable] {
        let show = itemTitle(title: item.title, season: item.season, label: item.label)
        let client = store.client
        return item.episodes.enumerated().compactMap { ix, ep in
            guard let url = client.vaultStreamURL(item: item.id, ep: ep.id) else { return nil }
            return VaultPlayable(
                positionKey: "pc:\(item.id):\(ep.id)",
                showTitle: show,
                episodeName: ep.name,
                url: url,
                headers: client.streamHeaders,
                tmdbId: item.tmdbId ?? 0,
                rawTitle: item.title,
                mediaType: item.type,
                season: item.season,
                episodeNumber: episodeNumber(name: ep.name, fallback: ix + 1),
                seasonEpisodeCount: item.episodes.count
            )
        }
    }
}

/// The Downloads library (2.2): vault episodes saved on
/// this phone and on the PC, with the PC's in-flight fetch
/// jobs. Everything plays in AD Scout's own player.
struct VaultDownloadsView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    @State private var pcItems: [VaultLibraryItem] = []
    @State private var jobs: [VaultJob] = []
    @State private var pcReached = false
    @State private var localToDelete: VaultLocalItem?
    @State private var pcToDelete: VaultLibraryItem?

    var body: some View {
        List {
            if player.current != nil {
                Section {
                    Button("Now playing: \(player.current?.episodeName ?? "")") {
                        player.showPlayer = true
                    }
                    .accessibilityLabel("Now playing: \(player.current?.episodeName ?? ""). Open the player.")
                }
            }

            Section("On this iPhone") {
                if store.vaultLocal.isEmpty {
                    Text("Nothing saved here yet. Open a title's Audio Vault page and download a season to this iPhone.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.vaultLocal) { item in
                    itemHeader(item.title, season: item.season, label: item.label)
                    ForEach(Array(item.episodes.enumerated()), id: \.element.id) { ix, ep in
                        let state = watchedState(item: (item.title, item.type, item.season, item.tmdbId),
                                                 episodeName: ep.name, fallback: ix + 1,
                                                 episodeCount: item.episodes.count)
                        episodeButton(
                            name: ep.name,
                            progressKey: "local:\(item.id):\(ep.file)",
                            watched: state.watched,
                            onToggleWatched: state.toggle
                        ) {
                            player.play(queue: VaultQueueBuilder.localQueue(store: store, item: item),
                                        startingAt: ix)
                            player.showPlayer = true
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Delete episode", role: .destructive) {
                                store.removeVaultLocalEpisode(item: item, episode: ep)
                            }
                        }
                    }
                    Button("Delete \(item.title) from this iPhone", role: .destructive) {
                        localToDelete = item
                    }
                    .font(.footnote)
                }
            }

            Section("On my PC") {
                if pcItems.isEmpty {
                    Text(pcReached
                         ? "Nothing on the PC yet. Send a download there from a title's Audio Vault page."
                         : "Checking the PC…")
                        .foregroundStyle(.secondary)
                }
                ForEach(pcItems) { item in
                    itemHeader(item.title, season: item.season, label: item.label)
                    ForEach(Array(item.episodes.enumerated()), id: \.element.id) { ix, ep in
                        let state = watchedState(item: (item.title, item.type, item.season, item.tmdbId),
                                                 episodeName: ep.name, fallback: ix + 1,
                                                 episodeCount: item.episodes.count)
                        episodeButton(
                            name: ep.name,
                            progressKey: "pc:\(item.id):\(ep.id)",
                            watched: state.watched,
                            onToggleWatched: state.toggle
                        ) {
                            player.play(queue: VaultQueueBuilder.pcQueue(store: store, item: item),
                                        startingAt: ix)
                            player.showPlayer = true
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Delete episode", role: .destructive) {
                                Task {
                                    try? await store.client.vaultDeleteEpisode(id: item.id, ep: ep.id)
                                    await refreshPC()
                                }
                            }
                        }
                    }
                    Button("Delete \(item.title) from the PC", role: .destructive) {
                        pcToDelete = item
                    }
                    .font(.footnote)
                }
                Button("Refresh the PC library") {
                    Task { await refreshPC() }
                }
            }

            if !jobs.isEmpty {
                Section("Fetching on the PC") {
                    ForEach(jobs) { job in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.label.isEmpty ? job.title : "\(job.title) — \(job.label)")
                            Text(jobText(job))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SettingsView()
                } label: {
                    Label("Settings", systemImage: "gear")
                }
            }
        }
        .task { await refreshPC() }
        .confirmationDialog(
            "Delete this download?",
            isPresented: Binding(
                get: { localToDelete != nil },
                set: { if !$0 { localToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete from this iPhone", role: .destructive) {
                if let item = localToDelete { store.removeVaultLocalItem(item) }
                localToDelete = nil
            }
            Button("Cancel", role: .cancel) { localToDelete = nil }
        } message: {
            Text(localToDelete.map { "\($0.title) and its episodes will be removed from this iPhone." } ?? "")
        }
        .confirmationDialog(
            "Delete this download?",
            isPresented: Binding(
                get: { pcToDelete != nil },
                set: { if !$0 { pcToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete from the PC", role: .destructive) {
                if let item = pcToDelete {
                    Task {
                        try? await store.client.vaultDelete(id: item.id)
                        await refreshPC()
                    }
                }
                pcToDelete = nil
            }
            Button("Cancel", role: .cancel) { pcToDelete = nil }
        } message: {
            Text(pcToDelete.map { "\($0.title) and its episodes will be removed from the PC." } ?? "")
        }
    }

    private func itemHeader(_ title: String, season: Int?, label: String) -> some View {
        Text(VaultQueueBuilder.itemTitle(title: title, season: season, label: label))
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    private func episodeButton(name: String, progressKey: String,
                               watched: Bool,
                               onToggleWatched: (() -> Void)? = nil,
                               action: @escaping () -> Void) -> some View {
        let progress = store.vaultProgressText(forKey: progressKey)
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                action()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Play \(name)")
                    if !progress.isEmpty {
                        Text(progress)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if watched {
                        Text("Watched")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityLabel("Play \(name)." + (progress.isEmpty ? "" : " \(progress).") + (watched ? " Watched." : ""))
            if let onToggleWatched {
                Button(watched ? "Mark as not watched" : "Mark as watched") {
                    onToggleWatched()
                }
                .font(.footnote)
            }
        }
    }

    /// The watched state + toggle for one vault episode,
    /// shared by the phone and PC lists (2.3). A nil
    /// toggle means the item has no TMDB id to sync
    /// against.
    private func watchedState(item: (title: String, type: String, season: Int?, tmdbId: Int?),
                              episodeName: String, fallback: Int, episodeCount: Int)
        -> (watched: Bool, toggle: (() -> Void)?) {
        guard let tmdbId = item.tmdbId, tmdbId > 0 else { return (false, nil) }
        if item.type == "movie" {
            let isWatched = store.isVaultMovieWatched(tmdbId: tmdbId, type: item.type)
            return (isWatched, {
                _ = store.toggleWatchedMovie(TitleVerdict(tmdbId: tmdbId, type: item.type,
                                                          title: item.title, year: nil, seasons: nil))
            })
        }
        guard let season = item.season else { return (false, nil) }
        let episode = VaultQueueBuilder.episodeNumber(name: episodeName, fallback: fallback)
        let isWatched = store.isVaultEpisodeWatched(tmdbId: tmdbId, type: item.type,
                                                    season: season, episode: episode)
        return (isWatched, {
            store.setVaultEpisodeWatched(tmdbId: tmdbId, type: item.type, title: item.title,
                                         season: season, episode: episode,
                                         episodeCount: episodeCount, watched: !isWatched)
        })
    }

    private func jobText(_ job: VaultJob) -> String {
        switch job.state {
        case "queued": return "Waiting to start on the PC."
        case "downloading": return "Downloading on the PC…"
        case "unpacking": return "Unpacking on the PC…"
        case "done": return job.note ?? "On the PC — find it under On my PC."
        case "needs-login":
            return "The Vault session expired. Open any title's Audio Vault page, sign in again, and send the download once more."
        case "failed": return "Failed: \(job.error ?? "unknown error")"
        default: return job.state
        }
    }

    private func refreshPC() async {
        if let items = try? await store.client.vaultLibrary() {
            pcItems = items
            pcReached = true
        }
        if let fetched = try? await store.client.vaultJobs() {
            jobs = fetched
        }
    }
}
