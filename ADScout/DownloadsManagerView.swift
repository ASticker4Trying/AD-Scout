import SwiftUI

/// The Downloads manager (2.7.5), reached from the
/// Library's Browse by place section: how much storage
/// the downloads use on each device, delete-by-show and
/// delete-by-season (an item here is one season's
/// download, or one movie version), and the
/// auto-delete toggle for finished episodes. Every
/// delete goes through the same confirmation the
/// Library's own season page uses, and through the same
/// store/bridge calls — this page is a second door to
/// the same machinery, not a second machinery.
struct DownloadsManagerView: View {
    @EnvironmentObject private var store: ScoutStore
    @State private var pcItems: [VaultLibraryItem] = []
    @State private var pendingDelete: PendingDelete?

    private enum PendingDelete: Identifiable {
        case localItem(VaultLocalItem)
        case pcItem(VaultLibraryItem)
        case group(VaultShowGroup)

        var id: String {
            switch self {
            case .localItem(let item): return "local:\(item.id)"
            case .pcItem(let item): return "pc:\(item.id)"
            case .group(let group): return "group:\(group.id)"
            }
        }

        var title: String {
            switch self {
            case .localItem(let item):
                return "Delete \(VaultQueueBuilder.itemTitle(title: item.title, season: item.season, label: item.label)) from this iPhone?"
            case .pcItem(let item):
                return "Delete \(VaultQueueBuilder.itemTitle(title: item.title, season: item.season, label: item.label)) from the PC?"
            case .group(let group):
                return "Delete all of \(group.title)?"
            }
        }

        var buttonLabel: String {
            switch self {
            case .localItem: return "Delete from this iPhone"
            case .pcItem: return "Delete from the PC"
            case .group: return "Delete everything"
            }
        }

        var message: String {
            switch self {
            case .localItem, .pcItem:
                return "The download and its playback progress will be removed."
            case .group(let group):
                return "Every downloaded season and version of \(group.title), on this iPhone and on the PC, will be removed, along with its playback progress."
            }
        }
    }

    private var groups: [VaultShowGroup] {
        vaultShowGroups(local: store.vaultLocal, pc: pcItems)
    }

    private var localBytes: Int64 {
        store.vaultLocal.reduce(Int64(0)) { $0 + VaultQueueBuilder.localBytes(store: store, item: $1) }
    }

    private var pcBytes: Int64 {
        pcItems.reduce(Int64(0)) { $0 + VaultQueueBuilder.pcBytes(item: $1) }
    }

    private var localEpisodeCount: Int {
        store.vaultLocal.reduce(0) { $0 + $1.episodes.count }
    }

    private var pcEpisodeCount: Int {
        pcItems.reduce(0) { $0 + $1.episodes.count }
    }

    var body: some View {
        List {
            Section("Storage") {
                storageRow(place: "On this iPhone", bytes: localBytes, count: localEpisodeCount)
                storageRow(place: "On my PC", bytes: pcBytes, count: pcEpisodeCount)
            }

            Section {
                Toggle("Auto-delete watched episodes", isOn: $store.autoDeleteWatched)
                    .accessibilityLabel("Auto-delete watched episodes")
                    .onChange(of: store.autoDeleteWatched) { _, _ in store.save() }
            } header: {
                Text("Auto-delete")
            } footer: {
                Text("When this is on, an episode or movie downloaded on this iPhone that plays to the very end has its file deleted to free space. Anything only partly watched is never deleted, and downloads on your PC are never deleted automatically.")
            }

            if groups.isEmpty {
                Section("Downloads") {
                    Text("Nothing downloaded yet.")
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.localItems) { item in
                        itemRow(
                            title: VaultQueueBuilder.itemTitle(title: item.title, season: item.season, label: item.label),
                            detail: "On this iPhone · \(VaultQueueBuilder.localSizeString(store: store, item: item))",
                            deleteLabel: "Delete from this iPhone"
                        ) {
                            pendingDelete = .localItem(item)
                        }
                    }
                    ForEach(group.pcItems) { item in
                        itemRow(
                            title: VaultQueueBuilder.itemTitle(title: item.title, season: item.season, label: item.label),
                            detail: "On my PC · \(VaultQueueBuilder.pcSizeString(item: item))",
                            deleteLabel: "Delete from the PC"
                        ) {
                            pendingDelete = .pcItem(item)
                        }
                    }
                    Button("Delete all of \(group.title)", role: .destructive) {
                        pendingDelete = .group(group)
                    }
                    .accessibilityLabel("Delete all downloads of \(group.title)")
                }
            }
        }
        .yapScreen()
        .navigationTitle("Manage downloads")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if pcItems.isEmpty && !store.vaultLibraryCache.isEmpty {
                pcItems = store.vaultLibraryCache
            }
            await refreshPC()
        }
        .confirmationDialog(
            pendingDelete?.title ?? "Delete?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { target in
            Button(target.buttonLabel, role: .destructive) {
                performDelete(target)
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text(target.message)
        }
    }

    private func storageRow(place: String, bytes: Int64, count: Int) -> some View {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let text = "\(place): \(size) across \(count) \(count == 1 ? "file" : "files")"
        return Text(text)
            .accessibilityLabel(text)
    }

    private func itemRow(title: String, detail: String, deleteLabel: String,
                         onDelete: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(deleteLabel, role: .destructive, action: onDelete)
                .font(.subheadline)
                .accessibilityLabel("\(deleteLabel): \(title)")
        }
        .accessibilityElement(children: .contain)
    }

    private func performDelete(_ target: PendingDelete) {
        switch target {
        case .localItem(let item):
            store.removeVaultLocalItem(item)
            Announce.post("Deleted from this iPhone.")
        case .pcItem(let item):
            Task {
                try? await store.client.vaultDelete(id: item.id)
                await refreshPC()
                Announce.post("Deleted from the PC.")
            }
        case .group(let group):
            for item in group.localItems {
                store.removeVaultLocalItem(item)
            }
            let pc = group.pcItems
            Task {
                for item in pc {
                    try? await store.client.vaultDelete(id: item.id)
                }
                await refreshPC()
                Announce.post("Deleted all downloads of \(group.title).")
            }
            if pc.isEmpty {
                Announce.post("Deleted all downloads of \(group.title).")
            }
        }
        pendingDelete = nil
    }

    private func refreshPC() async {
        if let items = try? await store.client.vaultLibrary() {
            pcItems = items
            store.noteVaultLibrary(items)
        }
    }
}
