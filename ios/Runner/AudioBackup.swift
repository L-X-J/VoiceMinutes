import CommonCrypto
import CryptoKit
import Foundation

// VMB1 is shared with Android Backups.kt. Only one 2-second audio frame is
// decrypted at a time. The final authenticated frame and EOF are both required.
enum AudioBackup {
  static let header = Data([0x56, 0x4d, 0x42, 0x01])
  private static let maxMetadata = 32 * 1024 * 1024
  private static let done = Data("done".utf8)
  private static let invalid = AudioProblem("无法恢复，请确认密码和备份文件是否完整")

  private static func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
    withUnsafeBytes(of: value.bigEndian) { Data($0) }
  }

  private static func number(_ data: Data, bytes: Int) throws -> Int {
    guard data.count == bytes else { throw invalid }
    let value = data.reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
    guard value <= Int32.max else { throw invalid }
    return Int(value)
  }

  private static func take(_ count: Int, from file: FileHandle) throws -> Data {
    var data = Data()
    while data.count < count {
      guard let part = try file.read(upToCount: count - data.count), !part.isEmpty else {
        throw invalid
      }
      data.append(part)
    }
    return data
  }

  struct Frames {
    private let key: SymmetricKey
    private var index: UInt64 = 0

    init(password: String, salt: Data) throws {
      guard (8...1024).contains(password.utf16.count), salt.count == 32 else {
        throw AudioProblem("备份密码须为 8 至 1024 个字符")
      }
      var derived = [UInt8](repeating: 0, count: 32)
      defer {
        _ = derived.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
      }
      let status = password.withCString { text in
        salt.withUnsafeBytes { raw in
          CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), text, password.utf8.count,
            raw.bindMemory(to: UInt8.self).baseAddress!, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &derived, 32)
        }
      }
      guard status == kCCSuccess else { throw AudioProblem("无法生成备份密钥") }
      key = SymmetricKey(data: derived)
    }

    private mutating func next() -> Data {
      defer { index += 1 }
      return header + bytes(index)
    }

    mutating func write(_ data: Data, to file: FileHandle) throws {
      let nonce = next()
      let box = try AES.GCM.seal(
        data, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: nonce)
      try file.write(contentsOf: bytes(UInt32(box.ciphertext.count + box.tag.count)))
      try file.write(contentsOf: box.ciphertext)
      try file.write(contentsOf: box.tag)
    }

    mutating func read(_ limit: Int, from file: FileHandle) throws -> Data {
      let length = try number(take(4, from: file), bytes: 4)
      guard (16...(limit + 16)).contains(length) else { throw invalid }
      let nonce = next()
      let box = try AES.GCM.SealedBox(combined: nonce + take(length, from: file))
      return try AES.GCM.open(box, using: key, authenticating: nonce)
    }
  }

  static func save(
    to file: URL, password: String, metadata: String, dirs: [String: String]
  ) throws {
    let data = Data(metadata.utf8)
    guard data.count <= maxMetadata, dirs.count <= 50_000 else {
      throw AudioProblem("备份过大，请减少会议数量")
    }
    let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    var frames = try Frames(password: password, salt: salt)
    try (header + salt).write(to: file, options: [.withoutOverwriting, .completeFileProtection])
    let out = try FileHandle(forWritingTo: file)
    defer { try? out.close() }
    try out.seekToEnd()
    try frames.write(data, to: out)
    try frames.write(bytes(UInt32(dirs.count)), to: out)
    for (id, path) in dirs {
      let folder = try AudioVault.directory(path)
      guard folder.lastPathComponent == id else { throw AudioProblem.corrupt }
      let vault = try AudioVault.open(folder)
      let ms = try vault.duration()
      guard ms > 0, ms <= Int32.max else { throw AudioProblem.corrupt }
      try frames.write(bytes(UInt64(ms)) + Data(id.utf8), to: out)
      for start in stride(from: 0, to: ms, by: 2_000) {
        try autoreleasepool {
          try frames.write(vault.read(from: start, to: min(start + 2_000, ms)), to: out)
        }
      }
    }
    try frames.write(done, to: out)
    try out.synchronize()
  }

  static func restore(from file: URL, into root: URL, password: String) throws -> String {
    guard root.lastPathComponent.hasPrefix("restore_"),
          !FileManager.default.fileExists(atPath: root.path)
    else { throw invalid }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    do {
      let input = try FileHandle(forReadingFrom: file)
      defer { try? input.close() }
      guard try take(4, from: input) == header else { throw AudioProblem("请选择声笺加密备份文件") }
      var frames = try Frames(password: password, salt: take(32, from: input))
      guard let metadata = try String(data: frames.read(maxMetadata, from: input), encoding: .utf8)
      else { throw invalid }
      let count = try number(frames.read(4, from: input), bytes: 4)
      guard count <= 50_000 else { throw invalid }
      for _ in 0..<count {
        let entry = try frames.read(136, from: input)
        let ms = try number(entry.prefix(8), bytes: 8)
        guard ms > 0, let id = String(data: entry.dropFirst(8), encoding: .utf8),
              AudioVault.validID(id)
        else { throw invalid }
        let folder = root.appendingPathComponent(id, isDirectory: true)
        let vault = try AudioVault.create(folder, encrypted: true, importing: true)
        for start in stride(from: 0, to: ms, by: 2_000) {
          try autoreleasepool {
            let expected = min(ms - start, 2_000) * AudioVault.bytesPerMs
            let pcm = try frames.read(expected, from: input)
            guard pcm.count == expected else { throw invalid }
            try vault.append(pcm)
          }
        }
        try vault.finish()
      }
      guard try frames.read(4, from: input) == done,
            try input.read(upToCount: 1)?.isEmpty != false
      else { throw invalid }
      return metadata
    } catch {
      try? FileManager.default.removeItem(at: root)
      throw error as? AudioProblem ?? invalid
    }
  }
}
