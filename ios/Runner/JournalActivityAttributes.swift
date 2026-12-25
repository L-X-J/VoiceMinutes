import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct JournalActivityAttributes: ActivityAttributes {
  // Only timing and capture state cross the lock screen boundary.
  struct ContentState: Codable, Hashable {
    let start: Date
    let pausedAt: Date?
    let autoResume: Bool?
    let validUntil: Date

    init(elapsedMs: Int, paused: Bool, autoResume: Bool = false, now: Date = Date()) {
      start = now.addingTimeInterval(-Double(elapsedMs) / 1000)
      pausedAt = paused ? now : nil
      self.autoResume = paused && autoResume
      validUntil = now.addingTimeInterval(300)
    }
  }

  static let destination = URL(string: "voiceminutes://journal")!
}
