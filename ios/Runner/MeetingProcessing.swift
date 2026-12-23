import ActivityKit
import BackgroundTasks
import Flutter
import UIKit

/// The same Flutter pipeline owns the work and its encrypted checkpoints in
/// both app states. The scheduler must never start a second, billable pipeline.
@MainActor
final class MeetingProcessing {
  private var current: MeetingJob?
  private var channel: FlutterMethodChannel?

  func attach(to messenger: FlutterBinaryMessenger) {
    // A killed Flutter process cannot still be working on these activities.
    if #available(iOS 16.1, *) {
      for old in Activity<MeetingActivityAttributes>.activities {
        Task { await old.end(dismissalPolicy: .immediate) }
      }
    }
    let channel = FlutterMethodChannel(name: "vm/processing", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self, let args = call.arguments as? [String: Any],
            let id = args["id"] as? String else { reply(nil); return }
      if call.method == "start" {
        guard let title = args["title"] as? String else { reply(nil); return }
        self.current?.finish(success: false, stage: "任务已停止")
        let job = MeetingJob(title: title, id: id) { [weak self] in
          self?.channel?.invokeMethod("expired", arguments: id)
        }
        self.current = job
        job.start(reply)
        return
      }
      guard let job = self.current, job.id == id else { reply(nil); return }
      switch call.method {
      case "update":
        if let stage = args["stage"] as? String, let percent = args["percent"] as? Int {
          job.update(stage: stage, percent: percent)
        }
      case "end":
        self.current = nil
        job.finish(success: args["success"] as? Bool == true, stage: args["stage"] as? String ?? "任务已停止")
      default:
        reply(FlutterMethodNotImplemented)
        return
      }
      reply(nil)
    }
  }
}

@MainActor
private final class MeetingJob {
  let id: String
  private let title: String
  private let onExpiration: () -> Void
  private var assertion = UIBackgroundTaskIdentifier.invalid
  private var pending: String?
  private var admission: FlutterResult?
  private var continued: BGTask?
  private var live: ((MeetingProgress, Bool) -> Task<Void, Never>)?
  private var progress = MeetingProgress()
  private var ended = false

  init(title: String, id: String, onExpiration: @escaping () -> Void) {
    self.title = title
    self.id = id
    self.onExpiration = onExpiration
  }

  func start(_ reply: @escaping FlutterResult) {
    admission = reply
    // Cover the transition to the scheduler, including an immediate lock.
    acquireAssertion()
    if #available(iOS 26.0, *), UIApplication.shared.applicationState != .background {
      requestContinuation()
    } else {
      useLimitedTime()
    }
  }

  private func acquireAssertion() {
    assertion = UIApplication.shared.beginBackgroundTask(withName: title) { [weak self] in
      guard let self, self.assertion != .invalid else { return }
      self.releaseAssertion()
      guard !self.ended else { return }
      // UIKit is about to suspend us. Unlike cancelling a system task, this
      // must not discard the in-memory ASR pass or close a paid request.
      self.progress.paused = true
      _ = self.live?(self.progress, false)
      NotificationCenter.default.addObserver(
        self, selector: #selector(self.resume), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
  }

  @objc private func resume() {
    NotificationCenter.default.removeObserver(self)
    guard !ended, progress.paused else { return }
    progress.paused = false
    acquireAssertion()
    _ = live?(progress, false)
  }

  @available(iOS 26.0, *)
  private func requestContinuation() {
    guard let bundle = Bundle.main.bundleIdentifier else { useLimitedTime(); return }
    // Each registration must be unique, including two runs of the same meeting.
    let identifier = "\(bundle).meeting.\(UUID().uuidString)"
    let scheduler = BGTaskScheduler.shared
    guard scheduler.register(forTaskWithIdentifier: identifier, using: .main, launchHandler: {
      [weak self] task in
      guard let self, self.pending == identifier, let task = task as? BGContinuedProcessingTask
      else { task.setTaskCompleted(success: false); return }
      self.pending = nil
      self.continued = task
      task.expirationHandler = { [weak self] in
        DispatchQueue.main.async { self?.expire() }
      }
      task.progress.totalUnitCount = 100
      task.progress.completedUnitCount = 0
      self.releaseAssertion()
      self.admit("continued")
    }) else { useLimitedTime(); return }

    pending = identifier
    let request = BGContinuedProcessingTaskRequest(
      identifier: identifier, title: title, subtitle: progress.stage)
    request.strategy = .fail
    // Do not stall foreground work if the system doesn't deliver a launch.
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
      if self?.pending == identifier { self?.useLimitedTime() }
    }
    #if compiler(>=6.4)
    if #available(iOS 27.0, *) {
      Task { [weak self] in
        do { try await scheduler.submitTaskRequest(request) }
        catch { if self?.pending == identifier { self?.useLimitedTime() } }
      }
      return
    }
    #endif
    do { try scheduler.submit(request) }
    catch { useLimitedTime() }
  }

  private func useLimitedTime() {
    cancelPending()
    if #available(iOS 16.1, *), UIApplication.shared.applicationState == .active,
       ActivityAuthorizationInfo().areActivitiesEnabled {
      startActivity()
    }
    admit(assertion == .invalid ? "foreground" : "limited")
  }

  private func admit(_ mode: String) {
    let reply = admission
    admission = nil
    reply?(mode)
  }

  func update(stage: String, percent: Int) {
    guard !ended else { return }
    // Only the final, persisted result can report 100%.
    progress.stage = stage
    progress.percent = min(99, max(progress.percent, percent))
    guard !progress.paused else { return }
    if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
      task.progress.completedUnitCount = Int64(progress.percent)
      task.updateTitle(title, subtitle: "\(progress.percent)% · \(stage)")
    }
    _ = live?(progress, false)
  }

  private func expire() {
    guard !ended else { return }
    onExpiration()
    finish(success: false, stage: "后台处理已停止，请打开声笺查看")
  }

  func finish(success: Bool, stage: String) {
    guard !ended else { return }
    ended = true
    NotificationCenter.default.removeObserver(self)
    cancelPending()
    admit("foreground")
    progress.stage = stage
    progress.paused = false
    if success { progress.percent = 100 }
    if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
      task.expirationHandler = nil
      task.updateTitle(title, subtitle: stage)
      task.progress.completedUnitCount = Int64(progress.percent)
      task.setTaskCompleted(success: success)
      continued = nil
    }
    if let terminal = live?(progress, true) {
      live = nil
      Task {
        await terminal.value
        releaseAssertion()
      }
    } else {
      releaseAssertion()
    }
  }

  private func cancelPending() {
    if let pending {
      self.pending = nil
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: pending)
    }
  }

  private func releaseAssertion() {
    guard assertion != .invalid else { return }
    UIApplication.shared.endBackgroundTask(assertion)
    assertion = .invalid
  }

  @available(iOS 16.1, *)
  private func startActivity() {
    typealias Attributes = MeetingActivityAttributes
    let attributes = Attributes(title: title)
    let initial = progress
    let activity: Activity<Attributes>
    do {
      if #available(iOS 16.2, *) {
        activity = try Activity.request(
          attributes: attributes, content: ActivityContent(state: initial, staleDate: Date().addingTimeInterval(120)))
      } else {
        activity = try Activity.request(attributes: attributes, contentState: initial)
      }
    } catch { return } // Display permission is independent of background time.

    // Serialize ActivityKit updates so an old progress event cannot win over end.
    var previous: Task<Void, Never>?
    live = { state, terminal in
      let task = Task { [previous] in
        await previous?.value
        let dismissal = ActivityUIDismissalPolicy.after(Date().addingTimeInterval(45))
        if #available(iOS 16.2, *) {
          let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(120))
          if terminal {
            await activity.end(content, dismissalPolicy: dismissal)
          } else {
            await activity.update(content)
          }
        } else if terminal {
          await activity.end(using: state, dismissalPolicy: dismissal)
        } else {
          await activity.update(using: state)
        }
      }
      previous = task
      return task
    }
  }
}
