import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: ScoutStore
    @State private var query = ""
    var goSearch: (String) -> Void

    private var continueItems: [ContinueItem] { store.continueWatching() }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Movie or show title", text: $query)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled(false)
                        .accessibilityLabel("Search for a movie or show")
                    Button("Search") {
                        let trimmed = query.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty else { return }
                        goSearch(trimmed)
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
                }

                Section {
                    if store.hits.isEmpty {
                        Text("Nothing new yet. When a watchlist title gains audio description or lands on Audio Vault, it will show up here.")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("No new hits. Watchlist updates will appear here.")
                    } else {
                        ForEach(store.hits) { hit in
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
                        }
                    }
                } header: {
                    Text("New for you")
                }

                if !continueItems.isEmpty {
                    Section {
                        ForEach(continueItems) { item in
                            NavigationLink(value: item.ref) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.ref.title)
                                        .font(.headline)
                                    Text(nextEpisodeLine(item))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityLabel("\(item.line).")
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
        }
    }

    /// "Season 2, Episode 4: <name>" — the part of the
    /// continue item after the show's name.
    private func nextEpisodeLine(_ item: ContinueItem) -> String {
        var text = "Season \(item.season), Episode \(item.episode)"
        if let name = item.episodeName, !name.isEmpty { text += ": \(name)" }
        return text
    }
}
