import SwiftUI

struct WatchedView: View {
    @EnvironmentObject private var store: ScoutStore

    private var movies: [WatchedEntry] { store.watched.filter { $0.type == "movie" } }
    private var shows: [WatchedEntry] { store.watched.filter { $0.type == "tv" } }

    var body: some View {
        NavigationStack {
            List {
                if store.watched.isEmpty {
                    Text("Nothing marked watched yet. Open a movie and tap “Mark as watched”, or open a show and tick off its seasons.")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("You have not marked anything watched yet.")
                }

                if !movies.isEmpty {
                    Section("Movies") {
                        ForEach(movies) { entry in
                            NavigationLink(value: entry.ref) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title)
                                        .font(.headline)
                                    Text("Watched \(dateText(entry.watchedDate))")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityLabel("\(entry.title). Watched \(dateText(entry.watchedDate)).")
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                let entry = movies[index]
                                store.removeWatched(tmdbId: entry.tmdbId, type: entry.type)
                            }
                        }
                    }
                }

                if !shows.isEmpty {
                    Section("Shows") {
                        ForEach(shows) { entry in
                            NavigationLink(value: entry.ref) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title)
                                        .font(.headline)
                                    ForEach(showLines(entry), id: \.self) { line in
                                        Text(line)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityLabel("\(entry.title). \(showLines(entry).joined(separator: ". ")).")
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                let entry = shows[index]
                                store.removeWatched(tmdbId: entry.tmdbId, type: entry.type)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Watched")
            .navigationDestination(for: TitleRef.self) { ref in
                TitleDetailView(ref: ref)
            }
        }
    }

    /// Seasons summary first, then each in-progress
    /// season, then the overall episode tally when the
    /// counts are known.
    private func showLines(_ entry: WatchedEntry) -> [String] {
        var lines: [String] = []
        if let progress = entry.progressLine {
            lines.append("\(entry.seasonsLine) · \(progress)")
        } else {
            lines.append(entry.seasonsLine)
        }
        for season in entry.inProgressSeasons {
            let watched = season.watchedEpisodes.count
            if let count = store.knownEpisodeCount(entry, season: season.season) {
                lines.append("Season \(season.season) in progress · \(watched) of \(count) episodes")
            } else {
                lines.append("Season \(season.season) in progress · \(watched) \(watched == 1 ? "episode" : "episodes") watched")
            }
        }
        if let totals = entry.episodeTotals(countFor: { store.knownEpisodeCount(entry, season: $0) }) {
            lines.append("\(totals.watched) of \(totals.total) episodes")
        }
        return lines
    }

    private func dateText(_ date: Date?) -> String {
        guard let date = date else { return "on an unknown date" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}
