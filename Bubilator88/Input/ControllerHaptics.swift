import CoreHaptics
import Foundation
import Synchronization

/// Haptic feedback driven by SSG noise effect detection.
/// Uses CHHapticEngine for DualSense/supported controllers.
///
/// The engine is only touched on `queue`. Creating one waits for the system's
/// haptics service, which can take more than five seconds, so that must not
/// happen on the main thread.
///
/// `@unchecked Sendable`: everything that changes is atomic or confined to
/// `queue`.
nonisolated final class ControllerHaptics: @unchecked Sendable {

  /// Shared, so that the engine of a controller is stopped before the next one
  /// is made for it.
  private static let queue = DispatchQueue(
    label: "com.bubilator88.haptics", qos: .userInitiated
  )

  private let makeEngine: @Sendable () -> CHHapticEngine?

  // MARK: Engine state (queue only)

  private var engine: CHHapticEngine?
  private var impactPlayer: CHHapticPatternPlayer?

  /// Whether impacts can be played. Read from the emulation thread, which must
  /// not queue up impacts while the engine is still being made.
  private let enabledFlag = Atomic<Bool>(false)

  /// Set by `stop()`, so that a start still waiting its turn is skipped.
  private let stoppedFlag = Atomic<Bool>(false)

  var isEnabled: Bool { enabledFlag.load(ordering: .relaxed) }

  /// - Parameter makeEngine: Called off the main thread, and may block.
  init(makeEngine: @escaping @Sendable () -> CHHapticEngine?) {
    self.makeEngine = makeEngine
  }

  // MARK: - Lifecycle

  /// Returns at once; `isEnabled` becomes true when the engine is ready.
  func start() {
    Self.queue.async { [self] in
      guard !stoppedFlag.load(ordering: .relaxed), let engine = makeEngine() else { return }
      self.engine = engine
      // CoreHaptics invokes the reset handler on its own queue.
      engine.resetHandler = { [weak self] in
        self?.enabledFlag.store(false, ordering: .relaxed)
        Self.queue.async { [weak self] in self?.startEngine() }
      }
      startEngine()
    }
  }

  /// Returns at once. The instance cannot be started again.
  func stop() {
    stoppedFlag.store(true, ordering: .relaxed)
    Self.queue.async { [self] in
      enabledFlag.store(false, ordering: .relaxed)
      impactPlayer = nil
      engine?.stop()
      engine = nil
    }
  }

  /// Start the engine and prepare the impact. On `queue`.
  private func startEngine() {
    guard let engine else { return }
    try? engine.start()
    let pattern = try? CHHapticPattern(events: [
      CHHapticEvent(
        eventType: .hapticTransient,
        parameters: [
          CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.3),
          CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.9),
        ],
        relativeTime: 0
      ),
    ], parameters: [])
    impactPlayer = pattern.flatMap { try? engine.makePlayer(with: $0) }
    enabledFlag.store(impactPlayer != nil, ordering: .relaxed)
  }

  // MARK: - Trigger

  /// Fire a single impact haptic. Called from the emulation thread.
  func playImpact() {
    guard isEnabled else { return }
    Self.queue.async { [self] in
      try? impactPlayer?.start(atTime: CHHapticTimeImmediate)
    }
  }
}
