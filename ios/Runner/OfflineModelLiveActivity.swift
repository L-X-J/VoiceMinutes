import ActivityKit
import UIKit

/// ActivityKit is presentation only. URLSession owns background execution.
@available(iOS 16.1, *)
@MainActor
final class OfflineModelLiveActivity {
  static let shared = OfflineModelLiveActivity()
  private var revision = 0
  private var pending: Task<Void, Never>?
  private var requested = Set<String>()

  func update(
    transfer: String, version: String, state: String, file: String,
    bytes: Int64, total: Int64, progress: Double = 0
  ) {
    revision += 1
    let sequence = revision
    let previous = pending
    let content = OfflineModelActivityAttributes.ContentState(
      state: state, file: file, bytes: bytes, total: total,
      progress: progress, updated: Date())
    let terminal = ["ready", "failed", "cancelled", "idle"].contains(state)
    pending = Task { [weak self] in
      await previous?.value
      guard let self, self.revision == sequence else { return }
      for old in Activity<OfflineModelActivityAttributes>.activities
      where old.attributes.transfer != transfer {
        await old.end(dismissalPolicy: .immediate)
      }
      var activity = Activity<OfflineModelActivityAttributes>.activities.first {
        $0.attributes.transfer == transfer
      }
      if activity == nil && !terminal && !self.requested.contains(transfer) &&
        UIApplication.shared.applicationState == .active &&
        ActivityAuthorizationInfo().areActivitiesEnabled {
        do {
          if #available(iOS 16.2, *) {
            activity = try Activity.request(
              attributes: OfflineModelActivityAttributes(transfer: transfer, version: version),
              content: ActivityContent(state: content, staleDate: Date().addingTimeInterval(90)),
              pushType: nil)
          } else {
            activity = try Activity.request(
              attributes: OfflineModelActivityAttributes(transfer: transfer, version: version),
              contentState: content, pushType: nil)
          }
          self.requested.insert(transfer)
        } catch {
          // A disabled or unavailable Live Activity must never stop a download.
          return
        }
      }
      guard let activity else { return }
      if #available(iOS 16.2, *) {
        let value = ActivityContent(state: content, staleDate: Date().addingTimeInterval(90))
        if terminal {
          await activity.end(value, dismissalPolicy: state == "ready" ? .after(Date().addingTimeInterval(60)) : .immediate)
        } else {
          await activity.update(value)
        }
      } else if terminal {
        await activity.end(using: content, dismissalPolicy: state == "ready" ? .after(Date().addingTimeInterval(60)) : .immediate)
      } else {
        await activity.update(using: content)
      }
    }
  }
}
