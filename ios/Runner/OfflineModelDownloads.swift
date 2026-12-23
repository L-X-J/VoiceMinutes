import CryptoKit
import Flutter
import Foundation
import Network
import UIKit

/// The native journal survives Flutter engine teardown and background relaunch.
/// It contains public model metadata only, never a meeting or a signed URL.
final class OfflineModelDownloads: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  private struct ModelFile: Codable, Equatable {
    let id: String
    let bytes: Int64
    let sha256: String
    let primary: String
    let fallback: String
  }

  private struct FileState: Codable {
    var spec: ModelFile
    var source: String
    var retry = 0
    var bytes: Int64 = 0
    var complete = false
    var retryAfter: Date?
    var requestID: String?
  }

  private struct Transfer: Codable {
    var version: String
    var transfer: String
    var generation: String
    var cellular: Bool
    var files: [FileState]
    var state = "queued"
    var error: String?
  }

  private static let wifiID = "net.icxl.app.voiceminutes.models.wifi"
  private static let cellularID = "net.icxl.app.voiceminutes.models.cellular"
  private let queue = DispatchQueue(label: "vm.models.download")
  private let verifier = DispatchQueue(label: "vm.models.verify", qos: .utility)
  private let monitor = NWPathMonitor()
  private let manager = FileManager.default
  private let root: URL
  private let journal: URL
  private var transfer: Transfer?
  private var sessions: [String: URLSession] = [:]
  private var tasks: [String: URLSessionDownloadTask] = [:]
  private var lastProgress: [String: (bytes: Int64, since: Date)] = [:]
  private var verifying: [String: String] = [:]
  private var backgroundCompletions: [String: () -> Void] = [:]
  private var finishedEvents = Set<String>()
  private var reconnecting = false
  private var transitioning = false
  private var path: NWPath?
  private var openRequested = false
  private var lastSave = Date.distantPast
  private var lastActivity = Date.distantPast
  private var lastActivityState = ""

  override init() {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    root = support.appendingPathComponent("offline-asr", isDirectory: true)
    journal = root.appendingPathComponent("download-state.json")
    super.init()
    if let data = try? Data(contentsOf: journal) {
      transfer = try? JSONDecoder().decode(Transfer.self, from: data)
    }
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      self.path = path
      self.lastProgress.removeAll()
      self.refresh()
      self.schedule()
    }
    monitor.start(queue: queue)
    queue.async { self.restore() }
    NotificationCenter.default.addObserver(
      self, selector: #selector(foreground), name: UIApplication.didBecomeActiveNotification, object: nil)
  }

  deinit { monitor.cancel(); NotificationCenter.default.removeObserver(self) }

  @objc private func foreground() {
    queue.async {
      self.lastActivity = .distantPast
      self.restore()
    }
  }

  func receive(_ url: URL) -> Bool {
    guard url.scheme == "voiceminutes", url.host == "offline-models" else { return false }
    queue.async { self.openRequested = true }
    return true
  }

  func handleBackground(_ identifier: String, completion: @escaping () -> Void) -> Bool {
    guard [Self.wifiID, Self.cellularID].contains(identifier) else { return false }
    queue.async {
      self.backgroundCompletions[identifier] = completion
      _ = self.session(identifier == Self.cellularID)
      self.restore()
      self.finishBackgroundEvents()
    }
    return true
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    queue.async {
      do {
        switch call.method {
        case "snapshot":
          self.checkStalledTransfers()
          self.refresh()
          self.reply(self.snapshot(consumeOpen: true), to: result)
        case "start":
          try self.start(call.arguments)
          self.reply(self.snapshot(), to: result)
        case "allowCellular":
          guard self.isActive, self.transfer?.cellular == false else {
            self.reply(self.snapshot(), to: result)
            return
          }
          self.transfer?.cellular = true
          self.transfer?.generation = UUID().uuidString
          try self.persist()
          self.cancelTasks(keepResume: true) {
            self.refresh()
            self.schedule()
            self.reply(self.snapshot(), to: result)
          }
        case "cancel":
          self.transfer?.state = "cancelled"
          self.transfer?.generation = UUID().uuidString
          self.transfer?.cellular = false
          try self.persist()
          self.publishActivity(force: true)
          self.cancelTasks(keepResume: true) { self.reply(self.snapshot(), to: result) }
        case "installation":
          try self.installation(call.arguments)
          self.reply(nil, to: result)
        default:
          self.reply(FlutterMethodNotImplemented, to: result)
        }
      } catch {
        self.reply(FlutterError(code: "offline_models", message: "无法保存模型下载状态，请检查可用空间", details: nil), to: result)
      }
    }
  }

  private func reply(_ value: Any?, to result: @escaping FlutterResult) {
    DispatchQueue.main.async { result(value) }
  }

  private var isActive: Bool {
    guard let state = transfer?.state else { return false }
    return !["idle", "cancelled", "failed", "downloaded"].contains(state)
  }

  private func start(_ arguments: Any?) throws {
    guard let args = arguments as? [String: Any],
      let version = args["version"] as? String, safeComponent(version),
      let cellular = args["cellular"] as? Bool,
      let rows = args["files"] as? [[String: Any]], !rows.isEmpty, rows.count <= 8 else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let specs: [ModelFile] = try rows.map { row in
      guard let id = row["id"] as? String, safeComponent(id),
        let bytes = row["bytes"] as? NSNumber, bytes.int64Value > 0,
        let sha = row["sha256"] as? String,
        sha.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
        let primary = row["primary"] as? String,
        let fallback = row["fallback"] as? String,
        validURL(fallback), primary.isEmpty || validURL(primary) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return ModelFile(id: id, bytes: bytes.int64Value, sha256: sha, primary: primary, fallback: fallback)
    }
    guard Set(specs.map(\.id)).count == specs.count else { throw CocoaError(.fileReadCorruptFile) }
    if let current = transfer, current.version == version,
      current.files.map(\.spec) == specs, isActive || current.state == "downloaded" {
      restore()
      return
    }
    guard !transitioning, !isActive else { return }
    let previous = transfer
    let files = specs.map { spec -> FileState in
      let resume = resumePath(version, spec.id)
      if previous?.version == version,
        let old = previous?.files.first(where: { $0.spec == spec }),
        manager.fileExists(atPath: resume.path) ||
          (old.complete && manager.fileExists(atPath: destination(version, spec.id).path)) {
        // Retain the origin only while its data survives. A fresh request
        // starts at the primary even if the last attempt exhausted both hosts.
        return FileState(spec: spec, source: old.source, bytes: old.bytes)
      }
      // An interrupted download with the same file name but a different
      // manifest or origin must not reuse the previous signed redirect.
      try? manager.removeItem(at: resume)
      return FileState(spec: spec, source: spec.primary.isEmpty ? "fallback" : "primary")
    }
    transfer = Transfer(
      version: version, transfer: UUID().uuidString, generation: UUID().uuidString,
      cellular: cellular, files: files)
    try manager.createDirectory(at: downloads(version), withIntermediateDirectories: true)
    try persist()
    restore()
    publishActivity(force: true)
  }

  private func safeComponent(_ value: String) -> Bool {
    value.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,120}$", options: .regularExpression) != nil
      && !value.contains("..")
  }

  private func validURL(_ value: String) -> Bool {
    guard let url = URL(string: value) else { return false }
    return url.scheme == "https" && url.host != nil && url.user == nil && url.password == nil
  }

  private func downloads(_ version: String) -> URL {
    root.appendingPathComponent(version, isDirectory: true).appendingPathComponent("downloads", isDirectory: true)
  }

  private func destination(_ version: String, _ id: String) -> URL {
    downloads(version).appendingPathComponent("\(id).tar.bz2")
  }

  private func resumePath(_ version: String, _ id: String) -> URL {
    downloads(version).appendingPathComponent("\(id).resume")
  }

  private func fileSize(_ url: URL) -> Int64 {
    (try? manager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
  }

  private func freeBytes() -> Int64? {
    // On the first run the download directory does not exist yet.
    let values = try? root.deletingLastPathComponent()
      .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return values?.volumeAvailableCapacityForImportantUsage
  }

  private func persist() throws {
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    if let transfer {
      try JSONEncoder().encode(transfer).write(to: journal, options: .atomic)
    }
    var location = root
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? location.setResourceValues(values)
    lastSave = Date()
  }

  private func checkpoint() {
    do { try persist() } catch { fail("无法保存下载进度，请检查可用空间") }
  }

  private func snapshot(consumeOpen: Bool = false) -> [String: Any] {
    let current = transfer
    let selected = current?.files.first(where: { verifying[$0.spec.id] != nil })
      ?? current?.files.first(where: { !$0.complete }) ?? current?.files.last
    var value: [String: Any] = [
      "version": current?.version ?? "", "state": current?.state ?? "idle",
      "bytes": current?.files.reduce(Int64(0)) { $0 + ($1.complete ? $1.spec.bytes : min($1.bytes, $1.spec.bytes)) } ?? 0,
      "file": selected?.spec.id ?? "", "source": selected?.source ?? "primary",
      "retry": selected?.retry ?? 0, "cellular": current?.cellular ?? false,
      "open": openRequested,
    ]
    if let capacity = freeBytes() { value["freeBytes"] = capacity }
    if let error = current?.error { value["error"] = error }
    if consumeOpen { openRequested = false }
    return value
  }

  private func session(_ cellular: Bool) -> URLSession {
    let identifier = cellular ? Self.cellularID : Self.wifiID
    if let existing = sessions[identifier] { return existing }
    let config = URLSessionConfiguration.background(withIdentifier: identifier)
    config.allowsCellularAccess = cellular
    config.allowsExpensiveNetworkAccess = cellular
    config.allowsConstrainedNetworkAccess = true
    config.waitsForConnectivity = true
    config.isDiscretionary = false
    config.sessionSendsLaunchEvents = true
    config.httpMaximumConnectionsPerHost = 2
    config.timeoutIntervalForRequest = 90
    config.timeoutIntervalForResource = 7 * 24 * 3600
    let operations = OperationQueue()
    operations.maxConcurrentOperationCount = 1
    operations.underlyingQueue = queue
    let value = URLSession(configuration: config, delegate: self, delegateQueue: operations)
    sessions[identifier] = value
    return value
  }

  private func restore() {
    guard !reconnecting, !transitioning, let current = transfer else { return }
    reconnecting = true
    let group = DispatchGroup()
    var recovered: [String: URLSessionDownloadTask] = [:]
    for cellular in [false, true] {
      group.enter()
      session(cellular).getAllTasks { existing in
        self.queue.async {
          for case let task as URLSessionDownloadTask in existing {
            if let record = self.record(task), record.generation == current.generation,
              current.files.contains(where: { $0.spec.id == record.id && !$0.complete &&
                $0.requestID == task.taskDescription }),
              recovered[record.id] == nil, self.isActive {
              recovered[record.id] = task
            } else { task.cancel() }
          }
          group.leave()
        }
      }
    }
    group.notify(queue: queue) {
      self.reconnecting = false
      defer { self.finishBackgroundEvents() }
      guard self.transfer?.generation == current.generation else { self.restore(); return }
      // A delegate callback can arrive before getAllTasks completes on a
      // background relaunch. Do not reinstate a task that already handed off.
      self.tasks = recovered.filter { id, task in
        self.transfer?.files.contains(where: { $0.spec.id == id && $0.requestID == task.taskDescription }) == true
      }
      self.lastProgress.removeAll()
      if self.isActive {
        for file in current.files where !file.complete {
          let incoming = self.destination(current.version, file.spec.id).appendingPathExtension("incoming")
          if self.manager.fileExists(atPath: incoming.path) { self.verify(incoming, id: file.spec.id, generation: current.generation) }
        }
      }
      self.refresh()
      self.schedule()
      self.publishActivity(force: true)
    }
  }

  private func schedule() {
    guard isActive, !reconnecting, !transitioning, let current = transfer else { return }
    for (index, file) in current.files.enumerated() where !file.complete {
      guard tasks[file.spec.id] == nil, verifying[file.spec.id] == nil else { continue }
      let final = destination(current.version, file.spec.id)
      let incoming = final.appendingPathExtension("incoming")
      if manager.fileExists(atPath: incoming.path) {
        verify(incoming, id: file.spec.id, generation: current.generation)
        continue
      }
      if manager.fileExists(atPath: final.path) {
        verify(final, id: file.spec.id, generation: current.generation)
        continue
      }
      let urlString = file.source == "primary" ? file.spec.primary : file.spec.fallback
      guard let url = URL(string: urlString) else { fail("模型下载地址不可用"); return }
      let session = session(current.cellular)
      let resume = resumePath(current.version, file.spec.id)
      let task: URLSessionDownloadTask
      if let data = try? Data(contentsOf: resume), !data.isEmpty {
        task = session.downloadTask(withResumeData: data)
        try? manager.removeItem(at: resume)
      } else {
        // The session enforces network permission. Keeping the request's
        // default allows resume data to move to the explicitly authorized
        // cellular session without retaining a per-request Wi-Fi restriction.
        let request = URLRequest(url: url)
        task = session.downloadTask(with: request)
        transfer?.files[index].bytes = 0
      }
      // Enqueue the retry before handing background events back to iOS. A
      // dispatch timer cannot start another transfer while the app is suspended.
      if let until = file.retryAfter, until > Date() { task.earliestBeginDate = until }
      task.taskDescription = "\(current.generation)|\(file.spec.id)|\(file.source)|\(UUID().uuidString)"
      transfer?.files[index].requestID = task.taskDescription
      do { try persist() } catch {
        task.cancel()
        fail("无法保存下载进度，请检查可用空间")
        return
      }
      tasks[file.spec.id] = task
      lastProgress[file.spec.id] = nil
      task.resume()
    }
    refresh()
  }

  // Background URLSession can retry a failed connection internally until its
  // resource timeout. While the app can run, enforce a no-progress deadline
  // without imposing a wall-clock limit on slow but productive downloads.
  private func checkStalledTransfers() {
    guard !reconnecting, !transitioning, isActive, let current = transfer,
      let path, path.status == .satisfied,
      current.cellular || (!path.isExpensive && !path.usesInterfaceType(.cellular)) else {
      lastProgress.removeAll()
      return
    }
    for (id, task) in tasks {
      guard let index = index(task) else { continue }
      if let until = current.files[index].retryAfter, until > Date() { continue }
      let bytes = current.files[index].bytes
      guard let sample = lastProgress[id], sample.bytes == bytes else {
        lastProgress[id] = (bytes, Date())
        continue
      }
      if Date().timeIntervalSince(sample.since) >= 45 {
        lastProgress[id] = nil
        task.cancel()
        handleFailure(id, error: URLError(.timedOut) as NSError)
      }
    }
  }

  private func refresh() {
    guard isActive else { return }
    let old = transfer?.state
    if transfer?.files.allSatisfy(\.complete) == true {
      transfer?.state = "downloaded"
      transfer?.error = nil
    } else if path?.status != .satisfied {
      transfer?.state = path == nil ? "queued" : "waitingNetwork"
    } else if transfer?.cellular == false && (path?.usesInterfaceType(.cellular) == true || path?.isExpensive == true) {
      transfer?.state = "waitingWifi"
    } else if !verifying.isEmpty {
      transfer?.state = "verifying"
    } else if transfer?.files.contains(where: { ($0.retryAfter ?? .distantPast) > Date() }) == true {
      if transfer?.state != "switching" { transfer?.state = "retrying" }
    } else {
      transfer?.state = tasks.isEmpty ? "queued" : "downloading"
    }
    if old != transfer?.state || Date().timeIntervalSince(lastSave) > 1 { checkpoint() }
    publishActivity(force: old != transfer?.state)
  }

  private func record(_ task: URLSessionTask) -> (generation: String, id: String, source: String)? {
    let parts = task.taskDescription?.split(separator: "|", omittingEmptySubsequences: false) ?? []
    guard parts.count == 4 else { return nil }
    return (String(parts[0]), String(parts[1]), String(parts[2]))
  }

  private func index(_ task: URLSessionTask) -> Int? {
    guard isActive, let token = record(task), token.generation == transfer?.generation else { return nil }
    return transfer?.files.firstIndex {
      $0.spec.id == token.id && $0.source == token.source && !$0.complete && $0.requestID == task.taskDescription
    }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    guard let index = index(downloadTask) else { return }
    let expected = transfer!.files[index].spec.bytes
    transfer?.files[index].bytes = min(totalBytesWritten, expected)
    refresh()
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    guard let index = index(downloadTask), let current = transfer else { return }
    let file = current.files[index]
    let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200...299).contains(status) else {
      handleFailure(file.spec.id, error: nil, immediateFallback: [403, 404, 410].contains(status),
                    reason: "模型来源不可用，请稍后重试")
      return
    }
    let incoming = destination(current.version, file.spec.id).appendingPathExtension("incoming")
    do {
      try? manager.removeItem(at: incoming)
      try manager.moveItem(at: location, to: incoming)
      transfer?.files[index].bytes = file.spec.bytes
      transfer?.files[index].requestID = nil
      tasks.removeValue(forKey: file.spec.id)
      verify(incoming, id: file.spec.id, generation: current.generation)
    } catch {
      fail("无法保存模型文件，请检查可用空间")
    }
  }

  private func verify(_ url: URL, id: String, generation: String) {
    guard verifying[id] == nil, let current = transfer,
      let file = current.files.first(where: { $0.spec.id == id }) else { return }
    verifying[id] = generation
    refresh()
    verifier.async {
      let valid = self.matches(url, spec: file.spec)
      self.queue.async {
        if self.verifying[id] == generation { self.verifying.removeValue(forKey: id) }
        defer { self.finishBackgroundEvents() }
        guard self.transfer?.generation == generation, self.isActive,
          let index = self.transfer?.files.firstIndex(where: { $0.spec.id == id }) else {
          self.schedule()
          return
        }
        if valid {
          do {
            let target = self.destination(current.version, id)
            if target != url {
              try? self.manager.removeItem(at: target)
              try self.manager.moveItem(at: url, to: target)
            }
            self.transfer?.files[index].complete = true
            self.transfer?.files[index].bytes = file.spec.bytes
            self.transfer?.files[index].retryAfter = nil
            try? self.manager.removeItem(at: self.resumePath(current.version, id))
            self.checkpoint()
            self.refresh()
            self.schedule()
          } catch { self.fail("无法保存模型文件，请检查可用空间") }
        } else {
          try? self.manager.removeItem(at: url)
          self.handleFailure(id, error: nil, immediateFallback: true, reason: "模型文件校验失败，请重新下载")
        }
      }
    }
  }

  private func matches(_ url: URL, spec: ModelFile) -> Bool {
    guard fileSize(url) == spec.bytes, let file = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? file.close() }
    do {
      var hash = SHA256()
      while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
      return hash.finalize().map { String(format: "%02x", $0) }.joined() == spec.sha256
    } catch { return false }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let error, let index = index(task), let current = transfer else { return }
    let id = current.files[index].spec.id
    tasks.removeValue(forKey: id)
    let ns = error as NSError
    if let data = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
      try? data.write(to: resumePath(current.version, id), options: .atomic)
    }
    handleFailure(id, error: ns)
  }

  private func handleFailure(_ id: String, error: NSError?, immediateFallback: Bool = false,
                             reason: String = "模型下载失败，请检查网络后重试") {
    guard isActive, let current = transfer,
      let index = current.files.firstIndex(where: { $0.spec.id == id }) else { return }
    tasks.removeValue(forKey: id)
    transfer?.files[index].requestID = nil
    if let error, error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError {
      fail("存储空间不足，请释放空间后重试")
      return
    }
    let networkErrors = [NSURLErrorNotConnectedToInternet,
      NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed, NSURLErrorCallIsActive]
    let waiting = path?.status != .satisfied ||
      (!current.cellular && (path?.usesInterfaceType(.cellular) == true || path?.isExpensive == true))
    if waiting || (error.map { networkErrors.contains($0.code) } ?? false) {
      transfer?.files[index].retryAfter = Date().addingTimeInterval(3)
      transfer?.state = current.cellular ? "waitingNetwork" : "waitingWifi"
      checkpoint()
      publishActivity(force: true)
      schedule()
      return
    }
    let file = current.files[index]
    let maximum = file.source == "primary" ? 2 : 1
    if file.retry < maximum && !immediateFallback {
      transfer?.files[index].retry += 1
      transfer?.files[index].retryAfter = Date().addingTimeInterval(Double(2 << file.retry))
      transfer?.state = "retrying"
    } else if file.source == "primary" {
      transfer?.files[index].source = "fallback"
      transfer?.files[index].retry = 0
      transfer?.files[index].bytes = 0
      transfer?.files[index].retryAfter = Date().addingTimeInterval(1)
      try? manager.removeItem(at: resumePath(current.version, id))
      transfer?.state = "switching"
    } else {
      fail(reason)
      return
    }
    checkpoint()
    publishActivity(force: true)
    schedule()
  }

  private func cancelTasks(keepResume: Bool, completion: @escaping () -> Void) {
    transitioning = true
    let existing = tasks
    tasks.removeAll()
    let generation = transfer?.generation
    let version = transfer?.version ?? ""
    let group = DispatchGroup()
    for (id, task) in existing {
      group.enter()
      task.cancel { data in
        self.queue.async {
          if keepResume, let data, self.transfer?.generation == generation {
            try? data.write(to: self.resumePath(version, id), options: .atomic)
          }
          group.leave()
        }
      }
    }
    group.notify(queue: queue) {
      self.transitioning = false
      completion()
      self.finishBackgroundEvents()
    }
  }

  private func fail(_ message: String) {
    guard transfer?.state != "failed" else { return }
    transfer?.state = "failed"
    transfer?.error = message
    transfer?.generation = UUID().uuidString
    transfer?.cellular = false
    try? persist()
    publishActivity(force: true)
    cancelTasks(keepResume: true) {}
  }

  private func installation(_ arguments: Any?) throws {
    guard let args = arguments as? [String: Any], let current = transfer,
      args["version"] as? String == current.version,
      let state = args["state"] as? String,
      ["extracting", "checking", "ready", "failed"].contains(state) else { return }
    // Only the package-complete transfer can advance to installation.
    guard current.state == "downloaded" else { return }
    let raw = (args["progress"] as? NSNumber)?.doubleValue ?? 0
    let progress = raw.isFinite ? min(1, max(0, raw)) : 0
    publishActivity(force: true, installation: state, progress: progress)
    if state == "ready" || state == "failed" {
      transfer?.state = "idle"
      transfer?.cellular = false
      transfer?.generation = UUID().uuidString
      try persist()
    }
  }

  private func publishActivity(force: Bool, installation: String? = nil, progress: Double = 0) {
    guard let current = transfer else { return }
    let state = installation ?? current.state
    guard force || lastActivityState != state || Date().timeIntervalSince(lastActivity) >= 3 else { return }
    lastActivity = Date()
    lastActivityState = state
    let bytes = current.files.reduce(Int64(0)) { $0 + ($1.complete ? $1.spec.bytes : min($1.bytes, $1.spec.bytes)) }
    let total = current.files.reduce(Int64(0)) { $0 + $1.spec.bytes }
    let file = current.files.first(where: { !$0.complete })?.spec.id ?? ""
    DispatchQueue.main.async {
      if #available(iOS 16.1, *) {
        OfflineModelLiveActivity.shared.update(
          transfer: current.transfer, version: current.version, state: state,
          file: file, bytes: bytes, total: total, progress: progress)
      }
    }
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    if let id = session.configuration.identifier { finishedEvents.insert(id) }
    finishBackgroundEvents()
  }

  private func finishBackgroundEvents() {
    // A failure can arrive while getAllTasks or a network policy change
    // temporarily prevents schedule() from registering the replacement task.
    guard !reconnecting, !transitioning, verifying.isEmpty else { return }
    var delivered = Set<String>()
    for id in finishedEvents {
      if let completion = backgroundCompletions.removeValue(forKey: id) {
        delivered.insert(id)
        DispatchQueue.main.async(execute: completion)
      }
    }
    finishedEvents.subtract(delivered)
  }
}
