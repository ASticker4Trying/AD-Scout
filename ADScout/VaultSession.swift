import Foundation
import SwiftUI
import WebKit

/// Whether the Audio Vault sign-in in the in-app
/// browser is still good (2.7.5). Three states, because
/// honesty needs all three: alive (the vault answered
/// as a signed-in member), expired (the vault bounced
/// the probe to its login page, showed its login form,
/// or no vault cookies exist at all), and unknown (the
/// probe couldn't get an answer — no verdict, and
/// nothing in the app treats unknown as expired).
enum VaultSessionState: Equatable {
    case unknown
    case alive
    case expired
}

/// The Vault session health check (2.7.5). The sign-in
/// lives in the vault browser's cookie store — the
/// default WKWebsiteDataStore, shared by every web view
/// the app makes — so the probe can run without opening
/// the browser: it takes the vault's cookies from that
/// store and asks the vault's own front page for itself,
/// signed in. The vault's established tell (the same
/// one the browser watches for) is the bounce to
/// /login; a page carrying a sign-out link is the
/// positive proof of life, and a password form with no
/// sign-out link is the login page served in place.
///
/// Checked on launch and again before every vault send
/// or download (through VaultBrowserModel's gate).
/// Entering the expired state is announced once; the
/// persistent banner lives on Home.
@MainActor
final class VaultSessionMonitor: ObservableObject {
    @Published private(set) var state: VaultSessionState = .unknown
    @Published private(set) var lastChecked: Date?

    static let vaultHost = "audiovault.net"
    static let vaultHome = URL(string: "https://audiovault.net/")!

    /// Runs the probe and folds the answer into the
    /// published state. A probe that can't answer leaves
    /// the state alone.
    @discardableResult
    func probeNow() async -> VaultSessionState {
        let result = await Self.probe()
        lastChecked = Date()
        if result != .unknown {
            let wasExpired = state == .expired
            state = result
            if result == .expired && !wasExpired {
                Announce.post("Your Audio Vault sign-in has expired. Sign in again from the Home tab before downloading from the Vault.")
            }
        }
        return state
    }

    /// The probe itself: cookies from the browser's
    /// store, one request to the vault's front page,
    /// redirects followed by the session (the response
    /// that comes back describes the FINAL page, which
    /// is where a login bounce lands).
    private static func probe() async -> VaultSessionState {
        let cookies = await vaultCookies()
        guard !cookies.isEmpty else { return .expired }
        var request = URLRequest(url: vaultHome)
        request.setValue(
            cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "),
            forHTTPHeaderField: "Cookie"
        )
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return .unknown // no answer: no verdict
        }
        if http.url?.path == "/login" { return .expired }
        let body = String(data: data, encoding: .utf8) ?? ""
        if body.contains("/logout") { return .alive }
        if body.contains("name=\"password\"") || body.contains("name='password'") {
            return .expired
        }
        return .unknown
    }

    /// The vault's cookies from the shared web-view
    /// store — the same store VaultBrowserModel reads
    /// its Cookie header from.
    private static func vaultCookies() async -> [HTTPCookie] {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let all: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        return all.filter { $0.domain.hasSuffix(vaultHost) }
    }
}
