import Foundation

// MARK: - Bridge contract models

/// One row from GET /adscout/search.
struct SearchResultItem: Codable, Identifiable, Hashable {
    var tmdbId: Int
    var type: String // "movie" or "tv"
    var title: String
    var year: Int?
    var overview: String?

    var id: String { "\(type)-\(tmdbId)" }
    var typeLabel: String { type == "tv" ? "Show" : "Movie" }
    var ref: TitleRef { TitleRef(tmdbId: tmdbId, type: type, title: title, year: year, overview: overview) }
}

struct SearchResponse: Codable {
    var results: [SearchResultItem] = []

    enum CodingKeys: String, CodingKey { case results }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = try c.decodeIfPresent([SearchResultItem].self, forKey: .results) ?? []
    }
}

/// Lightweight identity passed through navigation.
struct TitleRef: Identifiable, Hashable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    /// Carried from search results so the detail screen can
    /// show a summary even before (or without) a fresh
    /// title fetch. The title response's overview wins.
    var overview: String? = nil

    var id: String { "\(type)-\(tmdbId)" }
    var typeLabel: String { type == "tv" ? "Show" : "Movie" }
}

// MARK: - Verdict (GET /adscout/title)

struct ADPInfo: Codable, Equatable {
    var status: String = "unavailable" // found | none | unavailable
    var services: [String] = []

    enum CodingKeys: String, CodingKey { case status, services }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unavailable"
        services = try c.decodeIfPresent([String].self, forKey: .services) ?? []
    }
}

struct VaultVersion: Codable, Equatable, Identifiable {
    var label: String = ""
    var url: String = ""

    var id: String { url.isEmpty ? label : url }

    enum CodingKeys: String, CodingKey { case label, url }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
    }
}

struct VaultInfo: Codable, Equatable {
    var status: String = "unavailable" // found | none | unavailable
    var versions: [VaultVersion] = []

    enum CodingKeys: String, CodingKey { case status, versions }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unavailable"
        versions = try c.decodeIfPresent([VaultVersion].self, forKey: .versions) ?? []
    }
}

struct StremioInfo: Codable, Equatable {
    var status: String = "unavailable" // found | none | unavailable
    var bestName: String?

    enum CodingKeys: String, CodingKey { case status, bestName }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unavailable"
        bestName = try c.decodeIfPresent(String.self, forKey: .bestName)
    }

    /// A stream only counts as found when there is an actual release name.
    var foundName: String? {
        guard status == "found", let name = bestName, !name.isEmpty else { return nil }
        return name
    }
}

/// The full answer for one title.
struct TitleVerdict: Codable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    var imdbId: String?
    var seasons: Int?
    /// Brief plot summary from the bridge; may be empty.
    var overview: String = ""
    /// Shows only, e.g. "Returning Series" or "Ended".
    /// Null for movies and when the bridge doesn't know.
    var showStatus: String?
    var adp: ADPInfo = ADPInfo()
    var vault: VaultInfo = VaultInfo()
    var stremio: StremioInfo = StremioInfo()

    /// Stub used for watchlist/watched actions when the
    /// bridge can't be reached and no verdict is cached.
    init(tmdbId: Int, type: String, title: String, year: Int?, seasons: Int?) {
        self.tmdbId = tmdbId
        self.type = type
        self.title = title
        self.year = year
        self.imdbId = nil
        self.seasons = seasons
        self.overview = ""
        self.showStatus = nil
    }

    enum CodingKeys: String, CodingKey {
        case tmdbId, type, title, year, imdbId, seasons, overview, showStatus
        case adp, vault, stremio
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId) ?? 0
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "movie"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        imdbId = try c.decodeIfPresent(String.self, forKey: .imdbId)
        seasons = try c.decodeIfPresent(Int.self, forKey: .seasons)
        overview = try c.decodeIfPresent(String.self, forKey: .overview) ?? ""
        showStatus = try c.decodeIfPresent(String.self, forKey: .showStatus)
        adp = try c.decodeIfPresent(ADPInfo.self, forKey: .adp) ?? ADPInfo()
        vault = try c.decodeIfPresent(VaultInfo.self, forKey: .vault) ?? VaultInfo()
        stremio = try c.decodeIfPresent(StremioInfo.self, forKey: .stremio) ?? StremioInfo()
    }

    var ref: TitleRef {
        TitleRef(tmdbId: tmdbId, type: type, title: title, year: year,
                 overview: overview.isEmpty ? nil : overview)
    }

    /// One-line status used on watchlist rows.
    var summaryLine: String {
        if vault.status == "found" { return "On Audio Vault" }
        if adp.status == "found", let first = adp.services.first {
            return adp.services.count > 1 ? "AD on \(first) and more" : "AD on \(first)"
        }
        if adp.status == "unavailable" && vault.status == "unavailable" {
            return "Couldn't check last time"
        }
        return "No AD found yet"
    }
}

// MARK: - Season episodes (GET /adscout/season)

struct SeasonEpisode: Codable, Equatable, Identifiable {
    var episode: Int
    var name: String
    var airDate: String?
    var runtime: Int?

    var id: Int { episode }

    enum CodingKeys: String, CodingKey { case episode, name, airDate, runtime }

    init(episode: Int, name: String, airDate: String? = nil, runtime: Int? = nil) {
        self.episode = episode
        self.name = name
        self.airDate = airDate
        self.runtime = runtime
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        episode = try c.decodeIfPresent(Int.self, forKey: .episode) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        airDate = try c.decodeIfPresent(String.self, forKey: .airDate)
        runtime = try c.decodeIfPresent(Int.self, forKey: .runtime)
    }
}

/// One season's episode list, as fetched from the bridge
/// and cached in the snapshot for offline use.
struct SeasonResponse: Codable, Equatable {
    var tmdbId: Int
    var season: Int
    var episodes: [SeasonEpisode] = []

    enum CodingKeys: String, CodingKey { case tmdbId, season, episodes }

    init(tmdbId: Int, season: Int, episodes: [SeasonEpisode]) {
        self.tmdbId = tmdbId
        self.season = season
        self.episodes = episodes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId) ?? 0
        season = try c.decodeIfPresent(Int.self, forKey: .season) ?? 0
        episodes = try c.decodeIfPresent([SeasonEpisode].self, forKey: .episodes) ?? []
    }

    var sortedEpisodes: [SeasonEpisode] { episodes.sorted { $0.episode < $1.episode } }

    func episode(_ number: Int) -> SeasonEpisode? {
        episodes.first { $0.episode == number }
    }
}

// MARK: - Popular (GET /adscout/popular)

/// One row from GET /adscout/popular: a title the bridge
/// has confirmed has audio description, in TMDB
/// popularity order. Which list it arrived in (movies vs
/// shows) supplies its type — the payload carries none.
struct PopularItem: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var title: String
    var year: Int?
    var services: [String] = []

    var id: Int { tmdbId }

    enum CodingKeys: String, CodingKey { case tmdbId, title, year, services }

    init(tmdbId: Int, title: String, year: Int?, services: [String]) {
        self.tmdbId = tmdbId
        self.title = title
        self.year = year
        self.services = services
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId) ?? 0
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        services = try c.decodeIfPresent([String].self, forKey: .services) ?? []
    }

    func ref(as type: String) -> TitleRef {
        TitleRef(tmdbId: tmdbId, type: type, title: title, year: year)
    }

    /// "AD on: Netflix, Prime Video" — shown under the
    /// title and spoken as part of the row's label.
    var servicesLine: String {
        services.isEmpty ? "Audio description available"
                         : "AD on: \(services.joined(separator: ", "))"
    }
}

/// The popular-with-AD lists. Also cached in the app
/// snapshot, so the Popular screen opens instantly on the
/// last good fetch while a fresh one loads.
struct PopularResponse: Codable, Equatable {
    var movies: [PopularItem] = []
    var shows: [PopularItem] = []

    var isEmpty: Bool { movies.isEmpty && shows.isEmpty }

    enum CodingKeys: String, CodingKey { case movies, shows }

    init() {}

    init(movies: [PopularItem], shows: [PopularItem]) {
        self.movies = movies
        self.shows = shows
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        movies = try c.decodeIfPresent([PopularItem].self, forKey: .movies) ?? []
        shows = try c.decodeIfPresent([PopularItem].self, forKey: .shows) ?? []
    }
}

// MARK: - Local state

struct WatchEntry: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    var lastChecked: Date?
    var verdict: TitleVerdict?

    var id: String { "\(type)-\(tmdbId)" }
    var ref: TitleRef { TitleRef(tmdbId: tmdbId, type: type, title: title, year: year) }
}

/// Progress on one season of a show: which episodes he has
/// watched, how many episodes the season has (once fetched),
/// and whether he marked the whole season watched outright.
struct SeasonProgress: Codable, Equatable {
    var season: Int
    var episodeCount: Int?
    var watchedEpisodes: Set<Int> = []
    var markedComplete: Bool = false

    /// A season counts as watched when he marked it complete,
    /// or when the episode count is known and every episode
    /// is ticked.
    var isWatched: Bool {
        if markedComplete { return true }
        guard let count = episodeCount, count > 0 else { return false }
        return Set(1...count).isSubset(of: watchedEpisodes)
    }

    /// Anything ticked or marked at all.
    var hasProgress: Bool {
        markedComplete || !watchedEpisodes.isEmpty
    }

    /// Episodes counted as watched, capped at the known
    /// count; a marked-complete season counts in full.
    var watchedCount: Int {
        guard let count = episodeCount, count > 0 else { return watchedEpisodes.count }
        if markedComplete { return count }
        return min(watchedEpisodes.count, count)
    }
}

struct WatchedEntry: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    /// Movies: the day he marked it watched.
    var watchedDate: Date?
    /// Shows: per-season episode progress.
    var seasonProgress: [SeasonProgress] = []
    /// Shows: total seasons known when last fetched.
    var totalSeasons: Int?

    init(tmdbId: Int, type: String, title: String, year: Int?,
         watchedDate: Date?, seasonProgress: [SeasonProgress], totalSeasons: Int?) {
        self.tmdbId = tmdbId
        self.type = type
        self.title = title
        self.year = year
        self.watchedDate = watchedDate
        self.seasonProgress = seasonProgress
        self.totalSeasons = totalSeasons
    }

    enum CodingKeys: String, CodingKey {
        case tmdbId, type, title, year, watchedDate, seasonProgress, totalSeasons
        /// 1.0/1.1 snapshots stored whole watched seasons
        /// under this key; decoded once and migrated.
        case seasonsWatched
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId) ?? 0
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "movie"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        watchedDate = try c.decodeIfPresent(Date.self, forKey: .watchedDate)
        totalSeasons = try c.decodeIfPresent(Int.self, forKey: .totalSeasons)
        if let progress = try c.decodeIfPresent([SeasonProgress].self, forKey: .seasonProgress) {
            seasonProgress = progress
        } else if let legacy = try c.decodeIfPresent([Int].self, forKey: .seasonsWatched) {
            // Migration: a season he had marked watched in
            // 1.1 becomes a marked-complete season now.
            seasonProgress = legacy.map {
                SeasonProgress(season: $0, episodeCount: nil, watchedEpisodes: [], markedComplete: true)
            }
        } else {
            seasonProgress = []
        }
    }

    /// Explicit encoder: `seasonsWatched` is a decode-only
    /// legacy key, so synthesis can't be used.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tmdbId, forKey: .tmdbId)
        try c.encode(type, forKey: .type)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(year, forKey: .year)
        try c.encodeIfPresent(watchedDate, forKey: .watchedDate)
        try c.encode(seasonProgress, forKey: .seasonProgress)
        try c.encodeIfPresent(totalSeasons, forKey: .totalSeasons)
    }

    var id: String { "\(type)-\(tmdbId)" }
    var ref: TitleRef { TitleRef(tmdbId: tmdbId, type: type, title: title, year: year) }

    // MARK: Derived season state

    func progress(for season: Int) -> SeasonProgress? {
        seasonProgress.first { $0.season == season }
    }

    func isSeasonWatched(_ season: Int) -> Bool {
        progress(for: season)?.isWatched ?? false
    }

    /// Season numbers that count as fully watched.
    /// Specials (season 0) never count toward the show's
    /// main season totals, so they are filtered out here
    /// and in the lines built from this list.
    var seasonsWatched: [Int] {
        seasonProgress.filter { $0.season >= 1 && $0.isWatched }.map { $0.season }.sorted()
    }

    var hasAnyProgress: Bool {
        seasonProgress.contains { $0.hasProgress }
    }

    /// Every season watched, when the total is known.
    var isFullyWatched: Bool {
        guard type == "tv", let total = totalSeasons, total > 0 else { return false }
        return (1...total).allSatisfy { isSeasonWatched($0) }
    }

    var seasonsLine: String {
        let list = seasonsWatched.map(String.init).joined(separator: ", ")
        return list.isEmpty ? "No seasons watched yet" : "Seasons \(list)"
    }

    var progressLine: String? {
        guard type == "tv", let total = totalSeasons, total > 0 else { return nil }
        return "\(seasonsWatched.count) of \(total) seasons"
    }

    /// Seasons started but not finished, fewest first.
    var inProgressSeasons: [SeasonProgress] {
        seasonProgress
            .filter { !$0.isWatched && !($0.watchedEpisodes.isEmpty) }
            .sorted { $0.season < $1.season }
    }

    /// Overall episode totals across the seasons whose
    /// episode counts are known (from progress, or from
    /// `countFor` — the store's episode-list cache).
    /// Nil when no count is known at all.
    func episodeTotals(countFor: (Int) -> Int?) -> (watched: Int, total: Int)? {
        let highest = max(totalSeasons ?? 0, seasonProgress.map { $0.season }.max() ?? 0)
        guard highest > 0 else { return nil }
        var watched = 0
        var total = 0
        for season in 1...highest {
            let progress = self.progress(for: season)
            guard let count = progress?.episodeCount ?? countFor(season), count > 0 else { continue }
            total += count
            if let progress = progress {
                watched += progress.markedComplete ? count : min(progress.watchedEpisodes.count, count)
            }
        }
        return total > 0 ? (watched, total) : nil
    }
}

/// One "keep watching" row on Home: the next episode he
/// hasn't seen in a show he has started.
struct ContinueItem: Identifiable {
    var ref: TitleRef
    var season: Int
    var episode: Int
    var episodeName: String?

    var id: String { "\(ref.id)-s\(season)e\(episode)" }

    var line: String {
        var text = "\(ref.title) — Season \(season), Episode \(episode)"
        if let name = episodeName, !name.isEmpty { text += ": \(name)" }
        return text
    }
}

/// A "New for you" hit on Home, produced by watchlist diffing.
struct Hit: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var reason: String
    var date: Date

    var id: String { "\(type)-\(tmdbId)-\(reason)" }
    var ref: TitleRef { TitleRef(tmdbId: tmdbId, type: type, title: title, year: nil) }
}
