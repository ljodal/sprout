//
//  MenuView.swift
//  Sprout
//
//  The menu-bar icon and the popover window (current reading + history chart).
//

import SwiftUI
import Charts

// MARK: - Menu bar icon

struct MenuBarLabel: View {
    @ObservedObject var store: SensorStore

    var body: some View {
        if let latest = store.latest {
            let dry = latest.moisture < store.moistureThreshold
            Image(systemName: dry ? "drop.triangle.fill" : "leaf.fill")
            Text("\(latest.moisture)%")
        } else {
            Image(systemName: "leaf")
        }
    }
}

// MARK: - Popover window

enum TimeRange: String, CaseIterable, Identifiable {
    case day = "24h"
    case week = "7d"
    case month = "30d"
    case all = "All"

    var id: String { rawValue }

    var interval: TimeInterval? {
        switch self {
        case .day: 24 * 60 * 60
        case .week: 7 * 24 * 60 * 60
        case .month: 30 * 24 * 60 * 60
        case .all: nil
        }
    }
}

struct MenuView: View {
    @EnvironmentObject private var store: SensorStore
    @State private var range: TimeRange = .week

    private var visibleReadings: [SensorReading] {
        guard let interval = range.interval else { return store.readings }
        let cutoff = Date().addingTimeInterval(-interval)
        return store.readings.filter { $0.date >= cutoff }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()

            if let latest = store.latest {
                currentReading(latest)
                rangePicker
                chart
            } else {
                waitingState
            }

            Divider()
            thresholdControl
            footer
        }
        .padding(16)
        .frame(width: 340)
    }

    // MARK: Sections

    private var header: some View {
        HStack {
            Image(systemName: "leaf.fill").foregroundStyle(.green)
            Text(store.deviceName ?? "Sprout").font(.headline)
            Spacer()
            Text(store.status.label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func currentReading(_ latest: SensorReading) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(latest.moisture)%")
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .foregroundStyle(moistureColor(latest.moisture))
                Text("moisture").foregroundStyle(.secondary)
                Spacer()
            }

            HStack(spacing: 16) {
                metric("thermometer", String(format: "%.1f°C", latest.temperature))
                metric("sun.max", "\(latest.light) lx")
                metric("bolt", "\(latest.conductivity) µS")
                if let battery = store.battery {
                    metric(batterySymbol(battery), "\(battery)%")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            // Re-evaluate every second so the relative timestamp counts up live
            // while the window is open.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(updatedLine(latest, now: context.date))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func metric(_ symbol: String, _ value: String) -> some View {
        Label(value, systemImage: symbol)
    }

    private var rangePicker: some View {
        Picker("Range", selection: $range) {
            ForEach(TimeRange.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    @ViewBuilder
    private var chart: some View {
        let data = visibleReadings
        if data.count >= 2 {
            Chart {
                ForEach(data) { reading in
                    LineMark(
                        x: .value("Time", reading.date),
                        y: .value("Moisture", reading.moisture)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(.green)
                }
                RuleMark(y: .value("Threshold", store.moistureThreshold))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(.orange.opacity(0.7))
            }
            .chartYScale(domain: 0...100)
            .frame(height: 120)
        } else {
            Text("Collecting history… the chart appears once there are a few readings.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(height: 120, alignment: .center)
        }
    }

    private var waitingState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Waiting for the sensor…").font(.headline)
            Text(waitingHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var waitingHint: String {
        switch store.status {
        case .poweredOff: "Turn on Bluetooth to start listening."
        case .unauthorized: "Allow Bluetooth for Sprout in System Settings ▸ Privacy & Security."
        case .unsupported: "This Mac can't use Bluetooth Low Energy."
        default: "Make sure the Flower Care sensor is nearby and has battery."
        }
    }

    private var thresholdControl: some View {
        Stepper(value: $store.moistureThreshold, in: 5...60, step: 1) {
            HStack {
                Text("Water below")
                Text("\(store.moistureThreshold)%").bold()
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let error = store.lastConnectError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button {
                store.checkSensor()
            } label: {
                if store.isConnecting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Checking…")
                    }
                } else {
                    Text("Check sensor")
                }
            }
            .disabled(store.isConnecting)

            if let firmware = store.firmware {
                Text("v\(firmware)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
    }

    private func moistureColor(_ value: Int) -> Color {
        if value < store.moistureThreshold { .red }
        else if value < store.moistureThreshold + 10 { .orange }
        else { .green }
    }

    private func batterySymbol(_ level: Int) -> String {
        switch level {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    private func updatedLine(_ latest: SensorReading, now: Date) -> String {
        var line = "Updated " + Self.relativeFormatter.localizedString(for: latest.date, relativeTo: now)
        if let battery = store.battery, battery <= 15 {
            line += " • battery low"
        }
        return line
    }
}
