import ActivityKit
import UIKit

/// The engine owns capture. ActivityKit failures must never affect the microphone.
@available(iOS 16.1, *)
@MainActor
final class JournalLiveActivity {
  static let shared = JournalLiveActivity()
  private typealias Recording = Activity<JournalActivityAttributes>
  private var activity: Recording?
  private var pending: Task<Void, Never>?

  func clearInterruptedSessions() {
    // A microphone session cannot survive a process restart.
    for old in Recording.activities {
      Task { await old.end(dismissalPolicy: .immediate) }
    }
  }

  func show(_ state: JournalActivityAttributes.ContentState) {
    let stale = state.pausedAt == nil ? state.validUntil : nil
    guard let activity else {
      guard UIApplication.shared.applicationState == .active,
            ActivityAuthorizationInfo().areActivitiesEnabled else { return }
      if #available(iOS 16.2, *) {
        self.activity = try? Recording.request(
          attributes: JournalActivityAttributes(), content: ActivityContent(state: state, staleDate: stale))
      } else {
        self.activity = try? Recording.request(attributes: JournalActivityAttributes(), contentState: state)
      }
      return
    }

    // Retain the handle until stop so dismissing the card doesn't recreate it.
    guard activity.activityState != .dismissed, activity.activityState != .ended else { return }
    let previous = pending
    pending = Task {
      await previous?.value
      if #available(iOS 16.2, *) {
        await activity.update(ActivityContent(state: state, staleDate: stale))
      } else {
        await activity.update(using: state)
      }
    }
  }

  func end() {
    guard let activity else { return }
    self.activity = nil
    let previous = pending
    pending = nil
    Task {
      await previous?.value
      await activity.end(dismissalPolicy: .immediate)
    }
  }
}
