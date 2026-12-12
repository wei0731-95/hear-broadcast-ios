// Live Activity：接收中在動態島與鎖定畫面顯示最新一則字幕；緊急廣播改成紅色。

import ActivityKit
import SwiftUI
import WidgetKit

@main
struct HearBroadcastWidgetBundle: WidgetBundle {
    var body: some Widget {
        BroadcastLiveActivity()
    }
}

private let navy = Color(red: 0.12, green: 0.30, blue: 0.60)

struct BroadcastLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BroadcastActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .activityBackgroundTint(context.state.emergency ? .red : navy)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        Text(s.platformLabel.isEmpty ? String(localized: "接收中") : s.platformLabel)
                    } icon: {
                        Image(systemName: s.emergency ? "exclamationmark.triangle.fill" : "ear.and.waveform")
                    }
                    .font(.caption.bold())
                    .foregroundStyle(s.emergency ? .red : .yellow)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let t = s.receivedAt {
                        Text(t, format: .dateTime.hour().minute()).font(.caption.monospacedDigit())
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(s.text.isEmpty ? String(localized: "等待廣播中…") : s.text)
                        .font(.body.bold())
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: s.emergency ? "exclamationmark.triangle.fill" : "ear.and.waveform")
                    .foregroundStyle(s.emergency ? .red : .yellow)
            } compactTrailing: {
                if s.emergency {
                    Text("緊急").font(.caption2.bold()).foregroundStyle(.red)
                } else if let p = s.platform {
                    Text(p == 0 ? String(localized: "全站") : "\(p)")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(.yellow)
                } else {
                    Image(systemName: "waveform").foregroundStyle(.green)
                }
            } minimal: {
                Image(systemName: s.emergency ? "exclamationmark.triangle.fill" : "ear.and.waveform")
                    .foregroundStyle(s.emergency ? .red : .yellow)
            }
            .keylineTint(s.emergency ? .red : .yellow)
        }
    }
}

private struct LockScreenView: View {
    let state: BroadcastActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: state.emergency ? "exclamationmark.triangle.fill" : "ear.and.waveform")
                Text(state.platformLabel.isEmpty ? String(localized: "聽見廣播・接收中") : state.platformLabel)
                    .font(.subheadline.bold())
                Spacer()
                if let t = state.receivedAt {
                    Text(t, format: .dateTime.hour().minute()).font(.subheadline.monospacedDigit())
                }
            }
            .foregroundStyle(state.emergency ? .white : .yellow)
            Text(state.text.isEmpty ? String(localized: "等待廣播中…") : state.text)
                .font(.title3.bold())
                .lineLimit(3)
                .foregroundStyle(.white)
            Text(state.status)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
        }
        .padding()
    }
}
