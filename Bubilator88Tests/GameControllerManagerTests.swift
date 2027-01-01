import Foundation
import Testing
@testable import Bubilator88

@MainActor
struct GameControllerManagerTests {

  @Test("Pausing keeps the controller; only stop() lets go of it")
  func suspendKeepsController() {
    let viewModel = EmulatorViewModel()
    let manager = GameControllerManager()
    manager.start(viewModel: viewModel)
    defer { manager.stop() }

    manager.suspend()
    #expect(manager.isStarted)

    manager.start(viewModel: viewModel)
    #expect(manager.isStarted)

    manager.stop()
    #expect(!manager.isStarted)
  }

  @Test("A haptics service that does not answer does not hold up start")
  func hapticsDoNotBlock() async {
    let answer = DispatchSemaphore(value: 0)
    await confirmation { made in
      await withCheckedContinuation { done in
        let haptics = ControllerHaptics {
          #expect(!Thread.isMainThread)
          // Ends by itself, so that a blocking start fails instead of hanging.
          #expect(answer.wait(timeout: .now() + 5) == .success)
          made()
          done.resume()
          return nil
        }
        haptics.start()
        #expect(!haptics.isEnabled)
        answer.signal()
      }
    }
  }

  @Test("Haptics stopped before their turn never make an engine")
  func stoppedHapticsAreSkipped() async {
    let answer = DispatchSemaphore(value: 0)
    let busy = ControllerHaptics {
      _ = answer.wait(timeout: .now() + 5)
      return nil
    }
    let skipped = ControllerHaptics {
      Issue.record("made an engine after stop()")
      return nil
    }
    await withCheckedContinuation { done in
      let last = ControllerHaptics {
        done.resume()
        return nil
      }
      busy.start()
      skipped.start()
      skipped.stop()
      last.start()
      answer.signal()
    }
  }
}
