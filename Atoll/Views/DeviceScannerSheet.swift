import SwiftUI

struct DeviceScannerSheet: View {
    @Bindable var coordinator: WorkoutSessionCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if coordinator.bluetoothStatus != .poweredOn {
                    Section {
                        Label(coordinator.bluetoothStatus.message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.subheadline)
                    }
                }

                Section {
                    if coordinator.discoveredDevices.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Scanning for Fitbit HR sensor (0x180D)...")
                                    .font(.subheadline.weight(.medium))
                                Text("Enable Share Heart Rate in Google Health.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    } else {
                        ForEach(coordinator.discoveredDevices) { device in
                            Button {
                                coordinator.selectSensor(device)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: device.isLikelyFitbit ? "heart.circle.fill" : "waveform.path.ecg")
                                        .font(.title2)
                                        .foregroundStyle(device.isLikelyFitbit ? Color.teal : Color.secondary)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(device.name)
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            if device.isLikelyFitbit {
                                                Text("FITBIT")
                                                    .font(.caption2.weight(.bold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.teal.opacity(0.2), in: Capsule())
                                                    .foregroundStyle(.teal)
                                            }
                                        }
                                        Text(device.isAlreadyConnectedToSystem ? "Already paired to iPhone" : "Signal \(device.rssi) dBm")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                } header: {
                    Text("Heart Rate Sensors")
                } footer: {
                    Text("Atoll only connects to your Fitbit during active workout sessions and disconnects automatically when you finish.")
                }
            }
            .navigationTitle("Select Fitbit Sensor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        coordinator.startScanning()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Rescan")
                }
            }
            .onAppear {
                coordinator.startScanning()
            }
            .onDisappear {
                coordinator.stopScanning()
            }
        }
    }
}
