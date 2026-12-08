import SwiftUI

/// Push route from a title's season row to that season's
/// episode list.
struct SeasonRoute: Hashable {
    var ref: TitleRef
    var season: Int
}

struct TitleDetailView: View {
    @EnvironmentObject private var store: ScoutStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let ref: TitleRef

    @State private var verdict: TitleVerdict?
    @State private var isLoading = true
    @State private var loadFailed = false

    private var onWatchlist: Bool {
        store.watchEntry(tmdbId: ref.tmdbId, type: ref.type) != nil
    }

    private var watchedEntry: WatchedEntry? {
        store.watchedEntry(tmdbId: ref.tmdbId, type: ref.type)
    }

    private var totalSeasons: Int? {
        verdict?.seasons ?? watchedEntry?.totalSeasons
    }

    /// The verdict actions act on; falls back to a stub
    /// built from what we already know when the bridge is
    /// unreachable, so watchlist and watched still work.
    private var actionVerdict: TitleVerdict {
        verdict ?? TitleVerdict(tmdbId: ref.tmdbId, type: ref.type,
                                 title: ref.title, year: ref.year,
                                 seasons: totalSeasons)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(ref.title)
                        .font(.title3)
                        .fontWeight(.semibold)
                    Text(headerLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(ref.title), \(headerLine).")
                if isLoading {
                    HStack {
                        ProgressView()
                        Text("Checking…")
                    }
                    .accessibilityLabel("Checking audio description sources")
                } else if loadFailed {
                    Text(verdict == nil
                         ? "Couldn't reach the bridge just now."
                         : "Showing last known answers — the bridge couldn't be reached just now.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if hasAbout {
                Section("About") {
                    if let overview = aboutOverview {
                        Text(overview)
                            .accessibilityLabel(overview)
                    }
                    if ref.type == "tv", let status = verdict?.showStatus, !status.isEmpty {
                        Text(status)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Series status: \(status)")
                    }
                }
            }

            Section("Audio description") {
                Text(adpText)
                    .accessibilityLabel(adpText)
            }

            Section("Audio Vault") {
                if let vault = verdict?.vault, vault.status == "found", !vault.versions.isEmpty {
                    ForEach(vault.versions) { version in
                        if let url = URL(string: version.url) {
                            Link(destination: url) {
                                vaultRowLabel(version)
                            }
                            .accessibilityLabel("Download \(version.label) from Audio Vault")
                        } else {
                            Text(version.label)
                        }
                    }
                } else {
                    Text(vaultText)
                        .accessibilityLabel(vaultText)
                }
            }

            Section("Your Stremio") {
                Text(stremioText)
                    .accessibilityLabel(stremioText)
                if verdict?.stremio.foundName != nil {
                    Text("The release name suggests audio description — Stremio can't confirm it before playback.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Keep track") {
                if onWatchlist {
                    Text("On your watchlist")
                        .foregroundStyle(.primary)
                        .accessibilityLabel("\(ref.title) is on your watchlist")
                    Button("Remove from watchlist", role: .destructive) {
                        store.removeFromWatchlist(tmdbId: ref.tmdbId, type: ref.type)
                    }
                    .accessibilityLabel("Remove \(ref.title) from watchlist")
                } else {
                    Button("Add to watchlist") {
                        store.addToWatchlist(actionVerdict)
                    }
                    .accessibilityLabel("Add \(ref.title) to watchlist")
                }

                if ref.type == "movie" {
                    if let entry = watchedEntry, entry.watchedDate != nil {
                        Button("Watched ✓ — tap to undo") {
                            _ = store.toggleWatchedMovie(actionVerdict)
                        }
                        .accessibilityLabel("You watched \(ref.title) on \(dateText(entry.watchedDate)). Tap to mark not watched.")
                    } else {
                        Button("Mark as watched") {
                            _ = store.toggleWatchedMovie(actionVerdict)
                        }
                        .accessibilityLabel("Mark \(ref.title) as watched")
                    }
                }
            }

            if ref.type == "tv" {
                Section("Seasons") {
                    if let total = totalSeasons, total > 0 {
                        ForEach(1...total, id: \.self) { season in
                            seasonRow(season)
                        }
                    } else {
                        Text("Season count unavailable.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(ref.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: SeasonRoute.self) { route in
            SeasonDetailView(ref: route.ref, season: route.season)
        }
        .task {
            store.clearHits(tmdbId: ref.tmdbId, type: ref.type)
            if let cached = store.cachedVerdict(tmdbId: ref.tmdbId, type: ref.type) {
                verdict = cached
            }
            await reload()
        }
    }

    /// One Audio Vault version row: the version label plus
    /// a Download cue. At accessibility text sizes the cue
    /// drops below the label instead of squeezing beside it.
    @ViewBuilder
    private func vaultRowLabel(_ version: VaultVersion) -> some View {
        if dynamicTypeSize >= .accessibility1 {
            VStack(alignment: .leading, spacing: 2) {
                Text(version.label)
                downloadCue
            }
        } else {
            HStack {
                Text(version.label)
                Spacer()
                downloadCue
            }
        }
    }

    /// The cue that a Vault row is tappable: "Download" in
    /// the accent tint plus a trailing chevron.
    private var downloadCue: some View {
        HStack(spacing: 4) {
            Text("Download")
                .foregroundStyle(Color.accentColor)
            Image(systemName: "chevron.right")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// Each season row drills into its episode list, and
    /// says how far through the season he is.
    private func seasonRow(_ season: Int) -> some View {
        let entry = watchedEntry
        let progress = entry?.progress(for: season)
        let isWatched = progress?.isWatched ?? false
        let count = entry.flatMap { store.knownEpisodeCount($0, season: season) }
        let watchedCount = progress?.watchedEpisodes.count ?? 0
        let stateText: String
        if isWatched {
            stateText = "Watched"
        } else if watchedCount > 0, let count = count {
            stateText = "\(watchedCount) of \(count) episodes"
        } else if watchedCount > 0 {
            stateText = "\(watchedCount) episodes watched"
        } else {
            stateText = "Not watched"
        }
        return NavigationLink(value: SeasonRoute(ref: ref, season: season)) {
            if dynamicTypeSize >= .accessibility1 {
                // At accessibility text sizes the state drops
                // below the season name instead of squeezing
                // beside it.
                VStack(alignment: .leading, spacing: 2) {
                    Text("Season \(season)")
                        .foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        if isWatched {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.watchedGreen)
                        }
                        Text(stateText)
                            .foregroundStyle(.primary)
                    }
                }
            } else {
                HStack {
                    Text("Season \(season)")
                        .foregroundStyle(.primary)
                    Spacer()
                    if isWatched {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.watchedGreen)
                    }
                    Text(stateText)
                        .foregroundStyle(.primary)
                }
            }
        }
        .accessibilityLabel("Season \(season), \(stateText.lowercased())")
        .accessibilityHint("Double tap to open the episode list for season \(season)")
    }

    /// The summary to show: the title response's overview
    /// wins; the search result's is the fallback.
    private var aboutOverview: String? {
        if let overview = verdict?.overview, !overview.isEmpty { return overview }
        if let overview = ref.overview, !overview.isEmpty { return overview }
        return nil
    }

    private var hasAbout: Bool {
        if aboutOverview != nil { return true }
        if ref.type == "tv", let status = verdict?.showStatus, !status.isEmpty { return true }
        return false
    }

    private var headerLine: String {
        if let year = ref.year { return "\(ref.typeLabel), \(year)" }
        return ref.typeLabel
    }

    private var adpText: String {
        guard let adp = verdict?.adp else {
            return isLoading ? "Checking…" : "Couldn't check the AD listings"
        }
        switch adp.status {
        case "found":
            return adp.services.isEmpty
                ? "Audio description available"
                : "Audio description on: \(adp.services.joined(separator: ", "))"
        case "none":
            return "No AD services found"
        default:
            return "Couldn't check the AD listings"
        }
    }

    private var vaultText: String {
        guard let vault = verdict?.vault else {
            return isLoading ? "Checking…" : "Couldn't check Audio Vault"
        }
        switch vault.status {
        case "found": return "On Audio Vault"
        case "none": return "Not on Audio Vault"
        default: return "Couldn't check Audio Vault"
        }
    }

    private var stremioText: String {
        guard let stremio = verdict?.stremio else {
            return isLoading ? "Checking…" : "Couldn't check your Stremio"
        }
        if let name = stremio.foundName { return "Your Stremio: \(name)" }
        switch stremio.status {
        case "none": return "No AD-tagged stream found"
        case "found": return "No AD-tagged stream found"
        default: return "Couldn't check your Stremio"
        }
    }

    private func dateText(_ date: Date?) -> String {
        guard let date = date else { return "an unknown date" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    private func reload() async {
        isLoading = true
        do {
            let fresh = try await store.client.title(tmdbId: ref.tmdbId, type: ref.type)
            verdict = fresh
            loadFailed = false
            store.noteVerdict(fresh)
        } catch {
            loadFailed = true
        }
        isLoading = false
    }
}
