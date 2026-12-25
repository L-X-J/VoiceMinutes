import AVFoundation
import Flutter
import CoreLocation
import UIKit
import UniformTypeIdentifiers

final class AudioBridge: NSObject, UIDocumentPickerDelegate, CLLocationManagerDelegate {
  private var locator: CLLocationManager?

  private func locate() {
    let manager = CLLocationManager()
    locator = manager
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyKilometer
    // Keep coarse fixes available during long stationary conversations.
    manager.distanceFilter = kCLDistanceFilterNone
    manager.pausesLocationUpdatesAutomatically = false
    manager.allowsBackgroundLocationUpdates = true
    manager.showsBackgroundLocationIndicator = true
    if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    locationManagerDidChangeAuthorization(manager)
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard manager === locator else { return }
    switch manager.authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways: manager.startUpdatingLocation()
    default:
      manager.stopUpdatingLocation()
      engine.queue.async { self.engine.journal?.location = nil }
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard manager === locator, let fix = locations.last, fix.horizontalAccuracy >= 0 else { return }
    engine.queue.async {
      self.engine.journal?.location = (fix.coordinate.latitude, fix.coordinate.longitude, fix.timestamp)
    }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    guard manager === locator else { return }
    engine.queue.async { self.engine.journal?.location = nil }
  }

  private let engine = AudioEngine()
  private let files = DispatchQueue(label: "net.icxl.app.voiceminutes.files", qos: .userInitiated)
  private var selection: ((URL?) -> Void)?
  private var shared: URL?
  private var importing: Progress?

  // An incoming file remains unopened until Dart asks for explicit consent.
  func receive(_ url: URL) {
    guard shared == nil, url.isFileURL,
          UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true
    else { return }
    shared = url
  }

  private static func failure(_ message: String) -> FlutterError {
    FlutterError(code: "audio", message: message, details: nil)
  }

  private func run(
    _ queue: DispatchQueue, _ result: @escaping FlutterResult,
    _ work: @escaping () throws -> Any?
  ) {
    queue.async {
      let value: Any?
      do { value = try work() }
      catch let error as AudioProblem { value = Self.failure(error.message) }
      catch { value = Self.failure("无法完成音频操作，请检查文件格式和剩余空间") }
      DispatchQueue.main.async { result(value) }
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let dir = args["dir"] as? String
    let encrypted = args["encrypted"] as? Bool ?? true
    let engine = self.engine
    switch call.method {
    case "appVersion":
      let info = Bundle.main.infoDictionary
      result([
        "version": info?["CFBundleShortVersionString"] as? String ?? "",
        "build": Int(info?["CFBundleVersion"] as? String ?? "") ?? 0,
        "arm64": false,
      ])
    case "start":
      let granted: (Bool) -> Void = { allowed in
        DispatchQueue.main.async {
          guard allowed else {
            result(Self.failure("请在系统设置中允许声笺使用麦克风"))
            return
          }
          guard UIApplication.shared.applicationState != .background else {
            result(Self.failure("请在前台开始录音"))
            return
          }
          self.run(engine.queue, result) {
            let daily = args["journal"] as? Bool == true
            try engine.start(folder: AudioVault.directory(dir), encrypted: encrypted, daily: daily)
            if daily && args["location"] as? Bool == true {
              engine.onJournalCapture = { [weak self] recording in
                DispatchQueue.main.async {
                  if recording {
                    self?.locate()
                  } else {
                    self?.locator?.stopUpdatingLocation()
                    self?.locator = nil
                  }
                }
              }
              engine.onJournalCapture?(true)
            }
            return nil
          }
        }
      }
      if #available(iOS 17.0, *) {
        AVAudioApplication.requestRecordPermission(completionHandler: granted)
      } else {
        AVAudioSession.sharedInstance().requestRecordPermission(granted)
      }
    case "journalDrain":
      run(engine.queue, result) {
        guard let journal = engine.journal else { throw AudioProblem("长录音已中断") }
        var status = engine.status()
        status["chunks"] = journal.drain()
        return status
      }
    case "journalSave":
      run(files, result) {
        guard let bytes = args["pcm"] as? FlutterStandardTypedData else { throw AudioProblem("缺少语音片段") }
        let vault = try AudioVault.create(AudioVault.directory(dir), encrypted: true, importing: true)
        try vault.append(bytes.data)
        try vault.finish()
        return nil
      }
    case "status": run(engine.queue, result) { engine.status() }
    case "ack": run(engine.queue, result) { engine.acknowledge(); return nil }
    case "pause": run(engine.queue, result) { engine.pause(); return nil }
    case "resume": run(engine.queue, result) { try engine.resume(); return nil }
    case "stop": run(engine.queue, result) { engine.stop(); return engine.status() }
    case "recover":
      run(files, result) { try AudioVault.open(AudioVault.directory(dir)).duration() }
    case "read":
      run(files, result) {
        guard let from = args["start"] as? Int, let to = args["end"] as? Int else {
          throw AudioProblem("录音范围无效")
        }
        let reader = try AudioVault.open(AudioVault.directory(dir))
        return try FlutterStandardTypedData(bytes: reader.read(from: from, to: to))
      }
    case "play":
      run(engine.queue, result) {
        try engine.play(
          folder: AudioVault.directory(dir), offset: args["ms"] as? Int ?? 0,
          speed: args["speed"] as? Double ?? 1, endMs: args["endMs"] as? Int)
        return nil
      }
    case "position": run(engine.queue, result) { engine.position() }
    case "pausePlayer", "stopPlayer": run(engine.queue, result) { engine.stopPlayer(); return nil }
    case "hasShare": result(shared != nil)
    case "discardShare":
      shared = nil
      result(nil)
    case "pick", "importShare":
      let selected: (URL?) -> Void = { url in
        guard let url else { result(nil); return }
        self.decode(url: url, dir: dir, encrypted: encrypted, result: result)
      }
      if call.method == "importShare" {
        let url = shared
        shared = nil
        selected(url)
      } else {
        choose(UIDocumentPickerViewController(forOpeningContentTypes: [.audio]), result, selected)
      }
    case "importStatus":
      guard let progress = importing else { result(nil); return }
      result([
        "stage": progress.totalUnitCount > 0 ? "正在转换并保存音频" : "正在读取音频",
        "processedMs": progress.completedUnitCount, "totalMs": progress.totalUnitCount,
        "background": false,
      ])
    case "cancelImport":
      importing?.cancel()
      result(nil)
    case "backup":
      guard let password = args["password"] as? String, let metadata = args["metadata"] as? String,
            let dirs = args["dirs"] as? [String: String]
      else { result(Self.failure("备份信息不完整")); return }
      let target = FileManager.default.temporaryDirectory
        .appendingPathComponent("VoiceMinutes-\(UUID().uuidString).vmb")
      run(files, { value in
        if let error = value as? FlutterError {
          try? FileManager.default.removeItem(at: target)
          result(error)
          return
        }
        self.choose(UIDocumentPickerViewController(forExporting: [target], asCopy: true), { error in
          try? FileManager.default.removeItem(at: target)
          result(error)
        }) { url in
          try? FileManager.default.removeItem(at: target)
          result(url != nil)
        }
      }) {
        try AudioBackup.save(to: target, password: password, metadata: metadata, dirs: dirs)
        return nil
      }
    case "restore":
      choose(UIDocumentPickerViewController(forOpeningContentTypes: [.data]), result) { url in
        guard let url else { result(nil); return }
        self.run(self.files, result) {
          let root = try AudioVault.directory(args["root"] as? String)
          return try Self.withFile(url) { source in
            try AudioBackup.restore(from: source, into: root, password: args["password"] as? String ?? "")
          }
        }
      }
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func choose(
    _ picker: UIDocumentPickerViewController, _ failure: @escaping FlutterResult,
    _ completion: @escaping (URL?) -> Void
  ) {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard selection == nil,
          let scene = scenes.first(where: { $0.activationState == .foregroundActive }),
          let controller = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController,
          controller.presentedViewController == nil
    else { failure(Self.failure("请回到应用前台再选择文件")); return }
    selection = completion
    picker.delegate = self
    picker.allowsMultipleSelection = false
    controller.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    let complete = selection
    selection = nil
    complete?(urls.first)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    documentPicker(controller, didPickDocumentsAt: [])
  }

  private static func withFile<T>(_ url: URL, _ read: @escaping (URL) throws -> T) throws -> T {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var error: NSError?
    var result: Result<T, Error>?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { source in
      result = Result { try read(source) }
    }
    guard let result else { throw AudioProblem("无法读取文件，请确认文件已下载到本机") }
    return try result.get()
  }

  private func decode(url: URL, dir: String?, encrypted: Bool, result: @escaping FlutterResult) {
    let progress = Progress(totalUnitCount: 0)
    importing = progress
    run(files, { value in
      self.importing = nil
      result(progress.isCancelled ? nil : value)
    }) {
      try Self.withFile(url) { source -> [String: Any]? in
        if progress.isCancelled { return nil }
        let input: AVAudioFile
        do {
          input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
          guard FileManager.default.isReadableFile(atPath: source.path) else {
            throw AudioProblem("无法访问录音，请在「文件」中下载到本机后重新选择")
          }
          throw AudioProblem("无法打开音频，请确认文件完整且格式受支持")
        }
        let format = input.processingFormat
        var remaining = input.length
        guard format.sampleRate > 0, remaining > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)
        else { throw AudioProblem("未能读取有效的录音") }
        progress.totalUnitCount = Int64(Double(remaining) * 1000 / format.sampleRate)
        let folder = try AudioVault.directory(dir, importing: true)
        let vault = try AudioVault.create(folder, encrypted: encrypted, importing: true)
        let writer = try PCMWriter(format: format, vault: vault)
        // iOS 27 throws at EOF instead of returning an empty buffer.
        while remaining > 0 && !progress.isCancelled {
          let count = min(remaining, AVAudioFramePosition(buffer.frameCapacity))
          do {
            try input.read(into: buffer, frameCount: AVAudioFrameCount(count))
          } catch {
            throw AudioProblem("无法继续读取音频，请确认文件已下载完整且可播放")
          }
          guard buffer.frameLength > 0 else { throw AudioProblem("录音提前结束，请确认文件完整") }
          remaining -= AVAudioFramePosition(buffer.frameLength)
          try autoreleasepool { try writer.consume(buffer) }
          progress.completedUnitCount = Int64(vault.ms)
        }
        guard !progress.isCancelled else { return nil }
        try writer.consume(nil)
        try vault.finish()
        guard vault.ms > 0 else { throw AudioProblem("没有可导入的音频") }
        return ["name": url.lastPathComponent, "ms": vault.ms]
      }
    }
  }
}
