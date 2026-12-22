import SwiftUI

/// Builds player queues from downloaded vault items, local
/// or PC — shared by the Downloads screen and title pages.
enum VaultQueueBuilder {
    /// Episode number for watched sync (2.3): parsed
    /// from the vault's "S04E01"-style name when present,
    /// else the episode's place in the list.
    static func episodeNumber(name: String, fallback: Int) -> Int {
        let pattern = #"(?i)S\d{1,2}E(\d{1,3})"#
        if let range = name.range(of: pattern, options: .regularExpression),
           let value = Int(name[range].split(separator: "E").last ?? "") {
            return value
        }
        // The regex above matched on the whole SxxEyy token;
        // extract the digits after E directly to be safe.
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
           match.numberOfRanges > 1,
           let r = Range(match.range(at: 1), in: name),
           let value = Int(name[r]) {
            return value
        }
        return fallback
    }

    static func itemTitle(title: String, season: Int?, label: String) -> String {
        var text = title
        if let season { text += " — Season \(season)" }
        else if !label.isEmpty { text += " — \(label)" }
        return text
    }

    static func localQueue(store: ScoutStore, item: VaultLocalItem) -> [VaultPlayable] {
        let show = itemTitle(title: item.title, season: item.season, label: item.label)
        return item.episodes.enumerated().map { ix, ep in
            VaultPlayable(
                positionKey: "local:\(item.id):\(ep.file)",
                showTitle: show,
                episodeName: ep.name,
                url: store.vaultLocalFileURL(item: item, episode: ep),
                tmdbId: item.tmdbId ?? 0,
                rawTitle: item.title,
                mediaType: item.type,
                season: item.season,
                episodeNumber: episodeNumber(name: ep.name, fallback: ix + 1),
                seasonEpisodeCount: item.episodes.count
            )
        }
    }

    static func pcQueue(store: ScoutStore, item: VaultLibraryItem) -> [VaultPlayable] {
        let show = itemTitle(title: item.title, season: item.season, label: item.label)
        let client = store.client
        return item.episodes.enumerated().compactMap { ix, ep in
            guard let url = client.vaultStreamURL(item: item.id, ep: ep.id) else { return nil }
            return VaultPlayable(
                positionKey: "pc:\(item.id):\(ep.id)",
                showTitle: show,
                episodeName: ep.name,
                url: url,
                headers: client.streamHeaders,
                tmdbId: item.tmdbId ?? 0,
                rawTitle: item.title,
                mediaType: item.type,
                season: item.season,
                episodeNumber: episodeNumber(name: ep.name, fallback: ix + 1),
                seasonEpisodeCount: item.episodes.count
            )
        }
    }

    /// Queues for a whole title (2.6): one per downloaded
    /// item, seasons in ascending order — the input the
    /// resume logic scans.
    static func queues(store: ScoutStore, local: [VaultLocalItem], pc: [VaultLibraryItem]) -> [[VaultPlayable]] {
        var pairs: [(season: Int, queue: [VaultPlayable])] = []
        for item in local { pairs.append((item.season ?? 0, localQueue(store: store, item: item))) }
        for item in pc { pairs.append((item.season ?? 0, pcQueue(store: store, item: item))) }
        return pairs.sorted { $0.season < $1.season }.map { $0.queue }
    }

    /// Where he is in a playable (2.6), from the shared
    /// watched store.
    static func playableWatched(_ playable: VaultPlayable, store: ScoutStore) -> Bool {
        guard playable.tmdbId > 0 else { return false }
        if playable.mediaType == "movie" {
            return store.isVaultMovieWatched(tmdbId: playable.tmdbId, type: playable.mediaType)
        }
        guard let season = playable.season else { return false }
        return store.isVaultEpisodeWatched(tmdbId: playable.tmdbId, type: playable.mediaType,
                                           season: season, episode: playable.episodeNumber)
    }

    /// A place to pick listening back up (2.6).
    struct ResumeSpot {
        var queue: [VaultPlayable]
        var index: Int
        /// True when the episode is part-way through;
        /// false when it's simply the next unwatched one.
        var isResume: Bool
        var minutesLeft: Int?
    }

    /// The resume spot across a title's queues (2.6): the
    /// earliest in-progress episode wins; if nothing is
    /// in progress, the earliest unwatched episode; if
    /// everything is watched, nil.
    static func resumeSpot(store: ScoutStore, queues: [[VaultPlayable]]) -> ResumeSpot? {
        var firstFresh: ResumeSpot?
        for queue in queues {
            for (ix, playable) in queue.enumerated() {
                let pos = store.vaultPosition(forKey: playable.positionKey)
                let dur = store.vaultDurations[playable.positionKey] ?? 0
                if pos > 5 && (dur <= 0 || pos < dur - 10) {
                    return ResumeSpot(queue: queue, index: ix, isResume: true,
                                      minutesLeft: dur > 0 ? max(1, Int((dur - pos) / 60)) : nil)
                }
                if firstFresh == nil && !playableWatched(playable, store: store) {
                    firstFresh = ResumeSpot(queue: queue, index: ix, isResume: false, minutesLeft: nil)
                }
            }
        }
        return firstFresh
    }

    /// "Friends — Season 5 · 12 minutes left" for a
    /// resume row's detail line.
    static func spotDetail(_ spot: ResumeSpot) -> String {
        let playable = spot.queue[spot.index]
        if let minutes = spot.minutesLeft {
            return "\(playable.showTitle) · \(minutes) minutes left"
        }
        return playable.showTitle
    }

    /// Just the size ("812 MB") of a phone download,
    /// measured from the files themselves (2.5).
    static func localSizeString(store: ScoutStore, item: VaultLocalItem) -> String {
        var bytes: Int64 = 0
        for ep in item.episodes {
            let url = store.vaultLocalFileURL(item: item, episode: ep)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber {
                bytes += size.int64Value
            }
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Just the size of a PC item, from the bridge's
    /// per-episode sizes (2.5).
    static func pcSizeString(item: VaultLibraryItem) -> String {
        let bytes = item.episodes.reduce(Int64(0)) { $0 + Int64($1.size) }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// One show or movie in the Library (2.6): every
/// downloaded item for the same title, on the phone and
/// on the PC, grouped together.
struct VaultShowGroup: Identifiable {
    var id: String
    var title: String
    var type: String
    var tmdbId: Int?
    var localItems: [VaultLocalItem] = []
    var pcItems: [VaultLibraryItem] = []

    var summaryLine: String {
        var parts: [String] = []
        let localCount = localItems.count
        let pcCount = pcItems.count
        if type == "movie" {
            parts.append("Movie")
            if localCount + pcCount > 1 {
                parts.append("\(localCount + pcCount) versions")
            }
        } else {
            let seasons = Set(localItems.compactMap { $0.season } + pcItems.compactMap { $0.season }).count
            if seasons > 0 {
                parts.append(seasons == 1 ? "1 season" : "\(seasons) seasons")
            } else {
                let items = localCount + pcCount
                parts.append(items == 1 ? "1 item" : "\(items) items")
            }
            let episodes = localItems.reduce(0) { $0 + $1.episodes.count }
                + pcItems.reduce(0) { $0 + $1.episodes.count }
            parts.append(episodes == 1 ? "1 episode" : "\(episodes) episodes")
        }
        if localCount > 0 && pcCount > 0 {
            parts.append("\(localCount) on this iPhone, \(pcCount) on my PC")
        } else if localCount > 0 {
            parts.append("On this iPhone")
        } else {
            parts.append("On my PC")
        }
        return parts.joined(separator: " · ")
    }
}

/// Group the flat item lists into shows (2.6), keyed by
/// TMDB id when the items carry one, else by title.
func vaultShowGroups(local: [VaultLocalItem], pc: [VaultLibraryItem]) -> [VaultShowGroup] {
    var byID: [String: VaultShowGroup] = [:]
    var order: [String] = []
    func key(type: String, tmdbId: Int?, title: String) -> String {
        if let tmdbId, tmdbId > 0 { return "\(type)-\(tmdbId)" }
        return "title-\(type)-\(title.lowercased())"
    }
    for item in local {
        let k = key(type: item.type, tmdbId: item.tmdbId, title: item.title)
        if byID[k] == nil {
            byID[k] = VaultShowGroup(id: k, title: item.title, type: item.type, tmdbId: item.tmdbId)
            order.append(k)
        }
        byID[k]?.localItems.append(item)
    }
    for item in pc {
        let k = key(type: item.type, tmdbId: item.tmdbId, title: item.title)
        if byID[k] == nil {
            byID[k] = VaultShowGroup(id: k, title: item.title, type: item.type, tmdbId: item.tmdbId)
            order.append(k)
        }
        byID[k]?.pcItems.append(item)
    }
    return order.compactMap { byID[$0] }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
}

/// One downloaded item inside a show (2.6): a season on
/// one device, or a movie version.
struct VaultSeasonEntry: Identifiable {
    var id: String
    var season: Int?
    var label: String
    var title: String
    var type: String
    var tmdbId: Int?
    var local: VaultLocalItem?
    var pc: VaultLibraryItem?

    var isLocal: Bool { local != nil }
    var episodeCount: Int { local?.episodes.count ?? pc?.episodes.count ?? 0 }
    var episodeNames: [String] {
        local?.episodes.map { $0.name } ?? pc?.episodes.map { $0.name } ?? []
    }
    var rowTitle: String {
        if let season { return "Season \(season)" }
        if type == "movie" { return label.isEmpty ? "Movie" : label }
        return label.isEmpty ? "Specials" : label
    }
}

func vaultSeasonEntries(of group: VaultShowGroup) -> [VaultSeasonEntry] {
    var entries: [VaultSeasonEntry] = []
    for item in group.localItems {
        entries.append(VaultSeasonEntry(id: "local:\(item.id)", season: item.season, label: item.label,
                                        title: item.title, type: item.type, tmdbId: item.tmdbId,
                                        local: item, pc: nil))
    }
    for item in group.pcItems {
        entries.append(VaultSeasonEntry(id: "pc:\(item.id)", season: item.season, label: item.label,
                                        title: item.title, type: item.type, tmdbId: item.tmdbId,
                                        local: nil, pc: item))
    }
    return entries.sorted { ($0.season ?? 0) < ($1.season ?? 0) }
}

/// The Library (2.6): a list of shows; a show opens its
/// seasons; a season opens its episodes. In-progress
/// downloads and the PC's fetch jobs stay on this front
/// page, along with a Continue Watching strip whose rows
/// play directly.
struct VaultDownloadsView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    @EnvironmentObject private var downloads: VaultDownloadCenter
    @State private var pcItems: [VaultLibraryItem] = []
    @State private var jobs: [VaultJob] = []
    @State private var pcReached = false
    @State private var pcFailed = false
    @State private var libraryQuery = ""
    @State private var retryJob: VaultJob?
    @State private var lastOpenedGroup: String?
    @AccessibilityFocusState private var focusedGroup: String?

    private struct ContinueEntry: Identifiable {
        var group: VaultShowGroup
        var spot: VaultQueueBuilder.ResumeSpot
        var id: String { group.id }
    }

    private var groups: [VaultShowGroup] {
        vaultShowGroups(local: filteredLocal, pc: filteredPC)
    }

    private var continueEntries: [ContinueEntry] {
        groups.compactMap { group in
            guard let spot = VaultQueueBuilder.resumeSpot(
                store: store,
                queues: VaultQueueBuilder.queues(store: store, local: group.localItems, pc: group.pcItems)
            ) else { return nil }
            return ContinueEntry(group: group, spot: spot)
        }
    }

    var body: some View {
        List {
            if player.current != nil {
                Section {
                    Button("Now playing: \(player.current?.episodeName ?? "")") {
                        player.showPlayer = true
                    }
                    .accessibilityLabel("Now playing: \(player.current?.episodeName ?? ""). Open the player.")
                }
            }

            if !downloads.active.isEmpty {
                Section("Downloading to this iPhone") {
                    ForEach(downloads.active) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.displayTitle)
                            Text(phoneDownloadText(entry))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if entry.state == "failed" {
                                Button("Dismiss") { downloads.dismiss(entry) }
                                    .font(.footnote)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            continueWatchingSection
            showsSection

            if !jobs.isEmpty {
                Section("Fetching on the PC") {
                    ForEach(jobs) { job in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.label.isEmpty ? job.title : "\(job.title) — \(job.label)")
                            Text(jobText(job))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if (job.state == "failed" || job.state == "needs-login"), job.url != nil {
                                Button("Sign in and try again") { retryJob = job }
                                    .font(.footnote)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SettingsView()
                } label: {
                    Label("Settings", systemImage: "gear")
                }
            }
        }
        .task {
            // Live while he's looking at it (2.5): a PC
            // download landing shows up on its own.
            while !Task.isCancelled {
                await refreshPC()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
        .refreshable { await refreshPC() }
        .searchable(text: $libraryQuery, prompt: "Search downloads")
        .onAppear {
            // Back from a show: land on its row again.
            if let lastOpenedGroup { focusedGroup = lastOpenedGroup }
        }
        .sheet(item: $retryJob) { job in
            NavigationStack {
                VaultBrowserView(
                    startURL: URL(string: job.url ?? "") ?? URL(string: "https://audiovault.net")!,
                    context: VaultContext(
                        title: job.title, type: job.type ?? "tv",
                        season: job.season, label: job.label, tmdbId: job.tmdbId
                    )
                )
            }
        }
    }

    /// Continue Watching (2.6): in-progress and
    /// next-unwatched episodes across every download —
    /// and these rows play, they don't open a list.
    @ViewBuilder
    private var continueWatchingSection: some View {
        let entries = continueEntries
        if !entries.isEmpty {
            Section("Continue watching") {
                ForEach(entries) { entry in
                    let playable = entry.spot.queue[entry.spot.index]
                    let detail = VaultQueueBuilder.spotDetail(entry.spot)
                    Button {
                        player.play(queue: entry.spot.queue, startingAt: entry.spot.index)
                        player.showPlayer = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(entry.spot.isResume ? "Resume" : "Play") \(playable.episodeName)")
                            Text(detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("\(entry.spot.isResume ? "Resume" : "Play") \(playable.episodeName). \(detail).")
                }
            }
        }
    }

    @ViewBuilder
    private var showsSection: some View {
        Section("Shows and movies") {
            if groups.isEmpty {
                Text(showsEmptyText)
                    .foregroundStyle(.secondary)
            }
            ForEach(groups) { group in
                NavigationLink {
                    LibraryShowView(groupID: group.id, fallbackTitle: group.title,
                                    lastOpenedGroup: $lastOpenedGroup)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title)
                            .font(.headline)
                        Text(group.summaryLine)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("\(group.title). \(group.summaryLine).")
                .accessibilityFocused($focusedGroup, equals: group.id)
            }
            if !pcItems.isEmpty || !store.vaultLocal.isEmpty {
                Button("Refresh the PC library") {
                    Task { await refreshPC() }
                }
            }
        }
    }

    private var showsEmptyText: String {
        if pcFailed && store.vaultLocal.isEmpty {
            return "Couldn't reach the PC. Check it's on and awake, then pull down to try again."
        }
        if !pcReached && store.vaultLocal.isEmpty {
            return "Checking the PC…"
        }
        if libraryQuery.isEmpty {
            return "Nothing downloaded yet. Open a title's Audio Vault page and download a season to this iPhone or your PC."
        }
        return "No downloads match that search."
    }

    private func jobText(_ job: VaultJob) -> String {
        switch job.state {
        case "queued": return "Waiting to start on the PC."
        case "downloading": return "Downloading on the PC…"
        case "unpacking": return "Unpacking on the PC…"
        case "done": return job.note ?? "On the PC — find it in Shows and movies."
        case "needs-login":
            return "The Vault session expired. Open any title's Audio Vault page, sign in again, and send the download once more."
        case "failed": return "Failed: \(job.error ?? "unknown error")"
        default: return job.state
        }
    }

    private var filteredLocal: [VaultLocalItem] {
        libraryQuery.isEmpty
            ? store.vaultLocal
            : store.vaultLocal.filter { $0.title.localizedCaseInsensitiveContains(libraryQuery) }
    }

    private var filteredPC: [VaultLibraryItem] {
        libraryQuery.isEmpty
            ? pcItems
            : pcItems.filter { $0.title.localizedCaseInsensitiveContains(libraryQuery) }
    }

    private func phoneDownloadText(_ entry: ActivePhoneDownload) -> String {
        switch entry.state {
        case "unpacking": return "Unpacking…"
        case "failed": return "Didn't finish: \(entry.error ?? "unknown error")"
        default: return "Downloading… \(entry.percent) percent."
        }
    }

    private func refreshPC() async {
        do {
            let items = try await store.client.vaultLibrary()
            pcItems = items
            pcReached = true
            pcFailed = false
        } catch {
            pcFailed = true
        }
        if let fetched = try? await store.client.vaultJobs() {
            jobs = fetched
        }
        // Keep the position store honest (2.5): drop
        // entries for episodes that no longer exist.
        if pcReached {
            var valid = Set<String>()
            for item in store.vaultLocal {
                for ep in item.episodes { valid.insert("local:\(item.id):\(ep.file)") }
            }
            for item in pcItems {
                for ep in item.episodes { valid.insert("pc:\(item.id):\(ep.id)") }
            }
            store.pruneVaultPositions(validKeys: valid)
        }
    }
}

/// One show's page in the Library (2.6): a Continue row,
/// then its seasons. Reads the phone's downloads live
/// from the store and polls the PC like the Library
/// front page does, so a landing download appears here
/// too.
struct LibraryShowView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    let groupID: String
    let fallbackTitle: String
    @Binding var lastOpenedGroup: String?
    @State private var pcItems: [VaultLibraryItem] = []

    private var group: VaultShowGroup? {
        vaultShowGroups(local: store.vaultLocal, pc: pcItems).first { $0.id == groupID }
    }

    var body: some View {
        List {
            if let group {
                continueSection(group)
                Section(group.type == "movie" ? "Downloaded" : "Seasons") {
                    ForEach(vaultSeasonEntries(of: group)) { entry in
                        NavigationLink {
                            LibrarySeasonView(entryID: entry.id, fallbackTitle: group.title)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.rowTitle)
                                    .font(.headline)
                                Text(seasonDetail(entry))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityLabel("\(entry.rowTitle). \(seasonDetail(entry)).")
                    }
                }
            } else {
                Text("This download isn't here anymore.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(group?.title ?? fallbackTitle)
        .task {
            while !Task.isCancelled {
                if let items = try? await store.client.vaultLibrary() {
                    pcItems = items
                }
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
        .onAppear { lastOpenedGroup = groupID }
    }

    @ViewBuilder
    private func continueSection(_ group: VaultShowGroup) -> some View {
        if let spot = VaultQueueBuilder.resumeSpot(
            store: store,
            queues: VaultQueueBuilder.queues(store: store, local: group.localItems, pc: group.pcItems)
        ) {
            let playable = spot.queue[spot.index]
            let detail = VaultQueueBuilder.spotDetail(spot)
            Section("Continue") {
                Button {
                    player.play(queue: spot.queue, startingAt: spot.index)
                    player.showPlayer = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(spot.isResume ? "Resume" : "Play") \(playable.episodeName)")
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("\(spot.isResume ? "Resume" : "Play") \(playable.episodeName). \(detail).")
            }
        }
    }

    private func seasonDetail(_ entry: VaultSeasonEntry) -> String {
        var parts: [String] = [entry.isLocal ? "On this iPhone" : "On my PC"]
        if entry.season != nil && !entry.label.isEmpty {
            parts.append(entry.label)
        }
        parts.append(entry.episodeCount == 1 ? "1 episode" : "\(entry.episodeCount) episodes")
        if let size = entry.isLocal
            ? entry.local.map({ VaultQueueBuilder.localSizeString(store: store, item: $0) })
            : entry.pc.map({ VaultQueueBuilder.pcSizeString(item: $0) }) {
            parts.append(size)
        }
        if entry.type == "movie" {
            if let tmdbId = entry.tmdbId, tmdbId > 0,
               store.isVaultMovieWatched(tmdbId: tmdbId, type: entry.type) {
                parts.append("Watched")
            }
        } else if let season = entry.season, let tmdbId = entry.tmdbId, tmdbId > 0 {
            let watched = entry.episodeNames.enumerated().filter { ix, name in
                store.isVaultEpisodeWatched(
                    tmdbId: tmdbId, type: entry.type, season: season,
                    episode: VaultQueueBuilder.episodeNumber(name: name, fallback: ix + 1))
            }.count
            if watched > 0 {
                parts.append("\(watched) of \(entry.episodeNames.count) watched")
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// One season's page in the Library (2.6): the episode
/// list, with play, per-episode watched toggles and
/// deletes — plus mark-the-whole-season and deleting
/// the whole download, which used to live on the flat
/// Library list.
struct LibrarySeasonView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    @Environment(\.dismiss) private var dismiss
    let entryID: String
    let fallbackTitle: String
    @State private var pcItems: [VaultLibraryItem] = []
    @State private var confirmDelete = false

    private var entry: VaultSeasonEntry? {
        if entryID.hasPrefix("local:") {
            let id = String(entryID.dropFirst("local:".count))
            guard let item = store.vaultLocal.first(where: { $0.id == id }) else { return nil }
            return VaultSeasonEntry(id: entryID, season: item.season, label: item.label,
                                    title: item.title, type: item.type, tmdbId: item.tmdbId,
                                    local: item, pc: nil)
        }
        let id = String(entryID.dropFirst("pc:".count))
        guard let item = pcItems.first(where: { $0.id == id }) else { return nil }
        return VaultSeasonEntry(id: entryID, season: item.season, label: item.label,
                                title: item.title, type: item.type, tmdbId: item.tmdbId,
                                local: nil, pc: item)
    }

    var body: some View {
        List {
            if let entry {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(VaultQueueBuilder.itemTitle(title: entry.title, season: entry.season, label: entry.label))
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text(headerDetail(entry))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if entry.season != nil {
                    Section("Episodes") {
                        episodeRows(entry)
                    }
                } else {
                    Section {
                        episodeRows(entry)
                    }
                }

                Section {
                    if let markAll = markAllState(entry) {
                        Button(markAll.label) { markAllWatched(entry, target: markAll.target) }
                    }
                    Button(deleteLabel(entry), role: .destructive) { confirmDelete = true }
                }
            } else {
                Text("This download isn't here anymore.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(seasonNavTitle)
        .task {
            while !Task.isCancelled {
                if let items = try? await store.client.vaultLibrary() {
                    pcItems = items
                }
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
        .confirmationDialog(
            "Delete this download?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(entry?.isLocal == true ? "Delete from this iPhone" : "Delete from the PC",
                   role: .destructive) {
                deleteItem()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(entry.map {
                "\($0.title) and its episodes will be removed from \(entry?.isLocal == true ? "this iPhone" : "the PC")."
            } ?? "")
        }
    }

    private var seasonNavTitle: String {
        if let entry, let season = entry.season { return "Season \(season)" }
        return entry?.title ?? fallbackTitle
    }

    private func headerDetail(_ entry: VaultSeasonEntry) -> String {
        var parts: [String] = [entry.isLocal ? "On this iPhone" : "On my PC"]
        parts.append(entry.episodeCount == 1 ? "1 episode" : "\(entry.episodeCount) episodes")
        if let size = entry.isLocal
            ? entry.local.map({ VaultQueueBuilder.localSizeString(store: store, item: $0) })
            : entry.pc.map({ VaultQueueBuilder.pcSizeString(item: $0) }) {
            parts.append(size)
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func episodeRows(_ entry: VaultSeasonEntry) -> some View {
        if let item = entry.local {
            ForEach(Array(item.episodes.enumerated()), id: \.element.id) { ix, ep in
                let state = watchedState(item: (item.title, item.type, item.season, item.tmdbId),
                                         episodeName: ep.name, fallback: ix + 1,
                                         episodeCount: item.episodes.count)
                episodeButton(
                    name: ep.name,
                    progressKey: "local:\(item.id):\(ep.file)",
                    watched: state.watched,
                    onToggleWatched: state.toggle
                ) {
                    player.play(queue: VaultQueueBuilder.localQueue(store: store, item: item),
                                startingAt: ix)
                    player.showPlayer = true
                }
                .swipeActions(edge: .trailing) {
                    Button("Delete episode", role: .destructive) {
                        store.removeVaultLocalEpisode(item: item, episode: ep)
                    }
                }
            }
        } else if let item = entry.pc {
            ForEach(Array(item.episodes.enumerated()), id: \.element.id) { ix, ep in
                let state = watchedState(item: (item.title, item.type, item.season, item.tmdbId),
                                         episodeName: ep.name, fallback: ix + 1,
                                         episodeCount: item.episodes.count)
                episodeButton(
                    name: ep.name,
                    progressKey: "pc:\(item.id):\(ep.id)",
                    watched: state.watched,
                    onToggleWatched: state.toggle
                ) {
                    player.play(queue: VaultQueueBuilder.pcQueue(store: store, item: item),
                                startingAt: ix)
                    player.showPlayer = true
                }
                .swipeActions(edge: .trailing) {
                    Button("Delete episode", role: .destructive) {
                        Task {
                            try? await store.client.vaultDeleteEpisode(id: item.id, ep: ep.id)
                            if let items = try? await store.client.vaultLibrary() {
                                pcItems = items
                            }
                        }
                    }
                }
            }
        }
    }

    private func episodeButton(name: String, progressKey: String,
                               watched: Bool,
                               onToggleWatched: (() -> Void)? = nil,
                               action: @escaping () -> Void) -> some View {
        let progress = store.vaultProgressText(forKey: progressKey)
        let timeLeft = store.vaultTimeLeftText(forKey: progressKey)
        let detail = [progress, timeLeft].filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                action()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Play \(name)")
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if watched {
                        Text("Watched")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityLabel("Play \(name)." + (detail.isEmpty ? "" : " \(detail).") + (watched ? " Watched." : ""))
            if let onToggleWatched {
                Button(watched ? "Mark as not watched" : "Mark as watched") {
                    onToggleWatched()
                }
                .font(.footnote)
            }
        }
    }

    /// The watched state + toggle for one vault episode
    /// (2.3). A nil toggle means the item has no TMDB id
    /// to sync against.
    private func watchedState(item: (title: String, type: String, season: Int?, tmdbId: Int?),
                              episodeName: String, fallback: Int, episodeCount: Int)
        -> (watched: Bool, toggle: (() -> Void)?) {
        guard let tmdbId = item.tmdbId, tmdbId > 0 else { return (false, nil) }
        if item.type == "movie" {
            let isWatched = store.isVaultMovieWatched(tmdbId: tmdbId, type: item.type)
            return (isWatched, {
                _ = store.toggleWatchedMovie(TitleVerdict(tmdbId: tmdbId, type: item.type,
                                                          title: item.title, year: nil, seasons: nil))
            })
        }
        guard let season = item.season else { return (false, nil) }
        let episode = VaultQueueBuilder.episodeNumber(name: episodeName, fallback: fallback)
        let isWatched = store.isVaultEpisodeWatched(tmdbId: tmdbId, type: item.type,
                                                    season: season, episode: episode)
        return (isWatched, {
            store.setVaultEpisodeWatched(tmdbId: tmdbId, type: item.type, title: item.title,
                                         season: season, episode: episode,
                                         episodeCount: episodeCount, watched: !isWatched)
        })
    }

    /// The mark-whole-season action this page can offer
    /// (2.6), or nil when the item has no TMDB id.
    private func markAllState(_ entry: VaultSeasonEntry) -> (label: String, target: Bool)? {
        guard let tmdbId = entry.tmdbId, tmdbId > 0 else { return nil }
        if entry.type == "movie" {
            let watched = store.isVaultMovieWatched(tmdbId: tmdbId, type: entry.type)
            return (watched ? "Mark as not watched" : "Mark as watched", !watched)
        }
        guard let season = entry.season else { return nil }
        let states = entry.episodeNames.enumerated().map { ix, name in
            store.isVaultEpisodeWatched(
                tmdbId: tmdbId, type: entry.type, season: season,
                episode: VaultQueueBuilder.episodeNumber(name: name, fallback: ix + 1))
        }
        guard !states.isEmpty else { return nil }
        let target = states.contains(false)
        return (target ? "Mark season watched" : "Mark season as not watched", target)
    }

    private func markAllWatched(_ entry: VaultSeasonEntry, target: Bool) {
        guard let tmdbId = entry.tmdbId, tmdbId > 0 else { return }
        if entry.type == "movie" {
            if store.isVaultMovieWatched(tmdbId: tmdbId, type: entry.type) != target {
                _ = store.toggleWatchedMovie(TitleVerdict(tmdbId: tmdbId, type: entry.type,
                                                          title: entry.title, year: nil, seasons: nil))
            }
            return
        }
        guard let season = entry.season else { return }
        let names = entry.episodeNames
        for (ix, name) in names.enumerated() {
            store.setVaultEpisodeWatched(
                tmdbId: tmdbId, type: entry.type, title: entry.title,
                season: season,
                episode: VaultQueueBuilder.episodeNumber(name: name, fallback: ix + 1),
                episodeCount: names.count, watched: target)
        }
        Announce.post(target
            ? "\(entry.title) Season \(season) marked as watched."
            : "\(entry.title) Season \(season) marked as not watched.")
    }

    private func deleteLabel(_ entry: VaultSeasonEntry) -> String {
        if let season = entry.season {
            return entry.isLocal
                ? "Delete Season \(season) from this iPhone"
                : "Delete Season \(season) from the PC"
        }
        return entry.isLocal ? "Delete from this iPhone" : "Delete from the PC"
    }

    private func deleteItem() {
        guard let entry else { return }
        if let item = entry.local {
            store.removeVaultLocalItem(item)
            dismiss()
        } else if let item = entry.pc {
            Task {
                try? await store.client.vaultDelete(id: item.id)
                dismiss()
            }
        }
    }
}
