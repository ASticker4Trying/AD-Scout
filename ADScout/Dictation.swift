import AVFoundation
import Speech
import SwiftUI

/// Voice search (2.7.5): say a title instead of typing
/// it. One dictator owns the speech recognizer and the
/// audio engine for one search field; the final
/// transcription is what lands in the field — partial
/// results are listened to but never written, so the
/// field never fills with half-heard words. Permissions
/// are asked for on the first tap, in the order iOS
/// wants them (speech recognition, then the
/// microphone), and every failure is spoken in plain
/// words with the Settings path that fixes it.
@MainActor
final class SpeechDictator: ObservableObject {
    @Published var isListening = false
    /// Called once, with the final transcription, when a
    /// dictation ends with words in it.
    var onFinal: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var stopTimer: Task<Void, Never>?
    private var tapInstalled = false
    private var finished = true

    func start() {
        guard !isListening else { return }
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in
                guard status == .authorized else {
                    Announce.post("Speech recognition is off for Yapbuster. Turn it on in Settings, under Privacy and Security, then Speech Recognition.")
                    return
                }
                AVAudioApplication.requestRecordPermission { granted in
                    Task { @MainActor in
                        guard granted else {
                            Announce.post("Microphone access is off for Yapbuster. Turn it on in Settings, under Privacy and Security, then Microphone.")
                            return
                        }
                        self.begin()
                    }
                }
            }
        }
    }

    private func begin() {
        guard let recognizer, recognizer.isAvailable else {
            Announce.post("Speech recognition isn't available right now.")
            return
        }
        finished = false
        let session = AVAudioSession.sharedInstance()
        do {
            // playAndRecord so a dictation started while
            // the player is up ducks it instead of
            // fighting it; the player re-asserts its own
            // category the next time an episode starts.
            try session.setCategory(.playAndRecord, mode: .measurement,
                                    options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            Announce.post("Dictation couldn't start. \(error.localizedDescription)")
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        tapInstalled = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            cleanup()
            Announce.post("Dictation couldn't start. \(error.localizedDescription)")
            return
        }
        isListening = true
        Announce.post("Listening. Say the title.")
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result, result.isFinal {
                    self.finish(with: result.bestTranscription.formattedString)
                } else if error != nil {
                    self.finish(with: nil)
                }
            }
        }
        // Thirty seconds is a long title. Past that, wrap
        // up with whatever was heard.
        stopTimer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if self.isListening { self.stop() }
        }
    }

    /// Asks the recognizer to finish with what it has;
    /// the final result lands in the handler above.
    func stop() {
        request?.endAudio()
        engine.stop()
    }

    private func finish(with text: String?) {
        guard !finished else { return }
        finished = true
        cleanup()
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            onFinal?(trimmed)
        } else {
            Announce.post("Didn't catch that. Tap Dictate and try again.")
        }
    }

    private func cleanup() {
        stopTimer?.cancel()
        stopTimer = nil
        engine.stop()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        request = nil
        task?.cancel()
        task = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// The mic button that sits beside a search field
/// (2.7.5). Tap to dictate, tap again to finish early;
/// the final words fill the bound field and run the
/// field's search, exactly as if they had been typed
/// and submitted.
struct DictationButton: View {
    @Binding var text: String
    var accessibilityName: String = "Dictate search"
    var onFinal: () -> Void = {}
    @StateObject private var dictator = SpeechDictator()

    var body: some View {
        Button {
            if dictator.isListening {
                dictator.stop()
            } else {
                dictator.onFinal = { words in
                    text = words
                    onFinal()
                }
                dictator.start()
            }
        } label: {
            Label(dictator.isListening ? "Stop" : "Dictate",
                  systemImage: dictator.isListening ? "stop.circle.fill" : "mic.fill")
        }
        .accessibilityLabel(dictator.isListening ? "Stop dictating" : accessibilityName)
    }
}
