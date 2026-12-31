import AVFoundation
import Logging

/// Reads new text on the screen aloud.
@Observable @MainActor
final class ScreenSpeaker {
  typealias Synthesizer = @Sendable (_ text: String, _ style: Int) async throws -> Data
  /// Plays a WAV file to its end, or until the task is cancelled. The volume
  /// can change meanwhile, and is nil while the speech is to pause.
  typealias Player = @MainActor (Data, _ volume: @escaping @MainActor () -> Float?) async throws -> Void

  private struct Sentence {
    let text: String
    let source: SpeechTracker.Utterance
  }

  private(set) var isEnabled = false

  /// Speech goes on without sound, as the machine does.
  @ObservationIgnored var isMuted = false
  /// The machine stands still behind a hidden window.
  @ObservationIgnored var isPaused = false
  /// The machine runs backwards. What is on the screen then is not read, and
  /// what is there at the end counts as new.
  @ObservationIgnored var isRewinding = false {
    didSet { if isRewinding != oldValue { forgetScreen() } }
  }
  /// The screen as it is now.
  @ObservationIgnored var currentPixels: () -> [UInt8] = { [] }
  /// Called when the engine is gone, after this has turned itself off.
  @ObservationIgnored var onFailure: () -> Void = {}

  @ObservationIgnored private let reader: ScreenReader
  @ObservationIgnored private let synthesize: Synthesizer
  @ObservationIgnored private let play: Player
  @ObservationIgnored private let logger = Logger(label: "App.ScreenSpeaker")
  @ObservationIgnored private var tracker = SpeechTracker()
  @ObservationIgnored private var queue: [Sentence] = []
  @ObservationIgnored private var speaking: SpeechTracker.Utterance?
  @ObservationIgnored private var settling: Task<Void, Never>?
  @ObservationIgnored private var speech: Task<Void, Never>?

  init(reader: ScreenReader,
       synthesize: @escaping Synthesizer = { try await VoicevoxClient().synthesize($0, style: $1) },
       play: @escaping Player = ScreenSpeaker.playWAV) {
    self.reader = reader
    self.synthesize = synthesize
    self.play = play
  }

  /// Starts with the text already on the screen.
  func enable() {
    guard !isEnabled else { return }
    isEnabled = true
    readAgain()
    reader.start(.speech) { [weak self] in self?.observe($0) }
  }

  /// Reads the text on the screen from its beginning, as after a change of voice.
  func readAgain() {
    guard isEnabled else { return }
    clear()
    // `latest` is the only reading there will be while the screen stays as is.
    if let latest = reader.latest?.updated(to: OCRFrame(sequence: 0, pixels: currentPixels())) { observe(latest) }
  }

  func disable() {
    isEnabled = false
    reader.stop(.speech)
    clear()
  }

  /// The machine was reset or rewound, or a state loaded.
  func forgetScreen() {
    guard isEnabled else { return }
    clear()
    // Or it would skip a screen that looks the same as before.
    reader.reset()
  }

  private func clear() {
    settling?.cancel()
    settling = nil
    tracker = SpeechTracker()
    silence()
  }

  private func silence() {
    speech?.cancel()
    speech = nil
    speaking = nil
    queue = []
  }

  func observe(_ reading: ScreenReading) {
    guard isEnabled, !isRewinding else { return }
    tracker.observe(reading, at: .now)
    speakSettled()
    guard settling == nil, tracker.isWaiting else { return }
    settling = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        guard let self, !Task.isCancelled else { return }
        speakSettled()
        if !tracker.isWaiting {
          settling = nil
          return
        }
      }
    }
  }

  private func speakSettled() {
    guard tracker.isWaiting else { return }
    let new = tracker.takeSettled(at: .now, current: currentPixels())
    guard !new.isEmpty else { return }
    // The player has moved on from text that is gone. Without anything new to
    // say, it is still read to the end.
    for sentence in queue where !tracker.isOnScreen(sentence.source) { tracker.forget(sentence.source) }
    queue.removeAll { !tracker.isOnScreen($0.source) }
    // In a scrolling log that would cut off every sentence.
    if let speaking, !tracker.isScrolling, !tracker.isOnScreen(speaking) {
      tracker.forget(speaking)
      speech?.cancel()
      speech = nil
      self.speaking = nil
    }
    queue += new.flatMap { utterance in
      SpeechText.sentences(utterance.text).map { Sentence(text: $0, source: utterance) }
    }
    if speech == nil, !queue.isEmpty { speech = Task { await speakQueue() } }
  }

  private func speakQueue() async {
    var prepared: (text: String, audio: Task<Data, any Error>)?
    defer { prepared?.audio.cancel() }
    while !queue.isEmpty {
      let sentence = queue.removeFirst()
      speaking = sentence.source
      if prepared?.text != sentence.text {
        // The engine may work on one request at a time.
        prepared?.audio.cancel()
        prepared = (sentence.text, prepare(sentence.text))
      }
      let audio = prepared!.audio
      do {
        let data = try await withTaskCancellationHandler { try await audio.value } onCancel: { audio.cancel() }
        try Task.checkCancellation()
        // Have the next sentence ready when this one ends.
        prepared = queue.first.map { ($0.text, prepare($0.text)) }
        try await play(data) { [weak self] in self?.volume }
        try Task.checkCancellation()
      } catch {
        // A cancelled task has a successor that owns the state by now.
        guard !Task.isCancelled else { return }
        logger.warning("Speech failed: \(error)")
        // Text the engine can't speak is no reason to stop.
        // If it has quit, the next request can't connect.
        guard (error as? URLError)?.code == .cannotConnectToHost else { continue }
        disable()
        onFailure()
        return
      }
    }
    speaking = nil
    speech = nil
  }

  private func prepare(_ text: String) -> Task<Data, any Error> {
    let style = Settings.shared.speechStyle
    return Task { [synthesize] in try await synthesize(text, style) }
  }

  private var volume: Float? { isPaused ? nil : isMuted ? 0 : Settings.shared.speechVolume }

  private static func playWAV(_ data: Data, volume: @escaping @MainActor () -> Float?) async throws {
    let player = try AVAudioPlayer(data: data)
    defer { player.stop() }
    var isStarted = false
    while true {
      // At its end a player looks the same as a paused one.
      if isStarted, !player.isPlaying { return }
      if let volume = volume() {
        player.volume = volume
        if !isStarted {
          guard player.play() else { throw CocoaError(.featureUnsupported) }
          isStarted = true
        }
      } else if isStarted {
        player.pause()
        isStarted = false
      }
      try await Task.sleep(for: .milliseconds(30))
    }
  }
}
