# Beacon

**Fix macOS Universal Control lag, freezes, and random disconnects when sharing a mouse, keyboard, or trackpad between two Macs.**

If you use Apple’s built-in **Universal Control** to share a **Logitech MX Master 3 / 3S**, **Apple Magic Keyboard**, or **Apple Magic Trackpad** between two Macs (for example, an iMac and a MacBook Pro) and your pointer lags, freezes, or both your mouse and keyboard suddenly stop responding on the second Mac — **even when your trackpad is wired over USB** — Beacon keeps the connection alive automatically.

- **Single ~100-line native Swift utility** (zero third-party dependencies, builds locally with `swiftc`)
- **Keeps 100% native Universal Control** — seamless screen-edge switching, Apple Magic Keyboard sharing, and full multi-finger Magic Trackpad gestures (Mission Control, App Exposé, Space swipes)
- **No need for Logi Options+ Flow** (which cannot move an Apple Magic Keyboard or Magic Trackpad), **no Synergy/Deskflow** (which lose native Mac trackpad gestures and conflict with Logi Options+ buttons), and **no hardware KVM button**
- **Runs silently in the background** as a lightweight user LaunchAgent (~0.1s CPU per 30 minutes), automatically pauses on display sleep / screen lock / system sleep, and restarts automatically after reboots

---

## Symptoms This Fixes

You are likely hitting this exact macOS Continuity/Bluetooth bug if:

- Your **Logitech MX Master 3 / 3S**, **Magic Mouse**, **Magic Trackpad**, and/or **Apple Magic Keyboard** randomly freeze or stop working on your second Mac multiple times a day (often every 5–15 minutes).
- **Both pointer and keyboard stop working together** on the second Mac, then start working again 15–60 seconds later.
- Switching off your Logitech Bluetooth mouse and using a **wired Apple Magic Trackpad plugged in via USB** *still* freezes on the second Mac.
- Changing your Wi-Fi router to 5 GHz channel 149, updating Logi Options+, disconnecting Bluetooth audio, or plugging in a Thunderbolt Bridge cable did **not** stop the dropouts.

---

## Step 1: Confirm You Have This Bug (30 Seconds)

Run the read-only diagnostic script on your **secondary Mac** (the Mac where the shared mouse and keyboard freeze):

```bash
git clone https://github.com/dhirnitish/beacon.git
cd beacon
./diagnose.sh
```

If you see repeating pairs of:
- `UniversalControl ... Device Lost` (or `rapportd ... BLE device lost`)
- followed **exactly 45 seconds later** by `UniversalControl ... Device Unavailable` / `Disconnected` / `no virtual service; dropping events`

then you are hitting the exact BLE `NearbyInfo` beacon dropout that **Beacon** fixes.

---

## Step 2: Install on the **Host** Mac

> **Important:** Install Beacon on the **host/primary Mac** (the Mac your mouse, keyboard, and trackpad are physically paired/plugged into — *not* the secondary Mac that loses control).

```bash
git clone https://github.com/dhirnitish/beacon.git
cd beacon
chmod +x install.sh uninstall.sh diagnose.sh
./install.sh
```

1. On first launch, macOS will ask: **`"Beacon"` would like to use Bluetooth** — click **Allow**.
2. Beacon compiles cleanly to `~/Applications/Beacon.app` and installs a user LaunchAgent at `~/Library/LaunchAgents/com.beacon.ble-keepalive.plist` (`RunAtLoad` + `KeepAlive`), so it starts automatically after every reboot.
3. Verify it is pulsing:
   ```bash
   cat ~/Library/Logs/beacon.log
   ```
   You should see:
   ```text
   [YYYY-MM-DD HH:MM:SS] Bluetooth state=5 auth=3
   [YYYY-MM-DD HH:MM:SS] Pulse #1 OK (interval=8.0s)
   ```

### Tuning the Pulse Interval (Optional)

By default, Beacon triggers a **0.5-second** BLE advertisement pulse every **8.0 seconds** (`./install.sh 8.0 0.5`). You can customize the interval and duration at install time:

```bash
./install.sh 10.0 0.5
```

### Uninstall

```bash
./uninstall.sh
```

This cleanly stops the LaunchAgent and removes `~/Library/LaunchAgents/com.beacon.ble-keepalive.plist`, `~/Applications/Beacon.app`, and `~/Library/Logs/beacon.log`.

---

## Why This Happens (Root Cause)

Universal Control sends cursor/keyboard traffic over peer-to-peer Wi-Fi (AWDL), **but** macOS Continuity uses a separate **Bluetooth Low Energy (BLE) `NearbyInfo` (Type 16)** proximity beacon to decide whether the peer Mac is still nearby.

If the secondary Mac fails to receive a `NearbyInfo` packet from the host Mac for ~30 seconds:
1. `sharingd` / `rapportd` logs `BLE NearbyInfo lost` / `BLE device lost`.
2. **Exactly 45.00 seconds later**, `UniversalControl` marks the host Mac `Device Unavailable`, cancels the virtual keyboard and pointing device services (`no virtual service; dropping events`), and tears down the session — even while the 5 ms AWDL Wi-Fi link is completely healthy and local peripherals are wired over USB.

### What Over-the-Air BLE Captures Showed

Using a raw `CBCentralManager` capture (`AllowDuplicates: true`) on the secondary Mac while Universal Control was dropping on a healthy `-40 dBm` link:

| Device & BLE Advertisement | Packets in 90s | Max Gap | RSSI |
|---|---:|---:|---|
| Nearby Apple Watch `NearbyInfo` (Type 16) | 105 | 7.80 s | -58 to -44 dBm |
| **Host Mac AirPlay + NearbyInfoV2 (Type 9+22)** | **82** | **7.19 s** | **-52 to -36 dBm** |
| Nearby iPhone `NearbyInfo` (Type 16) | 72 | 10.23 s | -58 to -50 dBm |
| **Host Mac Handoff + `NearbyInfo` (Type 12+16)** | **54** *(in 20s)* | **1.78 s** | **-52 to -36 dBm** |
| **Host Mac `NearbyInfo` ALONE (Type 16)** | **21** | **56.44 s** | **-47 to -38 dBm** |

Whenever Handoff (Type 12) went idle on the host Mac, its connectable `NearbyInfo` (Type 16) advertising handle transmitted only **3–4 packets (~0.9 seconds)** after `StartAdvertising` and then **went completely silent for 56+ seconds**, even while the exact same Mac’s non-connectable AirPlay handle (Type 9+22) kept transmitting nonstop.

### How Beacon Fixes It

In macOS `bluetoothd`, whenever *any* `CBPeripheralManager` session starts or stops advertising, `LeBroadcaster::updateAdvertisement()` cycles `StopAdvertising` → `StartAdvertising` across all BLE advertising handles (`handle=0, 2, 3, 4`), kicking the host Mac’s `NearbyInfo` (Type 16) handle back onto the air.

Beacon pulses a minimal `CBPeripheralManager` advertisement (generic UUID `0xFFF0`) for **0.5 seconds every 8.0 seconds**, giving the secondary Mac’s passive 10% BLE scanner ~9 fresh `NearbyInfo` bursts inside every 75-second timeout window instead of letting the beacon go silent.

### Measured Results (Real Multi-Day Test)

Tested between an M4 iMac (host) and an M5 Pro MacBook Pro (secondary), both on macOS 27.2.1, sharing a Logitech MX Master 3 for Mac, Apple Magic Keyboard, and Apple Magic Trackpad:

| Phase | Duration | Universal Control Disconnects (`Device Unavailable`) | Rate |
|---|---:|---:|---:|
| **Baseline (no fix)** | 41 min sampled | **8** | **~11.7 / hr** |
| **Beacon (`18.0s` pulse)** | 2 hr 53 min | **3** | **~1.0 / hr** (−91%) |
| **Beacon (`8.0s` pulse)** | 2 hr 40 min | **0** | **0.0 / hr** (−100%) |
| **Follow-up (9 days later)** | 9 days running → reboot without LaunchAgent | 0 issues for 9 days; drops immediately returned (`6` `Device Lost` + disconnect in 15 min) after rebooting without Beacon; stopped immediately upon restarting Beacon | Confirmed |

---

## FAQ

**Does Beacon require `sudo` or disable SIP?**  
No. It runs as a standard unprivileged user LaunchAgent using Apple’s public `CoreBluetooth` framework (`CBPeripheralManager`).

**Why not just use Logi Options+ Flow?**  
Logi Options+ Flow only switches Logitech devices — if you use an **Apple Magic Keyboard** or **Apple Magic Trackpad**, they will not follow your Logitech mouse to the second Mac.

**Why not Deskflow, Synergy, or ShareMouse?**  
Software KVMs over LAN/Thunderbolt cannot reliably pass macOS 3- and 4-finger Magic Trackpad gestures (Mission Control, App Exposé, Space switching) to the remote Mac, and Logi Options+ button remappings can conflict with them (such as the Deskflow double-cursor bug).

**Does Beacon prevent my Mac from going to sleep?**  
No. Beacon holds zero power or sleep assertions, runs as a `Background` LaunchAgent, and automatically pauses all BLE pulsing whenever your display sleeps, the screen locks, or the Mac enters sleep (`NSWorkspace` + `com.apple.screenIsLocked`). It immediately resumes pulsing the instant you wake or unlock the Mac.

**Does this affect Bluetooth audio (AirPods) or battery life?**  
Beacon only advertises a tiny 16-bit UUID packet for 0.5 seconds every 8 seconds and uses ~0.1 seconds of CPU per 30 minutes. In multi-hour dual-Mac captures with AirPods Pro, Magic Keyboard, Magic Trackpad, and MX Master 3 all active, zero local Bluetooth disconnects occurred.

**Does this fix local Bluetooth interference on the host Mac (e.g., mouse stuttering on the host Mac itself)?**  
No — Beacon specifically fixes **Universal Control disconnects** caused by BLE `NearbyInfo` beacon silence between Macs. If your mouse stutters *locally* on the host Mac during Bluetooth calls or near unshielded USB 3 hubs, move USB 3 hubs away from the Mac or use a dedicated Logitech Unifying/Bolt receiver.

---

## License

MIT — see [LICENSE](LICENSE).
