import SwiftUI
import WebKit
import ZIPFoundation

/// The context a title page hands the vault browser: what
/// this download is, for labelling wherever it lands.
struct VaultContext {
    var title: String
    var type: String
    var season: Int?
    var label: String
    var tmdbId: Int?
}

/// The in-app Audio Vault browser (2.2). The vault's
/// downloads sit behind its login, so the pages open here —
/// he signs in on the vault's own page, in a persistent web
/// view (the sign-in sticks between visits, and his
/// password never touches app code). When a download comes
/// back, it's intercepted and he chooses where it lands:
/// this phone (unzipped into the app's own library) or his
/// PC (the bridge fetches with the same session, unpacks,
/// and streams it back).
struct VaultBrowserView: View {
    var startURL: URL
    var context: VaultContext

    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var downloads: VaultDownloadCenter
    @EnvironmentObject private var vaultSession: VaultSessionMonitor
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = VaultBrowserModel()

    var body: some View {
        VStack(spacing: 0) {
            Text(model.statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 6)
                .accessibilityLabel(model.statusText)
            VaultWebView(model: model, startURL: startURL)
        }
        .navigationTitle("Audio Vault")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button("Back") { model.goBack() }
                Button("Forward") { model.goForward() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Reload") { model.reload() }
            }
        }
        .task {
            model.attach(store: store, context: context, startURL: startURL, monitor: vaultSession)
        }
        .alert("Vault sign-in needed", isPresented: $model.showSignInAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Sign in again in the Vault browser first, then try again.")
        }
        .confirmationDialog(
            "Save this Audio Vault download?",
            isPresented: Binding(
                get: { model.pendingDownload != nil },
                set: { if !$0 { model.pendingDownload = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Download to this iPhone") {
                if let url = model.pendingDownload {
                    let context = context
                    Task {
                        // Session check first (2.7.3):
                        // a dead vault session stops the
                        // download before it starts.
                        guard await model.vaultSessionOK() else {
                            model.showSignInAlert = true
                            return
                        }
                        let cookie = await model.cookieHeader()
                        downloads.start(url: url, cookie: cookie, context: context, store: store)
                        // The download center owns it now —
                        // close the vault page (2.5).
                        dismiss()
                    }
                }
                model.pendingDownload = nil
            }
            Button("Send to my PC") {
                if let url = model.pendingDownload {
                    Task {
                        // Once the bridge has it, close
                        // the vault page (2.5).
                        if await model.sendToPC(url: url) { dismiss() }
                    }
                }
                model.pendingDownload = nil
            }
            Button("Cancel", role: .cancel) { model.pendingDownload = nil }
        } message: {
            Text(context.label.isEmpty ? context.title : "\(context.title) — \(context.label)")
        }
    }
}

@MainActor
final class VaultBrowserModel: ObservableObject {
    @Published var statusText = "Loading the Audio Vault page…"
    @Published var pendingDownload: URL?
    /// Set when the pre-send session check (2.7.3) finds
    /// a dead vault session; the view shows the sign-in
    /// alert and the send/download never starts.
    @Published var showSignInAlert = false

    private(set) var webView: WKWebView?
    private var store: ScoutStore?
    private var context: VaultContext?
    private var startURL: URL?
    private var monitor: VaultSessionMonitor?
    private var sawLogin = false
    private var retriedAfterLogin = false

    func attach(store: ScoutStore, context: VaultContext, startURL: URL,
                monitor: VaultSessionMonitor? = nil) {
        self.store = store
        self.context = context
        self.startURL = startURL
        self.monitor = monitor
    }

    func bind(webView: WKWebView) {
        self.webView = webView
    }

    func reload() {
        webView?.reload()
    }

    func goBack() {
        if webView?.canGoBack == true { webView?.goBack() }
    }

    func goForward() {
        if webView?.canGoForward == true { webView?.goForward() }
    }

    /// A page finished loading. When the vault bounces an
    /// unauthenticated download to its login page, remember
    /// — and once he has signed in (a later page finishes
    /// somewhere that isn't the login page), retry the
    /// download URL once, on its own.
    func pageFinished(url: URL?) {
        guard let url else { return }
        if url.path == "/login" {
            sawLogin = true
            statusText = "Sign in to Audio Vault. After you sign in, the download starts again on its own."
            return
        }
        // A page that isn't the login page, after the
        // vault showed us one (or while the monitor
        // thinks the session is dead): he has just signed
        // in — re-probe so Home's banner clears and the
        // session state is fresh for the next send
        // (2.7.5).
        if sawLogin || monitor?.state == .expired {
            Task { await monitor?.probeNow() }
        }
        if sawLogin, !retriedAfterLogin, let startURL {
            retriedAfterLogin = true
            statusText = "Signed in — fetching your download…"
            webView?.load(URLRequest(url: startURL))
            return
        }
        if pendingDownload == nil {
            statusText = "Tap the download on the page, and Yapbuster will ask where to save it."
        }
    }

    /// The session cookies for audiovault.net, as one Cookie
    /// header value — the vault session is the only thing
    /// that ever leaves the web view, and only to the vault
    /// itself (directly, or via his own bridge).
    func cookieHeader() async -> String {
        guard let cookieStore = webView?.configuration.websiteDataStore.httpCookieStore else { return "" }
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            cookieStore.getAllCookies { cont.resume(returning: $0) }
        }
        return cookies
            .filter { $0.domain.hasSuffix("audiovault.net") }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    /// The vault session check (2.7.3), run before any
    /// vault send or download starts — including each
    /// season of a multi-season run, so a session that
    /// expires mid-batch stops the next send instead of
    /// failing it silently (the Friends Seasons 7–10
    /// failure, 2026-12-21). The session counts as alive
    /// only when the web view still holds a vault cookie
    /// AND the bridge answers its vault-library ping.
    /// Since 2.7.5 the health check's authenticated probe
    /// (VaultSessionMonitor) also gets a say: a positive
    /// "expired" verdict from the vault itself stops the
    /// send before it starts. A probe that couldn't get
    /// an answer (unknown) doesn't block — the cookie and
    /// bridge checks above remain the gate then.
    func vaultSessionOK() async -> Bool {
        guard let store else { return false }
        let cookie = await cookieHeader()
        guard !cookie.isEmpty else { return false }
        guard await store.client.vaultSessionAlive() else { return false }
        if let monitor {
            let probed = await monitor.probeNow()
            if probed == .expired { return false }
        }
        return true
    }

    /// Sends the download to the PC bridge. Returns
    /// true when the bridge accepted it, so the view
    /// can close the vault page (2.5).
    func sendToPC(url: URL) async -> Bool {
        guard let store, let context else { return false }
        // Session check first (2.7.3): stop before
        // starting when the vault session is dead.
        guard await vaultSessionOK() else {
            showSignInAlert = true
            statusText = "Vault sign-in needed. Sign in again, then try again."
            return false
        }
        statusText = "Sending to your PC…"
        let cookie = await cookieHeader()
        do {
            _ = try await store.client.vaultFetch(
                url: url.absoluteString, cookie: cookie,
                title: context.title, type: context.type,
                season: context.season, label: context.label,
                tmdbId: context.tmdbId
            )
            statusText = "Sent to your PC. It downloads and unpacks there — watch the Library tab for it to land."
            Announce.post("Sent to your PC.")
            AppLog.post("pc send ok: \(context.title)", store: store)
            return true
        } catch {
            statusText = "Couldn't reach the bridge. Is the PC on?"
            Announce.post("Couldn't reach the bridge.")
            AppLog.post("pc send failed: \(error.localizedDescription)", store: store)
            return false
        }
    }
}

/// A one-shot URLSession download with progress, following
/// the vault's redirects with the session cookie attached.
final class VaultPhoneDownloader: NSObject, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<URL, Error>?
    private var progressHandler: ((Double) -> Void)?
    private var session: URLSession?

    func download(url: URL, cookie: String,
                  progress: @escaping (Double) -> Void) async throws -> URL {
        progressHandler = progress
        var request = URLRequest(url: url)
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 120
            config.timeoutIntervalForResource = 3600
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.session = session
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progressHandler?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // A login page here means the session died between
        // the tap and the fetch.
        if let http = downloadTask.response as? HTTPURLResponse,
           (http.url?.path == "/login") || (http.mimeType == "text/html") {
            continuation?.resume(throwing: NSError(
                domain: "VaultBrowser", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "The Vault asked for a sign-in again — reopen the page and sign in."]))
            continuation = nil
            return
        }
        let name = downloadTask.response?.suggestedFilename ?? "download.bin"
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "-" + name)
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            continuation?.resume(returning: dest)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}

private struct VaultWebView: UIViewRepresentable {
    var model: VaultBrowserModel
    var startURL: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: startURL))
        model.bind(webView: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let model: VaultBrowserModel
        init(model: VaultBrowserModel) { self.model = model }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            let http = navigationResponse.response as? HTTPURLResponse
            let disposition = http?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
            if !navigationResponse.canShowMIMEType || disposition.lowercased().contains("attachment") {
                if let url = navigationResponse.response.url {
                    Task { @MainActor in self.model.pendingDownload = url }
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url
            Task { @MainActor in self.model.pageFinished(url: url) }
        }
    }
}
