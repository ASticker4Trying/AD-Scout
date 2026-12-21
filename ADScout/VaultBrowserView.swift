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
            ToolbarItem(placement: .topBarTrailing) {
                Button("Reload") { model.reload() }
            }
        }
        .task {
            model.attach(store: store, context: context, startURL: startURL)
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
                    model.downloadToPhone(url: url)
                }
                model.pendingDownload = nil
            }
            Button("Send to my PC") {
                if let url = model.pendingDownload {
                    model.sendToPC(url: url)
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

    private(set) var webView: WKWebView?
    private var store: ScoutStore?
    private var context: VaultContext?
    private var startURL: URL?
    private var sawLogin = false
    private var retriedAfterLogin = false
    private var downloader: VaultPhoneDownloader?

    func attach(store: ScoutStore, context: VaultContext, startURL: URL) {
        self.store = store
        self.context = context
        self.startURL = startURL
    }

    func bind(webView: WKWebView) {
        self.webView = webView
    }

    func reload() {
        webView?.reload()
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
        if sawLogin, !retriedAfterLogin, let startURL {
            retriedAfterLogin = true
            statusText = "Signed in — fetching your download…"
            webView?.load(URLRequest(url: startURL))
            return
        }
        if pendingDownload == nil {
            statusText = "Tap the download on the page, and AD Scout will ask where to save it."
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

    func downloadToPhone(url: URL) {
        guard let store, let context else { return }
        statusText = "Downloading to this iPhone…"
        Announce.post("Downloading to this iPhone.")
        Task {
            let cookie = await cookieHeader()
            let dl = VaultPhoneDownloader()
            downloader = dl
            do {
                let file = try await dl.download(url: url, cookie: cookie) { [weak self] fraction in
                    Task { @MainActor in
                        self?.statusText = "Downloading to this iPhone… \(Int(fraction * 100)) percent."
                    }
                }
                statusText = "Unpacking…"
                let item = try Self.unpack(file: file, context: context)
                store.addVaultLocalItem(item)
                statusText = "Saved on this iPhone: \(item.episodes.count) \(item.episodes.count == 1 ? "episode" : "episodes"). Find it in the Library tab."
                Announce.post("Downloaded. \(item.episodes.count) episodes saved on this iPhone.")
                AppLog.post("phone download ok: \(context.title) \(item.episodes.count) episodes", store: store)
            } catch {
                statusText = "The download didn't finish. \(error.localizedDescription)"
                Announce.post("The download didn't finish.")
                AppLog.post("phone download failed: \(error.localizedDescription)", store: store)
            }
        }
    }

    func sendToPC(url: URL) {
        guard let store, let context else { return }
        statusText = "Sending to your PC…"
        Task {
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
            } catch {
                statusText = "Couldn't reach the bridge. Is the PC on?"
                Announce.post("Couldn't reach the bridge.")
                AppLog.post("pc send failed: \(error.localizedDescription)", store: store)
            }
        }
    }

    /// Turn a downloaded file into a registered local item:
    /// ZIPs unpack (audio entries only, flattened, in
    /// episode order); a bare audio file becomes a
    /// one-episode item.
    private static func unpack(file: URL, context: VaultContext) throws -> VaultLocalItem {
        let id = "L" + String(Int(Date().timeIntervalSince1970), radix: 36)
        let dir = ScoutStore.vaultDownloadsDir().appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let head = (try? FileHandle(forReadingFrom: file))?.readData(ofLength: 4) ?? Data()
        let isZip = head.count == 4 && head[0] == 0x50 && head[1] == 0x4b && head[2] == 0x03 && head[3] == 0x04
        var episodes: [VaultLocalEpisode] = []
        if isZip {
            let archive = try Archive(url: file, accessMode: .read)
            let audioExts: Set<String> = ["mp3", "m4a", "aac", "ogg", "oga", "flac", "wav", "opus"]
            var names: [String] = []
            for entry in archive where entry.type == .file {
                let base = (entry.path as NSString).lastPathComponent
                let ext = (base as NSString).pathExtension.lowercased()
                guard audioExts.contains(ext), !names.contains(base) else { continue }
                _ = try archive.extract(entry, to: dir.appendingPathComponent(base))
                names.append(base)
            }
            names.sort { a, b in
                let ka = a.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
                let kb = b.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
                for i in 0..<max(ka.count, kb.count) {
                    let d = (i < ka.count ? ka[i] : 0) - (i < kb.count ? kb[i] : 0)
                    if d != 0 { return d < 0 }
                }
                return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
            }
            episodes = names.map {
                VaultLocalEpisode(name: ($0 as NSString).deletingPathExtension, file: $0)
            }
            if episodes.isEmpty {
                throw NSError(domain: "VaultBrowser", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "The ZIP held no audio files."])
            }
        } else {
            var name = file.lastPathComponent
            if name.isEmpty { name = "episode.mp3" }
            let dest = dir.appendingPathComponent(name)
            try FileManager.default.moveItem(at: file, to: dest)
            episodes = [VaultLocalEpisode(name: (name as NSString).deletingPathExtension, file: name)]
            return VaultLocalItem(
                id: id, title: context.title, type: context.type,
                season: context.season, label: context.label,
                tmdbId: context.tmdbId, addedAt: Date().timeIntervalSince1970,
                episodes: episodes
            )
        }
        return VaultLocalItem(
            id: id, title: context.title, type: context.type,
            season: context.season, label: context.label,
            tmdbId: context.tmdbId, addedAt: Date().timeIntervalSince1970,
            episodes: episodes
        )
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
