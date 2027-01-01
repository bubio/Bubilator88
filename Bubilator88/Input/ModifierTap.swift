import AppKit

/// Recognizes a tap of Command alone or of Control+Shift: pressed with no
/// other modifier and released before any other key, modifier or button. A
/// shortcut that uses them presses another key first, so it is not a tap.
struct ModifierTap {
  /// The modifiers pressed so far as a possible tap, or nil.
  private var armed: NSEvent.ModifierFlags?

  /// Feed a flagsChanged event. Returns true when it completes a tap, which
  /// for Control+Shift is the release of the first of the two keys.
  mutating func flagsChanged(_ modifierFlags: NSEvent.ModifierFlags, keyCode: UInt16) -> Bool {
    let flags = modifierFlags.intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .numericPad, .function])
    if let armed, flags != armed, flags.isSubset(of: armed) {
      self.armed = nil
      return true
    }
    // The key code tells a press of the combination from the release of an
    // extra modifier that was held with it.
    switch (flags, keyCode) {
    case (.command, 0x36), (.command, 0x37),
         ([.control, .shift], 0x3B), ([.control, .shift], 0x3E),
         ([.control, .shift], 0x38), ([.control, .shift], 0x3C):
      armed = flags
    default:
      armed = nil
    }
    return false
  }

  /// Another key or button was pressed: what is held is not a tap.
  mutating func cancel() {
    armed = nil
  }
}
