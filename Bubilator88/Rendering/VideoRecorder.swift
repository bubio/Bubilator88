import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Logging
import Synchronization

// Marked `nonisolated` so the writeQueue helpers (which are themselves
// nonisolated to run off the main actor) can read these constants without
// hopping to MainActor — the default-isolation rule otherwise pulls
// top-level lets onto the main actor.
nonisolated private let kVideoWidth = 640
nonisolated private let kVideoHeight = 400
/// Only a hint for the encoder; see `videoTime` for the real timing.
nonisolated private let kVideoFPS: Int32 = 60
nonisolated private let kVideoTimescale: CMTimeScale = 90_000
nonisolated private let kAudioSampleRate: Double = 44_100
nonisolated private let videoLog = Logger(label: "App.VideoRecorder")

/// Screen + audio video recorder.
///
/// Receives 640×400 RGBA frames from the rendering path (or, when it records the
/// whole window, takes the newest picture from a `WindowStream` each time such a
/// frame arrives) and stereo float
/// audio from the YM2608 drain path, and encodes them via `AVAssetWriter`.
/// Two formats are supported via `RecordingFormat`:
///   - `.proRes4444` → Apple ProRes 4444 + AAC in `.mov` (full chroma).
///   - `.h264Mp4`    → H.264 + AAC in `.mp4` (smaller files).
///
/// Mutually exclusive with `AudioRecorder` (UI policy). The emulation
/// speed is locked to 1× while a session is active, so submission
/// and wall-clock advance together.
///
/// Encoding is offloaded to a dedicated serial queue; the emulator
/// threads only perform a single buffer copy and submit asynchronously.
@MainActor
@Observable
final class VideoRecorder {

  /// `nonisolated` because it is a plain descriptor read from the write queue
  /// as well as the main actor; it would otherwise inherit the enclosing
  /// class's default main-actor isolation.
  nonisolated enum RecordingFormat: String, CaseIterable, Identifiable {
    // ProRes 4444 keeps full 4:4:4 chroma — best for pixel-art /
    // wire-frame content where 1px colored lines would otherwise be
    // desaturated by H.264's 4:2:0 subsampling. Larger files.
    case proRes4444
    // H.264 + AAC in MP4. Small files, broadly compatible, but thin
    // colored lines lose saturation on busy pixel-art scenes.
    case h264Mp4

    var id: String { rawValue }

    var fileExtension: String {
      switch self {
      case .proRes4444: return "mov"
      case .h264Mp4:    return "mp4"
      }
    }
    var avFileType: AVFileType {
      switch self {
      case .proRes4444: return .mov
      case .h264Mp4:    return .mp4
      }
    }
    var displayName: String {
      switch self {
      case .proRes4444: return "Apple ProRes 4444 (.mov)"
      case .h264Mp4:    return "H.264 (.mp4)"
      }
    }
    var videoCodec: AVVideoCodecType {
      switch self {
      case .proRes4444: return .proRes4444
      case .h264Mp4:    return .h264
      }
    }
    /// Whether the codec accepts AVVideoCompressionPropertiesKey
    /// (bitrate / keyframe interval). ProRes is intra-only and ignores them.
    var usesCompressionSettings: Bool { self == .h264Mp4 }
  }

  private(set) var isRecording: Bool = false
  private(set) var lastOutputURL: URL?
  /// Whether the running session records the whole window.
  private(set) var isRecordingWindow = false

  /// Audio-thread / Metal-thread readable flag (avoids actor hop).
  ///
  /// `Atomic` rather than `nonisolated(unsafe) var`: written on the main actor
  /// by `start()`/`stop()`, read from the audio and Metal draw threads.
  @ObservationIgnored
  private let recordingFlag = Atomic<Bool>(false)

  /// Off-main-thread readable "is a session running" flag.
  nonisolated var isRecordingFlag: Bool { recordingFlag.load(ordering: .relaxed) }

  @ObservationIgnored
  nonisolated private let writeQueue = DispatchQueue(
    label: "com.bubilator88.videorecorder", qos: .utility
  )

  // MARK: Writer state (writeQueue only)

  @ObservationIgnored nonisolated(unsafe) private var writer: AVAssetWriter?
  @ObservationIgnored nonisolated(unsafe) private var videoInput: AVAssetWriterInput?
  @ObservationIgnored nonisolated(unsafe) private var audioInput: AVAssetWriterInput?
  @ObservationIgnored nonisolated(unsafe) private var pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor?

  /// The window being recorded, or nil to record the 640×400 screen.
  @ObservationIgnored nonisolated(unsafe) private var windowStream: WindowStream?

  /// Where the next frame goes, in seconds. Each frame advances it by the time
  /// the machine took to draw it, which is not 1/60: a 24kHz monitor runs at
  /// 55.42Hz and a 15kHz one at 62.42Hz. Only touched on writeQueue. A frame the
  /// encoder has no time for still takes its place, and the one before it is
  /// shown longer: closing the gap would leave the picture ahead of the sound.
  @ObservationIgnored nonisolated(unsafe) private var videoTime: Double = 0
  /// Monotonic audio sample counter (frames @ 44100Hz). writeQueue-only,
  /// advanced only on successful `audioInput.append`.
  @ObservationIgnored nonisolated(unsafe) private var audioSampleIndex: Int64 = 0
  /// Sound the encoder was not ready for. It waits its turn instead of being
  /// dropped, which would move all later sound forward. writeQueue-only.
  @ObservationIgnored nonisolated(unsafe) private var pendingAudio: [Float] = []
  /// Called once if the recording cannot go on. writeQueue-only.
  @ObservationIgnored nonisolated(unsafe) private var onFailure: (@MainActor @Sendable () -> Void)?

  /// Start a new recording session, of the whole window if given its stream.
  /// `onFailure` is called once if the window can no longer be captured or the
  /// file no longer written; the session still has to be stopped.
  func start(baseDirectory: URL,
             format: RecordingFormat,
             baseName: String,
             windowStream: WindowStream? = nil,
             onFailure: (@MainActor @Sendable () -> Void)? = nil) throws {
    guard !isRecording else { return }

    try FileManager.default.createDirectory(at: baseDirectory,
                                            withIntermediateDirectories: true)

    let fmt = DateFormatter.stable(pattern: "yyyy-MM-dd-HHmmss")
    let sanitized = Self.sanitize(baseName)
    let fileName = "\(sanitized)-\(fmt.string(from: Date())).\(format.fileExtension)"
    let url = baseDirectory.appending(component: fileName)
    if FileManager.default.fileExists(atPath: url.path) {
      try? FileManager.default.removeItem(at: url)
    }

    let newWriter = try AVAssetWriter(outputURL: url, fileType: format.avFileType)
    // Without this, a file whose writing fails midway, as on a full disk, cannot
    // be opened at all; with it, only the last two seconds are lost. A file that
    // is finished normally comes out the same either way.
    newWriter.movieFragmentInterval = CMTime(value: 2, timescale: 1)

    let width = windowStream?.width ?? kVideoWidth
    let height = windowStream?.height ?? kVideoHeight

    // Video input. Tag the stream as Rec.709 / sRGB so QuickTime and
    // other players interpret BGRA pixel data with the same primaries
    // & transfer the emulator already renders in (avoids the green/
    // washed cast of an untagged file decoded as Rec.601).
    let colorProperties: [String: Any] = [
      AVVideoColorPrimariesKey:     AVVideoColorPrimaries_ITU_R_709_2,
      AVVideoTransferFunctionKey:   AVVideoTransferFunction_ITU_R_709_2,
      AVVideoYCbCrMatrixKey:        AVVideoYCbCrMatrix_ITU_R_709_2,
    ]
    var videoSettings: [String: Any] = [
      AVVideoCodecKey:  format.videoCodec,
      AVVideoWidthKey:  width,
      AVVideoHeightKey: height,
      AVVideoColorPropertiesKey: colorProperties,
    ]
    if format.usesCompressionSettings {
      videoSettings[AVVideoCompressionPropertiesKey] = [
        AVVideoAverageBitRateKey: Self.bitRate(width: width, height: height),
        AVVideoMaxKeyFrameIntervalKey: Int(kVideoFPS) * 2,
        AVVideoExpectedSourceFrameRateKey: Int(kVideoFPS),
      ] as [String: Any]
    }
    let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
    videoIn.expectsMediaDataInRealTime = true
    videoIn.mediaTimeScale = kVideoTimescale

    let bufferAttrs: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
      kCVPixelBufferWidthKey as String:  width,
      kCVPixelBufferHeightKey as String: height,
      kCVPixelBufferMetalCompatibilityKey as String: true,
      kCVPixelBufferCGImageCompatibilityKey as String: true,
      kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
    ]
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: videoIn,
      sourcePixelBufferAttributes: bufferAttrs
    )

    guard newWriter.canAdd(videoIn) else {
      throw NSError(domain: "VideoRecorder", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot add video input"])
    }
    newWriter.add(videoIn)

    // Audio input (AAC stereo 44100)
    let audioSettings: [String: Any] = [
      AVFormatIDKey:         kAudioFormatMPEG4AAC,
      AVSampleRateKey:       kAudioSampleRate,
      AVNumberOfChannelsKey: 2,
      AVEncoderBitRateKey:   192_000,
    ]
    let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
    audioIn.expectsMediaDataInRealTime = true
    guard newWriter.canAdd(audioIn) else {
      throw NSError(domain: "VideoRecorder", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot add audio input"])
    }
    newWriter.add(audioIn)

    guard newWriter.startWriting() else {
      throw newWriter.error ?? NSError(
        domain: "VideoRecorder", code: 3,
        userInfo: [NSLocalizedDescriptionKey: "startWriting() failed"]
      )
    }
    newWriter.startSession(atSourceTime: CMTime.zero)

    writeQueue.sync {
      self.writer = newWriter
      self.videoInput = videoIn
      self.audioInput = audioIn
      self.pixelAdaptor = adaptor
      self.windowStream = windowStream
      self.videoTime = 0
      self.audioSampleIndex = 0
      self.pendingAudio = []
      self.onFailure = onFailure
    }

    lastOutputURL = url
    isRecordingWindow = windowStream != nil
    isRecording = true
    recordingFlag.store(true, ordering: .relaxed)
  }

  /// Stop the current session. Returns immediately; finishWriting runs
  /// asynchronously, then `completion` is invoked on the main thread once
  /// the file is fully closed (suitable for revealing in Finder), with whether
  /// all of it was written.
  func stop(completion: (@MainActor @Sendable (_ succeeded: Bool) -> Void)? = nil) {
    guard isRecording else {
      if let completion {
        Task { completion(true) }
      }
      return
    }
    recordingFlag.store(false, ordering: .relaxed)
    isRecording = false
    isRecordingWindow = false
    writeQueue.async { [self] in
      onFailure = nil
      let w = writer
      if w?.status == .writing {
        // The audio input can be waiting for more video, so end that first.
        videoInput?.markAsFinished()
        let deadline = Date(timeIntervalSinceNow: 2)
        writeAudio([])
        while !pendingAudio.isEmpty, w?.status == .writing, Date() < deadline {
          Thread.sleep(forTimeInterval: 0.005)
          writeAudio([])
        }
        audioInput?.markAsFinished()
      }
      pendingAudio = []
      writer = nil
      videoInput = nil
      audioInput = nil
      pixelAdaptor = nil
      windowStream = nil
      guard let w, w.status == .writing else {
        if let completion {
          DispatchQueue.main.async { completion(false) }
        }
        return
      }
      nonisolated(unsafe) let finished = w
      w.finishWriting {
        let succeeded = finished.status == .completed
        if !succeeded {
          videoLog.error("video could not be finished: \(String(describing: finished.error))")
        }
        if let completion {
          DispatchQueue.main.async { completion(succeeded) }
        }
      }
    }
  }

  // MARK: - Tap entry points

  /// Append one 640×400 RGBA frame, or the window as it is now when that is what
  /// is being recorded. Called once per emulated frame, off the main thread.
  ///
  /// - Parameter duration: How long the machine shows this frame, in seconds.
  nonisolated func appendFrame(_ rgba: [UInt8], width: Int, height: Int, duration: Double) {
    guard isRecordingFlag else { return }
    guard width == kVideoWidth, height == kVideoHeight else { return }
    let snapshot = rgba
    writeQueue.async { [self] in
      if let windowStream {
        writeWindowFrame(windowStream, duration: duration)
      } else {
        writeFrame(snapshot, duration: duration)
      }
      reportFailure()
    }
  }

  /// Append interleaved stereo Float32 [L,R,L,R,...] samples at 44100Hz.
  nonisolated func appendStereo(_ samples: [Float]) {
    guard isRecordingFlag else { return }
    guard !samples.isEmpty else { return }
    let snapshot = samples
    writeQueue.async { [self] in
      writeAudio(snapshot)
    }
  }

  // MARK: - writeQueue helpers

  /// A full disk, for example, fails the writer for good: nothing more gets into
  /// the file, and no call says so.
  nonisolated private func reportFailure() {
    guard let action = onFailure else { return }
    if let writer, writer.status == .failed {
      videoLog.error("video writing failed: \(String(describing: writer.error))")
    } else if windowStream?.hasFailed != true {
      return
    }
    onFailure = nil
    Task { @MainActor in action() }
  }

  /// H.264 bit rate: 6 Mbps for the 640×400 screen, more for a larger picture.
  nonisolated static func bitRate(width: Int, height: Int) -> Int {
    min(40_000_000, max(6_000_000, 6_000_000 * (width * height) / (kVideoWidth * kVideoHeight)))
  }

  nonisolated private func writeWindowFrame(_ stream: WindowStream, duration: Double) {
    defer {
      videoTime += duration
      stream.requestPicture()
    }
    guard let adaptor = pixelAdaptor, let videoInput, videoInput.isReadyForMoreMediaData,
          let pool = adaptor.pixelBufferPool else { return }
    var buffer: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
          let buffer else { return }
    Self.tagAsRec709(buffer)
    guard stream.draw(into: buffer) else { return }
    adaptor.append(buffer, withPresentationTime: videoPresentationTime)
  }

  nonisolated private var videoPresentationTime: CMTime {
    CMTime(seconds: videoTime, preferredTimescale: kVideoTimescale)
  }

  /// Tag the buffer as sRGB / Rec.709 source so the encoder doesn't
  /// assume Rec.601 for SD-sized content.
  nonisolated private static func tagAsRec709(_ buffer: CVPixelBuffer) {
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                          kCVImageBufferColorPrimaries_ITU_R_709_2,
                          .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                          kCVImageBufferTransferFunction_ITU_R_709_2,
                          .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                          kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                          .shouldPropagate)
  }

  nonisolated private func writeFrame(_ rgba: [UInt8], duration: Double) {
    defer { videoTime += duration }
    guard let adaptor = pixelAdaptor,
          let videoInput = videoInput,
          videoInput.isReadyForMoreMediaData,
          let pool = adaptor.pixelBufferPool else { return }

    var pbOut: CVPixelBuffer?
    let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
    guard status == kCVReturnSuccess, let pb = pbOut else { return }

    Self.tagAsRec709(pb)

    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }

    guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
    let dstStride = CVPixelBufferGetBytesPerRow(pb)
    let width = kVideoWidth
    let height = kVideoHeight
    let dst = base.assumingMemoryBound(to: UInt8.self)

    rgba.withUnsafeBufferPointer { srcPtr in
      guard let src = srcPtr.baseAddress else { return }
      for y in 0..<height {
        let srcRow = src.advanced(by: y * width * 4)
        let dstRow = dst.advanced(by: y * dstStride)
        // RGBA → BGRA per pixel.
        for x in 0..<width {
          let s = srcRow.advanced(by: x * 4)
          let d = dstRow.advanced(by: x * 4)
          d[0] = s[2]   // B ← src.B
          d[1] = s[1]   // G
          d[2] = s[0]   // R
          d[3] = 0xFF   // A: force opaque
        }
      }
    }

    adaptor.append(pb, withPresentationTime: videoPresentationTime)
  }

  nonisolated private func writeAudio(_ newSamples: [Float]) {
    guard writer?.status == .writing, let audioInput else { return }
    pendingAudio += newSamples
    guard audioInput.isReadyForMoreMediaData else { return }
    let samples = pendingAudio
    let frames = samples.count / 2
    guard frames > 0 else { return }

    var asbd = AudioStreamBasicDescription(
      mSampleRate:       kAudioSampleRate,
      mFormatID:         kAudioFormatLinearPCM,
      mFormatFlags:      kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
      mBytesPerPacket:   8,
      mFramesPerPacket:  1,
      mBytesPerFrame:    8,
      mChannelsPerFrame: 2,
      mBitsPerChannel:   32,
      mReserved:         0
    )

    var formatDesc: CMAudioFormatDescription?
    let fdStatus = CMAudioFormatDescriptionCreate(
      allocator: kCFAllocatorDefault,
      asbd: &asbd,
      layoutSize: 0, layout: nil,
      magicCookieSize: 0, magicCookie: nil,
      extensions: nil,
      formatDescriptionOut: &formatDesc
    )
    guard fdStatus == noErr, let fd = formatDesc else { return }

    let byteCount = samples.count * MemoryLayout<Float>.size
    var blockBuffer: CMBlockBuffer?
    let bbStatus = CMBlockBufferCreateWithMemoryBlock(
      allocator: kCFAllocatorDefault,
      memoryBlock: nil, blockLength: byteCount,
      blockAllocator: nil, customBlockSource: nil,
      offsetToData: 0, dataLength: byteCount,
      flags: 0,
      blockBufferOut: &blockBuffer
    )
    guard bbStatus == kCMBlockBufferNoErr, let bb = blockBuffer else { return }
    let copyStatus = samples.withUnsafeBufferPointer { ptr -> OSStatus in
      CMBlockBufferReplaceDataBytes(
        with: ptr.baseAddress!, blockBuffer: bb,
        offsetIntoDestination: 0, dataLength: byteCount
      )
    }
    guard copyStatus == kCMBlockBufferNoErr else { return }

    let pts = CMTime(value: audioSampleIndex,
                     timescale: CMTimeScale(kAudioSampleRate))
    var sampleBuffer: CMSampleBuffer?
    var sampleSize = 8 // bytes per frame (stereo float32)
    let timing = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: CMTimeScale(kAudioSampleRate)),
      presentationTimeStamp: pts,
      decodeTimeStamp: CMTime.invalid
    )
    let sbStatus = withUnsafePointer(to: timing) { timingPtr in
      CMSampleBufferCreate(
        allocator: kCFAllocatorDefault,
        dataBuffer: bb,
        dataReady: true,
        makeDataReadyCallback: nil,
        refcon: nil,
        formatDescription: fd,
        sampleCount: frames,
        sampleTimingEntryCount: 1,
        sampleTimingArray: timingPtr,
        sampleSizeEntryCount: 1,
        sampleSizeArray: &sampleSize,
        sampleBufferOut: &sampleBuffer
      )
    }
    guard sbStatus == noErr, let sb = sampleBuffer else { return }

    if audioInput.append(sb) {
      audioSampleIndex += Int64(frames)
      pendingAudio.removeAll(keepingCapacity: true)
    }
  }

  static func sanitize(_ s: String) -> String {
    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "Bubilator88" }
    let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
      .union(.controlCharacters)
    let cleaned = trimmed.unicodeScalars.map {
      bad.contains($0) ? "_" : String($0)
    }.joined()
    return cleaned.isEmpty ? "Bubilator88" : cleaned
  }
}
