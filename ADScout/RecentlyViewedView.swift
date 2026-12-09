import SwiftUI

/// The offline verdict history (1.7): the last 20 titles
/// whose verdicts were fetched, newest first, each with
/// its verdict summary and when it was last checked.
/// Opening one goes to the normal title page, which shows
/// the cached verdict first — with the "last known
/// answers" honesty line when the bridge can't be
/// reached — and refreshes it when it can.
struct RecentlyViewedView: View {
    @EnvironmentObject private var store: ScoutStore

    var body: some View {
        List {
            if store.recentlyViewed.isEmpty {
                Text("Nothing here yet. Titles you check will be kept here with their verdicts, so you can re-open them even when your PC is off.")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("No recently viewed titles yet. Titles you check will appear here.")
            } else {
                ForEach(store.recentlyViewed) { entry in
                    NavigationLink(value: entry.ref) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title)
                                .font(.headline)
                            Text(entry.verdict.summaryLine)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("Last checked \(checkedText(entry.lastChecked))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("\(entry.title). \(entry.verdict.summaryLine). Last checked \(checkedText(entry.lastChecked)).")
                }
            }
        }
        .navigationTitle("Recently viewed")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func checkedText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
