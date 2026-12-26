import SwiftUI

/// Surprise me (2.7.5): deal a random movie out of his
/// own Audio Vault library. The controls are his picks
/// from the feature list: a maximum runtime, unwatched
/// only (on by default), audio description required —
/// fixed on, because every copy in the Vault is the
/// described one, so there is nothing to toggle — and a
/// multi-select genre list from TMDB, where matching
/// ANY picked genre qualifies. "Deal" works through the
/// library's movies in random order, asking the bridge
/// for each candidate's verdict (runtime and genres
/// ride along in it) until one fits every filter;
/// "Reroll" deals a different one. A candidate whose
/// runtime the bridge doesn't know fails a set runtime
/// limit rather than slipping past it — pick "Any
/// length" to let those in.
struct SurpriseView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer

    /// 0 = any length.
    @State private var maxRuntime = 120
    @State private var unwatchedOnly = true
    @State private var selectedGenres: Set<String> = []
    @State private var genreNames: [String] = []
    @State private var pcItems: [VaultLibraryItem] = []
    @State private var dealt: TitleVerdict?
    @State private var dealtIds: Set<Int> = []
    @State private var status = "Set your picks, then tap Deal."
    @State private var isDealing = false

    var body: some View {
        List {
            Section("Your picks") {
                Picker("Maximum runtime", selection: $maxRuntime) {
                    Text("Up to 90 minutes").tag(90)
                    Text("Up to 2 hours").tag(120)
                    Text("Up to 2 hours 30").tag(150)
                    Text("Up to 3 hours").tag(180)
                    Text("Any length").tag(0)
                }
                .accessibilityLabel("Maximum runtime")
                Toggle("Unwatched only", isOn: $unwatchedOnly)
                    .accessibilityLabel("Unwatched only")
                Text("Audio description: always on. Every movie in your Vault is the described copy.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                if genreNames.isEmpty {
                    Text("Genre list unavailable — dealing from every genre.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(genreNames, id: \.self) { name in
                        Button {
                            if selectedGenres.contains(name) {
                                selectedGenres.remove(name)
                            } else {
                                selectedGenres.insert(name)
                            }
                        } label: {
                            HStack {
                                Text(name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if selectedGenres.contains(name) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Theme.gold)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .accessibilityLabel(selectedGenres.contains(name)
                            ? "\(name), selected"
                            : "\(name), not selected")
                    }
                }
            } header: {
                Text("Genres")
            } footer: {
                Text("Pick as many as you like — a movie qualifies if it matches any one of them. Pick none to deal from every genre.")
            }

            Section {
                Button(dealt == nil ? "Deal a movie" : "Reroll") {
                    Task { await deal() }
                }
                .disabled(isDealing)
                .accessibilityLabel(dealt == nil ? "Deal a movie" : "Reroll, deal a different movie")
                if isDealing {
                    Text("Dealing…")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Dealing")
                }
            }

            if let dealt {
                Section("Your movie") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dealt.title)
                            .font(.headline)
                        Text(dealtLine(dealt))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(dealt.title). \(dealtLine(dealt)).")
                    NavigationLink(value: TitleRef(tmdbId: dealt.tmdbId, type: dealt.type, title: dealt.title, year: dealt.year)) {
                        Text("Open title page")
                    }
                    .accessibilityLabel("Open the title page for \(dealt.title)")
                    if let playable = dealtPlayable(dealt) {
                        Button("Play \(dealt.title)") {
                            player.play(queue: [playable], startingAt: 0)
                            player.showPlayer = true
                        }
                        .accessibilityLabel("Play \(dealt.title)")
                    }
                }
            } else if !isDealing {
                Section {
                    Text(status)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .yapScreen()
        .navigationTitle("Surprise me")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let genres = try? await store.client.genres() {
                genreNames = genres.movie.map { $0.name }.sorted()
            }
            if pcItems.isEmpty {
                pcItems = store.vaultLibraryCache
            }
            if let items = try? await store.client.vaultLibrary() {
                pcItems = items
                store.noteVaultLibrary(items)
            }
        }
    }

    private func dealtLine(_ verdict: TitleVerdict) -> String {
        var parts: [String] = []
        if let year = verdict.year { parts.append(String(year)) }
        if let runtime = verdict.runtime, runtime > 0 {
            parts.append(runtime >= 60
                ? "\(runtime / 60) hours \(runtime % 60) minutes"
                : "\(runtime) minutes")
        }
        if !verdict.genres.isEmpty {
            parts.append(verdict.genres.joined(separator: ", "))
        }
        parts.append(verdict.summaryLine)
        return parts.joined(separator: " · ")
    }

    /// The dealt movie's playable: the phone's copy when
    /// one is downloaded, else the PC's.
    private func dealtPlayable(_ verdict: TitleVerdict) -> VaultPlayable? {
        if let local = store.vaultLocal.first(where: { $0.tmdbId == verdict.tmdbId }) {
            return VaultQueueBuilder.localQueue(store: store, item: local).first
        }
        if let pc = pcItems.first(where: { $0.tmdbId == verdict.tmdbId }) {
            return VaultQueueBuilder.pcQueue(store: store, item: pc).first
        }
        return nil
    }

    private func isUnwatched(_ tmdbId: Int) -> Bool {
        if let entry = store.watchedEntry(tmdbId: tmdbId, type: "movie"), entry.watchedDate != nil {
            return false
        }
        return !store.watchHistory.contains { $0.item.tmdbId == tmdbId }
    }

    /// Works through the Vault's movies in random order
    /// until one fits every filter. Titles already dealt
    /// this visit are skipped; when they run out, the
    /// dealt set resets once so Reroll keeps working.
    private func deal() async {
        isDealing = true
        dealt = nil
        if pcItems.isEmpty, let items = try? await store.client.vaultLibrary() {
            pcItems = items
            store.noteVaultLibrary(items)
        }
        let movies = pcItems.filter { $0.type == "movie" && ($0.tmdbId ?? 0) > 0 }
        var candidates = movies.filter { !dealtIds.contains($0.tmdbId ?? -1) }
        if candidates.isEmpty && !dealtIds.isEmpty {
            dealtIds = []
            candidates = movies
        }
        for candidate in candidates.shuffled() {
            guard let tmdbId = candidate.tmdbId,
                  let verdict = try? await store.client.title(tmdbId: tmdbId, type: "movie", region: store.region)
            else { continue }
            if unwatchedOnly && !isUnwatched(tmdbId) { continue }
            if maxRuntime > 0 {
                guard let runtime = verdict.runtime, runtime > 0, runtime <= maxRuntime else { continue }
            }
            if !selectedGenres.isEmpty
                && Set(verdict.genres).intersection(selectedGenres).isEmpty { continue }
            dealt = verdict
            dealtIds.insert(tmdbId)
            Announce.post("Dealt: \(verdict.title). \(dealtLine(verdict)).")
            isDealing = false
            return
        }
        status = movies.isEmpty
            ? "No movies in your Vault library yet. Download a movie from a title's Audio Vault page first."
            : "No movie in your Vault matches those picks. Try a longer runtime, fewer genres, or turning off Unwatched only."
        Announce.post(status)
        isDealing = false
    }
}
