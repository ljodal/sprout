//
//  FlowerCareScanner.swift
//  Sprout
//
//  Passively scans for Flower Care advertisements. No pairing or connection:
//  we just listen for the broadcast service-data and accumulate the latest
//  value of each measurement. When the sensor is out of range (e.g. the laptop
//  is at home) we simply receive nothing and resume when it reappears.
//
//  Separately, `connectForDeviceInfo()` makes an on-demand GATT connection to
//  read the battery level + firmware (characteristic 0x1A02) — the one thing
//  that isn't broadcast — and grabs an immediate full reading while connected.
//

import Foundation
import Combine
import CoreBluetooth
import OSLog

@MainActor
final class FlowerCareScanner: NSObject, ObservableObject {
    enum Status: Equatable {
        case unknown
        case poweredOff
        case unauthorized
        case unsupported
        case scanning

        var label: String {
            switch self {
            case .unknown: "Starting…"
            case .poweredOff: "Bluetooth is off"
            case .unauthorized: "Bluetooth not allowed"
            case .unsupported: "Bluetooth unavailable"
            case .scanning: "Listening"
            }
        }
    }

    @Published private(set) var status: Status = .unknown
    @Published private(set) var deviceName: String?

    // On-demand connection results.
    @Published private(set) var battery: Int?
    @Published private(set) var firmware: String?
    @Published private(set) var isConnecting = false
    @Published private(set) var lastConnectError: String?

    private let onSnapshot: (SensorReading) -> Void
    private let log = Logger(subsystem: "dev.sigurd.Sprout", category: "ble")
    private var central: CBCentralManager!

    private static let service = CBUUID(string: FlowerCareDecoder.serviceUUIDString)
    private static let modeChar = CBUUID(string: "00001a00-0000-1000-8000-00805f9b34fb")
    private static let dataChar = CBUUID(string: "00001a01-0000-1000-8000-00805f9b34fb")
    private static let infoChar = CBUUID(string: "00001a02-0000-1000-8000-00805f9b34fb")
    private static let realtimeMagic = Data([0xA0, 0x1F])

    // Latest known value of each measurement, accumulated across advertisements.
    private var temperature: Double?
    private var moisture: Int?
    private var light: Int?
    private var conductivity: Int?

    // Connection state.
    private var knownPeripheral: CBPeripheral?
    private var dataCharacteristic: CBCharacteristic?
    private var wantsConnect = false
    private var gotInfo = false
    private var gotData = false
    private var currentConnectIsAuto = false
    private var connectTimeout: Task<Void, Never>?

    init(onSnapshot: @escaping (SensorReading) -> Void) {
        self.onSnapshot = onSnapshot
        super.init()
        // Pass the main queue so delegate callbacks land on the main actor.
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func startScanning() {
        guard central.state == .poweredOn, !central.isScanning else { return }
        log.info("Start scanning for Flower Care advertisements")
        status = .scanning
        central.scanForPeripherals(
            withServices: [Self.service],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    /// Connect to read battery + firmware (and an immediate full reading).
    /// `auto` marks a periodic background read so its failures stay quiet.
    func connectForDeviceInfo(auto: Bool = false) {
        guard central.state == .poweredOn else {
            if !auto { lastConnectError = "Bluetooth isn't ready yet." }
            return
        }
        guard !isConnecting else { return }
        currentConnectIsAuto = auto
        if !auto { lastConnectError = nil }
        gotInfo = false
        gotData = false
        isConnecting = true

        if let peripheral = knownPeripheral {
            beginConnect(peripheral)
        } else {
            // Haven't seen the sensor yet — connect as soon as we discover it.
            wantsConnect = true
            startScanning()
            startConnectTimeout()
        }
    }

    private func beginConnect(_ peripheral: CBPeripheral) {
        wantsConnect = false
        central.stopScan()
        log.info("Connecting to sensor for battery/info")
        central.connect(peripheral)
        startConnectTimeout()
    }

    private func startConnectTimeout() {
        connectTimeout?.cancel()
        connectTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, !Task.isCancelled, self.isConnecting else { return }
            self.teardownConnection(error: "Couldn't reach the sensor (timed out).")
        }
    }

    private func teardownConnection(error: String?) {
        connectTimeout?.cancel()
        connectTimeout = nil
        if let error, !currentConnectIsAuto { lastConnectError = error }
        isConnecting = false
        wantsConnect = false
        if let peripheral = knownPeripheral,
           peripheral.state == .connected || peripheral.state == .connecting {
            central.cancelPeripheralConnection(peripheral)
        } else {
            startScanning()
        }
    }

    private func handle(serviceData blob: Data, name: String?) {
        guard let m = FlowerCareDecoder.decode(advertisement: blob) else { return }
        if let value = m.temperature { temperature = value }
        if let value = m.moisture { moisture = value }
        if let value = m.light { light = value }
        if let value = m.conductivity { conductivity = value }
        if let name, !name.isEmpty { deviceName = name }
        status = .scanning
        emitIfComplete()
    }

    /// Emit a snapshot once every measurement has been seen at least once, so
    /// each recorded reading is complete. Later packets refresh in place.
    private func emitIfComplete() {
        guard let temperature, let moisture, let light, let conductivity else { return }
        onSnapshot(
            SensorReading(
                date: Date(),
                temperature: temperature,
                moisture: moisture,
                light: light,
                conductivity: conductivity,
                battery: battery
            )
        )
    }
}

extension FlowerCareScanner: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                status = .scanning
                startScanning()
            case .poweredOff:
                status = .poweredOff
            case .unauthorized:
                status = .unauthorized
            case .unsupported:
                status = .unsupported
            default:
                status = .unknown
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        MainActor.assumeIsolated {
            guard
                let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
                let blob = serviceData[Self.service]
            else { return }

            // Remember the peripheral so we can connect for battery on demand.
            if knownPeripheral?.identifier != peripheral.identifier {
                knownPeripheral = peripheral
                peripheral.delegate = self
            }

            let name = peripheral.name
                ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
            handle(serviceData: blob, name: name)

            if wantsConnect {
                beginConnect(peripheral)
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didConnect peripheral: CBPeripheral
    ) {
        MainActor.assumeIsolated {
            log.info("Connected; discovering services")
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            teardownConnection(error: error?.localizedDescription ?? "Failed to connect.")
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            log.info("Disconnected")
            dataCharacteristic = nil
            isConnecting = false
            connectTimeout?.cancel()
            connectTimeout = nil
            startScanning()
        }
    }
}

extension FlowerCareScanner: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            for service in peripheral.services ?? [] {
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            for characteristic in service.characteristics ?? [] {
                switch characteristic.uuid {
                case Self.infoChar:
                    peripheral.readValue(for: characteristic)
                case Self.modeChar:
                    // Enable realtime data, then we'll read it on write-response.
                    peripheral.writeValue(Self.realtimeMagic, for: characteristic, type: .withResponse)
                case Self.dataChar:
                    dataCharacteristic = characteristic
                default:
                    break
                }
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            guard characteristic.uuid == Self.modeChar, error == nil else { return }
            if let data = dataCharacteristic {
                peripheral.readValue(for: data)
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            guard let value = characteristic.value, error == nil else { return }

            switch characteristic.uuid {
            case Self.infoChar:
                if let info = FlowerCareDecoder.decodeBatteryAndFirmware(value) {
                    battery = info.battery
                    firmware = info.firmware
                    gotInfo = true
                }
            case Self.dataChar:
                if let m = FlowerCareDecoder.decode(realtime: value) {
                    if let value = m.temperature { temperature = value }
                    if let value = m.moisture { moisture = value }
                    if let value = m.light { light = value }
                    if let value = m.conductivity { conductivity = value }
                    emitIfComplete()
                    gotData = true
                }
            default:
                break
            }

            if gotInfo && gotData {
                teardownConnection(error: nil)
            }
        }
    }
}
