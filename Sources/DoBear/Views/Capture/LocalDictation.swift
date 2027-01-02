import AVFoundation
import Foundation
import Observation
@preconcurrency import Speech

@MainActor
@Observable
final class LocalDictation {
  private enum Phase {
    case idle, authorizing, listening, finishing
  }

  private var phase = Phase.idle
  private(set) var error: String?
  var isListening: Bool { phase == .listening }
  var busy: Bool { phase == .authorizing || phase == .finishing }

  @ObservationIgnored private var session: UUID?
  @ObservationIgnored private var timeout: Task<Void, Never>?
  @ObservationIgnored private var engine: AVAudioEngine?
  @ObservationIgnored private var recognizer: SFSpeechRecognizer?
  @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
  @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
  @ObservationIgnored private var transcript = ""
  @ObservationIgnored private var receive: (@MainActor (String) -> Void)?

  isolated deinit {
    reset()
  }

  func toggle(receive: @escaping @MainActor (String) -> Void) {
    switch phase {
    case .idle:
      start(receive: receive)
    case .listening:
      stop()
    case .authorizing, .finishing:
      break
    }
  }

  func cancel() {
    reset()
    error = nil
  }

  func start(receive: @escaping @MainActor (String) -> Void) {
    error = nil
    guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil,
      Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
    else {
      error = "Dictation is available in the packaged DoBear app."
      return
    }
    // The Mac's own language: DoBear's words are English, but people speak in theirs.
    let spoken = Locale.preferredLanguages.first.flatMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) }
    guard let recognizer = spoken ?? SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
      error = "On-device dictation isn’t available for your current language."
      return
    }
    let id = UUID()
    session = id
    self.recognizer = recognizer
    self.receive = receive
    phase = .authorizing

    Task { [weak self] in
      let status = await Self.speechAuthorization()
      guard self?.session == id else { return }
      guard status == .authorized else {
        self?.finish(error: "Allow Speech Recognition in Privacy & Security to use dictation.")
        return
      }
      let microphoneAllowed = await AVCaptureDevice.requestAccess(for: .audio)
      guard let self, self.session == id else { return }
      guard microphoneAllowed else {
        self.finish(error: "Allow Microphone access in Privacy & Security to use dictation.")
        return
      }
      guard recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
        self.finish(error: "On-device dictation is currently unavailable.")
        return
      }
      self.listen(using: recognizer, session: id)
    }
  }

  private static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
    let status = SFSpeechRecognizer.authorizationStatus()
    guard status == .notDetermined else { return status }
    return await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { @Sendable status in
        continuation.resume(returning: status)
      }
    }
  }

  private func listen(using recognizer: SFSpeechRecognizer, session id: UUID) {
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      finish(error: "No microphone is available for dictation.")
      return
    }

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    request.taskHint = .dictation
    self.request = request
    self.engine = engine

    // Speech consumes buffers on the audio callback thread. Stop the tap before ending the request.
    input.installTap(onBus: 0, bufferSize: 1_024, format: format) { @Sendable buffer, _ in
      request.append(buffer)
    }
    do {
      engine.prepare()
      try engine.start()
    } catch {
      finish(error: "Couldn’t start the microphone.")
      return
    }

    phase = .listening
    recognitionTask = recognizer.recognitionTask(with: request) {
      @Sendable [weak self] result, error in
      let text = result?.bestTranscription.formattedString
      let isFinal = result?.isFinal == true
      let failed = error != nil

      Task { @MainActor [weak self] in
        guard let self, self.session == id else { return }
        if let text, !text.isEmpty { self.transcript = text }
        if isFinal {
          self.finish(error: "No speech was detected.")
        } else if failed {
          self.finish(error: "Couldn’t transcribe the audio on this Mac.")
        }
      }
    }
    timeout = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(30)) } catch { return }
      self?.stop()
    }
  }

  func stop() {
    guard phase == .listening else { return }
    phase = .finishing
    stopMicrophone()
    request?.endAudio()
    timeout?.cancel()
    timeout = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      self?.finish(error: "No speech was detected.")
    }
  }

  private func finish(error failure: String) {
    let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    let receive = self.receive
    reset()
    if text.isEmpty {
      error = failure
    } else {
      receive?(text)
    }
  }

  private func stopMicrophone() {
    guard let engine else { return }
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    self.engine = nil
  }

  private func reset() {
    session = nil
    timeout?.cancel()
    timeout = nil
    stopMicrophone()
    recognitionTask?.cancel()
    recognitionTask = nil
    request = nil
    recognizer = nil
    receive = nil
    transcript = ""
    phase = .idle
  }
}
