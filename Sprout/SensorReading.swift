//
//  SensorReading.swift
//  Sprout
//
//  A single snapshot of everything we can read from the Flower Care sensor.
//

import Foundation

struct SensorReading: Codable, Identifiable, Hashable {
    var id = UUID()
    let date: Date

    /// Air/soil temperature in °C.
    let temperature: Double
    /// Soil moisture in percent (0–100).
    let moisture: Int
    /// Ambient light in lux.
    let light: Int
    /// Soil conductivity / fertility in µS/cm.
    let conductivity: Int
    /// Battery level in percent, if it was read this cycle.
    let battery: Int?
}
