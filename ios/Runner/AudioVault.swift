import CryptoKit
import Foundation
import Security

struct AudioProblem: Error {
  let message: String
  init(_ message: String) { self.message = message }
  static let corrupt = AudioProblem("录音密钥、格式标记或音频片段缺失或损坏")
}

// Dart reads 16 kHz mono little-endian PCM16, in half-open millisecond ranges.
final class AudioVault {
  static let bytesPerMs = 32
  private static let live = 2_000 * bytesPerMs
  private static let bulk = 30_000 * bytesPerMs
  private static let files = FileManager.default

  static func validID(_ id: String) -> Bool {
    id.range(of: #"\A[a-zA-Z0-9_-]{1,128}\z"#, options: .regularExpression) != nil
  }

  // A platform channel supplies local meeting paths, never arbitrary paths to read or delete.
  static func directory(_ path: String?, importing: Bool = false) throws -> URL {
    guard let path, path.hasPrefix("/") else { throw AudioProblem("录音路径无效") }
    // Resolve the existing audio root before adding the as-yet missing meeting.
    // Resolving a nonexistent leaf can leave iOS's /var alias unexpanded.
    let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    let parent = url.deletingLastPathComponent()
    let base = importing ? parent.deletingLastPathComponent() : parent
    let root = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("audio", isDirectory: true)
    guard validID(url.lastPathComponent), !importing || parent.lastPathComponent == ".importing",
          base.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path
    else { throw AudioProblem("录音路径无效") }
    let container = importing ? root.appendingPathComponent(".importing", isDirectory: true) : root
    let local = container.appendingPathComponent(url.lastPathComponent, isDirectory: true)
    guard (try? files.destinationOfSymbolicLink(atPath: container.path)) == nil,
          (try? files.destinationOfSymbolicLink(atPath: local.path)) == nil
    else { throw AudioProblem("录音路径无效") }
    return local
  }

  // One non-migratory Keychain item wraps a separate random key for every meeting.
  // The audio key never enters the database, a backup, or the Flutter channel.
  private static func wrappingKey(create: Bool) throws -> SymmetricKey {
    let item: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "net.icxl.app.voiceminutes.audio",
      kSecAttrAccount as String: "wrapping-key-v1",
    ]
    var query = item
    query[kSecReturnData as String] = true
    var value: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &value)
    if status == errSecSuccess, let raw = value as? Data, raw.count == 32 {
      return SymmetricKey(data: raw)
    }
    if create && status == errSecItemNotFound {
      let key = SymmetricKey(size: .bits256)
      var insert = item
      insert[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
      insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      let result = SecItemAdd(insert as CFDictionary, nil)
      if result == errSecSuccess { return key }
      if result == errSecDuplicateItem { return try wrappingKey(create: false) }
    }
    throw AudioProblem("无法访问本机录音密钥，请解锁设备后重试")
  }

  let folder: URL
  private let key: SymmetricKey?
  private let size: Int
  private let suffix: String
  private var cached: (index: Int, pcm: Data)?
  private var pending = Data()
  private var next = 0
  private(set) var committedMs = 0
  var ms: Int { committedMs + pending.count / Self.bytesPerMs }

  private init(_ folder: URL, key: SymmetricKey?, size: Int) {
    self.folder = folder
    self.key = key
    self.size = size
    suffix = key == nil ? "pcm" : "pcmg"
  }

  private static func write(_ data: Data, to file: URL) throws {
    do {
      try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    } catch {
      throw AudioProblem("录音保存失败，请检查存储空间。已保留写入的片段")
    }
  }

  static func create(_ folder: URL, encrypted: Bool, importing: Bool = false) throws -> AudioVault {
    guard !files.fileExists(atPath: folder.path) else { throw AudioProblem("录音目录已存在") }
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    do {
      var url = folder
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try url.setResourceValues(values)
      let size = importing ? bulk : live
      let format = Data([1, importing ? 1 : 0])
      if !encrypted {
        try write(format, to: folder.appendingPathComponent("plain.vm"))
        return AudioVault(folder, key: nil, size: size)
      }
      let key = SymmetricKey(size: .bits256)
      let raw = format + key.withUnsafeBytes { Data($0) }
      let box = try AES.GCM.seal(raw, using: wrappingKey(create: true))
      guard let wrapped = box.combined else { throw AudioProblem.corrupt }
      try write(wrapped, to: folder.appendingPathComponent("key.vm"))
      return AudioVault(folder, key: key, size: size)
    } catch {
      try? files.removeItem(at: folder)
      throw error
    }
  }

  static func open(_ folder: URL) throws -> AudioVault {
    let wrapped = folder.appendingPathComponent("key.vm")
    let plain = folder.appendingPathComponent("plain.vm")
    let encrypted = files.fileExists(atPath: wrapped.path)
    guard encrypted != files.fileExists(atPath: plain.path) else { throw AudioProblem.corrupt }
    let header: Data
    if encrypted {
      let box = try AES.GCM.SealedBox(combined: Data(contentsOf: wrapped))
      header = try AES.GCM.open(box, using: wrappingKey(create: false))
    } else {
      header = try Data(contentsOf: plain)
    }
    guard header.count == (encrypted ? 34 : 2), header[0] == 1, header[1] <= 1 else {
      throw AudioProblem.corrupt
    }
    let key = encrypted ? SymmetricKey(data: header.suffix(32)) : nil
    return AudioVault(folder, key: key, size: header[1] == 1 ? bulk : live)
  }

  private func file(_ index: Int) -> URL { folder.appendingPathComponent("\(index).\(suffix)") }
  private func aad(_ index: Int) -> Data { Data("vm1/\(size)/\(index)".utf8) }

  func append(_ data: Data) throws {
    var offset = data.startIndex
    while offset < data.endIndex {
      let end = min(data.endIndex, offset + size - pending.count)
      pending.append(data[offset..<end])
      offset = end
      if pending.count == size { try finish() }
    }
  }

  func finish() throws {
    guard !pending.isEmpty else { return }
    let data: Data
    if let key {
      let box = try AES.GCM.seal(pending, using: key, authenticating: aad(next))
      guard let combined = box.combined else { throw AudioProblem.corrupt }
      data = combined
    } else {
      data = pending
    }
    try Self.write(data, to: file(next))
    committedMs += pending.count / Self.bytesPerMs
    pending.removeAll(keepingCapacity: true)
    next += 1
  }

  private func block(_ index: Int) throws -> Data {
    if let cached, cached.index == index { return cached.pcm }
    let data = try Data(contentsOf: file(index))
    let pcm: Data
    if let key {
      let box = try AES.GCM.SealedBox(combined: data)
      pcm = try AES.GCM.open(box, using: key, authenticating: aad(index))
    } else {
      pcm = data
    }
    guard !pcm.isEmpty, pcm.count <= size, pcm.count.isMultiple(of: 2) else {
      throw AudioProblem.corrupt
    }
    cached = (index, pcm)
    return pcm
  }

  func duration() throws -> Int {
    let names = try Self.files.contentsOfDirectory(atPath: folder.path)
      .filter { $0.hasSuffix(".pcm") || $0.hasSuffix(".pcmg") }
    guard !names.isEmpty else { return 0 }
    let present = Set(names)
    for i in names.indices where !present.contains(file(i).lastPathComponent) {
      throw AudioProblem.corrupt
    }
    let last = names.count - 1
    return try (last * size + block(last).count) / Self.bytesPerMs
  }

  func read(from: Int, to: Int) throws -> Data {
    guard from >= 0, to >= from, to <= Int32.max, to - from <= 120_000 else {
      throw AudioProblem("录音范围无效")
    }
    var offset = from * Self.bytesPerMs
    let end = to * Self.bytesPerMs
    var out = Data(capacity: end - offset)
    while offset < end {
      let pcm = try block(offset / size)
      let start = offset % size
      let length = min(end - offset, size - start)
      guard start + length <= pcm.count else { throw AudioProblem.corrupt }
      out.append(pcm[start..<(start + length)])
      offset += length
    }
    return out
  }
}
