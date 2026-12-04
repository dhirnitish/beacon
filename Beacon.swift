import AppKit
import CoreBluetooth
import Foundation

final class BeaconAgent: NSObject, CBPeripheralManagerDelegate {
    private var peripheralManager: CBPeripheralManager?
    private let queue = DispatchQueue(label: "com.beacon.ble-keepalive")
    private var timer: DispatchSourceTimer?
    private let intervalSeconds: TimeInterval
    private let pulseDurationSeconds: TimeInterval
    private let dryRun: Bool
    private var pulseCount: Int = 0
    private var screenAsleep = false
    private var systemAsleep = false
    private var screenLocked = false

    // Generic BLE service UUID used solely to trigger bluetoothd's
    // LeBroadcaster::updateAdvertisement cycle (StopAdvertising -> StartAdvertising).
    private let serviceUUID = CBUUID(string: "FFF0")
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private var isPaused: Bool {
        screenAsleep || systemAsleep || screenLocked
    }

    init(interval: TimeInterval, pulseDuration: TimeInterval, dryRun: Bool = false) {
        self.intervalSeconds = max(2.0, interval)
        self.pulseDurationSeconds = min(max(0.2, pulseDuration), 2.0)
        self.dryRun = dryRun
        super.init()
        setbuf(stderr, nil)

        registerPowerAndScreenObservers()

        if dryRun {
            log("Started in DRY-RUN mode (interval=\(self.intervalSeconds)s, pulse=\(self.pulseDurationSeconds)s)")
            queue.async { [weak self] in
                self?.startTimer()
                self?.runPulse()
            }
        } else {
            peripheralManager = CBPeripheralManager(delegate: self, queue: queue)
            log("Started (interval=\(self.intervalSeconds)s, pulse=\(self.pulseDurationSeconds)s, auth=\(CBManager.authorization.rawValue))")
        }
    }

    private func log(_ message: String) {
        fputs("[\(dateFormatter.string(from: Date()))] \(message)\n", stderr)
    }

    private func registerPowerAndScreenObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: nil) { [weak self] _ in
            self?.updatePauseState(reason: "screensDidSleep") { $0.screenAsleep = true }
        }
        wsCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.updatePauseState(reason: "screensDidWake") { $0.screenAsleep = false }
        }
        wsCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            self?.updatePauseState(reason: "willSleep") { $0.systemAsleep = true }
        }
        wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.updatePauseState(reason: "didWake") {
                $0.systemAsleep = false
                $0.screenAsleep = false
            }
        }

        let distCenter = DistributedNotificationCenter.default()
        distCenter.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: nil) { [weak self] _ in
            self?.updatePauseState(reason: "screenLocked") { $0.screenLocked = true }
        }
        distCenter.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: nil) { [weak self] _ in
            self?.updatePauseState(reason: "screenUnlocked") {
                $0.screenLocked = false
                $0.screenAsleep = false
                $0.systemAsleep = false
            }
        }
    }

    private func updatePauseState(reason: String, mutate: @escaping (BeaconAgent) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let wasPaused = self.isPaused
            mutate(self)
            let nowPaused = self.isPaused

            if nowPaused && !wasPaused {
                self.stopTimer()
                if let pm = self.peripheralManager, pm.isAdvertising {
                    pm.stopAdvertising()
                }
                self.log("Paused (\(reason))")
            } else if !nowPaused && wasPaused {
                self.log("Resumed (\(reason))")
                if self.dryRun || self.peripheralManager?.state == .poweredOn {
                    self.startTimer()
                    self.runPulse()
                }
            } else {
                self.log("Power/screen event (\(reason), paused=\(nowPaused))")
            }
        }
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        log("Bluetooth state=\(peripheral.state.rawValue) auth=\(CBManager.authorization.rawValue)")
        if peripheral.state == .poweredOn && !isPaused {
            startTimer()
            runPulse()
        } else {
            stopTimer()
            if peripheral.isAdvertising {
                peripheral.stopAdvertising()
            }
        }
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error = error {
            log("startAdvertising error: \(error.localizedDescription)")
        }
    }

    private func startTimer() {
        stopTimer()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + intervalSeconds, repeating: intervalSeconds)
        source.setEventHandler { [weak self] in
            self?.runPulse()
        }
        source.resume()
        timer = source
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func runPulse() {
        guard !isPaused else { return }
        if dryRun {
            pulseCount += 1
            log("DRY-RUN Pulse #\(pulseCount)")
            return
        }
        guard let pm = peripheralManager, pm.state == .poweredOn else { return }
        pulseCount += 1
        let current = pulseCount

        pm.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [serviceUUID]
        ])

        queue.asyncAfter(deadline: .now() + pulseDurationSeconds) { [weak self] in
            guard let self = self, let pm = self.peripheralManager else { return }
            if pm.isAdvertising {
                pm.stopAdvertising()
            }
            if current <= 5 || current % 100 == 0 {
                self.log("Pulse #\(current) OK (interval=\(self.intervalSeconds)s)")
            }
        }
    }

    func shutdown() {
        queue.sync {
            stopTimer()
            if let pm = peripheralManager, pm.isAdvertising {
                pm.stopAdvertising()
            }
            log("Stopped cleanly after \(pulseCount) pulses")
        }
    }
}

let rawArgs = Array(CommandLine.arguments.dropFirst())
let dryRun = rawArgs.contains("--dry-run")
let numericArgs = rawArgs.filter { !$0.hasPrefix("--") }
let interval = (numericArgs.count > 0 ? Double(numericArgs[0]) : nil) ?? 8.0
let pulse = (numericArgs.count > 1 ? Double(numericArgs[1]) : nil) ?? 0.5

// Initialize headless AppKit application so NSWorkspace sleep/wake notifications fire reliably.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let agent = BeaconAgent(interval: interval, pulseDuration: pulse, dryRun: dryRun)

signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
for sig in [sigTerm, sigInt] {
    sig.setEventHandler {
        agent.shutdown()
        exit(0)
    }
    sig.resume()
}

app.run()
