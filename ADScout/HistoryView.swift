import SwiftUI

/// The Watch history (2.7.5): everything the player has
/// played to the end, most recent first — title,
/// episode, and the date it finished. This is a log of
/// finishes, separate from the Watched list's progress
/// tracking: marking something watched by hand never
/// lands here, and clearing the history never unmarks
/// anything. Capped at the most recent 200 entries by
/// the store. "Watch again" plays the entry from the
/// beginning, on its own — it doesn't rebuild the queue
/// the finish originally played in.
struct HistoryView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    @State private var confirmClear = false

    var body: some View {
        List {
            if store.watchHistory.isEmpty {
                Text("Nothing here yet. When an episode or movie plays to the end, it will be listed here.")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Your watch history is empty.")
            } else {
                Section {
                    ForEach(store.watchHistory) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.item.episodeName)
                                .font(.headline)
                            Text("\(entry.item.showTitle) · Finished \(dateText(entry.date))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("Watch again") {
                                watchAgain(entry)
                            }
                            .font(.subheadline)
                        }
                        .accessibilityElement(children: .contain)
                        .swipeActions(edge: .trailing) {
                            Button("Remove", role: .destructive) {
                                store.removeWatchHistory(id: entry.id)
                                Announce.post("Removed from watch history.")
                            }
                        }
                    }
                }

                Section {
                    Button("Clear watch history", role: .destructive) {
                        confirmClear = true
                    }
                    .accessibilityLabel("Clear watch history")
                }
            }
        }
        .yapScreen()
        .navigationTitle("Watch history")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Clear watch history?",
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button("Clear history", role: .destructive) {
                store.clearWatchHistory()
                Announce.post("Watch history cleared.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The list of finished plays is emptied. Your watched progress and downloads are not touched.")
        }
    }

    /// Plays the entry from the beginning: its saved
    /// position is zeroed first, so the player's resume
    /// logic starts it fresh.
    private func watchAgain(_ entry: HistoryEntry) {
        guard let playable = entry.item.playable else {
            Announce.post("That one can't be played anymore.")
            return
        }
        store.setVaultPosition(0, forKey: playable.positionKey)
        player.play(queue: [playable], startingAt: 0)
        player.showPlayer = true
    }

    private func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
