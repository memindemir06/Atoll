import SwiftUI

struct SettingsView: View {
    @Bindable var viewModel: HeartRateMonitorViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Heart Rate Zones") {
                    Stepper(value: $viewModel.maxHeartRate, in: 120...220, step: 1) {
                        HStack {
                            Text("Max Heart Rate")
                            Spacer()
                            Text("\(viewModel.maxHeartRate) BPM")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    ForEach(HeartRateZone.allCases.filter { $0 != .resting }, id: \.self) { zone in
                        HStack {
                            Circle()
                                .fill(zone.tintColor)
                                .frame(width: 10, height: 10)
                            Text(zone.title)
                            Spacer()
                            Text(zoneRangeText(for: zone))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Dynamic Island & Display") {
                    Toggle("Auto-start Dynamic Island on connect", isOn: $viewModel.autoStartDynamicIsland)
                    Toggle("Keep screen awake while streaming", isOn: $viewModel.keepScreenAwake)
                }

                Section("Device") {
                    if let savedName = viewModel.savedDeviceName {
                        HStack {
                            Text("Saved Sensor")
                            Spacer()
                            Text(savedName)
                                .foregroundStyle(.secondary)
                        }
                        Button("Forget Saved Device", role: .destructive) {
                            viewModel.forgetSavedDevice()
                        }
                    } else {
                        Text("No Fitbit Air saved yet")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Testing") {
                    Toggle("Simulator Demo Mode", isOn: Binding(
                        get: { viewModel.isDemoModeActive },
                        set: { _ in viewModel.toggleDemoMode() }
                    ))
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func zoneRangeText(for zone: HeartRateZone) -> String {
        let maxHR = Double(viewModel.maxHeartRate)
        switch zone {
        case .resting:
            return "< \(Int(maxHR * 0.50))"
        case .warmUp:
            return "\(Int(maxHR * 0.50))–\(Int(maxHR * 0.60) - 1) BPM"
        case .fatBurn:
            return "\(Int(maxHR * 0.60))–\(Int(maxHR * 0.70) - 1) BPM"
        case .cardio:
            return "\(Int(maxHR * 0.70))–\(Int(maxHR * 0.80) - 1) BPM"
        case .peak:
            return "\(Int(maxHR * 0.80))–\(Int(maxHR * 0.90) - 1) BPM"
        case .maximum:
            return "\(Int(maxHR * 0.90))+ BPM"
        }
    }
}
