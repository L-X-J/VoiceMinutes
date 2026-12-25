import AVFoundation
import Flutter
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
  private let files = FileManager.default

  @MainActor
  func testAppleMinutesPreflightAndCancellation() async {
    let bridge = AppleMinutes()
    // Listing the actions must work without a meeting, task ID or prompt.
    let query = FlutterMethodCall(methodName: "availability", arguments: nil)
    let statuses = ["os", "available", "device", "disabled", "notReady", "language", "unavailable"]
    for _ in 0..<2 {
      var status: String?
      bridge.handle(query) { status = $0 as? String }
      XCTAssertTrue(statuses.contains(status ?? ""))
    }
    var report: [String: Any]?
    bridge.handle(FlutterMethodCall(methodName: "diagnostics", arguments: nil)) {
      report = $0 as? [String: Any]
    }
    XCTAssertTrue(statuses.contains(report?["status"] as? String ?? ""))
    XCTAssertNotNil(report?["iOS"] as? String)
    XCTAssertNotNil(report?["model"] as? String)
    if #available(iOS 18.2, *) {
      XCTAssertNotNil(report?["writingToolsSupported"] as? Bool)
    }
    let allowed = ["status", "appVersion", "build", "model", "iOS", "language", "region", "writingToolsSupported"]
    XCTAssertTrue((report ?? [:]).keys.allSatisfy(allowed.contains))
    let request = FlutterMethodCall(methodName: "prepare", arguments: [
      "id": "synthetic", "text": "今天暂缓上线，等待确认。", "rules": ["整理成纪要。"],
    ])
    let ready = expectation(description: "Local capability or a safe reason")
    bridge.handle(request) { value in
      defer { ready.fulfill() }
      if let error = value as? FlutterError {
        XCTAssertTrue(["os", "device", "disabled", "notReady", "language", "unavailable"].contains(error.code))
        XCTAssertNil(error.details)
        XCTAssertNil(error.message)
      } else {
        let budget = value as? [String: Int]
        XCTAssertGreaterThan(budget?["tokens"] ?? 0, 0)
        XCTAssertGreaterThan(budget?["units"] ?? 0, 0)
      }
    }
    await fulfillment(of: [ready], timeout: 15)
    guard #available(iOS 26.0, *) else { return }
    let cancelled = expectation(description: "Stop the current request before inference")
    bridge.handle(request) { value in
      XCTAssertEqual((value as? FlutterError)?.code, "cancelled")
      cancelled.fulfill()
    }
    bridge.handle(FlutterMethodCall(methodName: "cancel", arguments: ["id": "synthetic"])) {
      XCTAssertNil($0)
    }
    await fulfillment(of: [cancelled], timeout: 5)
  }

  private func fresh(_ prefix: String = "") throws -> URL {
    let parent = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("audio", isDirectory: true)
    try files.createDirectory(at: parent, withIntermediateDirectories: true)
    let url = parent.appendingPathComponent(prefix + UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  func testJournalRecoveryIgnoresLateEventsAndSupersededAttempts() throws {
    var recovery = JournalRecovery()
    XCTAssertFalse(recovery.interrupt(capturing: false, waitForEnd: true))
    XCTAssertNil(recovery.schedule(ended: true))

    XCTAssertTrue(recovery.interrupt(capturing: true, waitForEnd: false))
    let routeAttempt = try XCTUnwrap(recovery.schedule())
    XCTAssertTrue(recovery.interrupt(capturing: false, waitForEnd: true))
    XCTAssertNotEqual(recovery.ticket, routeAttempt)
    XCTAssertFalse(recovery.interrupt(capturing: false, waitForEnd: false))
    XCTAssertTrue(recovery.waitingForEnd)
    let resumeAttempt = try XCTUnwrap(recovery.schedule(ended: true))
    XCTAssertFalse(recovery.waitingForEnd)
    recovery.cancel()
    XCTAssertNil(recovery.schedule(ended: true))
    XCTAssertFalse(recovery.pending)

    XCTAssertTrue(recovery.interrupt(capturing: true, waitForEnd: false))
    XCTAssertNotEqual(recovery.schedule(), resumeAttempt)
  }

  func testJournalBoundariesAndLocationFreshness() throws {
    let input = JournalInput()
    input.location = (31.2, 121.4, Date())
    let before = Data(repeating: 1, count: 320)
    try input.append(before)
    try input.pause()
    input.location = (31.2, 121.4, Date(timeIntervalSinceNow: -301))
    let after = Data(repeating: 2, count: 640)
    try input.append(after)
    let batches = input.drain()
    XCTAssertEqual(batches.compactMap { $0["epoch"] as? Int }, [0, 1])
    XCTAssertEqual((batches.first?["pcm"] as? FlutterStandardTypedData)?.data, before)
    XCTAssertEqual((batches.last?["pcm"] as? FlutterStandardTypedData)?.data, after)
    XCTAssertNotNil(batches.first?["lat"])
    XCTAssertNil(batches.last?["lat"])
    XCTAssertEqual((input.drain().first?["pcm"] as? FlutterStandardTypedData)?.data.count, 0)
    XCTAssertThrowsError(try input.append(Data(count: 30_001 * 32)))
  }

  func testStorageBoundariesAndRecovery() throws {
    let pcm = Data((0..<(33_145 * 32)).map { UInt8(truncatingIfNeeded: $0 * 3) })
    for encrypted in [true, false] {
      for importing in [true, false] {
        let folder = try fresh()
        let writer = try AudioVault.create(folder, encrypted: encrypted, importing: importing)
        try writer.append(pcm.prefix(1500))
        try writer.append(pcm.dropFirst(1500))
        XCTAssertEqual(try AudioVault.open(folder).duration(), importing ? 30_000 : 32_000)
        try writer.finish()
        let reader = try AudioVault.open(folder)
        XCTAssertEqual(try reader.duration(), 33_145)
        XCTAssertEqual(try reader.read(from: 1_999, to: 33_145), pcm.dropFirst(1_999 * 32))
        XCTAssertThrowsError(try reader.read(from: 0, to: 120_001))
        XCTAssertThrowsError(try reader.read(from: 33_144, to: 33_146))
      }
    }
  }

  func testNewMeetingThroughContainerAlias() throws {
    let meeting = try fresh()
    let alias = try fresh()
    try files.createSymbolicLink(at: alias, withDestinationURL: meeting.deletingLastPathComponent())
    let path = alias.appendingPathComponent(meeting.lastPathComponent).path
    XCTAssertEqual(try AudioVault.directory(path).path, meeting.path)
    let pending = alias.appendingPathComponent(".importing").appendingPathComponent(meeting.lastPathComponent)
    XCTAssertEqual(try AudioVault.directory(pending.path, importing: true).lastPathComponent, meeting.lastPathComponent)
    XCTAssertThrowsError(try AudioVault.directory(alias.path))
  }

  func testBlockSubstitutionAndPathTraversalAreRejected() throws {
    let dir = try fresh()
    let writer = try AudioVault.create(dir, encrypted: true)
    try writer.append(Data(repeating: 1, count: 128_000))
    try Data(contentsOf: dir.appendingPathComponent("1.pcmg"))
      .write(to: dir.appendingPathComponent("0.pcmg"))
    XCTAssertThrowsError(try AudioVault.open(dir).read(from: 0, to: 10))
    XCTAssertThrowsError(try AudioVault.directory(dir.appendingPathComponent("../../outside").path))
    XCTAssertFalse(AudioVault.validID("../files"))
  }

  func testImportReadsThroughLastPartialBuffer() throws {
    let source = try XCTUnwrap(Bundle.main.url(
      forResource: FlutterDartProject.lookupKey(forAsset: "assets/probe.wav"), withExtension: nil))
    let expectedMs = 1890 // 30,240 frames at 16 kHz, including a final 1,568-frame read.
    let folder = try fresh(".importing/")
    let bridge = AudioBridge()
    bridge.receive(source)
    let done = expectation(description: "Import the bundled WAV")
    let call = FlutterMethodCall(methodName: "importShare", arguments: [
      "dir": folder.path, "encrypted": true,
    ])
    bridge.handle(call) { result in
      defer { done.fulfill() }
      guard let data = result as? [String: Any] else {
        return XCTFail((result as? FlutterError)?.message ?? "Missing import result")
      }
      XCTAssertEqual(data["ms"] as? Int, expectedMs)
    }
    wait(for: [done], timeout: 10)
    XCTAssertEqual(try AudioVault.open(folder).duration(), expectedMs)
  }

  func testDecoderPreservesContinuousStereoTime() throws {
    let folder = try fresh()
    let vault = try AudioVault.create(folder, encrypted: false)
    let stereo = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    let writer = try PCMWriter(format: stereo, vault: vault)
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 441))
    buffer.frameLength = 441
    for channel in 0..<2 {
      let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
      for index in 0..<441 { samples[index] = 0.25 }
    }
    for _ in 0..<100 { try writer.consume(buffer) }
    try writer.consume(nil)
    try vault.finish()
    XCTAssertEqual(Double(vault.ms), 1000, accuracy: 3)
    let pcm = try AudioVault.open(folder).read(from: 10, to: 990)
    XCTAssertEqual(pcm.count, 980 * 32)
    XCTAssertTrue(pcm.contains { $0 != 0 })
  }

  func testAndroidBackupFixtureAndIntegrity() throws {
    // Generated with Java PBEKeySpec and AES/GCM/NoPadding using salt 00...1f.
    let encoded = "Vk1CAQABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4fAAAAK3QCHa4wqF/JT6Juy3PR"
      + "KPsF3NRSTGiKX5DRwYD30vZC7Tqloe/PYZTDqJgAAAAUrDbaVZ+x526CMf/Q/GQpafzf5J8A"
      + "AAAU3ACiflgHWc74XH0GfMcMRcC0k+M="
    let bytes = try XCTUnwrap(Data(base64Encoded: encoded))
    let archive = try fresh()
    let staging = try fresh("restore_")
    let password = "声笺-123456"
    try bytes.write(to: archive)
    XCTAssertThrowsError(try AudioBackup.restore(from: archive, into: staging, password: "wrong-password"))
    XCTAssertFalse(files.fileExists(atPath: staging.path))
    try (bytes + Data([1])).write(to: archive)
    XCTAssertThrowsError(try AudioBackup.restore(from: archive, into: staging, password: password))
    XCTAssertFalse(files.fileExists(atPath: staging.path))
    try bytes.write(to: archive)
    XCTAssertEqual(
      try AudioBackup.restore(from: archive, into: staging, password: password),
      #"{"version":1,"meetings":[]}"#)
  }

  func testPlainAudioIsAlwaysReencryptedOnRestore() throws {
    let source = try fresh()
    let archive = try fresh()
    let staging = try fresh("restore_")
    let id = source.lastPathComponent
    let password = "portable-backup"
    let writer = try AudioVault.create(source, encrypted: false)
    let pcm = Data(repeating: 91, count: 32 * 2345)
    try writer.append(pcm)
    try writer.finish()
    try AudioBackup.save(to: archive, password: password, metadata: "{}", dirs: [id: source.path])
    _ = try AudioBackup.restore(from: archive, into: staging, password: password)
    let copy = staging.appendingPathComponent(id)
    XCTAssertTrue(files.fileExists(atPath: copy.appendingPathComponent("key.vm").path))
    XCTAssertEqual(try AudioVault.open(copy).read(from: 0, to: 2345), pcm)
  }
}
