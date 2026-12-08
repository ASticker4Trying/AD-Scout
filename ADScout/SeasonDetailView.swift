import SwiftUI

/// One season's episode list, nested inside the title's
/// season tracker. Every episode is a watched toggle;
/// the header carries the season's progress plus the
/// whole-season actions.
struct SeasonDetailView: View {
    @EnvironmentObject private var store: ScoutStore
    let ref: TitleRef
    let season: Int

    @State private var seasonInfo: SeasonResponse?
    @State private var isLoading = true
    @State private var confirmClear = false

    private var entry: WatchedEntry? {
        store.watchedEntry(tmdbId: ref.tmdbId, type: ref.type)
    }

    private var progress: SeasonProgress? {
        entry?.progress(for: season)
    }

    private var episodes: [SeasonEpisode] {
        seasonInfo?.sortedEpisodes ?? []
    }

    private var episodeCount: Int? {
        if let count = seasonInfo?.episodes.count { return count }
        return progress?.episodeCount
    }

    /// The verdict store actions act on; a stub built from
    /// what we already know, like the title screen's.
    private var actionVerdict: TitleVerdict {
        if let cached = store.cachedVerdict(tmdbId: ref.tmdbId, type: ref.type) {
            return cached
        }
        return TitleVerdict(tmdbId: ref.tmdbId, type: ref.type,
                            title: ref.title, year: ref.year,
                            seasons: entry?.totalSeasons)
    }

    var body: some View {
        List {
            Section {
                Text(progressText)
                    .accessibilityLabel(progressText)
                Button("Mark whole season watched") {
                    store.setSeasonComplete(actionVerdict, season: season, complete: true)
                }
                .accessibilityLabel("Mark all of season \(season) of \(ref.title) as watched")
                if let progress = progress, progress.hasProgress {
                    Button("Clear season", role: .destructive) {
                        confirmClear = true
                    }
                    .accessibilityLabel("Clear all watched progress for season \(season)")
                }
            } header: {
                Text("Season \(season)")
            }

            Section("Episodes") {
                if isLoading && seasonInfo == nil {
                    HStack {
                        ProgressView()
                        Text("Loading episodes…")
                    }
                    .accessibilityLabel("Loading the episode list")
                } else if seasonInfo == nil {
                    Text("Couldn't load the episode list. The bridge may be unreachable.")
                        .foregroundStyle(.secondary)
                    Button("Try again") {
                        Task { await reload() }
                    }
                } else if episodes.isEmpty {
                    Text("No episodes listed for this season.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(episodes) { episode in
                        episodeRow(episode)
                    }
                }
            }
        }
        .navigationTitle("\(ref.title) — Season \(season)")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear season \(season)?",
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear season", role: .destructive) {
                store.clearSeason(actionVerdict, season: season)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every watched mark for season \(season) of \(ref.title).")
        }
        .task {
            if let cached = store.cachedSeason(tmdbId: ref.tmdbId, season: season) {
                seasonInfo = cached
            }
            await reload()
        }
    }

    private func episodeRow(_ episode: SeasonEpisode) -> some View {
        // A season marked complete counts every episode as
        // watched even before any single one is ticked.
        let isWatched = (progress?.markedComplete ?? false)
            || (progress?.watchedEpisodes.contains(episode.episode) ?? false)
        return Button {
            store.toggleEpisode(actionVerdict, season: season,
                                episode: episode.episode, episodeCount: episodeCount)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Episode \(episode.episode)")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if !episode.name.isEmpty {
                        Text(episode.name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let airDate = episode.airDate, !airDate.isEmpty {
                        Text("First aired \(displayDate(airDate))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isWatched {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.watchedGreen)
                    Text("Watched")
                        .foregroundStyle(.primary)
                } else {
                    Text("Not watched")
                        .foregroundStyle(.primary)
                }
            }
        }
        .accessibilityLabel("Episode \(episode.episode)\(episode.name.isEmpty ? "" : ", \(episode.name)"), \(isWatched ? "watched" : "not watched")")
        .accessibilityHint(isWatched ? "Double tap to mark not watched" : "Double tap to mark watched")
    }

    private var progressText: String {
        guard let progress = progress, progress.hasProgress else {
            return "No episodes watched yet."
        }
        if progress.markedComplete {
            return "Season marked watched as a whole."
        }
        if progress.isWatched, let count = episodeCount {
            return "All \(count) episodes watched."
        }
        let watched = progress.watchedEpisodes.count
        if let count = episodeCount {
            return "\(watched) of \(count) episodes watched."
        }
        return "\(watched) \(watched == 1 ? "episode" : "episodes") watched."
    }

    private func displayDate(_ raw: String) -> String {
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        parser.locale = Locale(identifier: "en_US_POSIX")
        guard let date = parser.date(from: raw) else { return raw }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    private func reload() async {
        isLoading = true
        do {
            let fresh = try await store.client.season(tmdbId: ref.tmdbId, season: season)
            seasonInfo = fresh
            store.cacheSeason(fresh)
        } catch {
            // Keep whatever the cache gave us; with nothing
            // cached, the empty state offers a retry.
        }
        isLoading = false
    }
}
