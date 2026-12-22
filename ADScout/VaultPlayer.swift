import AVFoundation
import MediaPlayer
import SwiftUI

/// One playable vault episode: a local file on the phone
/// or a stream URL on the PC bridge (with its key header).
struct VaultPlayable: Identifiable {
    /// Position-store key: "local:<itemId>:<file>" or
    /// "pc:<itemId>:<epId>".
    var positionKey: String
    var showTitle: String
    var episodeName: String
    var url: URL
    var headers: [String: String] = [:]
    /// Watched-sync metadata (2.3): which TMDB title /
    /// season / episode this playable is, so finishing it
    /// can tick the shared watched state. tmdbId 0 = the
    /// vault item carried none; sync is skipped then.
    var tmdbId: Int = 0
    /// The item's plain title (no season/label suffix) —
    /// showTitle is display text and must never land in
    /// a watched entry's title field.
    var rawTitle: String = ""
    var mediaType: String = "movie"
    var season: Int?
    var episodeNumber: Int = 1
    var seasonEpisodeCount: Int = 1
    /// Store key for this title's remembered speed (2.4).
    var rateKey: String? {
        tmdbId > 0 ? "\(mediaType)-\(tmdbId)" : nil
    }
    var id: String { positionKey }
}

/// The Audio Vault player (2.2): AVPlayer with background
/// audio, lock-screen info and remote commands, per-episode
/// resume, speed control and 30-second skips. One queue —
/// the episodes of one downloaded item — with auto-advance.
@MainActor
final class VaultPlayer: ObservableObject {
    @Published var queue: [VaultPlayable] = []
    @Published var index = 0
    @Published var isPlaying = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var rate: Float = 1.0
    /// Last playback failure, in plain words — shown on
    /// the Now Playing screen and logged to the bridge.
    @Published var lastError: String?
    /// Set by any screen's Play button; the Now Playing
    /// destination is registered once per stack root and
    /// bound to this flag (2.2.1).
    @Published var showPlayer = false
    /// Binge countdown (2.4): seconds until the next
    /// episode auto-starts, and its name. Nil = no
    /// countdown running.
    @Published var autoAdvanceIn: Int?
    @Published var nextUpName: String?
    private var countdownTask: Task<Void, Never>?

    weak var store: ScoutStore?

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var lastSavedPosition: Double = -100

    static let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    var current: VaultPlayable? {
        queue.indices.contains(index) ? queue[index] : nil
    }
    var hasNext: Bool { index + 1 < queue.count }

    func attach(store: ScoutStore) {
        self.store = store
    }

    // MARK: - Playback

    func play(queue newQueue: [VaultPlayable], startingAt start: Int) {
        guard newQueue.indices.contains(start) else { return }
        queue = newQueue
        index = start
        startCurrent()
    }

    private func startCurrent() {
        guard let playable = current else { return }
        cancelAutoAdvance()
        // This show's remembered speed (2.4).
        if let key = playable.rateKey, let saved = store?.vaultRate(forKey: key) {
            rate = saved
        }
        // A local episode whose file isn't there (deleted
        // under us, a half-finished unpack) must say so —
        // not hand AVPlayer a dead URL (2.2.1).
        if playable.url.isFileURL,
           !FileManager.default.fileExists(atPath: playable.url.path) {
            lastError = "That episode's file isn't on this iPhone anymore."
            isPlaying = false
            Announce.post(lastError!)
            AppLog.post("play failed, file missing: \(playable.positionKey)", store: store)
            return
        }
        lastError = nil
        teardownItem()
        let asset: AVURLAsset
        if playable.headers.isEmpty {
            asset = AVURLAsset(url: playable.url)
        } else {
            asset = AVURLAsset(url: playable.url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": playable.headers,
            ])
        }
        let item = AVPlayerItem(asset: asset)
        let av = AVPlayer(playerItem: item)
        player = av
        position = 0
        duration = 0
        lastSavedPosition = -100

        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { /* playback still works foreground-only */ }

        // Resume where he left off, unless he finished it.
        let saved = store?.vaultPosition(forKey: playable.positionKey) ?? 0
        let savedDuration = store?.vaultDurations[playable.positionKey] ?? 0
        if saved > 5, savedDuration == 0 || saved < savedDuration - 10 {
            av.seek(to: CMTime(seconds: saved, preferredTimescale: 600))
            position = saved
        }

        timeObserver = av.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in
                self.position = time.seconds.isFinite ? time.seconds : 0
                if let d = self.player?.currentItem?.duration.seconds, d.isFinite, d > 0 {
                    self.duration = d
                    if let key = self.current?.positionKey {
                        self.store?.setVaultDuration(d, forKey: key)
                    }
                }
                if abs(self.position - self.lastSavedPosition) > 5 {
                    self.savePosition()
                }
            }
        }
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            let message = observed.error?.localizedDescription ?? "unknown error"
            Task { @MainActor in
                guard let self else { return }
                self.lastError = "That episode couldn't be played: \(message)"
                self.isPlaying = false
                Announce.post(self.lastError!)
                AppLog.post("item failed \(self.current?.positionKey ?? "?"): \(message)", store: self.store)
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.itemEnded() }
        }
        installRemoteCommands()
        av.rate = rate
        isPlaying = true
        updateNowPlaying()
        Announce.post("Playing \(playable.episodeName).")
        AppLog.post("play \(playable.positionKey) from \(playable.url.isFileURL ? "file" : "stream")", store: store)
    }

    /// Ticks the shared watched state for the episode
    /// on screen (2.3): the same season progress the
    /// checklist edits, so player and watchlist never
    /// disagree.
    private func markCurrentWatched() {
        guard let playable = current, playable.tmdbId > 0, let store else { return }
        if playable.mediaType == "movie" {
            store.setVaultMovieWatched(tmdbId: playable.tmdbId, type: playable.mediaType,
                                       title: playable.rawTitle)
        } else if let season = playable.season {
            store.setVaultEpisodeWatched(tmdbId: playable.tmdbId, type: playable.mediaType,
                                         title: playable.rawTitle, season: season,
                                         episode: playable.episodeNumber,
                                         episodeCount: playable.seasonEpisodeCount,
                                         watched: true)
        }
        AppLog.post("watched marked: \(playable.positionKey)", store: store)
    }

    private func itemEnded() {
        if let key = current?.positionKey, duration > 0 {
            store?.setVaultPosition(duration, forKey: key)
        }
        markCurrentWatched()
        if hasNext {
            beginAutoAdvance()
        } else {
            isPlaying = false
            updateNowPlaying()
            Announce.post("Finished.")
        }
    }

    /// Netflix-style beat between episodes (2.4): five
    /// seconds, announced, cancellable from the player
    /// screen, the remote, or any seek.
    private func beginAutoAdvance() {
        guard hasNext else { return }
        nextUpName = queue[index + 1].episodeName
        isPlaying = false
        autoAdvanceIn = 5
        updateNowPlaying()
        Announce.post("Finished. Next episode, \(nextUpName ?? ""), in 5 seconds.")
        countdownTask = Task { @MainActor in
            var left = 5
            while left > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                left -= 1
                autoAdvanceIn = left > 0 ? left : nil
            }
            if Task.isCancelled { return }
            advanceToNext()
        }
    }

    func cancelAutoAdvance() {
        countdownTask?.cancel()
        countdownTask = nil
        autoAdvanceIn = nil
        nextUpName = nil
    }

    private func advanceToNext() {
        autoAdvanceIn = nil
        nextUpName = nil
        index += 1
        startCurrent()
    }

    func toggle() {
        if autoAdvanceIn != nil {
            cancelAutoAdvance()
            advanceToNext()
            return
        }
        guard let av = player else { return }
        if isPlaying {
            av.pause()
            isPlaying = false
            savePosition()
        } else {
            av.rate = rate
            isPlaying = true
        }
        updateNowPlaying()
    }

    func skip(by seconds: Double) {
        cancelAutoAdvance()
        guard let av = player else { return }
        let target = max(0, position + seconds)
        av.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        position = target
        updateNowPlaying()
    }

    func seek(to seconds: Double) {
        cancelAutoAdvance()
        guard let av = player else { return }
        av.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        position = seconds
        updateNowPlaying()
    }

    func playNext() {
        if autoAdvanceIn != nil {
            cancelAutoAdvance()
            advanceToNext()
            return
        }
        guard hasNext else {
            AppLog.post("next ignored: at end of queue", store: store)
            return
        }
        markCurrentWatched()
        savePosition()
        index += 1
        AppLog.post("next: episode \(index + 1) of \(queue.count)", store: store)
        startCurrent()
    }

    /// Previous episode — or restart this one when
    /// more than a few seconds in, the way every
    /// podcast player treats the back button (2.2.2).
    func playPrevious() {
        if position > 5 {
            seek(to: 0)
            return
        }
        guard index > 0 else {
            seek(to: 0)
            return
        }
        savePosition()
        index -= 1
        startCurrent()
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        if isPlaying { player?.rate = newRate }
        // Remember it for this show (2.4).
        if let key = current?.rateKey {
            store?.setVaultRate(newRate, forKey: key)
        }
        updateNowPlaying()
    }

    func stop() {
        cancelAutoAdvance()
        savePosition()
        teardownItem()
        player = nil
        queue = []
        index = 0
        isPlaying = false
        position = 0
        duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func savePosition() {
        guard let key = current?.positionKey else { return }
        lastSavedPosition = position
        store?.setVaultPosition(position, forKey: key)
    }

    private func teardownItem() {
        statusObservation = nil
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
    }

    // MARK: - Lock screen / remotes

    private var remoteCommandsInstalled = false

    private func installRemoteCommands() {
        guard !remoteCommandsInstalled else { return }
        remoteCommandsInstalled = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            AppLog.post("remote play", store: self?.store)
            Task { @MainActor in if self?.isPlaying == false { self?.toggle() } }
            return .success
        }
        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            AppLog.post("remote pause", store: self?.store)
            Task { @MainActor in if self?.isPlaying == true { self?.toggle() } }
            return .success
        }
        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            AppLog.post("remote toggle", store: self?.store)
            Task { @MainActor in self?.toggle() }
            return .success
        }
        // Next/previous track (2.2.2, remapped 2.2.3):
        // the AirPods double-squeeze arrives as
        // nextTrackCommand — 2.2 never registered it at
        // all, which is why squeezing did nothing. Kita's
        // mapping: double-squeeze = skip forward 30,
        // triple-squeeze = back 30 (NOT episode jumps —
        // episodes auto-advance at the end on their own,
        // and the player screen keeps its Next Episode
        // button).
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            AppLog.post("remote next (skip forward)", store: self?.store)
            Task { @MainActor in self?.skip(by: 30) }
            return .success
        }
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            AppLog.post("remote previous (skip back)", store: self?.store)
            Task { @MainActor in self?.skip(by: -30) }
            return .success
        }
        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in
            AppLog.post("remote skip forward", store: self?.store)
            Task { @MainActor in self?.skip(by: 30) }
            return .success
        }
        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [30]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            AppLog.post("remote skip back", store: self?.store)
            Task { @MainActor in self?.skip(by: -30) }
            return .success
        }
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: e.positionTime) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let playable = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: playable.episodeName,
            MPMediaItemPropertyArtist: playable.showTitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
        ]
    }
}

/// The Now Playing screen for vault episodes: transport
/// buttons big and plain, a position slider VoiceOver can
/// adjust in 30-second steps, speed, and next-episode.
struct VaultNowPlayingView: View {
    @EnvironmentObject private var player: VaultPlayer

    var body: some View {
        List {
            if let current = player.current {
                Section {
                    Text(current.showTitle)
                        .font(.headline)
                    Text(current.episodeName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let error = player.lastError {
                    Section {
                        Text(error)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text(positionText)
                        .accessibilityLabel(positionLabel)
                    if player.duration > 0 {
                        Slider(
                            value: Binding(
                                get: { player.position },
                                set: { player.seek(to: $0) }
                            ),
                            in: 0...player.duration,
                            step: min(30, player.duration / 4)
                        )
                        .accessibilityLabel("Position")
                    }
                }
                if let seconds = player.autoAdvanceIn {
                    Section {
                        Text("Next episode in \(seconds) \(seconds == 1 ? "second" : "seconds"): \(player.nextUpName ?? "")")
                        Button("Play it now") { player.playNext() }
                        Button("Cancel autoplay") { player.cancelAutoAdvance() }
                    }
                }
                Section {
                    Button {
                        player.skip(by: -30)
                    } label: {
                        Label("Back 30 seconds", systemImage: "gobackward.30")
                    }
                    Button {
                        player.toggle()
                    } label: {
                        Label(player.isPlaying ? "Pause" : "Play",
                              systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                    }
                    Button {
                        player.skip(by: 30)
                    } label: {
                        Label("Forward 30 seconds", systemImage: "goforward.30")
                    }
                    if player.hasNext {
                        Button {
                            player.playNext()
                        } label: {
                            Label("Next episode", systemImage: "forward.end.fill")
                        }
                    }
                }
                Section {
                    Picker("Playback speed", selection: Binding(
                        get: { player.rate },
                        set: { player.setRate($0) }
                    )) {
                        ForEach(VaultPlayer.rates, id: \.self) { r in
                            Text(r == 1.0 ? "Normal (1×)" : String(format: "%g×", Double(r))).tag(r)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityLabel("Playback speed")
                }
                Section {
                    Button("Stop and clear", role: .destructive) {
                        player.stop()
                    }
                }
            } else {
                Text("Nothing is playing.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Now playing")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var positionText: String {
        "\(Self.clock(player.position)) of \(Self.clock(player.duration))"
    }
    private var positionLabel: String {
        "Position: \(Self.spoken(player.position)) of \(Self.spoken(player.duration))"
    }
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
    static func spoken(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 minutes" }
        let m = Int(seconds) / 60
        let s = Int(seconds) % 60
        return s > 0 ? "\(m) minutes \(s) seconds" : "\(m) minutes"
    }
}
