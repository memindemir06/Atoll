# Atoll

**Live Fitbit Air heart rate on your iPhone 15 Dynamic Island.**

Atoll is a native iOS app built with **SwiftUI**, **CoreBluetooth**, and **ActivityKit** that connects directly to a **Google Fitbit Air** over Bluetooth Low Energy using the standard Heart Rate Profile (`0x180D` / `0x2A37`) and pins your live BPM, heart rate zone, and session stats to the **Dynamic Island** and **Lock Screen**.

---

## Highlights

- **Dynamic Island & Lock Screen Live Activity**
  - **Compact Leading:** Zone-tinted heart or connection-status icon.
  - **Compact Trailing:** Monospaced live BPM with smooth numeric transitions (`contentTransition(.numericText())`).
  - **Minimal:** Compact BPM readout when sharing the Dynamic Island with another app.
  - **Expanded (Long-Press):** Device name, connection status, battery %, HR zone badge, large BPM readout, max-HR intensity bar, Min / Avg / Max stats, and a native auto-ticking session timer.
  - **Lock Screen & StandBy:** High-contrast dark banner matching the Dynamic Island aesthetic.
- **Direct BLE Streaming & Background Reliability**
  - Uses standard Bluetooth SIG **Heart Rate Service (`0x180D`)** and **Heart Rate Measurement (`0x2A37`)** plus optional **Battery Service (`0x180F` / `0x2A19`)**.
  - Enables `UIBackgroundModes: bluetooth-central` and CoreBluetooth State Preservation & Restoration (`CBCentralManagerOptionRestoreIdentifierKey`).
  - Calls `retrieveConnectedPeripherals(withServices: [0x180D])` on scan so it immediately finds your Fitbit Air even while it is already paired to your iPhone via Google Health.
  - Automatic background reconnect on range drops and a **5-second stale-signal watchdog** so the island never shows a frozen BPM.
- **Smart ActivityKit Throttling**
  - Deduplicates unchanged BPM values and paces routine updates to **1 Hz**, while pushing **heart rate zone changes** and **connection transitions immediately** (`NSSupportsLiveActivitiesFrequentUpdates = true`).
- **Built-in Demo Mode**
  - Simulate a live workout heart rate curve right from the dashboard to preview the Dynamic Island on an iPhone 15 Simulator or without wearing your Fitbit Air.
- **Pure-Swift Tested Core (`AtollCore`)**
  - The BLE binary packet parser, zone classifier, session tracker, and ActivityKit throttler live in a standalone Swift Package with unit tests.

---

## Architecture

```text
Atoll/
├── Atoll.xcodeproj/               # Xcode 15/16+ project (iOS 17.0+)
│   └── xcshareddata/xcschemes/    # Shared Atoll scheme
├── project.yml                    # Optional XcodeGen spec
├── AtollCore/                     # Standalone Swift Package (unit-tested)
│   ├── Sources/AtollCore/
│   │   ├── FitbitBLEConstants.swift
│   │   ├── HeartRateMeasurement.swift   # Spec-compliant 0x2A37 parser
│   │   ├── HeartRateZone.swift          # 5-zone classifier & intensity helper
│   │   ├── HeartRateSessionTracker.swift# Min/Avg/Max, ring buffer, stale check
│   │   └── LiveActivityThrottler.swift  # 1 Hz ActivityKit update gatekeeper
│   └── Tests/AtollCoreTests/
├── Shared/                        # Shared across App & Widget Extension
│   ├── HeartRateActivityAttributes.swift
│   └── HeartRateZone+Color.swift
├── Atoll/                         # Main iOS App target
│   ├── AtollApp.swift
│   ├── Bluetooth/FitbitHeartRateManager.swift
│   ├── LiveActivity/HeartRateLiveActivityManager.swift
│   ├── ViewModels/HeartRateMonitorViewModel.swift
│   ├── Views/
│   │   ├── DashboardView.swift
│   │   ├── DeviceScannerSheet.swift
│   │   └── SettingsView.swift
│   ├── Assets.xcassets/
│   └── Info.plist
└── AtollWidgetExtension/          # WidgetKit / ActivityKit extension target
    ├── AtollWidgetBundle.swift
    ├── HeartRateLiveActivity.swift
    └── Info.plist
```

### Data Flow

```mermaid
flowchart LR
    A[Fitbit Air<br/>BLE 0x180D / 0x2A37] -->|GATT Notify| B[FitbitHeartRateManager<br/>CoreBluetooth Central]
    B -->|Decoded BPM & Contact| C[HeartRateSessionTracker<br/>AtollCore]
    C --> D[HeartRateMonitorViewModel]
    D -->|SwiftUI| E[Dashboard & Sparkline]
    D -->|1 Hz Throttler| F[HeartRateLiveActivityManager<br/>ActivityKit]
    F --> G[Dynamic Island &<br/>Lock Screen]
```

---

## Requirements

- **iPhone 15** (or any iPhone with Dynamic Island / iOS 17.0+)
- **Google Fitbit Air** (or any standard BLE Heart Rate monitor supporting `0x180D` / `0x2A37`)
- **Xcode 15 or 16+** on macOS (to sign and install onto a physical iPhone)

---

## Setup

### 1. Enable Heart Rate Sharing on Your Fitbit Air

By default, the Fitbit Air does not openly broadcast its heart rate over BLE. Enable broadcasting first:

1. Open the **Google Health** app on your iPhone.
2. Tap the **Devices** icon (top-left) and select your **Fitbit Air**.
3. Open **Share heart rate** and toggle it **ON**.
4. Enable **Always visible** so Atoll can reconnect automatically after workouts or range drops.
5. **Important:** Do **not** pair your Fitbit Air inside *iOS Settings → Bluetooth*. Scan and select it directly inside Atoll.

### 2. Build & Run in Xcode

1. Clone this repository and open `Atoll.xcodeproj` in Xcode:
   ```bash
   git clone https://github.com/<your-username>/Atoll.git
   cd Atoll
   open Atoll.xcodeproj
   ```
2. Select the **Atoll** project in the left navigator. Under **Signing & Capabilities**, configure **both** targets (`Atoll` and `AtollWidgetExtension`):
   - Select your **Apple ID / Personal Team**.
   - Update the **Bundle Identifier** if needed (keep the extension prefixed with the app ID, e.g., `com.yourname.atoll` and `com.yourname.atoll.widget`).
3. Connect your **iPhone 15**, select it as the run destination, and press **Cmd + R**.
4. Grant **Bluetooth** and **Live Activities** permissions when prompted.
5. Tap **Scan for Fitbit Air**, select your band, and your active heart rate will appear on the Dynamic Island.

> **No band handy?** Tap **Preview Dynamic Island (Demo Mode)** on the dashboard to simulate a live workout stream.

---

## Testing

The core BLE packet parser, zone classification, session tracking, and Live Activity throttling logic can be tested directly with Swift Package Manager:

```bash
swift test --package-path AtollCore
```

---

## Troubleshooting

- **Fitbit Air doesn't appear in the scanner:** Confirm **Share heart rate** is turned **ON** in Google Health and that the Google Health app has recently synced. Toggle it off and back on if needed.
- **Disconnects after a workout:** Enable **Always visible** in the Fitbit Air's heart rate sharing settings in Google Health.
- **Dynamic Island doesn't appear:** Check *iOS Settings → Atoll → Live Activities* and ensure Live Activities are enabled. Also confirm you aren't in Low Power Mode with background activity restricted.

---

## License

This project is licensed under the [MIT License](LICENSE).
