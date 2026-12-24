import AppKit
import CoreBluetooth
import Foundation
import ServiceManagement

private let appVersion = "2.0.0"
private let repoURL = URL(string: "https://github.com/dhirnitish/beacon")!
private let issuesURL = URL(string: "https://github.com/dhirnitish/beacon/issues")!

private enum PrefKey {
    static let interval = "beacon.intervalSeconds"
    static let pulseDuration = "beacon.pulseDurationSeconds"
    static let debugLogging = "beacon.debugLogging"
}

private func describeBTState(_ state: CBManagerState) -> String {
    switch state {
    case .unknown: return "unknown (0)"
    case .resetting: return "resetting (1)"
    case .unsupported: return "unsupported (2)"
    case .unauthorized: return "unauthorized (3)"
    case .poweredOff: return "poweredOff (4)"
    case .poweredOn: return "poweredOn (5)"
    @unknown default: return "other (\(state.rawValue))"
    }
}

private func describeBTAuth(_ auth: CBManagerAuthorization) -> String {
    switch auth {
    case .notDetermined: return "notDetermined (0)"
    case .restricted: return "restricted (1)"
    case .denied: return "denied (2)"
    case .allowedAlways: return "allowedAlways (3)"
    @unknown default: return "other (\(auth.rawValue))"
    }
}

struct BeaconSnapshot {
    let statusTitle: String
    let iconName: String
    let isUserPaused: Bool
    let intervalSeconds: TimeInterval
    let pulseDurationSeconds: TimeInterval
    let debugLogging: Bool
    let pulseCount: Int
    let btState: CBManagerState
    let btAuth: CBManagerAuthorization
    let lastError: String?
    let uptimeMinutes: Int
}

final class BeaconController: NSObject, CBPeripheralManagerDelegate {
    private var peripheralManager: CBPeripheralManager?
    private let queue = DispatchQueue(label: "com.beacon.ble-keepalive")
    private let logQueue = DispatchQueue(label: "com.beacon.ble-keepalive.log")
    private var timer: DispatchSourceTimer?
    private let serviceUUID = CBUUID(string: "FFF0")

    private let dryRun: Bool
    private let headless: Bool
    private let startTime = Date()
    private let logFileURL: URL
    private let maxLogBytes: UInt64 = 2 * 1024 * 1024 // 2 MB cap

    private var intervalSeconds: TimeInterval
    private var pulseDurationSeconds: TimeInterval
    private var debugLogging: Bool
    private var pulseCount: Int = 0
    private var lastPulseDate: Date?
    private var lastError: String?

    private var screenAsleep = false
    private var systemAsleep = false
    private var screenLocked = false
    private var userPaused = false
    private var btState: CBManagerState = .unknown

    var onStateChange: ((BeaconSnapshot) -> Void)?

    private let logDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private var isPaused: Bool {
        screenAsleep || systemAsleep || screenLocked || userPaused
    }

    private var pauseReason: String? {
        if userPaused { return "paused manually" }
        if systemAsleep { return "system asleep" }
        if screenLocked { return "screen locked" }
        if screenAsleep { return "display asleep" }
        return nil
    }

    init(intervalOverride: TimeInterval?, pulseOverride: TimeInterval?, dryRun: Bool, headless: Bool, startBluetooth: Bool = true) {
        self.dryRun = dryRun
        self.headless = headless

        let defaults = UserDefaults.standard
        let savedInterval = defaults.double(forKey: PrefKey.interval)
        let savedPulse = defaults.double(forKey: PrefKey.pulseDuration)
        self.intervalSeconds = max(2.0, intervalOverride ?? (savedInterval > 0 ? savedInterval : 8.0))
        self.pulseDurationSeconds = min(max(0.2, pulseOverride ?? (savedPulse > 0 ? savedPulse : 0.5)), 2.0)
        self.debugLogging = defaults.bool(forKey: PrefKey.debugLogging)

        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        self.logFileURL = logsDir.appendingPathComponent("beacon.log")

        super.init()
        setbuf(stderr, nil)

        guard startBluetooth else { return }

        registerPowerAndScreenObservers()

        if dryRun {
            log("Beacon v\(appVersion) started in DRY-RUN mode (interval=\(intervalSeconds)s, pulse=\(pulseDurationSeconds)s)")
            queue.async { [weak self] in
                self?.startTimer()
                self?.runPulse()
            }
        } else {
            peripheralManager = CBPeripheralManager(delegate: self, queue: queue)
            log("Beacon v\(appVersion) started (interval=\(intervalSeconds)s, pulse=\(pulseDurationSeconds)s, auth=\(CBManager.authorization.rawValue), debug=\(debugLogging))")
        }
    }

    func logPath() -> URL {
        logFileURL
    }

    func currentSnapshot(completion: @escaping (BeaconSnapshot) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let snap = self.makeSnapshotLocked()
            DispatchQueue.main.async {
                completion(snap)
            }
        }
    }

    private func makeSnapshotLocked() -> BeaconSnapshot {
        let auth = CBManager.authorization
        let summary = statusSummaryLocked(auth: auth)
        let uptimeMins = Int(Date().timeIntervalSince(startTime) / 60)
        return BeaconSnapshot(
            statusTitle: summary.title,
            iconName: summary.iconName,
            isUserPaused: userPaused,
            intervalSeconds: intervalSeconds,
            pulseDurationSeconds: pulseDurationSeconds,
            debugLogging: debugLogging,
            pulseCount: pulseCount,
            btState: btState,
            btAuth: auth,
            lastError: lastError,
            uptimeMinutes: uptimeMins
        )
    }

    private func statusSummaryLocked(auth: CBManagerAuthorization) -> (title: String, iconName: String) {
        if dryRun {
            return ("Dry-Run (every \(Int(intervalSeconds))s · \(pulseCount) pulses)", "dot.radiowaves.left.and.right")
        }
        if auth == .denied || auth == .restricted {
            return ("Bluetooth Permission Denied", "exclamationmark.triangle")
        }
        if auth == .notDetermined {
            return ("Waiting for Bluetooth Permission…", "exclamationmark.triangle")
        }
        if btState == .poweredOff {
            return ("Bluetooth is Turned Off", "exclamationmark.triangle")
        }
        if let reason = pauseReason {
            return ("Paused (\(reason))", "pause.circle")
        }
        if btState == .poweredOn {
            return ("Active · every \(Int(intervalSeconds))s (\(pulseCount) pulses)", "dot.radiowaves.left.and.right")
        }
        return ("Starting Bluetooth…", "dot.radiowaves.left.and.right")
    }

    func log(_ message: String, debugOnly: Bool = false) {
        let shouldLogDebug = debugOnly
        let isDryRun = dryRun
        let url = logFileURL
        let maxBytes = maxLogBytes

        logQueue.async { [weak self] in
            guard let self = self else { return }
            if shouldLogDebug && !self.debugLogging { return }
            let line = "[\(self.logDateFormatter.string(from: Date()))] \(message)\n"
            fputs(line, stderr)
            guard !isDryRun else { return }
            self.appendToLogFileSync(line, url: url, maxBytes: maxBytes)
        }
    }

    private func appendToLogFileSync(_ line: String, url: URL, maxBytes: UInt64) {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? UInt64,
           size > maxBytes {
            let backupURL = url.deletingPathExtension().appendingPathExtension("prev.log")
            try? fm.removeItem(at: backupURL)
            try? fm.moveItem(at: url, to: backupURL)
        }
        guard let data = line.data(using: .utf8) else { return }
        if fm.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    func setInterval(_ seconds: TimeInterval) {
        let clamped = max(2.0, seconds)
        UserDefaults.standard.set(clamped, forKey: PrefKey.interval)
        queue.async { [weak self] in
            guard let self = self else { return }
            self.intervalSeconds = clamped
            self.log("Interval updated to \(clamped)s")
            if !self.isPaused && (self.dryRun || self.btState == .poweredOn) {
                self.startTimer()
                self.runPulse()
            }
            self.notifyUI()
        }
    }

    func toggleDebugLogging() {
        queue.async { [weak self] in
            guard let self = self else { return }
            let next = !self.debugLogging
            self.debugLogging = next
            UserDefaults.standard.set(next, forKey: PrefKey.debugLogging)
            self.log("Debug logging \(next ? "ENABLED" : "DISABLED")")
            self.notifyUI()
        }
    }

    func toggleManualPause() {
        queue.async { [weak self] in
            guard let self = self else { return }
            let wasPaused = self.isPaused
            self.userPaused.toggle()
            self.handlePauseTransition(wasPaused: wasPaused, reason: self.userPaused ? "manualPause" : "manualResume")
        }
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

    private func updatePauseState(reason: String, mutate: @escaping (BeaconController) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let wasPaused = self.isPaused
            mutate(self)
            self.handlePauseTransition(wasPaused: wasPaused, reason: reason)
        }
    }

    private func handlePauseTransition(wasPaused: Bool, reason: String) {
        let nowPaused = isPaused
        if nowPaused && !wasPaused {
            stopTimer()
            if let pm = peripheralManager, pm.isAdvertising {
                pm.stopAdvertising()
            }
            log("Paused (\(reason))")
        } else if !nowPaused && wasPaused {
            log("Resumed (\(reason))")
            if dryRun || btState == .poweredOn {
                startTimer()
                runPulse()
            }
        } else {
            log("Power/screen event (\(reason), paused=\(nowPaused))", debugOnly: true)
        }
        notifyUI()
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        btState = peripheral.state
        log("Bluetooth state=\(peripheral.state.rawValue) auth=\(CBManager.authorization.rawValue)")
        if peripheral.state == .poweredOn && !isPaused {
            lastError = nil
            startTimer()
            runPulse()
        } else {
            stopTimer()
            if peripheral.isAdvertising {
                peripheral.stopAdvertising()
            }
        }
        notifyUI()
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error = error {
            lastError = error.localizedDescription
            log("startAdvertising error: \(error.localizedDescription)")
            notifyUI()
        } else {
            log("startAdvertising callback OK", debugOnly: true)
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
            lastPulseDate = Date()
            log("DRY-RUN Pulse #\(pulseCount)")
            notifyUI()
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
            self.lastPulseDate = Date()
            if self.debugLogging || current <= 5 || current % 100 == 0 {
                self.log("Pulse #\(current) OK (interval=\(self.intervalSeconds)s)")
            }
            self.notifyUI()
        }
    }

    private func notifyUI() {
        guard !headless else { return }
        let snap = makeSnapshotLocked()
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(snap)
        }
    }

    func shutdown() {
        queue.sync {
            stopTimer()
            if let pm = peripheralManager, pm.isAdvertising {
                pm.stopAdvertising()
            }
            let count = pulseCount
            logQueue.sync {
                let line = "[\(logDateFormatter.string(from: Date()))] Stopped cleanly after \(count) pulses\n"
                fputs(line, stderr)
                if !dryRun {
                    appendToLogFileSync(line, url: logFileURL, maxBytes: maxLogBytes)
                }
            }
        }
    }

    // MARK: - Native Diagnostics & Sanitized Report

    struct DiagnosticSummary {
        let window: String
        let deviceLostCount: Int
        let deviceUnavailableCount: Int
        let droppedInputCount: Int
        let recentEvents: [String]
    }

    private static func runCommand(_ launchPath: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    static func collectQuickDiagnosticsSync(window: String = "60m") -> DiagnosticSummary {
        let predicate = "(process == \"UniversalControl\" AND (eventMessage CONTAINS \"Device Lost\" OR eventMessage CONTAINS \"Device Unavailable\" OR eventMessage CONTAINS \"Disconnected (\" OR eventMessage CONTAINS \"no virtual service\")) OR (process == \"rapportd\" AND eventMessage CONTAINS \"BLE device lost\")"
        let raw = runCommand("/usr/bin/log", ["show", "--last", window, "--style", "compact", "--predicate", predicate])
        let lines = raw.components(separatedBy: .newlines)

        var lost = 0
        var unavail = 0
        var vhid = 0
        var events: [String] = []

        for line in lines {
            guard line.count >= 19, line.first?.isNumber == true else { continue }
            let ts = String(line.prefix(19))
            if line.contains("Device Lost") {
                lost += 1
                events.append("\(ts)  UniversalControl: Device Lost (BLE peer beacon timed out)")
            } else if line.contains("Device Unavailable") {
                unavail += 1
                events.append("\(ts)  UniversalControl: Device Unavailable (45s disconnect triggered)")
            } else if line.contains("Disconnected (") {
                events.append("\(ts)  UniversalControl: Disconnected")
            } else if line.contains("no virtual service") {
                vhid += 1
            }
        }

        return DiagnosticSummary(
            window: window,
            deviceLostCount: lost,
            deviceUnavailableCount: unavail,
            droppedInputCount: vhid,
            recentEvents: Array(events.suffix(25))
        )
    }

    func runQuickDiagnostics(window: String = "60m", completion: @escaping (DiagnosticSummary) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let summary = Self.collectQuickDiagnosticsSync(window: window)
            DispatchQueue.main.async {
                completion(summary)
            }
        }
    }

    func generateSanitizedReportSync(window: String = "60m") -> String {
        let snap: BeaconSnapshot = queue.sync { makeSnapshotLocked() }
        let diag = Self.collectQuickDiagnosticsSync(window: window)
        let swVers = Self.runCommand("/usr/bin/sw_vers", []).trimmingCharacters(in: .whitespacesAndNewlines)
        let model = Self.runCommand("/usr/sbin/sysctl", ["-n", "hw.model"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let arch = Self.runCommand("/usr/bin/uname", ["-m"]).trimmingCharacters(in: .whitespacesAndNewlines)

        // Extract ONLY non-identifying host Bluetooth Controller fields (stop before Connected/Not Connected peripherals)
        let btRaw = Self.runCommand("/usr/sbin/system_profiler", ["SPBluetoothDataType"])
        let allowedBTKeys = ["State:", "Chipset:", "Firmware Version:", "Product ID:", "Transport:", "Vendor ID:"]
        var inControllerSection = false
        var btLines: [String] = []
        for rawLine in btRaw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed == "Bluetooth Controller:" {
                inControllerSection = true
                continue
            }
            if inControllerSection {
                if trimmed == "Connected:" || trimmed == "Not Connected:" || trimmed == "Services:" {
                    break
                }
                if allowedBTKeys.contains(where: { trimmed.hasPrefix($0) }) {
                    btLines.append(trimmed)
                }
            }
        }

        let logTail: String
        if let content = try? String(contentsOf: logFileURL, encoding: .utf8) {
            let trimmedLines = content.components(separatedBy: .newlines).filter { !$0.isEmpty }
            logTail = trimmedLines.isEmpty ? "(log file empty)" : trimmedLines.suffix(50).joined(separator: "\n")
        } else {
            logTail = "(no log file yet)"
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        return """
        === Beacon Sanitized Diagnostic Report ===
        Generated: \(formatter.string(from: Date()))
        Beacon Version: \(appVersion)
        Beacon Status: \(snap.statusTitle)
        Config: interval=\(snap.intervalSeconds)s, pulse=\(snap.pulseDurationSeconds)s, debugLogging=\(snap.debugLogging)
        Session Uptime: \(snap.uptimeMinutes) min, Total Pulses: \(snap.pulseCount)
        Bluetooth State: \(describeBTState(snap.btState)), Authorization: \(describeBTAuth(snap.btAuth))
        Last Error: \(snap.lastError ?? "none")

        --- System (Sanitized) ---
        Model: \(model) (\(arch))
        \(swVers)

        --- Host Bluetooth Controller (Sanitized) ---
        \(btLines.isEmpty ? "(unavailable)" : btLines.joined(separator: "\n"))

        --- Universal Control Events on This Mac (Last \(diag.window)) ---
        Device Lost: \(diag.deviceLostCount)
        Device Unavailable (disconnects): \(diag.deviceUnavailableCount)
        Dropped Virtual Input Events: \(diag.droppedInputCount)

        Recent Sanitized Events:
        \(diag.recentEvents.isEmpty ? "(none in last \(diag.window))" : diag.recentEvents.joined(separator: "\n"))

        --- Beacon Log Tail ---
        \(logTail)
        """
    }

    func generateSanitizedReport(window: String = "60m", completion: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let report = self.generateSanitizedReportSync(window: window)
            DispatchQueue.main.async {
                completion(report)
            }
        }
    }
}

final class MenuBarAppDelegate: NSObject, NSApplicationDelegate {
    private let controller: BeaconController
    private var statusItem: NSStatusItem!

    private let statusMenuItem = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    private let dmgWarningItem = NSMenuItem(title: "Tip: Move Beacon.app into Applications", action: nil, keyEquivalent: "")
    private let openBTSettingsItem = NSMenuItem(title: "Open Bluetooth Settings…", action: #selector(openBluetoothSettings), keyEquivalent: "")
    private let pauseResumeItem = NSMenuItem(title: "Pause Beacon", action: #selector(togglePause), keyEquivalent: "")
    private let startAtLoginItem = NSMenuItem(title: "Start at Login", action: #selector(toggleStartAtLogin), keyEquivalent: "")
    private let debugLoggingItem = NSMenuItem(title: "Enable Debug Logging", action: #selector(toggleDebugLogging), keyEquivalent: "")
    private var intervalItems: [(TimeInterval, NSMenuItem)] = []

    init(controller: BeaconController) {
        self.controller = controller
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        buildMenu()
        controller.onStateChange = { [weak self] snapshot in
            self?.applySnapshot(snapshot)
        }
        controller.currentSnapshot { [weak self] snapshot in
            self?.applySnapshot(snapshot)
        }
    }

    private func buildMenu() {
        let menu = NSMenu()

        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        dmgWarningItem.isEnabled = false
        dmgWarningItem.isHidden = !Bundle.main.bundlePath.hasPrefix("/Volumes/")
        menu.addItem(dmgWarningItem)

        openBTSettingsItem.target = self
        openBTSettingsItem.isHidden = true
        menu.addItem(openBTSettingsItem)

        pauseResumeItem.target = self
        menu.addItem(pauseResumeItem)

        menu.addItem(.separator())

        // Pulse Interval submenu
        let intervalParent = NSMenuItem(title: "Pulse Interval", action: nil, keyEquivalent: "")
        let intervalSubmenu = NSMenu()
        let options: [(TimeInterval, String)] = [
            (5.0, "5 seconds (Aggressive)"),
            (8.0, "8 seconds (Recommended)"),
            (12.0, "12 seconds"),
            (18.0, "18 seconds (Light)")
        ]
        for (sec, label) in options {
            let item = NSMenuItem(title: label, action: #selector(selectInterval(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(sec)
            intervalSubmenu.addItem(item)
            intervalItems.append((sec, item))
        }
        intervalParent.submenu = intervalSubmenu
        menu.addItem(intervalParent)

        startAtLoginItem.target = self
        menu.addItem(startAtLoginItem)

        menu.addItem(.separator())

        // Diagnostics submenu
        let diagParent = NSMenuItem(title: "Diagnostics", action: nil, keyEquivalent: "")
        let diagSubmenu = NSMenu()

        let checkItem = NSMenuItem(title: "Check Universal Control Drops (Last 60m)", action: #selector(runCheckDrops), keyEquivalent: "")
        checkItem.target = self
        diagSubmenu.addItem(checkItem)

        debugLoggingItem.target = self
        diagSubmenu.addItem(debugLoggingItem)

        let exportItem = NSMenuItem(title: "Export Sanitized Debug Report…", action: #selector(exportDebugReport), keyEquivalent: "")
        exportItem.target = self
        diagSubmenu.addItem(exportItem)

        let openLogItem = NSMenuItem(title: "Reveal Log File in Finder", action: #selector(revealLogFile), keyEquivalent: "")
        openLogItem.target = self
        diagSubmenu.addItem(openLogItem)

        diagParent.submenu = diagSubmenu
        menu.addItem(diagParent)

        menu.addItem(.separator())

        let aboutItem = NSMenuItem(title: "About Beacon (v\(appVersion))", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        let quitItem = NSMenuItem(title: "Quit Beacon", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func applySnapshot(_ snapshot: BeaconSnapshot) {
        statusMenuItem.title = "Status: \(snapshot.statusTitle)"

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: snapshot.iconName, accessibilityDescription: "Beacon")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Beacon: \(snapshot.statusTitle)"
        }

        openBTSettingsItem.isHidden = !(snapshot.btAuth == .denied || snapshot.btAuth == .restricted)
        pauseResumeItem.title = snapshot.isUserPaused ? "Resume Beacon" : "Pause Beacon"

        for (sec, item) in intervalItems {
            item.state = abs(snapshot.intervalSeconds - sec) < 0.1 ? .on : .off
        }

        debugLoggingItem.state = snapshot.debugLogging ? .on : .off

        if #available(macOS 13.0, *) {
            let loginStatus = SMAppService.mainApp.status
            startAtLoginItem.state = (loginStatus == .enabled) ? .on : .off
        } else {
            startAtLoginItem.isHidden = true
        }
    }

    @objc private func openBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func togglePause() {
        controller.toggleManualPause()
    }

    @objc private func selectInterval(_ sender: NSMenuItem) {
        controller.setInterval(TimeInterval(sender.tag))
    }

    @objc private func toggleDebugLogging() {
        controller.toggleDebugLogging()
    }

    @objc private func toggleStartAtLogin() {
        guard #available(macOS 13.0, *) else { return }
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
                controller.log("Start at Login disabled")
            } else {
                try service.register()
                controller.log("Start at Login enabled")
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could Not Update Start at Login"
            alert.informativeText = "Make sure Beacon.app is inside your Applications folder, then try again (or add Beacon manually in System Settings -> General -> Login Items).\n\nDetails: \(error.localizedDescription)"
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        controller.currentSnapshot { [weak self] snapshot in
            self?.applySnapshot(snapshot)
        }
    }

    @objc private func runCheckDrops() {
        controller.runQuickDiagnostics(window: "60m") { summary in
            let alert = NSAlert()
            alert.messageText = "Universal Control Check (Last \(summary.window))"

            let advice: String
            if summary.deviceUnavailableCount > 0 {
                advice = "MATCH: This Mac lost its peer's BLE beacon and hit the 45-second Universal Control disconnect timeout.\n\nRemember: Beacon should be installed and running on the HOST Mac (the Mac your mouse/keyboard are paired or plugged into)."
            } else if summary.deviceLostCount > 0 {
                advice = "This Mac logged \(summary.deviceLostCount) brief 'Device Lost' blips, though none lasted 45 seconds in the last hour. That is normal when Beacon is keeping the peer alive."
            } else {
                advice = "No Universal Control BLE disconnects detected on this Mac in the last hour. (Note: if you are checking from your HOST Mac, run this check on your SECONDARY Mac where input freezes.)"
            }

            let recentBlock = summary.recentEvents.isEmpty
                ? ""
                : "\n\nRecent events:\n" + summary.recentEvents.suffix(8).joined(separator: "\n")

            alert.informativeText = """
            Device Lost events: \(summary.deviceLostCount)
            Universal Control disconnects (Device Unavailable): \(summary.deviceUnavailableCount)
            Dropped input events: \(summary.droppedInputCount)

            \(advice)\(recentBlock)
            """
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Export Full Debug Report…")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertSecondButtonReturn {
                self.exportDebugReport()
            }
        }
    }

    @objc private func exportDebugReport() {
        controller.generateSanitizedReport { report in
            let panel = NSSavePanel()
            let stampFormatter = DateFormatter()
            stampFormatter.dateFormat = "yyyyMMdd-HHmmss"
            panel.nameFieldStringValue = "beacon-debug-\(stampFormatter.string(from: Date())).txt"
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
            panel.canCreateDirectories = true
            panel.title = "Export Sanitized Beacon Debug Report"
            panel.message = "All personal names, MAC addresses, IPs, and device UUIDs are automatically stripped."

            NSApp.activate(ignoringOtherApps: true)
            if panel.runModal() == .OK, let dest = panel.url {
                do {
                    try report.write(to: dest, atomically: true, encoding: .utf8)
                    let done = NSAlert()
                    done.messageText = "Debug Report Saved"
                    done.informativeText = "Saved sanitized report to:\n\(dest.path)\n\nYou can attach or paste this file into a GitHub Issue."
                    done.addButton(withTitle: "Reveal in Finder")
                    done.addButton(withTitle: "Open GitHub Issues")
                    done.addButton(withTitle: "Done")
                    let resp = done.runModal()
                    if resp == .alertFirstButtonReturn {
                        NSWorkspace.shared.activateFileViewerSelecting([dest])
                    } else if resp == .alertSecondButtonReturn {
                        NSWorkspace.shared.open(issuesURL)
                    }
                } catch {
                    let errAlert = NSAlert()
                    errAlert.messageText = "Failed to Save Report"
                    errAlert.informativeText = error.localizedDescription
                    errAlert.runModal()
                }
            }
        }
    }

    @objc private func revealLogFile() {
        let url = controller.logPath()
        if !FileManager.default.fileExists(atPath: url.path) {
            controller.log("Log file opened by user")
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func showAbout() {
        let alert = NSAlert()
        alert.messageText = "Beacon v\(appVersion)"
        alert.informativeText = "Keeps macOS Universal Control alive by pulsing a tiny 0.5s BLE advertisement on the host Mac so Continuity's NearbyInfo presence beacon never goes silent.\n\nAutomatically pauses on display sleep, system sleep, and screen lock."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open GitHub Repo")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.open(repoURL)
        }
    }

    @objc private func quitApp() {
        controller.shutdown()
        NSApp.terminate(nil)
    }
}

// MARK: - Entry Point

let rawArgs = Array(CommandLine.arguments.dropFirst())
let dryRun = rawArgs.contains("--dry-run")
let headless = rawArgs.contains("--headless")
let printReport = rawArgs.contains("--report")
let numericArgs = rawArgs.filter { !$0.hasPrefix("--") }
let intervalArg = numericArgs.count > 0 ? Double(numericArgs[0]) : nil
let pulseArg = numericArgs.count > 1 ? Double(numericArgs[1]) : nil

if printReport {
    let reportController = BeaconController(
        intervalOverride: intervalArg,
        pulseOverride: pulseArg,
        dryRun: true,
        headless: true,
        startBluetooth: false
    )
    print(reportController.generateSanitizedReportSync(window: "60m"))
    exit(0)
}

if !dryRun, let bundleID = Bundle.main.bundleIdentifier {
    let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    if !existing.isEmpty {
        fputs("Beacon is already running (PID \(existing[0].processIdentifier)).\n", stderr)
        exit(0)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(headless ? .prohibited : .accessory)

let controller = BeaconController(
    intervalOverride: intervalArg,
    pulseOverride: pulseArg,
    dryRun: dryRun,
    headless: headless
)

var menuDelegate: MenuBarAppDelegate?
if !headless {
    let delegate = MenuBarAppDelegate(controller: controller)
    app.delegate = delegate
    menuDelegate = delegate
}

signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
for sig in [sigTerm, sigInt] {
    sig.setEventHandler {
        controller.shutdown()
        exit(0)
    }
    sig.resume()
}

app.run()
