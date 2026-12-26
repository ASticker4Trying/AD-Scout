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
/// a title's downloaded episodes across all its seasons
/// (2.7.4) — with auto-advance.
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
    /// Sleep timer (2.5): a deadline for the timed
    /// mode, or the end-of-episode flag.
    @Published var sleepTimerEndsAt: Date?
    @Published var sleepAtEpisodeEnd = false
    private var sleepTask: Task<Void, Never>?
    private var wasInterrupted = false
    /// Set when he taps pause during an interruption
    /// (2.7.4): the interruption-end handler then leaves
    /// playback stopped instead of resuming it.
    private var userPausedDuringInterruption = false
    /// Load-failure retries (2.7.4): which episode is
    /// failing and how many retries it has used up.
    private var failedKey: String?
    private var failedCount = 0
    private var retryTask: Task<Void, Never>?
    /// Stall recovery (2.7.4), keyed to the episode it
    /// belongs to, so a reload of the same episode keeps
    /// its "already reloaded once" memory and can't loop.
    private var stallKey: String?
    private var stallAttempted = false
    private var stallReloaded = false
    private var stallAttemptAt: Date?
    private var lastProgressAt = Date()
    private var lastProgressPosition: Double = 0
    private var stallObserver: NSObjectProtocol?
    /// The binge countdown's silent keep-alive player
    /// (2.7.4) — see startCountdownAudio().
    private var countdownPlayer: AVPlayer?

    weak var store: ScoutStore?

    init() {
        installSessionObservers()
    }

    /// Calls, Siri, and headphones (2.5): when an
    /// interruption begins, AVPlayer pauses itself but
    /// our isPlaying flag used to keep saying "playing";
    /// and pulling AirPods out used to leave playback
    /// running through the speaker. Both are handled
    /// here now.
    private func installSessionObservers() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self else { return }
                switch type {
                case .began:
                    AppLog.post("interruption began", store: self.store)
                    if self.isPlaying {
                        self.wasInterrupted = true
                        self.userPausedDuringInterruption = false
                        self.isPlaying = false
                        self.savePosition()
                        self.updateNowPlaying()
                    }
                case .ended:
                    let shouldResume = optionsRaw & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0
                    AppLog.post("interruption ended (shouldResume: \(shouldResume))", store: self.store)
                    if self.wasInterrupted {
                        // Resume (2.7.4) whenever he was
                        // listening when the interruption
                        // hit — the system's shouldResume
                        // hint alone used to leave playback
                        // stopped after calls and Siri. The
                        // one exception: he paused during
                        // the interruption itself.
                        if self.userPausedDuringInterruption {
                            AppLog.post("interruption: not resuming, he paused during it", store: self.store)
                        } else {
                            self.reactivateSession(context: "interruption resume")
                            self.player?.rate = self.rate
                            self.isPlaying = true
                            self.updateNowPlaying()
                            AppLog.post("interruption: resumed", store: self.store)
                        }
                    } else if self.autoAdvanceIn != nil {
                        // The interruption silenced the
                        // countdown's keep-alive audio:
                        // restart it so the pending advance
                        // still completes on time.
                        self.startCountdownAudio()
                        AppLog.post("interruption: countdown audio restarted", store: self.store)
                    } else if self.isPlaying, self.player?.timeControlStatus == .paused {
                        // An advance fired mid-interruption
                        // and its episode loaded but stayed
                        // silent: start it now.
                        self.reactivateSession(context: "interruption resume")
                        self.player?.rate = self.rate
                        AppLog.post("interruption: started the episode loaded during it", store: self.store)
                    }
                    self.wasInterrupted = false
                    self.userPausedDuringInterruption = false
                @unknown default:
                    break
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.player?.pause()
                self.isPlaying = false
                self.savePosition()
                self.updateNowPlaying()
                Announce.post("Paused — your headphones disconnected.")
            }
        }
    }

    /// Re-activate the audio session after an
    /// interruption or a stall (2.7.4). Failures are
    /// logged, never swallowed.
    private func reactivateSession(context: String) {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            AppLog.post("audio session error on \(context): \(error.localizedDescription)", store: store)
        }
    }

    // MARK: - Sleep timer

    func setSleepTimer(minutes: Int) {
        sleepTask?.cancel()
        sleepAtEpisodeEnd = false
        sleepTimerEndsAt = Date().addingTimeInterval(Double(minutes) * 60)
        Announce.post("Sleep timer set: playback stops in \(minutes) minutes.")
        sleepTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            if Task.isCancelled { return }
            sleepTimerEndsAt = nil
            player?.pause()
            isPlaying = false
            savePosition()
            updateNowPlaying()
            Announce.post("Sleep timer. Playback stopped.")
        }
    }

    func setSleepTimerEndOfEpisode() {
        sleepTask?.cancel()
        sleepTimerEndsAt = nil
        sleepAtEpisodeEnd = true
        Announce.post("Sleep timer set: playback stops at the end of this episode.")
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimerEndsAt = nil
        sleepAtEpisodeEnd = false
    }

    var sleepTimerLabel: String? {
        if sleepAtEpisodeEnd { return "Sleep timer: stops at the end of this episode" }
        if let ends = sleepTimerEndsAt {
            let mins = max(1, Int(ends.timeIntervalSinceNow / 60))
            return "Sleep timer: about \(mins) \(mins == 1 ? "minute" : "minutes") left"
        }
        return nil
    }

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

    /// Relaunch restore (2.5): rebuild the saved queue
    /// and load its episode PAUSED — the mini-player
    /// shows it, and he presses play when he wants it.
    func restoreFromStore() {
        guard current == nil,
              let session = store?.vaultSession,
              !session.items.isEmpty else { return }
        let playables = session.items.compactMap { $0.playable }
        guard playables.count == session.items.count,
              session.index < playables.count else { return }
        queue = playables
        index = session.index
        startCurrent(autoplay: false)
        AppLog.post("session restored: \(playables.count) episodes at \(index + 1)", store: store)
    }

    /// Queue jump from the Now Playing queue list
    /// (2.5): navigation, not completion — no watched
    /// marking, unlike the Next Episode button.
    func jump(to newIndex: Int) {
        guard queue.indices.contains(newIndex), newIndex != index else { return }
        cancelAutoAdvance()
        savePosition()
        index = newIndex
        startCurrent()
    }

    private func startCurrent(autoplay: Bool = true) {
        guard let playable = current else { return }
        cancelAutoAdvance()
        // A fresh start supersedes any pending load
        // retry (2.7.4); the retry closure nils the task
        // before calling this, so its own start survives.
        retryTask?.cancel()
        retryTask = nil
        // This show's remembered speed (2.4), else
        // his default speed (2.5).
        if let key = playable.rateKey, let saved = store?.vaultRate(forKey: key) {
            rate = saved
        } else {
            rate = Float(store?.defaultRate ?? 1.0)
        }
        // Remember the session so a relaunch restores
        // it paused (2.5).
        store?.setVaultSession(VaultSession(items: queue.map { VaultSessionItem($0) }, index: index))
        // A local episode whose file isn't there (deleted
        // under us, a half-finished unpack) must say so —
        // not hand AVPlayer a dead URL (2.2.1). Since
        // 2.7.4 it goes through the same failure path as
        // a failed load: no retries (the file won't come
        // back), but a skip to the next episode when the
        // queue has one.
        if playable.url.isFileURL,
           !FileManager.default.fileExists(atPath: playable.url.path) {
            handleLoadFailure(rawError: "file missing",
                              stopText: "That episode's file isn't on this iPhone anymore.",
                              key: playable.positionKey, retryable: false)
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
        // Stall bookkeeping for the new item (2.7.4): a
        // different episode starts clean; a reload of
        // the SAME episode (stall recovery) keeps its
        // already-reloaded flag so recovery can't loop.
        if stallKey != playable.positionKey {
            stallKey = playable.positionKey
            stallReloaded = false
        }
        stallAttempted = false
        stallAttemptAt = nil
        lastProgressAt = Date()
        lastProgressPosition = 0

        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // Playback may still work in the foreground,
            // but the failure is logged now (2.7.4) — a
            // session that never activated is exactly how
            // background playback silently dies.
            AppLog.post("audio session error at start: \(error.localizedDescription)", store: store)
        }

        // Resume where he left off, unless he finished it.
        let saved = store?.vaultPosition(forKey: playable.positionKey) ?? 0
        let savedDuration = store?.vaultDurations[playable.positionKey] ?? 0
        if saved > 5, savedDuration == 0 || saved < savedDuration - 10 {
            av.seek(to: CMTime(seconds: saved, preferredTimescale: 600))
            position = saved
        }
        lastProgressPosition = position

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
                self.watchStallProgress()
            }
        }
        let itemKey = playable.positionKey
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                if observed.status == .readyToPlay {
                    // A retry that made it: clear the
                    // failure count for this episode.
                    if self.failedKey == itemKey {
                        self.failedKey = nil
                        self.failedCount = 0
                    }
                    return
                }
                guard observed.status == .failed,
                      self.current?.positionKey == itemKey else { return }
                let message = observed.error?.localizedDescription ?? "unknown error"
                self.handleLoadFailure(rawError: message,
                                       stopText: "That episode couldn't be played: \(message)",
                                       key: itemKey, retryable: true)
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.itemEnded() }
        }
        stallObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.noteStall(reason: "notification") }
        }
        installRemoteCommands()
        if autoplay {
            av.rate = rate
            isPlaying = true
            Announce.post("Playing \(playable.episodeName).")
        } else {
            av.pause()
            isPlaying = false
        }
        updateNowPlaying()
        AppLog.post("play \(playable.positionKey) from \(playable.url.isFileURL ? "file" : "stream")", store: store)
    }

    /// Ticks the shared watched state for the episode
    /// on screen (2.3): the same season progress the
    /// checklist edits, so player and watchlist never
    /// disagree.
    private func markCurrentWatched() {
        // Watch history (2.7.5): every finish the player
        // reports lands in the history — including plays
        // with no TMDB id, which the watched-state sync
        // below has to skip.
        if let playable = current {
            store?.recordWatchHistory(playable)
        }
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
        AppLog.post("episode ended: \(current?.positionKey ?? "?")", store: store)
        if let key = current?.positionKey, duration > 0 {
            store?.setVaultPosition(duration, forKey: key)
        }
        markCurrentWatched()
        // Auto-delete (2.7.5): only here, on the natural
        // end — a Next tap is not a finish, and the store
        // method itself refuses anything but a local
        // download with the toggle on.
        if let key = current?.positionKey, key.hasPrefix("local:"),
           store?.autoDeleteWatched == true {
            store?.autoDeleteLocalIfNeeded(positionKey: key)
            AppLog.post("auto-delete checked finished download: \(key)", store: store)
        }
        if sleepAtEpisodeEnd {
            sleepAtEpisodeEnd = false
            isPlaying = false
            updateNowPlaying()
            Announce.post("End of the episode. Sleep timer stopped playback.")
        } else if hasNext {
            beginAutoAdvance()
        } else {
            isPlaying = false
            updateNowPlaying()
            Announce.post("Finished.")
            AppLog.post("advance: at end of queue", store: store)
        }
    }

    /// Netflix-style beat between episodes (2.4): five
    /// seconds, announced, cancellable from the player
    /// screen, the remote, or any seek. Since 2.7.4 a
    /// silent file plays through the gap (see
    /// startCountdownAudio), so the countdown completes
    /// with the phone locked instead of being suspended
    /// mid-beat.
    private func beginAutoAdvance() {
        guard hasNext else { return }
        let seconds = store?.countdownSeconds ?? 5
        if seconds <= 0 {
            advanceToNext()
            return
        }
        nextUpName = queue[index + 1].episodeName
        isPlaying = false
        autoAdvanceIn = seconds
        updateNowPlaying()
        Announce.post("Finished. Next episode, \(nextUpName ?? ""), in \(seconds) seconds.")
        AppLog.post("countdown started: \(seconds)s to \(queue[index + 1].positionKey)", store: store)
        startCountdownAudio()
        countdownTask = Task { @MainActor in
            var left = seconds
            while left > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                left -= 1
                autoAdvanceIn = left > 0 ? left : nil
            }
            if Task.isCancelled { return }
            AppLog.post("countdown finished", store: self.store)
            self.advanceToNext()
        }
    }

    func cancelAutoAdvance() {
        let wasCounting = countdownTask != nil || autoAdvanceIn != nil
        countdownTask?.cancel()
        countdownTask = nil
        autoAdvanceIn = nil
        nextUpName = nil
        stopCountdownAudio()
        if wasCounting {
            AppLog.post("countdown cancelled", store: store)
        }
    }

    private func advanceToNext() {
        let from = current
        autoAdvanceIn = nil
        nextUpName = nil
        countdownTask = nil
        index += 1
        if let from, let to = current {
            if let a = from.season, let b = to.season, a != b {
                AppLog.post("advance: episode \(index + 1) of \(queue.count), crossed into season \(b)", store: store)
            } else {
                AppLog.post("advance: episode \(index + 1) of \(queue.count)", store: store)
            }
        }
        startCurrent()
    }

    /// The countdown's keep-alive (2.7.4). The old
    /// countdown was a silent Task.sleep with nothing
    /// rendering: with the phone locked, iOS could
    /// suspend the app mid-gap and the next episode
    /// simply never started. Now a silent file plays
    /// through the gap on its own player — an app that
    /// is rendering audio (even silence) under the audio
    /// background mode is not suspended, so the
    /// countdown runs to completion and the advance
    /// fires on time, locked or not. The file is 30
    /// seconds, longer than the longest countdown (10).
    private func startCountdownAudio() {
        stopCountdownAudio()
        guard let url = Self.silenceURL() else { return }
        let silent = AVPlayer(playerItem: AVPlayerItem(url: url))
        countdownPlayer = silent
        silent.play()
    }

    private func stopCountdownAudio() {
        countdownPlayer?.pause()
        countdownPlayer = nil
    }

    /// A 30-second silent WAV in the caches folder,
    /// generated once (8 kHz mono PCM — silence is
    /// silence at any sample rate, and the file stays
    /// under half a megabyte).
    private static func silenceURL() -> URL? {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("countdown-silence.wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let sampleRate: UInt32 = 8000
        let frames: UInt32 = sampleRate * 30
        let dataSize: UInt32 = frames * 2
        var bytes: [UInt8] = []
        func addText(_ s: String) { bytes.append(contentsOf: s.utf8) }
        func addU32(_ v: UInt32) {
            bytes.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff),
                                      UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
        }
        func addU16(_ v: UInt16) {
            bytes.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)])
        }
        addText("RIFF"); addU32(36 + dataSize); addText("WAVE")
        addText("fmt "); addU32(16); addU16(1); addU16(1)
        addU32(sampleRate); addU32(sampleRate * 2); addU16(2); addU16(16)
        addText("data"); addU32(dataSize)
        var data = Data(bytes)
        data.append(Data(count: Int(dataSize)))
        try? data.write(to: url)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// A load failure (2.7.4): retry the same episode a
    /// couple of times with short pauses (a PC waking
    /// up, a Wi-Fi blip); if it still won't load and a
    /// later episode exists, skip to it and say so;
    /// stop only when nothing playable remains. Every
    /// attempt and outcome is logged.
    private func handleLoadFailure(rawError: String, stopText: String, key: String, retryable: Bool) {
        AppLog.post("item failed \(key): \(rawError)", store: store)
        if failedKey != key {
            failedKey = key
            failedCount = 0
        }
        let maxRetries = retryable ? 2 : 0
        if failedCount < maxRetries {
            failedCount += 1
            let attempt = failedCount
            let delay = attempt * 2
            isPlaying = false
            updateNowPlaying()
            AppLog.post("retry \(attempt) for \(key) in \(delay)s", store: store)
            retryTask?.cancel()
            retryTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                if Task.isCancelled { return }
                self.retryTask = nil
                guard self.current?.positionKey == key else { return }
                AppLog.post("retrying \(key) (attempt \(attempt))", store: self.store)
                self.startCurrent()
            }
            return
        }
        failedKey = nil
        failedCount = 0
        if hasNext {
            Announce.post("That episode wouldn't load. Skipping to the next one.")
            AppLog.post("skipping \(key) after failures", store: store)
            index += 1
            startCurrent()
        } else {
            lastError = stopText
            isPlaying = false
            Announce.post(lastError!)
            updateNowPlaying()
        }
    }

    /// Playback stalled (2.7.4): log it and try the
    /// cheap fix first — re-activate the session and
    /// re-apply the rate. The watchdog below escalates
    /// to a reload if that doesn't take.
    private func noteStall(reason: String) {
        guard let key = current?.positionKey, isPlaying else { return }
        if stallKey != key {
            stallKey = key
            stallAttempted = false
            stallReloaded = false
        }
        AppLog.post("stall (\(reason)): \(key)", store: store)
        if !stallAttempted {
            stallAttempted = true
            stallAttemptAt = Date()
            reactivateSession(context: "stall recovery")
            player?.rate = rate
            AppLog.post("stall recovery attempted: \(key)", store: store)
        }
    }

    /// Stall watchdog (2.7.4), ticked by the periodic
    /// time observer: while he means to be playing,
    /// forward motion resets the clock and closes out
    /// any stall; ten seconds without motion is a
    /// stall; ten more after a failed cheap recovery
    /// earns ONE reload of the current episode at its
    /// saved position.
    private func watchStallProgress() {
        guard let key = current?.positionKey else { return }
        if position > lastProgressPosition + 0.25 {
            if stallAttempted {
                AppLog.post("stall recovered: \(key)", store: store)
            }
            stallAttempted = false
            stallReloaded = false
            stallAttemptAt = nil
            lastProgressPosition = position
            lastProgressAt = Date()
            return
        }
        guard isPlaying, player?.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        if !stallAttempted {
            if Date().timeIntervalSince(lastProgressAt) > 10 {
                noteStall(reason: "watchdog")
            }
        } else if !stallReloaded, let attemptAt = stallAttemptAt,
                  Date().timeIntervalSince(attemptAt) > 10 {
            stallReloaded = true
            AppLog.post("stall: reloading \(key)", store: store)
            savePosition()
            startCurrent()
        }
    }

    func toggle() {
        if wasInterrupted {
            // A tap while a call or Siri still holds the
            // audio session (2.7.4): his way of saying
            // "stay paused" — the interruption-end
            // handler honors it instead of resuming.
            userPausedDuringInterruption = true
            AppLog.post("interruption: he paused during it", store: store)
            return
        }
        if autoAdvanceIn != nil {
            cancelAutoAdvance()
            advanceToNext()
            return
        }
        if retryTask != nil {
            // A load retry is counting down: a tap means
            // "try again now" (2.7.4).
            retryTask?.cancel()
            retryTask = nil
            failedCount = 0
            startCurrent()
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
        retryTask?.cancel()
        retryTask = nil
        cancelSleepTimer()
        store?.setVaultSession(nil)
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
        if let stallObserver {
            NotificationCenter.default.removeObserver(stallObserver)
        }
        stallObserver = nil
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
        // all, which is why squeezing did nothing. The
        // mapping: double-squeeze = skip forward,
        // triple-squeeze = skip back (NOT episode jumps —
        // episodes auto-advance at the end on their own,
        // and the player screen keeps its Next Episode
        // button). The two lengths are his Settings
        // picks since 2.7.5 (30 and 30 by default); the
        // preferredIntervals are read once here, at
        // install, as the system's hint — the commands
        // themselves always use the current settings.
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            AppLog.post("remote next (skip forward)", store: self?.store)
            Task { @MainActor in self?.skip(by: Double(self?.store?.skipForwardSeconds ?? 30)) }
            return .success
        }
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            AppLog.post("remote previous (skip back)", store: self?.store)
            Task { @MainActor in self?.skip(by: -Double(self?.store?.skipBackSeconds ?? 30)) }
            return .success
        }
        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: store?.skipForwardSeconds ?? 30)]
        center.skipForwardCommand.addTarget { [weak self] _ in
            AppLog.post("remote skip forward", store: self?.store)
            Task { @MainActor in self?.skip(by: Double(self?.store?.skipForwardSeconds ?? 30)) }
            return .success
        }
        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: store?.skipBackSeconds ?? 30)]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            AppLog.post("remote skip back", store: self?.store)
            Task { @MainActor in self?.skip(by: -Double(self?.store?.skipBackSeconds ?? 30)) }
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
    @EnvironmentObject private var store: ScoutStore

    var body: some View {
        List {
            if let current = player.current {
                // Artwork for the playing title (2.7), from
                // the cached verdict when there is one —
                // backdrop first, poster as fallback. A
                // decorative card above the title rows;
                // VoiceOver still meets the title first.
                let artwork = store.cachedVerdict(tmdbId: current.tmdbId, type: current.mediaType)
                Section {
                    PosterImage(path: artwork?.backdropPath ?? artwork?.posterPath,
                                title: current.showTitle, aspect: 16.0 / 9.0)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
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
                        .tint(Theme.gold)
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
                        player.skip(by: -Double(store.skipBackSeconds))
                    } label: {
                        Label("Back \(store.skipBackSeconds) seconds", systemImage: "gobackward.\(store.skipBackSeconds)")
                    }
                    Button {
                        player.toggle()
                    } label: {
                        // The gold disc (2.7): the same
                        // button in the same place in the
                        // transport section — its face is
                        // now a big Marquee Gold disc, and
                        // the spoken label is pinned to the
                        // same word it had as a Label.
                        HStack {
                            Spacer()
                            ZStack {
                                Circle()
                                    .fill(Theme.gold)
                                    .frame(width: 56, height: 56)
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.title2)
                                    .foregroundStyle(Theme.onGold)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    Button {
                        player.skip(by: Double(store.skipForwardSeconds))
                    } label: {
                        Label("Forward \(store.skipForwardSeconds) seconds", systemImage: "goforward.\(store.skipForwardSeconds)")
                    }
                    if player.index > 0 {
                        Button {
                            player.playPrevious()
                        } label: {
                            Label("Previous episode", systemImage: "backward.end.fill")
                        }
                    }
                    if player.hasNext {
                        Button {
                            player.playNext()
                        } label: {
                            Label("Next episode", systemImage: "forward.end.fill")
                        }
                    }
                }

                Section("Sleep timer") {
                    if let label = player.sleepTimerLabel {
                        Text(label)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(label)
                    }
                    Picker("Sleep timer", selection: sleepSelection) {
                        Text("Off").tag("off")
                        Text("10 minutes").tag("10")
                        Text("20 minutes").tag("20")
                        Text("30 minutes").tag("30")
                        Text("45 minutes").tag("45")
                        Text("60 minutes").tag("60")
                        Text("End of this episode").tag("end")
                    }
                    .pickerStyle(.menu)
                    .accessibilityLabel("Sleep timer")
                }

                if player.queue.count > 1 {
                    Section("Episodes") {
                        ForEach(Array(player.queue.enumerated()), id: \.offset) { ix, ep in
                            Button {
                                player.jump(to: ix)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ep.episodeName)
                                    if ix == player.index {
                                        Text("Now playing")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityLabel(ix == player.index
                                ? "\(ep.episodeName), now playing."
                                : "Play \(ep.episodeName).")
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
        .yapScreen()
        .navigationTitle("Now playing")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityAction(.magicTap) {
            player.toggle()
        }
    }

    /// The sleep picker's selection, derived from the
    /// player's timer state (2.5).
    private var sleepSelection: Binding<String> {
        Binding(
            get: {
                if player.sleepAtEpisodeEnd { return "end" }
                if let ends = player.sleepTimerEndsAt {
                    let mins = ends.timeIntervalSinceNow / 60
                    for option in [10, 20, 30, 45, 60] where Double(option) >= mins {
                        return String(option)
                    }
                    return "60"
                }
                return "off"
            },
            set: { choice in
                switch choice {
                case "off": player.cancelSleepTimer()
                case "end": player.setSleepTimerEndOfEpisode()
                default:
                    if let minutes = Int(choice) { player.setSleepTimer(minutes: minutes) }
                }
            }
        )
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
