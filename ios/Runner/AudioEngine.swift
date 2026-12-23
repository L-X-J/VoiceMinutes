import AVFoundation
import Foundation

// Keep one converter per stream so fractional sample positions survive buffer boundaries.
final class PCMWriter {
  private let converter: AVAudioConverter
  private let output: AVAudioPCMBuffer
  private let vault: AudioVault
  private(set) var level = 0.0

  init(format: AVAudioFormat, vault: AudioVault) throws {
    guard format.sampleRate > 0, format.channelCount > 0,
          let mono = AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false),
          let converter = AVAudioConverter(from: format, to: mono),
          let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 4096)
    else { throw AudioProblem("无法转换此音频格式") }
    converter.downmix = format.channelCount > 1
    self.converter = converter
    self.output = buffer
    self.vault = vault
  }

  // A nil input drains the converter at pause, stop, or EOF. It does not seal
  // the last partial vault block, which remains appendable across pauses.
  func consume(_ input: AVAudioPCMBuffer?) throws {
    var pending = input
    repeat {
      output.frameLength = 0
      var error: NSError?
      let status = converter.convert(to: output, error: &error) { _, state in
        guard let next = pending else {
          state.pointee = input == nil ? .endOfStream : .noDataNow
          return nil
        }
        pending = nil
        state.pointee = .haveData
        return next
      }
      guard status != .error, let samples = output.int16ChannelData?[0] else {
        throw AudioProblem("音频转换失败")
      }
      let count = Int(output.frameLength)
      if count > 0 {
        if input != nil {
          var peak = 0
          for i in stride(from: 0, to: count, by: 4) { peak = max(peak, abs(Int(samples[i]))) }
          level = Double(peak) / 32768
        }
        try vault.append(Data(bytes: samples, count: count * 2))
      }
      if status != .haveData || count == 0 { return }
    } while true
  }
}

// Mic, playback, and their callbacks share a serial queue. File imports and
// cloud reads use a different queue so they cannot starve real-time capture.
final class AudioEngine {
  let queue = DispatchQueue(label: "net.icxl.app.voiceminutes.engine", qos: .userInitiated)
  private let session = AVAudioSession.sharedInstance()
  private var observers: [NSObjectProtocol] = []
  private var capture: AVAudioEngine?
  private var writer: PCMWriter?
  private var vault: AudioVault?
  private var micError = ""
  private var lastDir = ""
  private var savedMs = 0

  init() {
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) {
        [weak self] event in
        let type = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        if type == AVAudioSession.InterruptionType.began.rawValue { self?.interrupted() }
      },
      center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) {
        [weak self] event in
        let reason = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
          self?.interrupted()
        }
      },
      center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                         object: nil, queue: nil) { [weak self] _ in self?.interrupted() },
    ]
  }

  deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

  private func interrupted() {
    queue.async {
      if self.capture != nil {
        self.pause()
        self.micError = "音频被系统中断，请确认后继续录音"
      }
      if self.player != nil {
        self.stopPlayer()
        self.playError = "播放被系统中断"
      }
    }
  }

  func status() -> [String: Any] {
    [
      "state": vault == nil ? "idle" : capture == nil ? "paused" : "recording",
      "dir": lastDir, "ms": vault?.ms ?? savedMs, "level": writer?.level ?? 0, "error": micError,
    ]
  }

  func acknowledge() {
    guard vault == nil else { return }
    lastDir = ""
    savedMs = 0
    micError = ""
  }

  func start(folder: URL, encrypted: Bool) throws {
    guard vault == nil, lastDir.isEmpty else { throw AudioProblem("请先保存当前录音") }
    stopPlayer()
    vault = try AudioVault.create(folder, encrypted: encrypted)
    do {
      try resume()
      lastDir = folder.path
    } catch {
      vault = nil
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
  }

  func resume() throws {
    guard let vault, capture == nil else { return }
    do {
      try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
      try session.setActive(true)
      let engine = AVAudioEngine()
      let node = engine.inputNode
      let format = node.outputFormat(forBus: 0)
      guard session.isInputAvailable, format.channelCount > 0, format.sampleRate > 0 else {
        throw AudioProblem("没有可用的麦克风")
      }
      let converter = try PCMWriter(format: format, vault: vault)
      node.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self, weak engine] buffer, _ in
        // AVAudioEngine owns the tap buffer. Copy it before leaving the callback.
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength)
        else { return }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for i in source.indices {
          if let from = source[i].mData, let to = target[i].mData {
            memcpy(to, from, Int(source[i].mDataByteSize))
          }
        }
        self?.queue.async { [weak self, weak engine] in
          guard let self, let engine, self.capture === engine else { return }
          do {
            guard copy.format == format else {
              self.pause()
              self.micError = "麦克风已切换，请确认后继续录音"
              return
            }
            try self.writer?.consume(copy)
          } catch {
            self.stop(reason: (error as? AudioProblem)?.message ?? "录音中断，已保留写入的片段")
          }
        }
      }
      engine.prepare()
      try engine.start()
      capture = engine
      writer = converter
      micError = ""
    } catch {
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
      throw error as? AudioProblem ?? AudioProblem("麦克风暂时不可用，请检查权限和其他音频应用")
    }
  }

  func pause() {
    guard let engine = capture else { return }
    capture = nil
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    do { try writer?.consume(nil) }
    catch { micError = "录音中断，已保留写入的片段" }
    writer = nil
    try? session.setActive(false, options: .notifyOthersOnDeactivation)
  }

  func stop(reason: String = "") {
    guard let vault else { return }
    pause()
    if !reason.isEmpty { micError = reason }
    do { try vault.finish() }
    catch { micError = "录音未完整写入，请检查存储空间。已保留写入的片段" }
    savedMs = vault.committedMs
    if savedMs == 0 { try? FileManager.default.removeItem(at: vault.folder) }
    self.vault = nil
  }

  private var playback: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var reader: AudioVault?
  private var playError = ""
  private var origin = 0, played = 0, scheduled = 0, end = 0

  func position() -> [String: Any] {
    if let player, let last = player.lastRenderTime, let time = player.playerTime(forNodeTime: last) {
      played = min(end, max(played, origin + Int(time.sampleTime / 16)))
    }
    return ["playing": player != nil, "ms": played, "error": playError]
  }

  func stopPlayer() {
    guard let node = player else { return }
    player = nil
    node.stop()
    playback?.stop()
    playback = nil
    reader = nil
    try? session.setActive(false, options: .notifyOthersOnDeactivation)
  }

  func play(folder: URL, offset: Int, speed: Double, endMs: Int? = nil) throws {
    guard vault == nil else { throw AudioProblem("请先结束录音再回听") }
    stopPlayer()
    let source = try AudioVault.open(folder)
    let duration = try source.duration()
    end = min(endMs ?? duration, duration)
    guard offset >= 0, offset < end, (0.25...4).contains(speed),
          let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)
    else { throw AudioProblem("录音播放范围无效") }
    let engine = AVAudioEngine()
    let node = AVAudioPlayerNode()
    let rate = AVAudioUnitTimePitch()
    rate.rate = Float(speed)
    engine.attach(node)
    engine.attach(rate)
    engine.connect(node, to: rate, format: mono)
    engine.connect(rate, to: engine.mainMixerNode, format: mono)
    origin = offset
    played = offset
    scheduled = offset
    playError = ""
    player = node
    playback = engine
    reader = source
    do {
      try session.setCategory(.playback, mode: .spokenAudio)
      try session.setActive(true)
      for _ in 0..<3 { try schedule(mono) }
      try engine.start()
      node.play()
    } catch {
      stopPlayer()
      throw error
    }
  }

  private func schedule(_ format: AVAudioFormat) throws {
    guard let player, let reader, scheduled < end else { return }
    let until = min(end, scheduled + 1_000)
    let data = try reader.read(from: scheduled, to: until)
    let length = AVAudioFrameCount(data.count / 2)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length),
          let samples = buffer.floatChannelData?[0]
    else { throw AudioProblem.corrupt }
    buffer.frameLength = length
    data.withUnsafeBytes { bytes in
      let pcm = bytes.bindMemory(to: Int16.self)
      for i in pcm.indices { samples[i] = Float(pcm[i]) / 32768 }
    }
    scheduled = until
    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self, weak player] _ in
      self?.queue.async { [weak self, weak player] in
        guard let self, let player, self.player === player else { return }
        self.played = max(self.played, until)
        if until == self.end {
          self.stopPlayer()
        } else {
          do { try self.schedule(format) }
          catch {
            self.playError = "无法继续读取本机录音"
            self.stopPlayer()
          }
        }
      }
    }
  }
}
