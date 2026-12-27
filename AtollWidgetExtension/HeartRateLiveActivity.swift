import ActivityKit
import SwiftUI
import WidgetKit

struct HeartRateLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HeartRateActivityAttributes.self) { context in
            // Lock Screen & StandBy Live Activity Banner
            LockScreenHeartRateView(context: context)
                .activityBackgroundTint(Color(red: 0.05, green: 0.06, blue: 0.09).opacity(0.92))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "atoll://live"))
        } dynamicIsland: { context in
            let accent = accentColor(for: context.state)

            return DynamicIsland {
                // Expanded Dynamic Island (long-press)
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(context.state.connectionState.statusColor)
                                .frame(width: 7, height: 7)
                            Text(context.attributes.deviceName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        if let battery = context.state.batteryLevel {
                            Label("\(battery)%", systemImage: "battery.75")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Text(context.state.connectionState.statusLabel)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(context.state.zone.title.uppercased())
                            .font(.caption2.weight(.bold))
                            .tracking(0.6)
                            .foregroundStyle(accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.18), in: Capsule())

                        Text(context.attributes.sessionStartDate, style: .timer)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.center) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: leadingSymbol(for: context.state))
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(accent)

                        Text(context.state.formattedBPM)
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(.white)

                        Text("BPM")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        // Zone intensity progress bar
                        GeometryReader { proxy in
                            let fraction = HeartRateZone.intensityFraction(
                                bpm: context.state.bpm,
                                maxHeartRate: context.attributes.maxHeartRate
                            )
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.14))
                                Capsule()
                                    .fill(accent)
                                    .frame(width: max(6, proxy.size.width * fraction))
                            }
                        }
                        .frame(height: 5)
                        .padding(.horizontal, 6)

                        HStack {
                            miniStat(label: "MIN", value: context.state.minBPM)
                            Spacer()
                            miniStat(label: "AVG", value: context.state.averageBPM)
                            Spacer()
                            miniStat(label: "MAX", value: context.state.maxBPM)
                        }
                        .padding(.horizontal, 12)
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: leadingSymbol(for: context.state))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.leading, 2)
            } compactTrailing: {
                Text(context.state.formattedBPM)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(accent)
                    .padding(.trailing, 2)
            } minimal: {
                Text(context.state.formattedBPM)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(accent)
            }
            .widgetURL(URL(string: "atoll://live"))
            .keylineTint(accent)
        }
    }

    // MARK: - Helpers

    private func accentColor(for state: HeartRateActivityAttributes.ContentState) -> Color {
        switch state.connectionState {
        case .connected:
            return state.sensorContactDetected ? state.zone.tintColor : .orange
        case .reconnecting, .signalStale:
            return .orange
        case .disconnected:
            return .gray
        }
    }

    private func leadingSymbol(for state: HeartRateActivityAttributes.ContentState) -> String {
        switch state.connectionState {
        case .connected:
            return state.sensorContactDetected ? "heart.fill" : "heart.slash.fill"
        case .reconnecting, .signalStale:
            return "antenna.radiowaves.left.and.right.slash"
        case .disconnected:
            return "heart"
        }
    }

    private func miniStat(label: String, value: Int) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value > 0 ? "\(value)" : "--")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
        }
    }
}

private struct LockScreenHeartRateView: View {
    let context: ActivityViewContext<HeartRateActivityAttributes>

    private var accent: Color {
        context.state.connectionState == .connected
            ? context.state.zone.tintColor
            : context.state.connectionState.statusColor
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(context.state.connectionState.statusColor)
                        .frame(width: 8, height: 8)
                    Text(context.attributes.deviceName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                }

                Spacer()

                Text(context.state.zone.title.uppercased())
                    .font(.caption2.weight(.bold))
                    .tracking(0.6)
                    .foregroundStyle(accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(accent.opacity(0.18), in: Capsule())

                Text(context.attributes.sessionStartDate, style: .timer)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }

            HStack(alignment: .lastTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "heart.fill")
                        .font(.title3)
                        .foregroundStyle(accent)

                    Text(context.state.formattedBPM)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(.white)

                    Text("BPM")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 14) {
                    lockStat(label: "MIN", value: context.state.minBPM)
                    lockStat(label: "AVG", value: context.state.averageBPM)
                    lockStat(label: "MAX", value: context.state.maxBPM)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func lockStat(label: String, value: Int) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            Text(value > 0 ? "\(value)" : "--")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
        }
    }
}
