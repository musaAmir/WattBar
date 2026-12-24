import XCTest
@testable import WattBarCore

final class EnergyExportTests: XCTestCase {
    private func reading(_ system: Float?, _ battery: Float?) -> PowerReading {
        PowerReading(systemTotal: system, batteryRate: battery, batteryPercent: nil,
                     isCharging: nil, isOnExternalPower: nil, adapterInput: nil)
    }

    func testCostNeedsAPriceAndNeverHidesASmallAmount() throws {
        let us = Locale(identifier: "en_US")
        XCTAssertNil(EnergyCost.text(wattHours: 500, pricePerKWh: 0, locale: us))
        XCTAssertNil(EnergyCost.text(wattHours: 500, pricePerKWh: -1, locale: us))
        XCTAssertNil(EnergyCost.text(wattHours: nil, pricePerKWh: 2, locale: us))
        XCTAssertEqual(EnergyCost.text(wattHours: 1_500, pricePerKWh: 2, locale: us), "$3.00")
        XCTAssertEqual(EnergyCost.text(wattHours: 1, pricePerKWh: 2, locale: us), "<$0.01")
        XCTAssertEqual(EnergyCost.text(wattHours: 0, pricePerKWh: 2, locale: us), "$0.00")
        let swedish = try XCTUnwrap(EnergyCost.text(wattHours: 1_500, pricePerKWh: 2, locale: Locale(identifier: "sv_SE")))
        XCTAssertTrue(swedish.contains("3,00") && swedish.contains("kr"), swedish)
    }

    func testHourlyRowsSplitAtTheHourAndKeepSensorsApart() throws {
        let hour = Date(timeIntervalSince1970: 7_200)
        var history = EnergyHistory()
        history.record(reading(36, nil), at: hour.addingTimeInterval(-10))
        history.record(reading(36, nil), at: hour)
        history.record(reading(36, 18), at: hour.addingTimeInterval(10))
        history.record(reading(36, 18), at: hour.addingTimeInterval(20))
        let rows = history.hourlyRows()
        XCTAssertEqual(rows.map(\.start), [hour.addingTimeInterval(-3_600), hour])
        XCTAssertNil(rows[0].battery)
        XCTAssertEqual(try XCTUnwrap(rows[0].system).wattHours, 0.1, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(rows[1].system).recordedSeconds, 20, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(rows[1].battery).wattHours, 0.05, accuracy: 0.0001)
        XCTAssertEqual(EnergyExport.csv(rows), """
        hour_start_utc,system_wh,system_average_w,system_recorded_s,battery_wh,battery_average_w,battery_recorded_s
        1970-01-01T01:00:00Z,0.1000,36.00,10,,,
        1970-01-01T02:00:00Z,0.2000,36.00,20,0.0500,18.00,10

        """)
    }

    func testRowsMergeOldAndRecentHistoryWithoutLosingEnergy() {
        let start = Date(timeIntervalSince1970: 3_600 * 1_000)
        var history = EnergyHistory()
        for offset in stride(from: 0.0, through: 86_400 * 1.5, by: 10) {
            history.record(reading(20, nil), at: start.addingTimeInterval(offset))
        }
        let rows = history.hourlyRows()
        XCTAssertEqual(rows.count, 36)
        XCTAssertEqual(rows.map(\.start), rows.map(\.start).sorted())
        let total: Double = rows.compactMap { $0.system?.wattHours }.reduce(0, +)
        XCTAssertEqual(total, 720, accuracy: 0.01)
    }

    func testEmptyHistoryExportsOnlyTheHeader() {
        XCTAssertEqual(EnergyExport.csv(EnergyHistory().hourlyRows()).split(separator: "\n").count, 1)
    }
}
