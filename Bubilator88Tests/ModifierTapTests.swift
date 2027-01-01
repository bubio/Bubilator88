import AppKit
import Testing
@testable import Bubilator88

@MainActor
struct ModifierTapTests {
  private let command: UInt16 = 0x37
  private let control: UInt16 = 0x3B
  private let shift: UInt16 = 0x38
  private let option: UInt16 = 0x3A

  /// `#expect` cannot call a mutating method itself.
  private func feed(_ tap: inout ModifierTap, _ flags: NSEvent.ModifierFlags, _ key: UInt16) -> Bool {
    tap.flagsChanged(flags, keyCode: key)
  }

  @Test func commandAlone() {
    var tap = ModifierTap()
    #expect(feed(&tap, .command, command) == false)
    #expect(feed(&tap, [], command) == true)
  }

  @Test func controlShiftInEitherOrder() {
    for (first, flag, second) in [(control, NSEvent.ModifierFlags.control, shift),
                                  (shift, .shift, control)] {
      var tap = ModifierTap()
      #expect(feed(&tap, flag, first) == false)
      #expect(feed(&tap, [.control, .shift], second) == false)
      #expect(feed(&tap, flag, second) == true)
      #expect(feed(&tap, [], first) == false)
    }
  }

  @Test func controlOrShiftAloneIsNotATap() {
    for (flag, key) in [(NSEvent.ModifierFlags.control, control), (.shift, shift)] {
      var tap = ModifierTap()
      #expect(feed(&tap, flag, key) == false)
      #expect(feed(&tap, [], key) == false)
    }
  }

  @Test func anotherKeyCancels() {
    var tap = ModifierTap()
    _ = feed(&tap, .control, control)
    _ = feed(&tap, [.control, .shift], shift)
    tap.cancel()
    #expect(feed(&tap, .control, shift) == false)
    #expect(feed(&tap, [], control) == false)
  }

  @Test func anotherModifierCancels() {
    var tap = ModifierTap()
    _ = feed(&tap, .control, control)
    _ = feed(&tap, [.control, .shift], shift)
    #expect(feed(&tap, [.control, .shift, .option], option) == false)
    #expect(feed(&tap, [.control, .shift], option) == false)
    #expect(feed(&tap, .control, shift) == false)
  }

  @Test func capsLockDoesNotMatter() {
    var tap = ModifierTap()
    _ = feed(&tap, [.control, .capsLock], control)
    #expect(feed(&tap, [.control, .shift, .capsLock], shift) == false)
    #expect(feed(&tap, [.control, .capsLock], shift) == true)
  }
}
