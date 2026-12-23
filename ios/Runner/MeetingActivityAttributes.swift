import ActivityKit

struct MeetingProgress: Codable, Hashable {
  var stage = "准备处理会议"
  var percent = 0
  var paused = false
}

@available(iOS 16.1, *)
struct MeetingActivityAttributes: ActivityAttributes {
  typealias ContentState = MeetingProgress

  // Only a generic task title, never the meeting's title or identifier.
  let title: String
}
