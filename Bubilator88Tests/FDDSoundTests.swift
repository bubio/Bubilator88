import Foundation
import Testing
@testable import Bubilator88

@MainActor
struct FDDSoundTests {

  /// A suspended queue stands for an output device that does not answer.
  @Test("An output device that does not answer holds up neither start nor stop")
  func startAndStopDoNotWait() {
    let queue = DispatchQueue(label: "FDDSoundTests")
    let sound = FDDSound(queue: queue)
    queue.suspend()
    sound.start()
    sound.volume = 0.1
    #expect(!sound.isEnabled)
    sound.playSeekStep(drive: 0)
    sound.updateTapeMotor(running: true)
    sound.stop()
    queue.resume()
    queue.sync {}
    #expect(!sound.isEnabled)
  }
}
