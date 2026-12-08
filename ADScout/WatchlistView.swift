import SwiftUI

struct WatchlistView: View {
    @EnvironmentObject private var store: ScoutStore

    var body: some View {
        NavigationStack {
            List {
                if store.watchlist.isEmpty {
                    Text("Nothing on your watchlist yet. Open a title and tap “Add to watchlist” — AD Scout will keep an eye on it and flag it here and on Home when audio description shows up.")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Your watchlist is empty.")
                } else {
                    ForEach(store.watchlist) { entry in
                        NavigationLink(value: entry.ref) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(.headline)
                                Text(statusLine(entry))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityLabel("\(entry.title). \(statusLine(entry)).")
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            let entry = store.watchlist[index]
                            store.removeFromWatchlist(tmdbId: entry.tmdbId, type: entry.type)
                        }
                    }
                }
            }
            .navigationTitle("Watchlist")
            .navigationDestination(for: TitleRef.self) { ref in
                TitleDetailView(ref: ref)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await store.checkWatchlist() }
                    } label: {
                        if store.isChecking {
                            ProgressView()
                        } else {
                            Text("Check now")
                        }
                    }
                    .disabled(store.isChecking || store.watchlist.isEmpty)
                    .accessibilityLabel(store.isChecking ? "Checking watchlist" : "Check watchlist now")
                }
            }
        }
    }

    private func statusLine(_ entry: WatchEntry) -> String {
        let summary = entry.verdict?.summaryLine ?? "Not checked yet"
        guard let checked = entry.lastChecked else { return summary }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return "\(summary) · checked \(formatter.localizedString(for: checked, relativeTo: Date()))"
    }
}
