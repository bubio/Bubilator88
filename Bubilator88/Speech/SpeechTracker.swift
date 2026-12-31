import CoreGraphics
import Foundation

/// Decides which lines of the screen to read aloud: those that are new, once
/// they have stopped changing.
nonisolated struct SpeechTracker {
  struct Utterance: Equatable, Sendable {
    let text: String
    /// The lines it was made of. See `isOnScreen`.
    let lines: Set<Int>
  }

  private struct Line {
    let id: Int
    var text: String
    /// In pixels of the 640×400 screen.
    var rect: CGRect
    /// When this text was first and last read.
    var since: ContinuousClock.Instant
    var lastRead: ContinuousClock.Instant
    var isDone = false
    /// The beginning of `text` that was read aloud before the rest appeared.
    var heard: String?
    /// It moved up before it was read aloud, so nothing more is written to it.
    var hasScrolled = false
  }

  /// How long a line has to stay the same. Text appears one character at a
  /// time in many games.
  static let settleTime: Duration = .milliseconds(500)

  /// How long text can be gone and still count as the same when it returns.
  /// Prompts such as "press the space key" often blink as a whole.
  static let blinkTime: Duration = .seconds(2)

  private var lines: [Line] = []
  /// Lines that were read aloud and are gone, with nothing in their place.
  private var gone: [(line: Line, since: ContinuousClock.Instant)] = []
  private var last: ScreenReading?
  private var nextID = 0
  /// Whether text has moved up since the last line was taken.
  private(set) var isScrolling = false

  /// Whether a line still waits to be read aloud.
  var isWaiting: Bool { lines.contains { !$0.isDone } }

  func isOnScreen(_ utterance: Utterance) -> Bool {
    lines.contains { utterance.lines.contains($0.id) }
  }

  /// It was not read to its end, so it is new if it blinks back.
  mutating func forget(_ utterance: Utterance) {
    gone.removeAll { utterance.lines.contains($0.line.id) }
  }

  mutating func observe(_ reading: ScreenReading, at now: ContinuousClock.Instant) {
    let before = lines
    var known = lines
    lines = []
    gone.removeAll { $0.since + Self.blinkTime < now }
    var moved: Set<Int> = []
    for found in reading.lines where Self.isReadable(found.text) {
      let rect = found.rect.applying(CGAffineTransform(scaleX: 640, y: 400))
      let samePixels = last?.isUnchanged(found.rect, in: reading.pixels) ?? false
      // Text only moves up. Further down it is a message that came again.
      let isAbove = { (old: CGRect) in old.midY > rect.midY + rect.height / 2 }
      let hasScrolled = { (line: Line) in
        isAbove(line.rect) || line.isDone && line.rect.midY > rect.midY - rect.height / 2
      }
      // Each known line answers for one line only, so that a message repeated
      // below its first copy counts as new.
      let match = known.firstIndex { samePixels && Self.coincide($0.rect, rect) }
        ?? known.firstIndex { Self.coincide($0.rect, rect) && isSame($0, found.text, rect, in: reading) }
        // Scrolled text.
        ?? known.firstIndex { hasScrolled($0) && Self.key($0.text) == Self.key(found.text) }
        ?? known.firstIndex {
          $0.isDone && isAbove($0.rect) && Self.isSimilar($0.text, found.text) && hasMoved($0.rect, to: rect, in: reading)
        }
      if let match {
        var line = known.remove(at: match)
        if isAbove(line.rect) {
          moved.insert(line.id)
          line.hasScrolled = true
        }
        line.rect = rect
        line.lastRead = now
        if !line.isDone { line.text = found.text }
        lines.append(line)
      } else if let blinking = gone.firstIndex(where: {
        Self.coincide($0.line.rect, rect) && Self.key($0.line.text) == Self.key(found.text)
      }) {
        var line = gone.remove(at: blinking).line
        line.rect = rect
        line.lastRead = now
        lines.append(line)
      } else if let (index, heard, rest) = continued(known, found.text, rect, in: reading) {
        // The game paused in the middle of the line.
        var line = known.remove(at: index)
        line.lastRead = now
        if Self.isReadable(rest) {
          line.text = found.text
          line.rect = rect
          line.since = now
          line.heard = heard
          line.isDone = false
        } else {
          // A cursor taken for a letter, or not enough to go by yet.
          line.text = heard
          line.heard = nil
          line.isDone = true
        }
        lines.append(line)
      } else {
        // A part of a line that OCR read in one piece before. It is kept even
        // if that was read aloud: the whole line may be gone the next time.
        // Not so if that has scrolled: this is the same message once more.
        let whole = samePixels ? before.first { !moved.contains($0.id) && Self.covers($0.rect, rect) } : nil
        let isDone = whole?.isDone ?? false
        lines.append(Line(id: isDone ? whole!.id : nextID, text: found.text, rect: rect,
                          since: whole?.since ?? now, lastRead: now, isDone: isDone))
        nextID += 1
      }
    }
    // OCR can miss a line that is still there. One that has grown is not
    // missing: its beginning is unchanged, but a line found now covers it.
    let new = lines.filter { !$0.isDone }
    for line in known where !new.contains(where: { Self.covers($0.rect, line.rect) }) {
      if Self.isUnchanged(line.rect, from: last, to: reading) {
        lines.append(line)
      } else if line.isDone {
        gone.append((line, now))
      }
    }
    gone.removeAll { old in lines.contains { Self.covers($0.rect, old.line.rect) } }
    // Lines that scrolled into view settle some readings later.
    isScrolling = !moved.isEmpty || isScrolling && before.contains { !$0.isDone }
      && lines.contains { line in before.contains { $0.id == line.id } }
    last = reading
  }

  /// The new text that has settled. Each line is returned once.
  ///
  /// `current` is the screen as it is now. A screen that stays exactly the
  /// same is not read again, so without it a finished line would look like one
  /// whose next character has not been read yet.
  mutating func takeSettled(at now: ContinuousClock.Instant, current: [UInt8]) -> [Utterance] {
    var result: [Utterance] = []
    for block in Self.blocks(lines.filter { !$0.isDone }) {
      let height = block.map(\.rect.height).max() ?? 0
      let bounds = block.map(\.rect).reduce(CGRect.null) { $0.union($1) }
      // Where the next character or line would appear.
      let ahead = CGRect(x: bounds.minX, y: bounds.minY,
                         width: bounds.width + 2 * height, height: bounds.height + height)
        .applying(CGAffineTransform(scaleX: 1.0 / 640, y: 1.0 / 400))
      let isStill = last?.isUnchanged(ahead, in: current) ?? false
      let settled = block.filter { line in
        // Reading the same text twice settles it next to a blinking cursor.
        line.since + Self.settleTime <= (isStill ? now : line.lastRead)
      }
      // A log that keeps scrolling never settles as a whole, and a page that
      // is written line by line only at its end. Until then its first rows are
      // taken, up to one that ends a sentence.
      let waiting = Set(block.map(\.id)).subtracting(settled.map(\.id))
      let written = block.prefix { !waiting.contains($0.id) }
      let end = written.lastIndex { Self.endsSentence($0.text) }.map { $0 + 1 } ?? 0
      let block = waiting.isEmpty ? block : block[..<end] + block[end...].filter { $0.hasScrolled && !waiting.contains($0.id) }
      guard !block.isEmpty else { continue }
      let ids = Set(block.map(\.id))
      for i in lines.indices where ids.contains(lines[i].id) { lines[i].isDone = true }
      let text = Self.join(block)
      if !Self.isMenu(block.map(\.text)), !text.isEmpty {
        result.append(Utterance(text: text, lines: ids))
      }
    }
    return result
  }

  // MARK: - Lines

  /// At least two kana or kanji.
  private static func isReadable(_ text: String) -> Bool {
    text.unicodeScalars.count(where: SpeechText.isJapaneseLetter) >= 2
  }

  private static func isUnchanged(_ rect: CGRect, from last: ScreenReading?, to reading: ScreenReading) -> Bool {
    last?.isUnchanged(rect.applying(CGAffineTransform(scaleX: 1.0 / 640, y: 1.0 / 400)), in: reading.pixels) ?? false
  }

  private static func covers(_ whole: CGRect, _ part: CGRect) -> Bool {
    whole.contains(CGPoint(x: part.midX, y: part.midY))
  }

  private static func endsSentence(_ text: String) -> Bool {
    text.last { !"」』".contains($0) }.map { "。！？!?".contains($0) } ?? false
  }

  /// Whether two boxes begin at the same place.
  private static func coincide(_ a: CGRect, _ b: CGRect) -> Bool {
    let height = min(a.height, b.height)
    return abs(a.midY - b.midY) < height / 2 && abs(a.minX - b.minX) < height
  }

  /// Whether `text`, found where `line` was, is that line read again. OCR does
  /// not read the same text the same way every time.
  private func isSame(_ line: Line, _ text: String, _ rect: CGRect, in reading: ScreenReading) -> Bool {
    // A line that is still being written must not pass for the same, so there
    // the length counts.
    guard line.isDone else { return line.text.count == text.count && Self.isSimilar(line.text, text) }
    let old = Self.key(line.text)
    let new = Self.key(text)
    if old == new { return true }
    // Too short an addition to make the text differ much.
    if let rest = rest(of: text, after: line.text, line.rect, in: reading), Self.isReadable(rest) { return false }
    guard Self.isSimilar(line.text, text) else { return false }
    // Similar text is new if the screen changed where the characters differ:
    // 「ゴブリンA」 and 「ゴブリンB」. Anywhere else it is a cursor.
    // The boxes are a little wider than the text and can touch the cursor.
    var shared = line.rect.intersection(rect)
    shared.size.width -= 4
    return new.difference(from: old).allSatisfy { change in
      let cell = switch change {
      case .remove(let offset, _, _): Self.cell(offset, of: line.text, in: line.rect)
      case .insert(let offset, _, _): Self.cell(offset, of: text, in: rect)
      }
      return Self.isUnchanged(cell.intersection(shared), from: last, to: reading)
    }
  }

  /// The line of `known` that `text` continues, what was read aloud of it, and
  /// what was added.
  private func continued(_ known: [Line], _ text: String, _ rect: CGRect,
                         in reading: ScreenReading) -> (index: Int, heard: String, rest: String)? {
    for (i, line) in known.enumerated() where Self.coincide(line.rect, rect) {
      guard let heard = line.isDone ? line.text : line.heard else { continue }
      if let rest = rest(of: text, after: heard, line.rect, in: reading) { return (i, heard, rest) }
    }
    return nil
  }

  /// What follows `beginning` in `text`, or nil if `text` begins otherwise.
  /// A misreading passes only if the pixels in `rect` are the same as before.
  private func rest(of text: String, after beginning: String, _ rect: CGRect, in reading: ScreenReading) -> String? {
    if let rest = Self.rest(of: text, after: beginning, exactly: true) { return rest }
    guard Self.isUnchanged(rect, from: last, to: reading) else { return nil }
    return Self.rest(of: text, after: beginning, exactly: false)
  }

  private static func rest(of text: String, after beginning: String, exactly: Bool) -> String? {
    var beginning = Array(beginning)
    while let mark = beginning.last, mark.isWhitespace || SpeechText.isSymbol(mark) { beginning.removeLast() }
    let text = Array(text)
    guard !beginning.isEmpty, text.count > beginning.count else { return nil }
    if text.starts(with: beginning) { return String(text[beginning.count...]) }
    if exactly { return nil }
    let distances = distances(beginning, text)
    let end = distances.indices.min { a, b in
      (distances[a], abs(a - beginning.count)) < (distances[b], abs(b - beginning.count))
    }!
    return distances[end] * 5 <= beginning.count ? String(text[end...]) : nil
  }

  /// The part of a line that has not been read aloud.
  private static func unheard(_ line: Line) -> String {
    guard let heard = line.heard else { return line.text }
    return rest(of: line.text, after: heard, exactly: false) ?? String(line.text.dropFirst(heard.count))
  }

  /// Whether the pixels in `old` are now at the height of `new`.
  private func hasMoved(_ old: CGRect, to new: CGRect, in reading: ScreenReading) -> Bool {
    guard let last, last.pixels.count == 640 * 400 * 4, reading.pixels.count == last.pixels.count else { return false }
    // Without the edges, where the neighboring lines can show.
    let box = old.insetBy(dx: 0, dy: 2).integral.intersection(CGRect(x: 0, y: 0, width: 640, height: 400))
    guard !box.isEmpty else { return false }
    let shift = Int((new.midY - old.midY).rounded())
    let count = Int(box.width) * 4
    return last.pixels.withUnsafeBytes { before in
      reading.pixels.withUnsafeBytes { after in
        // The box is not found at the very same place every time.
        (shift - 4...shift + 4).contains { shift in
          guard Int(box.minY) + shift >= 0, Int(box.maxY) + shift <= 400 else { return false }
          return (Int(box.minY)..<Int(box.maxY)).allSatisfy { y in
            memcmp(before.baseAddress! + (y * 640 + Int(box.minX)) * 4,
                   after.baseAddress! + ((y + shift) * 640 + Int(box.minX)) * 4, count) == 0
          }
        }
      }
    }
  }

  /// The letters and digits. A cursor next to the text is often read as a
  /// symbol or a punctuation mark.
  private static func key(_ text: String) -> [Character] {
    text.flatMap(letters)
  }

  private static func letters(_ character: Character) -> [Character] {
    String(character).precomposedStringWithCompatibilityMapping.filter { $0.isLetter || $0.isNumber }
  }

  /// About where the character at `offset` in the key of `text` is, with room
  /// for one character on each side: some games mix wide and narrow ones.
  private static func cell(_ offset: Int, of text: String, in rect: CGRect) -> CGRect {
    let indices = text.enumerated().flatMap { i, character in letters(character).map { _ in i } }
    let width = rect.width / CGFloat(text.count)
    return CGRect(x: rect.minX + CGFloat(indices[offset] - 1) * width, y: rect.minY, width: width * 3, height: rect.height)
  }

  private static func isSimilar(_ a: String, _ b: String) -> Bool {
    let a = key(a)
    let b = key(b)
    return distances(a, b)[b.count] * 5 <= min(a.count, b.count)
  }

  /// The Levenshtein distances from `a` to each beginning of `b`.
  private static func distances(_ a: [Character], _ b: [Character]) -> [Int] {
    var row = Array(0...b.count)
    for (i, x) in a.enumerated() {
      var diagonal = row[0]
      row[0] = i + 1
      for (j, y) in b.enumerated() {
        let cost = min(diagonal + (x == y ? 0 : 1), row[j] + 1, row[j + 1] + 1)
        diagonal = row[j + 1]
        row[j + 1] = cost
      }
    }
    return row
  }

  // MARK: - Blocks

  /// Groups lines that continue each other, in reading order.
  private static func blocks(_ lines: [Line]) -> [[Line]] {
    var blocks: [[Line]] = []
    for line in lines {
      let touching = blocks.indices.filter { i in blocks[i].contains { areNeighbors($0.rect, line.rect) } }
      let merged = touching.flatMap { blocks[$0] } + [line]
      for i in touching.reversed() { blocks.remove(at: i) }
      blocks.append(merged)
    }
    return blocks.map { rows($0).flatMap { $0 } }.sorted { a, b in
      (a[0].rect.minY, a[0].rect.minX) < (b[0].rect.minY, b[0].rect.minX)
    }
  }

  private static func areNeighbors(_ a: CGRect, _ b: CGRect) -> Bool {
    let height = min(a.height, b.height)
    let gapX = max(a.minX, b.minX) - min(a.maxX, b.maxX)
    let gapY = max(a.minY, b.minY) - min(a.maxY, b.maxY)
    if abs(a.midY - b.midY) < height / 2 { return gapX < height * 1.5 }
    return gapX < 0 && gapY < height
  }

  private static func rows(_ block: [Line]) -> [[Line]] {
    var rows: [[Line]] = []
    for line in block.sorted(by: { $0.rect.midY < $1.rect.midY }) {
      if let first = rows.last?.first, line.rect.midY - first.rect.midY < first.rect.height / 2 {
        rows[rows.count - 1].append(line)
      } else {
        rows.append([line])
      }
    }
    return rows.map { $0.sorted { $0.rect.minX < $1.rect.minX } }
  }

  /// A list of commands: short lines without punctuation.
  private static func isMenu(_ texts: [String]) -> Bool {
    texts.count >= 3 && texts.allSatisfy { $0.count <= 10 && !$0.contains(where: { "。、！？!?「」".contains($0) }) }
  }

  /// A row that ends well before the widest one was broken on purpose, so it
  /// gets a pause. The others were only wrapped.
  private static func join(_ block: [Line]) -> String {
    let rows = rows(block)
    let left = block.map(\.rect.minX).min() ?? 0
    let right = block.map(\.rect.maxX).max() ?? 0
    var text = ""
    for (i, row) in rows.enumerated() {
      text += row.map(unheard).joined()
      let end = row.map(\.rect.maxX).max() ?? 0
      if i < rows.count - 1, end - left < (right - left) * 0.75,
         let mark = text.last, mark.isLetter || mark.isNumber {
        text += "、"
      }
    }
    return text
  }
}

/// Prepares recognized text for a speech engine.
nonisolated enum SpeechText {
  /// Kana or kanji, not Japanese punctuation.
  static func isJapaneseLetter(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x3041...0x3096, 0x30A1...0x30FA, 0x4E00...0x9FFF, 0xFF66...0xFF6F, 0xFF71...0xFF9D: true
    default: false
    }
  }

  /// Cursors and frames, such as ▼.
  static func isSymbol(_ character: Character) -> Bool {
    character.unicodeScalars.contains { $0.properties.generalCategory == .otherSymbol }
  }

  /// From this length on, a sentence is also cut at a comma or a space. The
  /// engine takes seconds for a long text, and some games use no periods.
  private static let longSentence = 50

  /// The sentences to speak, one by one, so that the first starts early.
  static func sentences(_ text: String) -> [String] {
    var result: [String] = []
    var sentence = ""
    let characters = Array(normalize(text))
    for (i, character) in characters.enumerated() {
      sentence.append(character)
      let next = i + 1 < characters.count ? characters[i + 1] : nil
      if "。!?".contains(character), next.map({ !"。!?」』)".contains($0) }) ?? true {
        result.append(sentence)
        sentence = ""
      } else if sentence.count >= longSentence, "、, ".contains(character) {
        result.append(sentence)
        sentence = ""
      }
    }
    result.append(sentence)
    return result.filter { $0.contains { $0.isLetter || $0.isNumber } }
  }

  /// Drops cursors and frames. Text without hiragana and kanji is turned into
  /// hiragana: the engine takes katakana for a name and reads the particle ハ
  /// as "ha".
  private static func normalize(_ text: String) -> String {
    let wide = text.precomposedStringWithCompatibilityMapping
      .filter { !isSymbol($0) }
    let isKatakanaOnly = !wide.unicodeScalars.contains {
      (0x3041...0x3096).contains($0.value) || (0x4E00...0x9FFF).contains($0.value)
    }
    return isKatakanaOnly ? wide.applyingTransform(.hiraganaToKatakana, reverse: true) ?? wide : wide
  }
}
