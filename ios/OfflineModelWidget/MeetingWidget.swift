import ActivityKit
import SwiftUI
import WidgetKit

/// Earlier systems and jobs without a continued processing grant use ActivityKit.
/// A continued processing task already has its own system Live Activity.
struct MeetingWidget: Widget {
  private let mint = Color(red: 0.41, green: 0.87, blue: 0.78)

  var body: some WidgetConfiguration {
    ActivityConfiguration(for: MeetingActivityAttributes.self) { context in
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Label(context.attributes.title, systemImage: "waveform.circle.fill")
          Spacer()
          Text("\(context.state.percent)%").monospacedDigit()
        }
        .font(.headline)
        progress(context)
      }
      .padding(16)
      .activityBackgroundTint(Color(.systemBackground))
      .activitySystemActionForegroundColor(.teal)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label("声笺", systemImage: "waveform").foregroundStyle(mint)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Text("\(context.state.percent)%").monospacedDigit()
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(alignment: .leading, spacing: 8) {
            progress(context)
          }
        }
      } compactLeading: {
        Image(systemName: context.state.paused ? "pause.fill" : "waveform").foregroundStyle(mint)
      } compactTrailing: {
        Text("\(context.state.percent)%").font(.caption2).monospacedDigit()
      } minimal: {
        Text("\(context.state.percent)%")
          .font(.caption2).monospacedDigit().minimumScaleFactor(0.7)
      }
      .keylineTint(mint)
    }
  }

  @ViewBuilder
  private func progress(_ context: ActivityViewContext<MeetingActivityAttributes>) -> some View {
    ProgressView(value: Double(context.state.percent), total: 100).tint(.teal)
    if context.state.paused {
      Text("后台时间已用完，请打开声笺继续").font(.subheadline)
    } else if #available(iOSApplicationExtension 16.2, *), context.isStale {
      Text("进度可能延迟，请打开声笺查看").font(.subheadline).foregroundStyle(.secondary)
    } else {
      Text(context.state.stage).font(.subheadline).lineLimit(2)
    }
  }
}
