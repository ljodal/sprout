//
//  FlowerCareDecoder.swift
//  Sprout
//
//  Decodes Xiaomi Flower Care (HHCCJCY01) BLE advertisements.
//
//  The sensor broadcasts measurements as MiBeacon "object" data inside the
//  service-data for UUID 0xFE95. No GATT connection is required. Each
//  advertisement usually carries a *single* measurement, so callers accumulate
//  results over time. Ported from the `strawberries` Python project.
//

import Foundation

enum FlowerCareDecoder {
    /// Xiaomi service-data UUID (16-bit) carried in BLE advertisements.
    static let serviceUUIDString = "FE95"

    /// A partial set of measurements decoded from one advertisement.
    struct Measurements: Equatable {
        var temperature: Double?    // °C
        var moisture: Int?          // %
        var light: Int?             // lux
        var conductivity: Int?      // µS/cm

        var isEmpty: Bool {
            temperature == nil && moisture == nil && light == nil && conductivity == nil
        }
    }

    /// Decode a single Flower Care advertisement service-data blob, or return
    /// `nil` if it isn't a (supported, unencrypted) Flower Care frame.
    static func decode(advertisement data: Data) -> Measurements? {
        // Header: frame control (0x2071) + product id (0x0098), little-endian,
        // i.e. the bytes 71 20 98 00. The frame counter + MAC follow, and the
        // TLV object payload starts at byte 12.
        guard data.count >= 12 else { return nil }
        guard data[0] == 0x71, data[1] == 0x20, data[2] == 0x98, data[3] == 0x00 else {
            return nil
        }

        var result = Measurements()
        var payload = data.subdata(in: 12 ..< data.count)

        while payload.count >= 3 {
            let type = Int(payload[0]) | (Int(payload[1]) << 8)
            let length = Int(payload[2])
            guard payload.count >= 3 + length else { break }
            let value = payload.subdata(in: 3 ..< (3 + length))

            switch type {
            case 0x1004: // temperature, int16 LE, 0.1 °C
                if let raw = int16LE(value) { result.temperature = Double(raw) / 10 }
            case 0x1007: // luminosity, uint24 LE, lux
                result.light = uintLE(value)
            case 0x1008: // soil moisture, uint8, %
                result.moisture = value.first.map(Int.init)
            case 0x1009: // soil conductivity, uint16 LE, µS/cm
                result.conductivity = uintLE(value)
            default:
                break // ignore unknown object types
            }

            payload = payload.subdata(in: (3 + length) ..< payload.count)
        }

        return result.isEmpty ? nil : result
    }

    /// Decode the 16-byte realtime payload read from characteristic 0x1A01
    /// (after writing the 0xA01F "enable realtime" command to 0x1A00). Unlike an
    /// advertisement, this carries every measurement at once.
    static func decode(realtime data: Data) -> Measurements? {
        guard data.count >= 10 else { return nil }
        var result = Measurements()
        if let raw = int16LE(data.subdata(in: 0 ..< 2)) {
            result.temperature = Double(raw) / 10
        }
        result.light = uintLE(data.subdata(in: 3 ..< 7))   // uint32 LE, lux
        result.moisture = Int(data[7])                      // uint8, %
        result.conductivity = uintLE(data.subdata(in: 8 ..< 10)) // uint16 LE, µS/cm
        return result
    }

    /// Decode the battery + firmware payload read from characteristic 0x1A02.
    /// Requires a GATT connection, so it's unused by passive scanning — kept
    /// here for a possible future "refresh battery" action.
    static func decodeBatteryAndFirmware(_ data: Data) -> (battery: Int, firmware: String)? {
        guard data.count >= 7 else { return nil }
        let battery = Int(data[0])
        let firmware = String(decoding: data.subdata(in: 2 ..< 7), as: UTF8.self)
        return (battery, firmware)
    }

    // MARK: - Little-endian helpers

    private static func int16LE(_ data: Data) -> Int16? {
        guard data.count >= 2 else { return nil }
        let raw = UInt16(data[0]) | (UInt16(data[1]) << 8)
        return Int16(bitPattern: raw)
    }

    private static func uintLE(_ data: Data) -> Int? {
        guard !data.isEmpty else { return nil }
        var result = 0
        for (i, byte) in data.enumerated() {
            result |= Int(byte) << (8 * i)
        }
        return result
    }
}
