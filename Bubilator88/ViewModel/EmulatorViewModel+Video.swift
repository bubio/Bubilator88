import Foundation
import AppKit
import SwiftUI

// MARK: - Video Recording

extension EmulatorViewModel {

  /// True while a video recording session is active.
  var isVideoRecording: Bool { videoRecorder.isRecording }

  var defaultVideoDirectory: URL {
    if let custom = Settings.shared.videoRecordingDirectory {
      return URL(filePath: custom, directoryHint: .isDirectory)
    }
    return FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser.appending(component: "Movies")
  }

  var videoRecordingBaseName: String {
    if let fileName = drive0FileName, !fileName.isEmpty {
      return (fileName as NSString).deletingPathExtension
    }
    if let name = drive0Name, !name.isEmpty {
      return name
    }
    return "Bubilator88"
  }

  func toggleVideoRecording() {
    if isVideoRecording {
      stopVideoRecording()
    } else {
      startVideoRecording()
    }
  }

  func startVideoRecording() {
    guard !isVideoRecording, !isStartingWindowRecording else { return }
    // Mutually exclusive with audio recording.
    guard !audioRecorder.isRecording else {
      showToast(String(localized: "Stop audio recording first",
                       comment: "Mutual exclusion toast"))
      return
    }

    let fmtRaw = Settings.shared.videoRecordingFormat
    let format = VideoRecorder.RecordingFormat(rawValue: fmtRaw) ?? .proRes4444

    let baseDir: URL
    if Settings.shared.videoRecordingAutoSave {
      baseDir = defaultVideoDirectory
    } else {
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.canCreateDirectories = true
      panel.prompt = String(localized: "Choose", comment: "Choose folder prompt")
      panel.message = String(localized: "Choose a folder to save the video",
                             comment: "Save video message")
      panel.directoryURL = defaultVideoDirectory
      guard panel.runModal() == .OK, let chosen = panel.url else { return }
      baseDir = chosen
    }

    guard Settings.shared.videoRecordingIncludesWindow, let window = metalView?.window else {
      beginVideoRecording(in: baseDir, format: format, windowStream: nil)
      return
    }
    isStartingWindowRecording = true
    Task {
      defer { isStartingWindowRecording = false }
      await hideToastForCapture()
      guard let stream = await WindowStream.start(window: window) else {
        showVideoRecordingFailure()
        return
      }
      // Any of these may have changed while the capture was starting.
      guard !audioRecorder.isRecording, !isRewinding, emulationSpeed == .x1 else {
        showVideoRecordingFailure()
        return
      }
      beginVideoRecording(in: baseDir, format: format, windowStream: stream)
    }
  }

  /// Keep what has been recorded so far, and say that it ended early.
  private func videoRecordingFailed() {
    guard isVideoRecording else { return }
    stopVideoRecording()
    showVideoRecordingFailure()
  }

  private func beginVideoRecording(in directory: URL, format: VideoRecorder.RecordingFormat,
                                   windowStream: WindowStream?) {
    do {
      try videoRecorder.start(baseDirectory: directory,
                              format: format,
                              baseName: videoRecordingBaseName,
                              windowStream: windowStream,
                              onFailure: { [weak self] in self?.videoRecordingFailed() })
    } catch {
      showVideoRecordingFailure()
      return
    }
    let message = String(format: String(localized: "Recording video to %@",
                                        comment: "Video recording started toast"),
                         videoRecorder.lastOutputURL?.lastPathComponent ?? "")
    guard windowStream != nil else {
      showToast(message)
      return
    }
    // A toast would be in every video's first seconds. VoiceOver still says it.
    AccessibilityNotification.Announcement(message).post()
    metalView?.updateDrawLoop()
  }

  private func showVideoRecordingFailure() {
    showToast(String(localized: "Video recording failed",
                     comment: "Video recording error toast"))
  }

  func stopVideoRecording() {
    guard isVideoRecording else { return }
    let url = videoRecorder.lastOutputURL
    // Reveal in Finder only after AVAssetWriter has actually flushed
    // its container — otherwise the file viewer may grab a still-open,
    // unindexed file (especially noticeable for long recordings).
    videoRecorder.stop { [weak self] succeeded in
      if let url, FileManager.default.fileExists(atPath: url.path) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
      if !succeeded { self?.showVideoRecordingFailure() }
    }
    metalView?.updateDrawLoop()
    showToast(String(localized: "Video recording stopped",
                     comment: "Video recording stopped toast"))
  }
}
