import SwiftUI

struct DashboardView: View {
    @Bindable var viewModel: HeartRateMonitorViewModel
    @State private var showingScanner = false
    @State private var showingSettings = false
    @State private var pulseScale: CGFloat = 1.0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    statusBanner
                    heartRateHeroCard
                    dynamicIslandControlCard
                    sessionStatsRow
                    sparklineCard
                    quickActionsSection
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Color(red: 0.04, green: 0.05, blue: 0.07).ignoresSafeArea())
            .navigationTitle("Atoll")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingScanner = true
                    } label: {
                        Label("Connect", systemImage: "dot.radiowaves.left.and.right")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $showingScanner) {
                DeviceScannerSheet(viewModel: viewModel)
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView(viewModel: viewModel)
            }
            .alert(
                "Atoll",
                isPresented: Binding(
                    get: { viewModel.alertMessage != nil },
                    set: { if !$0 { viewModel.alertMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) { viewModel.alertMessage = nil }
            } message: {
                Text(viewModel.alertMessage ?? "")
            }
        }
    }

    // MARK: - Subviews

    private var statusBanner: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(viewModel.connectionState.statusColor)
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.connectedDeviceName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(statusSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let battery = viewModel.batteryLevel {
                HStack(spacing: 4) {
                    Image(systemName: batteryIcon(for: battery))
                        .font(.caption)
                    Text("\(battery)%")
                        .font(.caption.monospacedDigit().weight(.medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.08), in: Capsule())
            }

            Button(viewModel.connectionState == .disconnected ? "Pair" : "Switch") {
                showingScanner = true
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .tint(viewModel.currentZone.tintColor)
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var heartRateHeroCard: some View {
        VStack(spacing: 16) {
            HStack {
                Label(viewModel.currentZone.title.uppercased(), systemImage: viewModel.currentZone.symbolName)
                    .font(.caption.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(viewModel.currentZone.tintColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(viewModel.currentZone.tintColor.opacity(0.16), in: Capsule())

                Spacer()

                if viewModel.connectionState == .connected || viewModel.isDemoModeActive {
                    Text(viewModel.snapshot.sessionStartDate, style: .timer)
                        .font(.subheadline.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(viewModel.currentZone.tintColor)
                    .scaleEffect(pulseScale)
                    .onChange(of: viewModel.snapshot.lastSampleDate) { _, _ in
                        guard viewModel.snapshot.currentBPM > 0 else { return }
                        withAnimation(.easeOut(duration: 0.14)) {
                            pulseScale = 1.18
                        }
                        withAnimation(.easeIn(duration: 0.24).delay(0.14)) {
                            pulseScale = 1.0
                        }
                    }

                Text(viewModel.snapshot.currentBPM > 0 ? "\(viewModel.snapshot.currentBPM)" : "--")
                    .font(.system(size: 76, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.white)

                Text("BPM")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)

            // Intensity bar relative to max heart rate
            VStack(spacing: 6) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.1))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [viewModel.currentZone.tintColor.opacity(0.75), viewModel.currentZone.tintColor],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(8, proxy.size.width * viewModel.intensityFraction))
                            .animation(.easeInOut(duration: 0.35), value: viewModel.intensityFraction)
                    }
                }
                .frame(height: 8)

                HStack {
                    Text("\(Int((viewModel.intensityFraction * 100).rounded()))% of Max HR")
                    Spacer()
                    Text("Max \(viewModel.maxHeartRate) BPM")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            if viewModel.snapshot.sensorContact == .notDetected {
                Label("Sensor contact lost — tighten your Fitbit Air band", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(viewModel.currentZone.tintColor.opacity(0.28), lineWidth: 1)
                )
        )
    }

    private var dynamicIslandControlCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Capsule()
                    .fill(Color.black)
                    .frame(width: 64, height: 24)
                    .overlay(
                        HStack(spacing: 5) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(viewModel.isDynamicIslandActive ? viewModel.currentZone.tintColor : .gray)
                            Text(viewModel.snapshot.currentBPM > 0 ? "\(viewModel.snapshot.currentBPM)" : "--")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                        }
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    )
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Dynamic Island")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(viewModel.isDynamicIslandActive ? "Showing live HR on Dynamic Island & Lock Screen" : "Pin live heart rate to Dynamic Island")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                viewModel.toggleDynamicIsland()
            } label: {
                Text(viewModel.isDynamicIslandActive ? "Stop" : "Start")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(viewModel.isDynamicIslandActive ? .red : viewModel.currentZone.tintColor)
        }
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var sessionStatsRow: some View {
        HStack(spacing: 12) {
            statTile(title: "MIN", value: viewModel.snapshot.minBPM, tint: .cyan)
            statTile(title: "AVG", value: viewModel.snapshot.averageBPM, tint: .white)
            statTile(title: "MAX", value: viewModel.snapshot.maxBPM, tint: .orange)
        }
    }

    private func statTile(title: String, value: Int, tint: Color) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            Text(value > 0 ? "\(value)" : "--")
                .font(.title2.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var sparklineCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Live Trend")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                if viewModel.snapshot.sampleCount > 0 {
                    Button("Reset") {
                        viewModel.resetSessionStats()
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }
            }

            HeartRateSparkline(
                samples: viewModel.snapshot.history,
                tint: viewModel.currentZone.tintColor
            )
            .frame(height: 88)
        }
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var quickActionsSection: some View {
        VStack(spacing: 10) {
            if viewModel.connectionState == .disconnected && !viewModel.isDemoModeActive {
                Button {
                    showingScanner = true
                } label: {
                    Label("Scan for Fitbit Air", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.25, green: 0.78, blue: 0.65))
            } else {
                Button(role: .destructive) {
                    viewModel.disconnect()
                } label: {
                    Label(viewModel.isDemoModeActive ? "Stop Demo Mode" : "Disconnect Fitbit Air", systemImage: "xmark.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
            }

            if viewModel.connectionState == .disconnected {
                Button {
                    viewModel.toggleDemoMode()
                } label: {
                    Label("Preview Dynamic Island (Demo Mode)", systemImage: "play.circle")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(.secondary)
            }
        }
    }

    // MARK: - Helpers

    private var statusSubtitle: String {
        if viewModel.isDemoModeActive {
            return "Simulated live stream active"
        }
        if viewModel.bluetoothStatus != .poweredOn && viewModel.bluetoothStatus != .unknown {
            return viewModel.bluetoothStatus.message
        }
        return viewModel.connectionState.statusLabel
    }

    private func batteryIcon(for level: Int) -> String {
        switch level {
        case 76...100: return "battery.100"
        case 51...75: return "battery.75"
        case 26...50: return "battery.50"
        case 11...25: return "battery.25"
        default: return "battery.0"
        }
    }
}

/// Lightweight Canvas sparkline for the recent heart rate samples.
private struct HeartRateSparkline: View {
    let samples: [HeartRateSample]
    let tint: Color

    var body: some View {
        if samples.count < 2 {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.03))
                Text("Waiting for heart rate packets...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Canvas { context, size in
                let bpms = samples.map(\.bpm)
                let minVal = Double((bpms.min() ?? 60) - 5)
                let maxVal = Double((bpms.max() ?? 160) + 5)
                let span = max(10.0, maxVal - minVal)

                var linePath = Path()
                var fillPath = Path()

                for (idx, sample) in samples.enumerated() {
                    let x = size.width * (Double(idx) / Double(samples.count - 1))
                    let normalizedY = (Double(sample.bpm) - minVal) / span
                    let y = size.height * (1.0 - normalizedY)
                    let point = CGPoint(x: x, y: y)

                    if idx == 0 {
                        linePath.move(to: point)
                        fillPath.move(to: CGPoint(x: x, y: size.height))
                        fillPath.addLine(to: point)
                    } else {
                        linePath.addLine(to: point)
                        fillPath.addLine(to: point)
                    }
                }

                fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
                fillPath.closeSubpath()

                context.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [tint.opacity(0.28), tint.opacity(0.0)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )

                context.stroke(
                    linePath,
                    with: .color(tint),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}
