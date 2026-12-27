import SwiftUI

struct DeviceScannerSheet: View {
    @Bindable var viewModel: HeartRateMonitorViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if viewModel.bluetoothStatus != .poweredOn {
                    Section {
                        Label(viewModel.bluetoothStatus.message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.subheadline)
                    }
                }

                Section {
                    if viewModel.discoveredDevices.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Scanning for Fitbit Air (BLE 0x180D)...")
                                    .font(.subheadline.weight(.medium))
                                Text("Make sure Share Heart Rate is enabled in Google Health.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    } else {
                        ForEach(viewModel.discoveredDevices) { device in
                            Button {
                                viewModel.connect(to: device)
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
                                        Text(device.isAlreadyConnectedToSystem ? "Already paired to iPhone — tap to stream" : "Signal \(device.rssi) dBm")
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
                }

                Section("Fitbit Air Setup") {
                    setupStep(number: 1, text: "Open the Google Health app on your iPhone 15.")
                    setupStep(number: 2, text: "Tap the Devices icon (top-left) and select your Fitbit Air.")
                    setupStep(number: 3, text: "Open Share heart rate and turn it ON.")
                    setupStep(number: 4, text: "Enable \"Always visible\" so Atoll can reconnect automatically.")
                    setupStep(number: 5, text: "Do not pair via iOS Settings → Bluetooth; select it right here in Atoll.")
                }
            }
            .navigationTitle("Connect Fitbit Air")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        viewModel.startScanning()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Rescan")
                }
            }
            .onAppear {
                viewModel.startScanning()
            }
            .onDisappear {
                viewModel.stopScanning()
            }
        }
    }

    private func setupStep(number: Int, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.black)
                .frame(width: 20, height: 20)
                .background(Color.teal, in: Circle())
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
