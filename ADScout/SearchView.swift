import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var store: ScoutStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @State private var results: [SearchResultItem] = []
    @State private var status = "Type a title, then tap Search."
    @State private var isSearching = false

    var body: some View {
        NavigationStack {
            VStack {
                HStack {
                    TextField("Movie or show title", text: $query)
                        .textInputAutocapitalization(.words)
                        .accessibilityLabel("Search for a movie or show")
                        .onSubmit { runSearch() }
                    Button("Search") { runSearch() }
                        .frame(minHeight: 44)
                        .padding(.horizontal, 8)
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                }
                .padding(.horizontal)
                .padding(.top, 8)

                if isSearching {
                    ProgressView("Searching…")
                        .padding()
                        .accessibilityLabel("Searching")
                }

                List {
                    if results.isEmpty {
                        Text(status)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(results) { item in
                            NavigationLink(value: item.ref) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.headline)
                                    Text(detailLine(item))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    if let overview = item.overview, !overview.isEmpty {
                                        Text(overview)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(dynamicTypeSize >= .accessibility1 ? 4 : 2)
                                    }
                                }
                            }
                            .accessibilityLabel(accessibilityLine(item))
                        }
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("Search")
            .navigationDestination(for: TitleRef.self) { ref in
                TitleDetailView(ref: ref)
            }
            .onChange(of: store.pendingSearch) { _, newValue in
                guard let seeded = newValue, !seeded.isEmpty else { return }
                store.pendingSearch = nil
                query = seeded
                runSearch()
            }
        }
    }

    private func detailLine(_ item: SearchResultItem) -> String {
        if let year = item.year { return "\(item.typeLabel), \(year)" }
        return item.typeLabel
    }

    private func accessibilityLine(_ item: SearchResultItem) -> String {
        if let year = item.year { return "\(item.title), \(item.typeLabel), \(year)." }
        return "\(item.title), \(item.typeLabel)."
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !isSearching else { return }
        isSearching = true
        status = "Searching…"
        Task {
            do {
                let found = try await store.client.search(query: trimmed)
                results = found
                status = found.isEmpty
                    ? "No matches for “\(trimmed)”."
                    : "Type a title, then tap Search."
            } catch {
                results = []
                status = "Couldn't reach the bridge. Check the address and key in Settings, and that the PC is on."
            }
            isSearching = false
        }
    }
}
