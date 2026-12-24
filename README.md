# Beacon

**Fix macOS Universal Control lag, freezes, and random disconnects when sharing a mouse, keyboard, or trackpad between two Macs.**

If you use Apple's built-in **Universal Control** to share a **Logitech MX Master 3 / 3S**, **Apple Magic Keyboard**, or **Apple Magic Trackpad** between two Macs (for example, an iMac and a MacBook Pro, or two MacBook Pros) and your pointer lags, freezes, or both your mouse and keyboard suddenly stop responding on the second Mac (even when your trackpad is wired over USB), Beacon keeps the connection alive automatically.

- **Lightweight native macOS menu bar app** (Universal binary for Apple Silicon & Intel, macOS 13+, zero third-party dependencies, single Swift source file)
- **Keeps 100% native Universal Control** with seamless screen-edge switching, Apple Magic Keyboard sharing, and full multi-finger Magic Trackpad gestures (Mission Control, App Exposé, Space swipes)
- **No need for Logi Options+ Flow** (which cannot move an Apple Magic Keyboard or Magic Trackpad), **no Synergy/Deskflow** (which lose native Mac trackpad gestures and conflict with Logi Options+ buttons), and **no hardware KVM button**
- **Sleep-friendly & lightweight** (~0.1s CPU per 30 minutes), automatically pauses on display sleep, screen lock, and system sleep, and supports one-click **Start at Login**
- **Built-in Diagnostics & Sanitized Debug Reports** right from the menu bar to check for Universal Control drops or export a privacy-safe report for troubleshooting

---

## Download & Easy Install (No Terminal Needed)

> **Important:** Install Beacon on your **Host Mac** (the main Mac your mouse, keyboard, or trackpad are physically paired or plugged into, **not** the secondary Mac where the pointer freezes).

### [Download Beacon.dmg (v2.0.0, macOS 13+ Universal)](https://github.com/dhirnitish/beacon/releases/latest/download/Beacon.dmg)

*(Or browse all builds on the [Releases page](https://github.com/dhirnitish/beacon/releases).)*

1. **Download `Beacon.dmg`** on your **Host Mac** and double-click it to open.
2. Drag **Beacon.app** into your **Applications** folder.
3. Open **Beacon** from **Applications**.
   - **First-launch macOS Gatekeeper notice:** Beacon is a free, open-source app and is not signed with a paid Apple Developer ID certificate, so macOS will show *"Apple could not verify Beacon.app"* on first launch. Click **Done**, open **System Settings -> Privacy & Security**, scroll down to **Security**, and click **Open Anyway** next to Beacon. You only have to do this once. *(If you prefer not to bypass Gatekeeper, you can [build it locally from source](#option-2-build-from-source-terminal) in one command.)*
4. When macOS asks **`"Beacon"` would like to use Bluetooth**, click **Allow**.
5. Click the **Beacon** radio-wave icon in your top menu bar and check **Start at Login** so it starts automatically after restarts.

That's it. You should see **Status: Active · every 8s** in the Beacon menu bar dropdown.

### Uninstall (App Version)
1. Click the Beacon icon in the menu bar, uncheck **Start at Login**, and click **Quit Beacon**.
2. Drag **Beacon.app** from **Applications** to the Trash.

---

## Built-in Diagnostics & Troubleshooting

Click the **Beacon** icon in your menu bar and open **Diagnostics**:

- **Check Universal Control Drops (Last 60m):** Scans macOS system logs on that Mac for the `Device Lost` / `Device Unavailable` (45-second BLE timeout) signature. Run this on your **secondary Mac** to confirm you have this exact bug, or after installing Beacon on your host Mac to verify disconnects are gone.
- **Enable Debug Logging:** Turns on verbose pulse and sleep/wake logging in `~/Library/Logs/beacon.log` (automatically rotated at 2 MB).
- **Export Sanitized Debug Report...:** Saves a plain-text diagnostic report you can attach to a [GitHub Issue](https://github.com/dhirnitish/beacon/issues). It includes Beacon status, macOS version, Mac model identifier, host Bluetooth controller chipset/firmware, Universal Control drop counts/timestamps, and the Beacon log tail. **Personal names, MAC addresses, device UUIDs, connected peripheral lists, and IP addresses are never included.**
- **Pulse Interval:** Defaults to **8 seconds (Recommended)**. You can adjust it between `5s`, `8s`, `12s`, and `18s` directly from the menu bar.

---

## Symptoms This Fixes

You are likely hitting this exact macOS Continuity/Bluetooth bug if:

- Your **Logitech MX Master 3 / 3S**, **Magic Mouse**, **Magic Trackpad**, and/or **Apple Magic Keyboard** randomly freeze or stop working on your second Mac multiple times a day (often every 5 to 15 minutes).
- **Both pointer and keyboard stop working together** on the second Mac, then start working again 15 to 60 seconds later.
- Switching off your Logitech Bluetooth mouse and using a **wired Apple Magic Trackpad plugged in via USB** *still* freezes on the second Mac.
- Changing your Wi-Fi router to 5 GHz channel 149, updating Logi Options+, disconnecting Bluetooth audio, or plugging in a Thunderbolt Bridge cable did **not** stop the dropouts.

---

## Option 2: Build from Source (Terminal)

If you prefer compiling directly from [Beacon.swift](Beacon.swift) (which avoids the Gatekeeper warning and installs a user LaunchAgent):

### 1. Optional: Confirm the bug on your secondary Mac (30 seconds)
```bash
git clone https://github.com/dhirnitish/beacon.git
cd beacon
./diagnose.sh
```
If you see repeating pairs of `UniversalControl ... Device Lost` followed **45 seconds later** by `UniversalControl ... Device Unavailable`, you are hitting this exact BLE `NearbyInfo` dropout.

### 2. Install on your Host Mac
```bash
git clone https://github.com/dhirnitish/beacon.git
cd beacon
chmod +x install.sh uninstall.sh diagnose.sh build-dmg.sh
./install.sh
```

- Click **Allow** when macOS asks for Bluetooth permission.
- Installs `~/Applications/Beacon.app` and a user LaunchAgent (`~/Library/LaunchAgents/com.beacon.ble-keepalive.plist`).
- Optional arguments: `./install.sh 8.0 0.5` (custom interval/pulse) or `./install.sh 8.0 0.5 --headless` (no menu bar icon).
- Print a sanitized report from the terminal anytime: `~/Applications/Beacon.app/Contents/MacOS/Beacon --report`
- Build your own universal `.dmg` locally: `./build-dmg.sh`
- Uninstall the LaunchAgent build: `./uninstall.sh`

---

## Why This Happens (Root Cause)

Universal Control sends cursor/keyboard traffic over peer-to-peer Wi-Fi (AWDL), **but** macOS Continuity uses a separate **Bluetooth Low Energy (BLE) `NearbyInfo` (Type 16)** proximity beacon to decide whether the peer Mac is still nearby.

If the secondary Mac fails to receive a `NearbyInfo` packet from the host Mac for ~30 seconds:
1. `sharingd` / `rapportd` logs `BLE NearbyInfo lost` / `BLE device lost`.
2. **Exactly 45.00 seconds later**, `UniversalControl` marks the host Mac `Device Unavailable`, cancels the virtual keyboard and pointing device services (`no virtual service; dropping events`), and tears down the session, even while the 5 ms AWDL Wi-Fi link is completely healthy and local peripherals are wired over USB.

### What Over-the-Air BLE Captures Showed

Using a raw `CBCentralManager` capture (`AllowDuplicates: true`) on the secondary Mac while Universal Control was dropping on a healthy `-40 dBm` link:

| Device & BLE Advertisement | Packets in 90s | Max Gap | RSSI |
|---|---:|---:|---|
| Nearby Apple Watch `NearbyInfo` (Type 16) | 105 | 7.80 s | -58 to -44 dBm |
| **Host Mac AirPlay + NearbyInfoV2 (Type 9+22)** | **82** | **7.19 s** | **-52 to -36 dBm** |
| Nearby iPhone `NearbyInfo` (Type 16) | 72 | 10.23 s | -58 to -50 dBm |
| **Host Mac Handoff + `NearbyInfo` (Type 12+16)** | **54** *(in 20s)* | **1.78 s** | **-52 to -36 dBm** |
| **Host Mac `NearbyInfo` ALONE (Type 16)** | **21** | **56.44 s** | **-47 to -38 dBm** |

Whenever Handoff (Type 12) went idle on the host Mac, its connectable `NearbyInfo` (Type 16) advertising handle transmitted only **3 to 4 packets (~0.9 seconds)** after `StartAdvertising` and then **went completely silent for 56+ seconds**, even while the exact same Mac's non-connectable AirPlay handle (Type 9+22) kept transmitting nonstop.

### How Beacon Fixes It

In macOS `bluetoothd`, whenever *any* `CBPeripheralManager` session starts or stops advertising, `LeBroadcaster::updateAdvertisement()` cycles `StopAdvertising -> StartAdvertising` across all BLE advertising handles (`handle=0, 2, 3, 4`), kicking the host Mac's `NearbyInfo` (Type 16) handle back onto the air.

Beacon pulses a minimal `CBPeripheralManager` advertisement (generic UUID `0xFFF0`) for **0.5 seconds every 8.0 seconds**, giving the secondary Mac's passive 10% BLE scanner ~9 fresh `NearbyInfo` bursts inside every 75-second timeout window instead of letting the beacon go silent.

### Measured Results & Confirmed Setups

Tested between an M4 iMac (host) and an M5 Pro MacBook Pro (secondary), sharing a Logitech MX Master 3 for Mac, Apple Magic Keyboard, and Apple Magic Trackpad (and also confirmed by community users on M5 MacBook Pro host -> M1 Pro MacBook Pro secondary):

| Phase | Duration | Universal Control Disconnects (`Device Unavailable`) | Rate |
|---|---:|---:|---:|
| **Baseline (no fix)** | 41 min sampled | **8** | **~11.7 / hr** |
| **Beacon (`18.0s` pulse)** | 2 hr 53 min | **3** | **~1.0 / hr** (-91%) |
| **Beacon (`8.0s` pulse)** | 2 hr 40 min | **0** | **0.0 / hr** (-100%) |
| **Follow-up (9 days later)** | 9 days running -> reboot without auto-start | 0 issues for 9 days; drops immediately returned (`6` `Device Lost` + disconnect in 15 min) after rebooting without Beacon; stopped immediately upon restarting Beacon | Confirmed |

---

## FAQ

**Why does macOS say "Apple could not verify Beacon.app"?**  
Apple requires a paid $99/year Apple Developer account to notarize prebuilt `.dmg` apps so Gatekeeper trusts them automatically. Beacon is a free, single-file open-source utility, so you can either click **Open Anyway** in **System Settings -> Privacy & Security** once, inspect [Beacon.swift](Beacon.swift) yourself, or compile it locally with `./install.sh`.

**Does Beacon require `sudo` or disable SIP?**  
No. It runs as a standard unprivileged user app using Apple's public `CoreBluetooth` framework (`CBPeripheralManager`).

**Does Beacon prevent my Mac from going to sleep?**  
No. Beacon holds zero power or sleep assertions and automatically pauses all BLE pulsing whenever your display sleeps, the screen locks, or the Mac enters sleep (`NSWorkspace` + `com.apple.screenIsLocked`). It immediately resumes pulsing the instant you wake or unlock the Mac.

**Why not just use Logi Options+ Flow?**  
Logi Options+ Flow only switches Logitech devices. If you use an **Apple Magic Keyboard** or **Apple Magic Trackpad**, they will not follow your Logitech mouse to the second Mac.

**Why not Deskflow, Synergy, or ShareMouse?**  
Software KVMs over LAN/Thunderbolt cannot reliably pass macOS 3- and 4-finger Magic Trackpad gestures (Mission Control, App Exposé, Space switching) to the remote Mac, and Logi Options+ button remappings can conflict with them (such as the Deskflow double-cursor bug).

**Does this affect Bluetooth audio (AirPods) or battery life?**  
Beacon only advertises a tiny 16-bit UUID packet for 0.5 seconds every 8 seconds and uses ~0.1 seconds of CPU per 30 minutes. In multi-hour dual-Mac captures with AirPods Pro, Magic Keyboard, Magic Trackpad, and MX Master 3 all active, zero local Bluetooth disconnects occurred.

**Does this fix local Bluetooth interference on the host Mac (e.g., mouse stuttering on the host Mac itself)?**  
No. Beacon specifically fixes **Universal Control disconnects** caused by BLE `NearbyInfo` beacon silence between Macs. If your mouse stutters *locally* on the host Mac during Bluetooth calls or near unshielded USB 3 hubs, move USB 3 hubs away from the Mac or use a dedicated Logitech Unifying/Bolt receiver.

---

## License

MIT (see [LICENSE](LICENSE)).
