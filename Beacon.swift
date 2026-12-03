import Foundation
import CoreBluetooth

final class BeaconAgent: NSObject, CBPeripheralManagerDelegate {
    private var peripheralManager: CBPeripheralManager!
    private let queue = DispatchQueue(label: "com.beacon.ble-keepalive")
    private var timer: DispatchSourceTimer?
    private let intervalSeconds: TimeInterval
    private let pulseDurationSeconds: TimeInterval
    private var pulseCount: Int = 0
    // Standard generic BLE service UUID used solely to trigger bluetoothd's
    // LeBroadcaster::updateAdvertisement cycle (StopAdvertising -> StartAdvertising).
    private let serviceUUID = CBUUID(string: "FFF0")
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    init(interval: TimeInterval, pulseDuration: TimeInterval) {
        self.intervalSeconds = max(2.0, interval)
        self.pulseDurationSeconds = min(max(0.2, pulseDuration), 2.0)
        super.init()
        setbuf(stderr, nil)
        peripheralManager = CBPeripheralManager(delegate: self, queue: queue)
        log("Started (interval=\(self.intervalSeconds)s, pulse=\(self.pulseDurationSeconds)s, auth=\(CBManager.authorization.rawValue))")
    }

    private func log(_ message: String) {
        fputs("[\(dateFormatter.string(from: Date()))] \(message)\n", stderr)
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        log("Bluetooth state=\(peripheral.state.rawValue) auth=\(CBManager.authorization.rawValue)")
        if peripheral.state == .poweredOn {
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
        guard peripheralManager.state == .poweredOn else { return }
        pulseCount += 1
        let current = pulseCount

        peripheralManager.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [serviceUUID]
        ])

        queue.asyncAfter(deadline: .now() + pulseDurationSeconds) { [weak self] in
            guard let self = self else { return }
            if self.peripheralManager.isAdvertising {
                self.peripheralManager.stopAdvertising()
            }
            if current <= 5 || current % 100 == 0 {
                self.log("Pulse #\(current) OK (interval=\(self.intervalSeconds)s)")
            }
        }
    }

    func shutdown() {
        stopTimer()
        if peripheralManager.isAdvertising {
            peripheralManager.stopAdvertising()
        }
        log("Stopped cleanly after \(pulseCount) pulses")
    }
}

let args = CommandLine.arguments
let interval = (args.count > 1 ? Double(args[1]) : nil) ?? 8.0
let pulse = (args.count > 2 ? Double(args[2]) : nil) ?? 0.5

let agent = BeaconAgent(interval: interval, pulseDuration: pulse)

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

RunLoop.main.run()
