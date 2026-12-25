import ActivityKit
import SwiftUI
import WidgetKit

@main
struct OfflineModelWidgetBundle: WidgetBundle {
  var body: some Widget {
    OfflineModelWidget()
    MeetingWidget()
    JournalWidget()
  }
}

struct OfflineModelWidget: Widget {
  private let accent = Color(red: 0.0, green: 0.48, blue: 0.41)
  private let destination = URL(string: "voiceminutes://offline-models")!

  var body: some WidgetConfiguration {
    ActivityConfiguration(for: OfflineModelActivityAttributes.self) { context in
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          Image(systemName: "waveform.circle.fill").foregroundStyle(accent)
          Text("声笺 · 离线模型").font(.headline)
          Spacer()
          Text(percent(context.state)).monospacedDigit().font(.headline)
        }
        Text(context.state.label).font(.subheadline)
        ProgressView(value: context.state.fraction).tint(accent)
        HStack {
          Text(detail(context.state)).font(.caption).foregroundStyle(.secondary)
          Spacer()
          if #available(iOSApplicationExtension 16.2, *), context.isStale {
            Text("进度可能延迟").font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      .padding(16)
      .activityBackgroundTint(Color(.systemBackground))
      .activitySystemActionForegroundColor(accent)
      .widgetURL(destination)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label("声笺", systemImage: "waveform").foregroundStyle(accent)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Text(percent(context.state)).monospacedDigit()
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(alignment: .leading, spacing: 8) {
            Text(context.state.label).font(.subheadline)
            ProgressView(value: context.state.fraction).tint(accent)
            Text(detail(context.state)).font(.caption).foregroundStyle(.secondary)
          }
        }
      } compactLeading: {
        Image(systemName: "arrow.down.circle").foregroundStyle(accent)
      } compactTrailing: {
        Text(percent(context.state)).font(.caption2).monospacedDigit()
      } minimal: {
        ProgressView(value: context.state.fraction).progressViewStyle(.circular).tint(accent)
      }
      .widgetURL(destination)
      .keylineTint(accent)
    }
  }

  private func percent(_ state: OfflineModelActivityAttributes.ContentState) -> String {
    if state.state == "ready" { return "完成" }
    if state.state == "downloaded" || state.state == "verifying" { return "准备中" }
    if ["waitingWifi", "waitingNetwork", "queued", "retrying", "switching"].contains(state.state) { return "等待" }
    return "\(Int(state.fraction * 100))%"
  }

  private func detail(_ state: OfflineModelActivityAttributes.ContentState) -> String {
    if ["extracting", "checking", "ready"].contains(state.state) { return "在本机准备，无需上传录音" }
    let count = ByteCountFormatter.string(fromByteCount: state.bytes, countStyle: .decimal)
    let total = ByteCountFormatter.string(fromByteCount: state.total, countStyle: .decimal)
    return "\(count) / \(total)"
  }
}
