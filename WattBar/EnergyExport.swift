import Foundation

/// What recorded energy cost at the user's own price. Without a price there is no cost to show.
enum EnergyCost {
    static let priceKey = "electricityPricePerKWh"

    static func text(wattHours: Double?, pricePerKWh: Double, locale: Locale = .current) -> String? {
        guard let wattHours, wattHours.isFinite, wattHours >= 0,
              pricePerKWh.isFinite, pricePerKWh > 0 else { return nil }
        let cost = wattHours / 1_000 * pricePerKWh
        let style = FloatingPointFormatStyle<Double>.Currency(code: currencyCode(locale), locale: locale)
        // A laptop uses very little in an hour; don't round that down to nothing.
        if cost > 0, cost < 0.01 { return "<" + (0.01).formatted(style) }
        return cost.formatted(style)
    }

    static func currencyCode(_ locale: Locale = .current) -> String { locale.currency?.identifier ?? "USD" }
}

/// Recorded energy in one clock hour. A sensor without measurements stays nil rather than zero.
struct EnergyExportRow: Equatable {
    struct Totals: Equatable {
        var wattHours = 0.0
        var recordedSeconds = 0.0
    }
    let start: Date
    var system: Totals?
    var battery: Totals?
}

enum EnergyExport {
    static func csv(_ rows: [EnergyExportRow]) -> String {
        let formatter = ISO8601DateFormatter()
        func fields(_ totals: EnergyExportRow.Totals?) -> [String] {
            guard let totals, totals.recordedSeconds > 0 else { return ["", "", ""] }
            let average = totals.wattHours * 3_600 / totals.recordedSeconds
            return [number(totals.wattHours, 4), number(average, 2), number(totals.recordedSeconds, 0)]
        }
        let header = ["hour_start_utc", "system_wh", "system_average_w", "system_recorded_s",
                      "battery_wh", "battery_average_w", "battery_recorded_s"]
        let lines = rows.map { [formatter.string(from: $0.start)] + fields($0.system) + fields($0.battery) }
        return ([header] + lines).map { $0.joined(separator: ",") }.joined(separator: "\n") + "\n"
    }

    /// Always a decimal point, whatever the Mac's region uses.
    private static func number(_ value: Double, _ decimals: Int) -> String {
        String(format: "%.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
