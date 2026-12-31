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
}
