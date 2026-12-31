import CoreGraphics
import Foundation
import Network
import Testing
@testable import Bubilator88

/// Text in 16×20 cells, drawn as one shade per character.
private struct Screen {
  var lines: [(x: Int, y: Int, text: String)] = []
  var cursor = false

  init(_ lines: (x: Int, y: Int, text: String)..., cursor: Bool = false) {
    self.lines = lines
    self.cursor = cursor
  }

  var pixels: [UInt8] {
    var pixels = [UInt8](repeating: 0, count: 640 * 400 * 4)
    for line in lines {
      for (i, scalar) in line.text.unicodeScalars.enumerated() {
        let at = ((line.y + 10) * 640 + line.x + i * 16 + 8) * 4
        pixels[at] = UInt8(scalar.value & 0xFF)
        pixels[at + 1] = UInt8(scalar.value >> 8 & 0xFF)
      }
      if cursor { pixels[((line.y + 10) * 640 + line.x + line.text.count * 16 + 8) * 4] = 255 }
    }
    return pixels
  }

  /// `texts` replaces what OCR makes of the lines.
  func reading(_ texts: [String]? = nil) -> ScreenReading {
    ScreenReading(sequence: 0, pixels: pixels, text: "", lines: zip(lines, texts ?? lines.map(\.text)).map { line, text in
      ScreenTextLine(text: text, rect: CGRect(x: Double(line.x) / 640, y: Double(line.y) / 400,
                                              width: Double(line.text.count * 16) / 640, height: 20.0 / 400))
    })
  }
}

struct SpeechTrackerTests {
  private var tracker = SpeechTracker()
  private let start = ContinuousClock.now

  /// Shows `screen` at `ms` and returns what is said once it has settled.
  private mutating func show(_ screen: Screen, _ texts: [String]? = nil, at ms: Int) -> [String] {
    tracker.observe(screen.reading(texts), at: start + .milliseconds(ms))
    return tracker.takeSettled(at: start + .milliseconds(ms + 600), current: screen.pixels).map(\.text)
  }

  @Test mutating func waitsUntilTheLineIsComplete() {
    let part = Screen((0, 300, "ドアを"))
    let whole = Screen((0, 300, "ドアを開けた。"))
    tracker.observe(part.reading(), at: start)
    #expect(tracker.takeSettled(at: start + .milliseconds(100), current: part.pixels).isEmpty)
    // The next characters are there, but not read yet.
    #expect(tracker.takeSettled(at: start + .milliseconds(900), current: whole.pixels).isEmpty)
    #expect(show(whole, at: 1000) == ["ドアを開けた。"])
    #expect(!tracker.isWaiting)
  }

  @Test mutating func readsOnlyAddedLines() {
    #expect(show(Screen((0, 300, "ドアを開けた。")), at: 0) == ["ドアを開けた。"])
    #expect(show(Screen((0, 300, "ドアを開けた。"), (0, 320, "だれもいない。")), at: 1000) == ["だれもいない。"])
    // Scrolled by one line.
    #expect(show(Screen((0, 300, "だれもいない。"), (0, 320, "外に出よう。")), at: 2000) == ["外に出よう。"])
  }

  @Test mutating func blinkingCursorDoesNotHoldUpOrRepeat() {
    let off = Screen((0, 300, "ドアを開けた。"))
    let on = Screen((0, 300, "ドアを開けた。"), cursor: true)
    tracker.observe(off.reading(), at: start)
    #expect(tracker.takeSettled(at: start + .milliseconds(600), current: on.pixels).isEmpty)
    tracker.observe(on.reading(), at: start + .milliseconds(700))
    #expect(tracker.takeSettled(at: start + .milliseconds(700), current: off.pixels).map(\.text) == ["ドアを開けた。"])
    #expect(show(off, at: 1400).isEmpty)
  }

  @Test mutating func misreadingIsNotNewText() {
    let screen = Screen((0, 300, "ここは動物の国の入口です。"))
    #expect(show(screen, at: 0).count == 1)
    // The same pixels, then a cursor next to the text.
    #expect(show(screen, ["まったく別の読み取り結果"], at: 1000).isEmpty)
    let withCursor = Screen((0, 300, "ここは動物の国の入口です。"), cursor: true)
    #expect(show(withCursor, ["ここは動物の園の入口です。"], at: 2000).isEmpty)
    // Missed once.
    tracker.observe(ScreenReading(sequence: 0, pixels: withCursor.pixels, text: "", lines: []), at: start + .seconds(3))
    #expect(show(withCursor, at: 4000).isEmpty)
    // Misread while it scrolls.
    #expect(show(Screen((0, 280, "ここは動物の国の入口です。"), cursor: true), ["ここは動物の園の入口です。"], at: 5000).isEmpty)
  }

  @Test(arguments: [
    ("ゴブリンAの攻撃！", "ゴブリンBの攻撃！"),
    ("100ゴールド手に入れた", "200ゴールド手に入れた"),
    ("ここは動物の国の入口です。", "ここは動物の国の出口です。")
  ]) mutating func similarLineIsNew(first: String, second: String) {
    #expect(show(Screen((0, 300, first)), at: 0) == [first])
    #expect(show(Screen((0, 300, second)), at: 1000) == [second])
    // Below the first, then scrolled by one line.
    #expect(show(Screen((0, 300, second), (0, 320, first)), at: 2000) == [first])
    #expect(show(Screen((0, 300, first), (0, 320, second)), at: 3000) == [second])
  }

  @Test(arguments: ["はい。▼", "はい。V", "はい。口"]) mutating func cursorReadAsTextIsNotNew(withCursor: String) {
    let off = Screen((0, 300, "はい。"))
    let on = Screen((0, 300, "はい。"), cursor: true)
    var said: [String] = []
    for i in 0..<6 { said += show(i % 2 == 0 ? off : on, i % 2 == 0 ? nil : [withCursor], at: i * 1000) }
    #expect(said == ["はい。"])
    tracker = SpeechTracker()
    said = []
    for i in 0..<6 { said += show(i % 2 == 0 ? on : off, i % 2 == 0 ? [withCursor] : nil, at: i * 1000) }
    #expect(said == [withCursor])
  }

  @Test mutating func lastLetterMisreadNextToACursorIsNotNew() {
    #expect(show(Screen((0, 300, "ドアを開ける")), at: 0) == ["ドアを開ける"])
    // The box takes in the cursor.
    let box = CGRect(x: 0, y: 0.75, width: 7 * 16.0 / 640, height: 0.05)
    let on = ScreenReading(sequence: 0, pixels: Screen((0, 300, "ドアを開ける"), cursor: true).pixels, text: "",
                           lines: [ScreenTextLine(text: "ドアを開けろ", rect: box)])
    tracker.observe(on, at: start + .milliseconds(1000))
    #expect(tracker.takeSettled(at: start + .milliseconds(1600), current: on.pixels).isEmpty)
  }

  /// What OCR made of a real screen with a blinking block after the text.
  @Test mutating func cursorAtTheEdgeOfTheBoxIsNotNew() {
    let off = [UInt8](repeating: 0, count: 640 * 400 * 4)
    var on = off
    for y in 188..<210 { for x in 496..<504 { on[(y * 640 + x) * 4] = 255 } }
    let readings = [(off, "アナログRGBディスプレイをご使用ですか（Y/N）？", 128.0, 371.0),
                    (on, "アナログRGBディスプレイをご使用ですか（YAN）", 125.0, 387.0)].map { pixels, text, x, width in
      ScreenReading(sequence: 0, pixels: pixels, text: "", lines: [
        ScreenTextLine(text: text, rect: CGRect(x: x / 640, y: 187.0 / 400, width: width / 640, height: 25.0 / 400))
      ])
    }
    var count = 0
    for i in 0..<6 {
      let reading = readings[i % 2]
      tracker.observe(reading, at: start + .milliseconds(i * 1000))
      count += tracker.takeSettled(at: start + .milliseconds(i * 1000 + 600), current: reading.pixels).count
    }
    #expect(count == 1)
  }

  @Test mutating func readsOnlyTheRestOfAContinuedLine() {
    #expect(show(Screen((0, 300, "そのとき、")), at: 0) == ["そのとき、"])
    // Too little to go by.
    #expect(show(Screen((0, 300, "そのとき、ド")), at: 1000).isEmpty)
    let part = Screen((0, 300, "そのとき、ドアが"))
    tracker.observe(part.reading(), at: start + .milliseconds(2000))
    #expect(tracker.takeSettled(at: start + .milliseconds(2100), current: part.pixels).isEmpty)
    // The beginning is misread this time.
    #expect(show(Screen((0, 300, "そのとき、ドアが開いた。")), ["そのとさ、ドアが開いた。"], at: 2200) == ["ドアが開いた。"])
    #expect(show(Screen((0, 300, "そのとき、ドアが開いた。だれもいない。")), at: 3000) == ["だれもいない。"])
    // Another line that begins alike.
    #expect(show(Screen((0, 300, "そのときのことだ。")), at: 4000) == ["そのときのことだ。"])
  }

  @Test mutating func shortEndingOfALongLineIsRead() {
    #expect(show(Screen((0, 300, "ここは動物の国の入口です")), at: 0) == ["ここは動物の国の入口です"])
    #expect(show(Screen((0, 300, "ここは動物の国の入口ですから")), at: 1000) == ["から"])
  }

  @Test mutating func messageRepeatedWhileScrollingIsReadAgain() {
    let message = "敵は攻撃した。"
    #expect(show(Screen((0, 300, "宝箱がある。"), (0, 320, message)), at: 0) == ["宝箱がある。" + message])
    #expect(show(Screen((0, 300, message), (0, 320, message)), at: 1000) == [message])
    #expect(show(Screen((0, 300, message), (0, 320, message)), at: 2000).isEmpty)
  }

  @Test(arguments: [250, 400, 700]) mutating func readsALogThatKeepsScrolling(interval: Int) {
    let log = ["剣を振る。", "敵は倒れた。", "宝箱がある。", "扉が開いた。", "道は続く。", "夜が明けた。", "外に出た。", "雨が降る。"]
    var said: [String] = []
    for i in 0..<6 {
      let screen = Screen((0, 300, log[i]), (0, 320, log[i + 1]), (0, 340, log[i + 2]))
      for ms in stride(from: 0, to: interval, by: 50) {
        let now = start + .milliseconds(i * interval + ms)
        if ms == 0 { tracker.observe(screen.reading(), at: now) }
        said += tracker.takeSettled(at: now, current: screen.pixels).map(\.text)
      }
    }
    // The last lines have not settled yet. The first ones were gone too soon
    // at the shortest interval.
    let text = said.joined()
    #expect(text.contains("宝箱がある。扉が開いた。道は続く。"))
    #expect(log.allSatisfy { text.components(separatedBy: $0).count <= 2 })
  }

  @Test mutating func unchangedPartOfAChangedLineIsNotNew() {
    func reading(_ text: String, _ cuts: [Int]) -> ScreenReading {
      let lines = zip(cuts, cuts.dropFirst() + [text.count]).map { from, to in
        ScreenTextLine(text: String(Array(text)[from..<to]),
                       rect: CGRect(x: Double(from * 16) / 640, y: 0.75, width: Double((to - from) * 16) / 640, height: 0.05))
      }
      return ScreenReading(sequence: 0, pixels: Screen((0, 300, text)).pixels, text: "", lines: lines)
    }
    var said: [String] = []
    let changed = "ハイ、K・B！例の事件のほうはどう？"
    for (i, reading) in [reading("ハイ、J・B！例の事件のほうはどう？", [0]), reading(changed, [0, 7]),
                         reading(changed, [0, 7]), reading(changed, [0])].enumerated() {
      tracker.observe(reading, at: start + .milliseconds(i * 1000))
      said += tracker.takeSettled(at: start + .milliseconds(i * 1000 + 600), current: reading.pixels).map(\.text)
    }
    #expect(said == ["ハイ、J・B！例の事件のほうはどう？", "ハイ、K・B！"])
  }

  /// Murder Club: with each blink of `COMMAND`, OCR breaks the line in
  /// another way, though the line itself stays the same.
  @Test(arguments: [false, true]) mutating func lineBrokenInTwoIsNotNewText(startsBroken: Bool) {
    func reading(_ i: Int) -> ScreenReading {
      let isBroken = (i % 2 == 0) == startsBroken
      let parts: [(x: Double, width: Double, text: String)] = isBroken
        ? [(38, 125, "「ハイ、0・B："), (167, 194, "例の事件のほうばどう？")]
        : [(35, 323, "「ハイ、・B！、例の事件のほうはどう？")]
      let lines = parts.map { part in
        ScreenTextLine(text: part.text, rect: CGRect(x: part.x / 640, y: 320.0 / 400, width: part.width / 640, height: 22.0 / 400))
      }
      let screen = Screen((40, 320, "ハイ、J・B！　例の事件のほうはどう？"), (480, 260, isBroken ? "" : "点"))
      return ScreenReading(sequence: 0, pixels: screen.pixels, text: "", lines: lines)
    }
    var said: [String] = []
    for i in 0..<8 {
      let screen = reading(i)
      let now = start + .milliseconds(i * 700)
      tracker.observe(screen, at: now)
      said += tracker.takeSettled(at: now, current: screen.pixels).map(\.text)
      // No other reading comes while the screen stays the same.
      said += tracker.takeSettled(at: now + .milliseconds(600), current: screen.pixels).map(\.text)
    }
    #expect(said.count == 1)
    #expect(said.first?.hasSuffix("どう？") == true)
    #expect(!tracker.isWaiting)
  }

  @Test mutating func shortLineThatChangedIsNew() {
    #expect(show(Screen((0, 300, "剣を取る")), at: 0) == ["剣を取る"])
    #expect(show(Screen((0, 300, "盾を取る")), at: 1000) == ["盾を取る"])
  }

  @Test mutating func messageShownAgainIsReadAgain() {
    #expect(show(Screen((0, 300, "なにもない。")), at: 0).count == 1)
    #expect(show(Screen(), at: 1000).isEmpty)
    #expect(show(Screen((0, 300, "なにもない。")), at: 3500).count == 1)
    // Another message in between, so it did not just blink.
    #expect(show(Screen((0, 300, "ドアがある。")), at: 4500).count == 1)
    #expect(show(Screen((0, 300, "なにもない。")), at: 5500).count == 1)
  }

  @Test mutating func blinkingTextIsReadOnce() {
    let prompt = Screen((200, 300, "スペースキーを押してください"))
    #expect(show(prompt, at: 0).count == 1)
    for i in 0..<10 {
      #expect(show(Screen(), at: 1000 + i * 2000).isEmpty)
      #expect(show(prompt, at: 2000 + i * 2000).isEmpty)
    }
  }

  @Test mutating func joinsWrappedLinesAndSkipsMenus() {
    let screen = Screen(
      (0, 300, "あなたのからだが"), (0, 320, "しんぱいだわ」"),
      (400, 20, "話す"), (400, 40, "調べる"), (400, 60, "その他"),
      (300, 200, "HP 30"))
    #expect(show(screen, at: 0) == ["あなたのからだがしんぱいだわ」"])
    #expect(!tracker.isWaiting)
  }

  @Test mutating func readsEachSentenceOfAPageBeingWritten() {
    let rows = ["俺の名は哲也。", "ひょんな事からその日俺は", "カームという少女に出会った。", "何故か愛し合う（？）", "ようになり、"]
    var said: [String] = []
    var time = 0
    for (i, row) in rows.enumerated() {
      for length in 1...row.count {
        var screen = Screen()
        screen.lines = rows[..<i].enumerated().map { (0, 40 + $0 * 24, $1) } + [(0, 40 + i * 24, String(row.prefix(length)))]
        time += 120
        let now = start + .milliseconds(time)
        tracker.observe(screen.reading(), at: now)
        let new = tracker.takeSettled(at: now, current: screen.pixels).map(\.text)
        // Long before the page is complete.
        if i == 1, length == row.count { #expect(said == ["俺の名は哲也。"]) }
        said += new
        if i == 4, length == row.count {
          said += tracker.takeSettled(at: now + .milliseconds(600), current: screen.pixels).map(\.text)
        }
      }
    }
    #expect(said == ["俺の名は哲也。", "ひょんな事からその日俺はカームという少女に出会った。", "何故か愛し合う（？）ようになり、"])
  }

  @Test mutating func pausesAfterAShortRow() {
    #expect(show(Screen((0, 300, "ひょんな事から"), (0, 320, "俺はカームという少女に出会った。")), at: 0)
      == ["ひょんな事から、俺はカームという少女に出会った。"])
  }

  @Test func sentences() {
    #expect(SpeechText.sentences("「待て!!」と言った。さあ行こう▼") == ["「待て!!」と言った。", "さあ行こう"])
    #expect(SpeechText.sentences("ﾜﾀｼﾊ ﾀﾞﾚ？") == ["わたしは だれ?"])
    #expect(SpeechText.sentences("ドアを開ける") == ["ドアを開ける"])
    #expect(SpeechText.sentences("・・・").isEmpty)
    let row = "ワタシハ　フルイ　シロノ　チカデ　メヲ　サマシタ　"
    let parts = SpeechText.sentences(String(repeating: row, count: 8))
    #expect(parts.count == 4)
    #expect(parts.allSatisfy { $0.count < 60 })
    #expect(parts.joined().count == row.count * 8)
  }
}

@MainActor
struct ScreenSpeakerTests {
  @MainActor private final class Voice {
    var said: [String] = []
    var finished: [String] = []
    var holds = false
    var error: URLError.Code?
    var refused = 0

    func synthesize(_ text: String) throws -> Data {
      if let error {
        refused += 1
        throw URLError(error)
      }
      return Data(text.utf8)
    }
    var volume: () -> Float? = { -1 }
  }

  private let voice = Voice()
  private let reader: ScreenReader
  private let speaker: ScreenSpeaker

  init() {
    let voice = voice
    reader = ScreenReader { _, _ in nil }
    speaker = ScreenSpeaker(reader: reader, synthesize: { text, _ in
      try await voice.synthesize(text)
    }, play: { data, volume in
      voice.volume = volume
      let text = String(decoding: data, as: UTF8.self)
      voice.said.append(text)
      while voice.holds { try await Task.sleep(for: .milliseconds(5)) }
      // The wait can end just as the task is cancelled.
      try Task.checkCancellation()
      voice.finished.append(text)
    })
  }

  private func show(_ screen: Screen) {
    speaker.currentPixels = { screen.pixels }
    speaker.observe(screen.reading())
  }

  @Test func readsSentencesInOrder() async throws {
    speaker.enable()
    show(Screen((0, 300, "ドアを開けた。だれもいない。")))
    try await waitUntil { voice.finished.count == 2 }
    #expect(voice.finished == ["ドアを開けた。", "だれもいない。"])
  }

  @Test func newTextInterruptsTextThatIsGone() async throws {
    voice.holds = true
    speaker.enable()
    show(Screen((0, 300, "ドアを開けた。だれもいない。")))
    try await waitUntil { voice.said.count == 1 }
    show(Screen((0, 300, "ここは駅の待合室だ。")))
    try await waitUntil { voice.said.count == 2 }
    voice.holds = false
    try await waitUntil { voice.finished.count == 1 }
    #expect(voice.finished == ["ここは駅の待合室だ。"])
  }

  @Test func turnsOffWhenTheEngineIsGone() async throws {
    var failures = 0
    speaker.onFailure = { failures += 1 }
    voice.error = .cannotConnectToHost
    speaker.enable()
    #expect(reader.wantsSample)
    show(Screen((0, 300, "ドアを開けた。")))
    try await waitUntil { failures == 1 }
    #expect(!speaker.isEnabled)
    #expect(!reader.wantsSample)
  }

  @Test(arguments: [URLError.Code.badServerResponse, .timedOut])
  func staysOnWhenASentenceFails(error: URLError.Code) async throws {
    var failures = 0
    speaker.onFailure = { failures += 1 }
    voice.error = error
    speaker.enable()
    show(Screen((0, 300, "ドアを開けた。")))
    try await waitUntil { voice.refused == 1 }
    voice.error = nil
    show(Screen((0, 300, "ここは駅の待合室だ。")))
    try await waitUntil { voice.finished.count == 1 }
    #expect(voice.finished == ["ここは駅の待合室だ。"])
    #expect(speaker.isEnabled)
    #expect(failures == 0)
  }

  @Test func mutingAppliesWhileSpeaking() async throws {
    voice.holds = true
    speaker.enable()
    show(Screen((0, 300, "ドアを開けた。")))
    try await waitUntil { voice.said.count == 1 }
    #expect(voice.volume() == Settings.shared.speechVolume)
    speaker.isMuted = true
    #expect(voice.volume() == 0)
    speaker.isPaused = true
    #expect(voice.volume() == nil)
    speaker.disable()
  }

  @Test func scrollingDoesNotCutOffASentence() async throws {
    voice.holds = true
    speaker.enable()
    show(Screen((0, 300, "剣を振る。"), (0, 320, "敵は倒れた。")))
    try await waitUntil { voice.said.count == 1 }
    show(Screen((0, 300, "敵は倒れた。"), (0, 320, "宝箱がある。")))
    show(Screen((0, 300, "宝箱がある。"), (0, 320, "扉が開いた。")))
    // Read once more before the new lines settle.
    show(Screen((0, 300, "宝箱がある。"), (0, 320, "扉が開いた。"), cursor: true))
    try await Task.sleep(for: .milliseconds(1000))
    voice.holds = false
    try await waitUntil { voice.finished.count == 3 }
    #expect(voice.finished == ["剣を振る。", "宝箱がある。", "扉が開いた。"])
  }

  /// The reader skips a screen that has not changed.
  @Test func sameScreenIsReadAgainAfterRewinding() async throws {
    let screen = Screen((0, 300, "ドアを開けた。"))
    let line = screen.reading().lines
    let reader = ScreenReader { _, _ in line }
    let speaker = ScreenSpeaker(reader: reader, synthesize: { [voice] text, _ in try await voice.synthesize(text) },
                                play: { [voice] data, _ in voice.finished.append(String(decoding: data, as: UTF8.self)) })
    speaker.currentPixels = { screen.pixels }
    speaker.enable()
    reader.sample(OCRFrame(sequence: 1, pixels: screen.pixels), immediate: true)
    try await waitUntil { voice.finished.count == 1 }

    speaker.isRewinding = true
    reader.sample(OCRFrame(sequence: 2, pixels: screen.pixels), immediate: true)
    try await waitUntil { reader.latest?.sequence == 2 }
    try await Task.sleep(for: .milliseconds(900))
    #expect(voice.finished.count == 1)

    speaker.isRewinding = false
    reader.sample(OCRFrame(sequence: 3, pixels: screen.pixels), immediate: true)
    try await waitUntil { voice.finished.count == 2 }
    #expect(voice.finished.count == 2)
    speaker.disable()
  }

  @Test func readsTheSameScreenAgainWithAnotherVoice() async throws {
    let screen = Screen((0, 300, "ドアを開けた。だれもいない。"))
    let line = screen.reading().lines
    let reader = ScreenReader { _, _ in line }
    let speaker = ScreenSpeaker(reader: reader, synthesize: { [voice] text, _ in try await voice.synthesize(text) },
                                play: { [voice] data, _ in
                                  voice.said.append(String(decoding: data, as: UTF8.self))
                                  while voice.holds { try await Task.sleep(for: .milliseconds(5)) }
                                  try Task.checkCancellation()
                                  voice.finished.append(String(decoding: data, as: UTF8.self))
                                })
    speaker.currentPixels = { screen.pixels }
    speaker.readAgain()
    #expect(!speaker.isEnabled)
    voice.holds = true
    speaker.enable()
    reader.sample(OCRFrame(sequence: 1, pixels: screen.pixels), immediate: true)
    try await waitUntil { voice.said.count == 1 }

    // No new reading comes from a paused machine.
    speaker.readAgain()
    try await waitUntil { voice.said.count == 2 }
    voice.holds = false
    try await waitUntil { voice.finished.count == 2 }
    #expect(voice.said == ["ドアを開けた。", "ドアを開けた。", "だれもいない。"])
    #expect(voice.finished == ["ドアを開けた。", "だれもいない。"])
    speaker.disable()
  }

  /// The prompt is off when other text appears, before or while it is read.
  @Test(arguments: [false, true])
  func blinkingPromptThatWasDroppedIsReadLater(isSpeaking: Bool) async throws {
    let prompt = (x: 200, y: 300, text: "スペースキーを押してください")
    let story = (x: 0, y: 40, text: "昔々のことだった。")
    let more = (x: 0, y: 160, text: "竜が現れた。")
    let first = isSpeaking ? [prompt] : [story, prompt]
    let rest = isSpeaking ? [more] : [story, more]
    func show(_ lines: [(x: Int, y: Int, text: String)]) {
      var screen = Screen()
      screen.lines = lines
      self.show(screen)
    }
    voice.holds = true
    speaker.enable()
    show(first)
    try await waitUntil { voice.said == [first[0].text] }
    show(rest)
    try await Task.sleep(for: .milliseconds(900))
    show(rest + [prompt])
    try await Task.sleep(for: .milliseconds(900))
    voice.holds = false
    try await waitUntil { voice.finished.contains(prompt.text) }
    #expect(voice.finished == rest.map(\.text) + [prompt.text])
    // Now that it was read, it only blinks.
    show(rest)
    show(rest + [prompt])
    try await Task.sleep(for: .milliseconds(900))
    #expect(voice.finished.count == rest.count + 1)
    speaker.disable()
  }

  @Test func disablingStopsSpeech() async throws {
    voice.holds = true
    speaker.enable()
    show(Screen((0, 300, "ドアを開けた。だれもいない。")))
    try await waitUntil { voice.said.count == 1 }
    speaker.disable()
    voice.holds = false
    try await Task.sleep(for: .milliseconds(100))
    #expect(voice.finished.isEmpty)
    #expect(voice.said.count == 1)
  }
}

/// Answers like a VOICEVOX engine on a free port of 127.0.0.1. App Transport
/// Security applies to the test host as it does to the app.
struct VoicevoxClientTests {
  private actor Requests {
    var lines: [String] = []
    func add(_ line: String) { lines.append(line) }
  }

  private func serve(_ requests: Requests) async throws -> (NWListener, VoicevoxClient) {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { connection in
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
        let line = String(decoding: data ?? Data(), as: UTF8.self).prefix { $0 != "\r\n" }
        Task {
          await requests.add(String(line))
          let body = if line.contains("/speakers") {
            #"[{"name":"A","styles":[{"name":"n","id":3,"type":"streaming_talk"}]},{"name":"B","styles":[]}]"#
          } else if line.contains("/audio_query") { "{}" } else { "RIFF" }
          let status = line.contains("speaker=404") ? "422 Unprocessable Entity" : "200 OK"
          let response = "HTTP/1.1 \(status)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
          connection.send(content: Data(response.utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
      }
    }
    listener.start(queue: .global())
    let deadline = ContinuousClock.now + .seconds(10)
    while listener.port?.rawValue ?? 0 == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    let port = try #require(listener.port?.rawValue)
    return (listener, VoicevoxClient(baseURL: try #require(URL(string: "http://127.0.0.1:\(port)"))))
  }

  @Test func listsVoices() async throws {
    let (listener, client) = try await serve(Requests())
    defer { listener.cancel() }
    let speakers = try await client.speakers()
    #expect(speakers.map(\.name) == ["A"])
    #expect(speakers.first?.styles.map(\.id) == [3])
  }

  @Test func synthesizes() async throws {
    let requests = Requests()
    let (listener, client) = try await serve(requests)
    defer { listener.cancel() }
    #expect(try await client.synthesize("ア&イ+5", style: 3) == Data("RIFF".utf8))
    #expect(await requests.lines == [
      "POST /audio_query?text=%E3%82%A2%26%E3%82%A4%2B5&speaker=3 HTTP/1.1", "POST /synthesis?speaker=3 HTTP/1.1"
    ])
    await #expect(throws: URLError.self) { try await client.synthesize("ア", style: 404) }
  }
}
