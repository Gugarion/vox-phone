import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct VoxLinkWidgets: WidgetBundle {
    var body: some Widget { VoiceActivityWidget() }
}

/// The recording and waiting state in the Dynamic Island and on the Lock Screen.
struct VoiceActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceActivityAttributes.self) { context in
            LockScreenVoice(context: context)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PhaseIcon(phase: context.state.phase).font(.title2)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.sessionName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.since, style: .timer).monospacedDigit().frame(width: 52)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(phaseWords(context)).font(.headline).lineLimit(1)
                        Spacer()
                        CancelButton()
                    }
                }
            } compactLeading: {
                PhaseIcon(phase: context.state.phase)
            } compactTrailing: {
                Text(context.attributes.sessionName).lineLimit(1).frame(maxWidth: 72)
            } minimal: {
                PhaseIcon(phase: context.state.phase)
            }
        }
    }
}

private func phaseWords(_ context: ActivityViewContext<VoiceActivityAttributes>) -> String {
    if context.isStale { return "Waiting, open the app" }
    switch context.state.phase {
    case .recording: return "Recording"
    case .sending: return "Sending"
    case .thinking: return "Thinking"
    case .stillWaiting: return "Still waiting"
    case .answering: return "Answering"
    case .nothingHeard: return "Nothing heard"
    case .failed: return context.state.reason ?? "Failed"
    }
}

/// A red dot while recording, a speaker while answering, a warning when it failed, otherwise an hourglass.
private struct PhaseIcon: View {
    let phase: VoiceActivityAttributes.Phase

    var body: some View {
        switch phase {
        case .recording:
            Image(systemName: "circle.fill").foregroundStyle(.red)
        case .sending:
            Image(systemName: "arrow.up.circle").foregroundStyle(.blue)
        case .answering:
            Image(systemName: "speaker.wave.2.fill").foregroundStyle(.green)
        case .nothingHeard, .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        case .thinking, .stillWaiting:
            Image(systemName: "hourglass").foregroundStyle(.orange)
        }
    }
}

private struct CancelButton: View {
    var body: some View {
        Button(intent: CancelIntent()) {
            Label("Cancel", systemImage: "xmark")
        }
        .tint(.gray)
    }
}

private struct LockScreenVoice: View {
    let context: ActivityViewContext<VoiceActivityAttributes>

    var body: some View {
        HStack(spacing: 12) {
            PhaseIcon(phase: context.state.phase).font(.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(phaseWords(context)).font(.headline)
                Text(context.attributes.sessionName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(context.state.since, style: .timer).font(.title3).monospacedDigit().frame(width: 64)
            CancelButton()
        }
        .padding()
    }
}
