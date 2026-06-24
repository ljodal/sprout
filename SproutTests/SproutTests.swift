//
//  SproutTests.swift
//  SproutTests
//
//  Created by Sigurd Ljødal on 24/06/2026.
//

import Testing
import Foundation
@testable import Sprout

struct SproutTests {

    // Real advertisement captured from a Flower Care sensor (temperature 19.6 °C).
    @Test func decodesTemperatureAdvertisement() throws {
        let data = Data(hex: "7120980012f34f6b8d7cc40d041002c400a9")
        let measurements = try #require(FlowerCareDecoder.decode(advertisement: data))
        #expect(measurements.temperature == 19.6)
        #expect(measurements.moisture == nil)
        #expect(measurements.light == nil)
        #expect(measurements.conductivity == nil)
    }

    @Test func ignoresNonFlowerCareData() {
        let data = Data(hex: "deadbeef0000000000000000000010")
        #expect(FlowerCareDecoder.decode(advertisement: data) == nil)
    }

    @Test(arguments: [
        ("6328332e312e39", 99, "3.1.9"),
        ("642d332e322e34", 100, "3.2.4"),
    ])
    func decodesBatteryAndFirmware(input: String, battery: Int, firmware: String) throws {
        let result = try #require(FlowerCareDecoder.decodeBatteryAndFirmware(Data(hex: input)))
        #expect(result.battery == battery)
        #expect(result.firmware == firmware)
    }
}

private extension Data {
    /// Build `Data` from a hex string (test helper).
    init(hex: String) {
        var bytes = [UInt8]()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        self.init(bytes)
    }
}
