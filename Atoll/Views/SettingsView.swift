import SwiftUI

struct SettingsView: View {
    @Bindable var coordinator: WorkoutSessionCoordinator
    @Environment(\.dismiss) private var dismiss

    @State private var hevyAPIKeyInput: String = ""

    var body: some View {
        NavigationStack {
            Form {
                CoachSettings(coordinator: coordinator)
                Section("Strength Defaults") {
                    Picker("Weight Unit", selection: Binding(
                        get: { coordinator.preferences.weightUnit },
                        set: { unit in coordinator.updatePreferences { $0.weightUnit = unit } }
                    )) {
                        Text("kg").tag(WeightUnit.kg)
                        Text("lb").tag(WeightUnit.lb)
                    }
                    .pickerStyle(.segmented)

                    Stepper(
                        "Default Rest: \(coordinator.preferences.defaultRestSeconds)s",
                        value: Binding(
                            get: { coordinator.preferences.defaultRestSeconds },
                            set: { secs in coordinator.updatePreferences { $0.defaultRestSeconds = secs } }
                        ),
                        in: 15...600,
                        step: 15
                    )
                }

                DisclosureGroup("Heart rate zones") {
                    Stepper(
                        value: Binding(
                            get: { coordinator.preferences.hrZones.maxHeartRate },
                            set: { val in
                                coordinator.updatePreferences {
                                    $0.hrZones = HeartRateZoneConfiguration(
                                        maxHeartRate: val,
                                        warmUpMinRatio: $0.hrZones.warmUpMinRatio,
                                        fatBurnMinRatio: $0.hrZones.fatBurnMinRatio,
                                        cardioMinRatio: $0.hrZones.cardioMinRatio,
                                        peakMinRatio: $0.hrZones.peakMinRatio,
                                        maximumMinRatio: $0.hrZones.maximumMinRatio
                                    )
                                }
                            }
                        ),
                        in: 120...220,
                        step: 1
                    ) {
                        HStack {
                            Text("Max Heart Rate")
                            Spacer()
                            Text("\(coordinator.preferences.hrZones.maxHeartRate) BPM")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    zoneRatioStepper("Z2 Fat Burn Min", ratio: coordinator.preferences.hrZones.fatBurnMinRatio) { newVal in
                        coordinator.updatePreferences {
                            $0.hrZones = HeartRateZoneConfiguration(
                                maxHeartRate: $0.hrZones.maxHeartRate,
                                warmUpMinRatio: $0.hrZones.warmUpMinRatio,
                                fatBurnMinRatio: newVal,
                                cardioMinRatio: $0.hrZones.cardioMinRatio,
                                peakMinRatio: $0.hrZones.peakMinRatio,
                                maximumMinRatio: $0.hrZones.maximumMinRatio
                            )
                        }
                    }

                    zoneRatioStepper("Z3 Cardio Min", ratio: coordinator.preferences.hrZones.cardioMinRatio) { newVal in
                        coordinator.updatePreferences {
                            $0.hrZones = HeartRateZoneConfiguration(
                                maxHeartRate: $0.hrZones.maxHeartRate,
                                warmUpMinRatio: $0.hrZones.warmUpMinRatio,
                                fatBurnMinRatio: $0.hrZones.fatBurnMinRatio,
                                cardioMinRatio: newVal,
                                peakMinRatio: $0.hrZones.peakMinRatio,
                                maximumMinRatio: $0.hrZones.maximumMinRatio
                            )
                        }
                    }

                    zoneRatioStepper("Z4 Peak Min", ratio: coordinator.preferences.hrZones.peakMinRatio) { newVal in
                        coordinator.updatePreferences {
                            $0.hrZones = HeartRateZoneConfiguration(
                                maxHeartRate: $0.hrZones.maxHeartRate,
                                warmUpMinRatio: $0.hrZones.warmUpMinRatio,
                                fatBurnMinRatio: $0.hrZones.fatBurnMinRatio,
                                cardioMinRatio: $0.hrZones.cardioMinRatio,
                                peakMinRatio: newVal,
                                maximumMinRatio: $0.hrZones.maximumMinRatio
                            )
                        }
                    }

                    ForEach(HeartRateZone.allCases.filter { $0 != .resting }, id: \.self) { zone in
                        let range = coordinator.preferences.hrZones.bpmRange(for: zone)
                        HStack {
                            Circle()
                                .fill(zone.tintColor)
                                .frame(width: 9, height: 9)
                            Text("\(zone.shortLabel) · \(zone.title)")
                            Spacer()
                            Text("\(range.lowerBound)–\(range.upperBound) BPM")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Sensor & Display") {
                    if let savedName = coordinator.savedSensorName {
                        HStack {
                            Text("Saved Fitbit")
                            Spacer()
                            Text(savedName)
                                .foregroundStyle(.secondary)
                        }
                        Button("Forget Saved Device", role: .destructive) {
                            coordinator.forgetSavedSensor()
                        }
                    } else {
                        Text("No Fitbit paired yet")
                            .foregroundStyle(.secondary)
                    }

                    Toggle("Keep screen awake during workout", isOn: Binding(
                        get: { coordinator.preferences.keepScreenAwake },
                        set: { val in coordinator.updatePreferences { $0.keepScreenAwake = val } }
                    ))

                    #if targetEnvironment(simulator)
                    Toggle("Simulator Demo HR Stream", isOn: Binding(
                        get: { coordinator.isDemoModeEnabled },
                        set: { coordinator.setDemoMode($0) }
                    ))
                    #endif
                }

                DisclosureGroup("Optional Hevy sync") {
                Section {
                    SecureField("Hevy Pro API Key", text: $hevyAPIKeyInput)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    Button("Save Key & Sync Routines") {
                        coordinator.saveHevyAPIKey(hevyAPIKeyInput)
                        Task { await coordinator.refreshHevyLibrary() }
                    }
                    .disabled(hevyAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !coordinator.isHevyConfigured)

                    if coordinator.isHevyConfigured {
                        HStack {
                            Text("Cached Library")
                            Spacer()
                            Text("\(coordinator.cachedRoutines.count) routines · \(coordinator.cachedTemplates.count) exercises")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Hevy Integration")
                } footer: {
                    Text("Stored securely in iOS Keychain. Generate your API key in Hevy web settings.")
                }

                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                hevyAPIKeyInput = coordinator.currentHevyAPIKey()
            }
        }
    }

    private func zoneRatioStepper(_ title: String, ratio: Double, onChange: @escaping (Double) -> Void) -> some View {
        Stepper(
            "\(title): \(Int((ratio * 100).rounded()))%",
            value: Binding(
                get: { Int((ratio * 100).rounded()) },
                set: { onChange(Double($0) / 100.0) }
            ),
            in: 45...95,
            step: 5
        )
        .font(.subheadline)
    }
}
