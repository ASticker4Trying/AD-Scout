import Foundation

enum BridgeError: Error {
    case badSettings
    case http(Int)
    case unreachable
}

/// Talks to the AD Scout endpoints on the user's own self-hosted bridge.
/// Patient timeouts: the bridge sometimes has to fetch and
/// parse slow listing sites, so nothing here is in a hurry.
struct BridgeClient {
    var baseURLString: String
    var key: String

    private func makeSession(requestTimeout: TimeInterval, resourceTimeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }

    private var session: URLSession { makeSession(requestTimeout: 30, resourceTimeout: 90) }

    /// The popular list's first-ever build server-side can
    /// take up to a minute, so this session waits longer
    /// before giving up. Later calls are cached bridge-side
    /// and come back fast.
    private var slowSession: URLSession { makeSession(requestTimeout: 90, resourceTimeout: 120) }

    private func makeRequest(path: String, queryItems: [URLQueryItem]) throws -> URLRequest {
        let trimmed = baseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard var components = URLComponents(string: trimmed + path) else {
            throw BridgeError.badSettings
        }
        if !queryItems.isEmpty { components.queryItems = queryItems }
        guard let url = components.url else { throw BridgeError.badSettings }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "X-Bridge-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func get<T: Decodable>(path: String, queryItems: [URLQueryItem]) async throws -> T {
        try await get(path: path, queryItems: queryItems, session: session)
    }

    private func get<T: Decodable>(path: String, queryItems: [URLQueryItem], session: URLSession) async throws -> T {
        let request = try makeRequest(path: path, queryItems: queryItems)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw BridgeError.unreachable
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw BridgeError.http(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw BridgeError.unreachable
        }
    }

    func search(query: String) async throws -> [SearchResultItem] {
        let response: SearchResponse = try await get(
            path: "/adscout/search",
            queryItems: [URLQueryItem(name: "q", value: query)]
        )
        return response.results
    }

    /// The region only steers the bridge's TMDB
    /// watch-providers lookup (1.7); the AD verdict itself
    /// is region-independent. Bridges older than 1.7
    /// ignore the parameter and simply return no
    /// providers field.
    func title(tmdbId: Int, type: String, region: String = "US") async throws -> TitleVerdict {
        return try await get(
            path: "/adscout/title",
            queryItems: [
                URLQueryItem(name: "tmdbId", value: String(tmdbId)),
                URLQueryItem(name: "type", value: type),
                URLQueryItem(name: "region", value: region)
            ]
        )
    }

    func season(tmdbId: Int, season: Int) async throws -> SeasonResponse {
        return try await get(
            path: "/adscout/season",
            queryItems: [
                URLQueryItem(name: "tmdbId", value: String(tmdbId)),
                URLQueryItem(name: "season", value: String(season))
            ]
        )
    }

    /// The most popular movies and shows confirmed to have
    /// AD. Uses the slow session: the first-ever call can
    /// take up to a minute while the bridge builds the list.
    func popular() async throws -> PopularResponse {
        return try await get(path: "/adscout/popular", queryItems: [], session: slowSession)
    }

    /// Movies and shows that most recently gained AD,
    /// per the Audio Description Project's recent
    /// additions. Same payload shape as /adscout/popular
    /// (see docs/newly-described-endpoint.md). Uses the
    /// slow session for the same reason. Bridges that
    /// don't serve it yet answer 404, which `get` surfaces
    /// as BridgeError.http(404).
    func newlyDescribed() async throws -> PopularResponse {
        return try await get(path: "/adscout/newly-described", queryItems: [], session: slowSession)
    }

    /// Cheap reachability check for Settings' Test
    /// connection button: the bridge's open /health route,
    /// with a short timeout so a dead address fails fast.
    func ping() async -> Bool {
        guard let request = try? makeRequest(path: "/health", queryItems: []) else { return false }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let pingSession = URLSession(configuration: config)
        guard let (_, response) = try? await pingSession.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }
}
