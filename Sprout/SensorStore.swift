//
//  SensorStore.swift
//  Sprout
//
//  Owns the scanner, the persisted history, and the watering-alert logic.
//

import Foundation
import Combine

@MainActor
final class SensorStore: ObservableObject {
    /// Persisted history (throttled to roughly one point per `minPersistInterval`).
    @Published private(set) var readings: [SensorReading] = []
    /// The most recent live reading (updated on every advertisement).
    @Published private(set) var latest: SensorReading?
    @Published private(set) var status: FlowerCareScanner.Status = .unknown
    @Published private(set) var deviceName: String?
    @Published private(set) var battery: Int?
    @Published private(set) var firmware: String?
    @Published private(set) var isConnecting = false
    @Published private(set) var lastConnectError: String?

    /// Moisture percentage below which we consider the plant thirsty.
    @Published var moistureThreshold: Int {
        didSet {
            defaults.set(moistureThreshold, forKey: Keys.threshold)
            thresholdChanged(from: oldValue)
        }
    }

    private lazy var scanner = FlowerCareScanner { [weak self] reading in
        self?.ingest(reading)
    }

    private let defaults = UserDefaults.standard
    private let fileURL: URL

    /// Keep ~90 days of history and store at most one point every 5 minutes.
    private let maxHistory: TimeInterval = 90 * 24 * 60 * 60
    private let minPersistInterval: TimeInterval = 5 * 60
    /// Re-notify at most every 12 hours while the plant stays dry.
    private let notifyThrottle: TimeInterval = 12 * 60 * 60
    /// Refresh battery at most every 6 hours, retrying every 15 min on failure.
    private let batteryInterval: TimeInterval = 6 * 60 * 60
    private let batteryRetryBackoff: TimeInterval = 15 * 60

    private var lastPersisted: Date?
    private var lastBatteryRead: Date?
    private var lastBatteryAttempt: Date?
    private var cancellables = Set<AnyCancellable>()

    private enum Keys {
        static let threshold = "moistureThreshold"
        static let wasDry = "wasDry"
        static let lastNotified = "lastNotified"
        static let battery = "battery"
        static let firmware = "firmware"
        static let lastBatteryRead = "lastBatteryRead"
    }

    init() {
        moistureThreshold = (defaults.object(forKey: Keys.threshold) as? Int) ?? 20
        fileURL = Self.makeStoreURL()
        load()
        latest = readings.last
        lastPersisted = readings.last?.date

        // Restore last-known battery/firmware so they show before any reconnect.
        battery = defaults.object(forKey: Keys.battery) as? Int
        firmware = defaults.string(forKey: Keys.firmware)
        lastBatteryRead = defaults.object(forKey: Keys.lastBatteryRead) as? Date

        // Mirror the scanner's published state onto the store.
        scanner.$status.assign(to: &$status)
        scanner.$deviceName.assign(to: &$deviceName)
        scanner.$isConnecting.assign(to: &$isConnecting)
        scanner.$lastConnectError.assign(to: &$lastConnectError)

        // Battery/firmware only update (and persist) when actually read; we don't
        // let the scanner's initial nil clobber the restored value.
        scanner.$battery
            .compactMap { $0 }
            .sink { [weak self] in self?.recordBattery($0) }
            .store(in: &cancellables)
        scanner.$firmware
            .compactMap { $0 }
            .sink { [weak self] value in
                self?.firmware = value
                self?.defaults.set(value, forKey: Keys.firmware)
            }
            .store(in: &cancellables)

        scanner.startScanning() // no-op until Bluetooth powers on
    }

    private func recordBattery(_ value: Int) {
        battery = value
        lastBatteryRead = Date()
        defaults.set(value, forKey: Keys.battery)
        defaults.set(lastBatteryRead, forKey: Keys.lastBatteryRead)
    }

    /// Periodically refresh battery while the sensor is in range (i.e. while
    /// we're receiving readings). Battery moves slowly, so 6h is plenty.
    private func maybeRefreshBattery(at now: Date) {
        guard !isConnecting else { return }
        if let last = lastBatteryRead, now.timeIntervalSince(last) < batteryInterval { return }
        if let attempt = lastBatteryAttempt, now.timeIntervalSince(attempt) < batteryRetryBackoff { return }
        lastBatteryAttempt = now
        scanner.connectForDeviceInfo(auto: true)
    }

    /// Manually (re)start scanning — wired to the "Scan now" button.
    func refresh() {
        scanner.startScanning()
    }

    /// Connect on demand to read battery + firmware (and a fresh reading).
    func checkSensor() {
        scanner.connectForDeviceInfo()
    }

    // MARK: - Ingestion

    private func ingest(_ reading: SensorReading) {
        latest = reading
        evaluateWatering(reading)
        maybeRefreshBattery(at: reading.date)

        // Throttle how often we persist a point.
        if let last = lastPersisted, reading.date.timeIntervalSince(last) < minPersistInterval {
            return
        }
        lastPersisted = reading.date
        readings.append(reading)
        prune()
        save()
    }

    private func evaluateWatering(_ reading: SensorReading) {
        let isDry = reading.moisture < moistureThreshold
        let wasDry = defaults.bool(forKey: Keys.wasDry)

        guard isDry else {
            defaults.set(false, forKey: Keys.wasDry)
            return
        }

        let lastNotified = defaults.object(forKey: Keys.lastNotified) as? Date
        let throttled = lastNotified.map { reading.date.timeIntervalSince($0) < notifyThrottle } ?? false

        // Notify on the OK→dry transition, or periodically while it stays dry.
        if !wasDry || !throttled {
            NotificationManager.shared.notifyNeedsWater(
                moisture: reading.moisture,
                threshold: moistureThreshold,
                plant: deviceName
            )
            defaults.set(reading.date, forKey: Keys.lastNotified)
        }
        defaults.set(true, forKey: Keys.wasDry)
    }

    /// Re-check against the latest reading when the threshold changes, so raising
    /// "Water below" above the current moisture alerts immediately (rather than
    /// waiting for the next OK→dry transition). Also doubles as a manual trigger.
    private func thresholdChanged(from old: Int) {
        guard let reading = latest, moistureThreshold != old else { return }
        let nowDry = reading.moisture < moistureThreshold
        let wasDryAtOld = reading.moisture < old

        if nowDry && !wasDryAtOld {
            NotificationManager.shared.notifyNeedsWater(
                moisture: reading.moisture,
                threshold: moistureThreshold,
                plant: deviceName
            )
            defaults.set(reading.date, forKey: Keys.lastNotified)
            defaults.set(true, forKey: Keys.wasDry)
        } else if !nowDry {
            defaults.set(false, forKey: Keys.wasDry)
        }
    }

    // MARK: - Persistence

    private func prune() {
        let cutoff = Date().addingTimeInterval(-maxHistory)
        readings.removeAll { $0.date < cutoff }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let stored = try? decoder.decode([SensorReading].self, from: data) {
            readings = stored
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(readings) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func makeStoreURL() -> URL {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("Sprout", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("readings.json")
    }
}
