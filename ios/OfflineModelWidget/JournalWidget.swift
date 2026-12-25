import ActivityKit
import SwiftUI
import WidgetKit

struct JournalWidget: Widget {
  private typealias Context = ActivityViewContext<JournalActivityAttributes>

  var body: some WidgetConfiguration {
    ActivityConfiguration(for: JournalActivityAttributes.self) { context in
      HStack(spacing: 12) {
        icon(context).font(.title)
        VStack(alignment: .leading, spacing: 4) {
          Text("声笺 · 每日记录").font(.caption).foregroundStyle(.secondary)
          Text(label(context)).font(.headline)
        }
        Spacer(minLength: 0)
        timer(context).font(.title2.weight(.semibold)).frame(width: 112)
      }
      .padding(16)
      .activityBackgroundTint(Color(.systemBackground))
      .widgetURL(JournalActivityAttributes.destination)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          HStack { icon(context); Text(label(context)) }.font(.headline)
        }
        DynamicIslandExpandedRegion(.trailing) {
          timer(context).font(.headline).frame(width: 100)
        }
        DynamicIslandExpandedRegion(.bottom) {
          Text("轻触返回声笺，管理长录音").font(.caption).foregroundStyle(.secondary)
        }
      } compactLeading: {
        icon(context)
      } compactTrailing: {
        timer(context).font(.caption2).frame(width: 52)
      } minimal: {
        icon(context)
      }
      .widgetURL(JournalActivityAttributes.destination)
    }
  }

  private func stale(_ context: Context) -> Bool {
    if #available(iOSApplicationExtension 16.2, *) { return context.isStale }
    return false
  }

  private func label(_ context: Context) -> String {
    if stale(context) { return "请确认录音状态" }
    if context.state.autoResume == true { return "等待自动恢复" }
    return context.state.pausedAt == nil ? "长录音中" : "长录音已暂停"
  }

  private func icon(_ context: Context) -> some View {
    let paused = context.state.pausedAt != nil
    let symbol = context.state.autoResume == true ? "clock.arrow.circlepath" : paused ? "pause.circle.fill" : "waveform"
    return Image(systemName: stale(context) ? "exclamationmark.circle" : symbol)
      .foregroundStyle(stale(context) || paused ? Color.orange : Color.red)
      .accessibilityLabel(label(context))
  }

  @ViewBuilder
  private func timer(_ context: Context) -> some View {
    let state = context.state
    if stale(context) {
      Text("打开查看").font(.caption)
    } else {
      Text(timerInterval: state.start...state.validUntil, pauseTime: state.pausedAt, countsDown: false)
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).multilineTextAlignment(.trailing)
    }
  }
}
