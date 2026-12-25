import XCTest
@testable import WattBarCore

/// Synthetic registry and sensor values only. Nothing here opens AppleSMC or the battery registry.
final class PowerTransitionTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func registry(external: Bool?, charging: Bool?, milliamps: Int? = nil, millivolts: Int = 12_000,
                          capacity: Int = 50, maximum: Int = 100, inputMilliwatts: Int? = nil) -> [String: Any] {
        var info: [String: Any] = ["Voltage": millivolts, "CurrentCapacity": capacity, "MaxCapacity": maximum]
        info["ExternalConnected"] = external
        info["IsCharging"] = charging
        info["InstantAmperage"] = milliamps
        if let inputMilliwatts { info["PowerTelemetryData"] = ["SystemPowerIn": inputMilliwatts] }
        return info
    }

    private func menuTitle(_ reading: PowerReading, _ mode: DisplayMode) -> String {
        let button = NSButton(title: "", target: nil, action: nil)
        PowerReading.configureMenuBarButton(button)
        reading.updateMenuBarButton(button, mode: mode)
        return button.title
    }

    // MARK: Units

    func testEveryWholeChargeLevelIsShownExactly() {
        for level in 0...100 {
            let reading = SMC.resolvePowerData(system: nil, battery: nil,
                info: registry(external: false, charging: false, capacity: level))
            XCTAssertEqual(reading.batteryPercent, level)
        }
    }

    func testMilliampHourCapacityNeverRoundsUpToFull() {
        let info = registry(external: true, charging: true, capacity: 4_999, maximum: 5_000)
        XCTAssertEqual(SMC.resolvePowerData(system: nil, battery: nil, info: info).batteryPercent, 99)
        XCTAssertNil(SMC.resolvePowerData(system: nil, battery: nil,
            info: registry(external: true, charging: true, maximum: 0)).batteryPercent)
    }

    func testMillivoltsMilliampsAndUnsignedDischargeCurrentBecomeWatts() {
        var info = registry(external: false, charging: false, milliamps: -1_500, millivolts: 11_400)
        XCTAssertEqual(SMC.resolvePowerData(system: nil, battery: nil, info: info).batteryRate, 17.1)
        // The registry can publish -1500 mA as an unsigned 64-bit value.
        info["InstantAmperage"] = NSNumber(value: UInt64(bitPattern: -1_500))
        let unsigned = SMC.resolvePowerData(system: nil, battery: nil, info: info)
        XCTAssertEqual(unsigned.batteryRate, 17.1)
        XCTAssertEqual(unsigned.systemTotal, 17.1)
    }

    // MARK: Battery drain and charger input

    func testDrainChargeAndCableInputStaySeparateThroughPlugCycle() {
        let onBattery = SMC.resolvePowerData(system: 14, battery: -14,
            info: registry(external: false, charging: false, milliamps: -1_167, inputMilliwatts: 60_000), adapter: 60)
        XCTAssertEqual(menuTitle(onBattery, .systemTotal), "14.0 W")
        XCTAssertEqual(menuTitle(onBattery, .battery), "14.0 W")

        let charging = SMC.resolvePowerData(system: 20, battery: 38,
            info: registry(external: true, charging: true, milliamps: 3_167, inputMilliwatts: 60_000))
        XCTAssertEqual(menuTitle(charging, .systemTotal), "20.0 W · 60.0 W in")
        XCTAssertEqual(menuTitle(charging, .battery), "38.0 W · 60.0 W in")

        // An undersized charger: connected, but the battery still drains.
        let topUp = SMC.resolvePowerData(system: 45, battery: -15,
            info: registry(external: true, charging: false, milliamps: -1_250, inputMilliwatts: 30_000))
        XCTAssertEqual(menuTitle(topUp, .systemTotal), "45.0 W · 30.0 W in")
        XCTAssertEqual(topUp.batteryStatus, "Plugged In · Not Charging")

        // Without a system sensor, drain on a charger is only part of the draw.
        XCTAssertNil(SMC.resolvePowerData(system: nil, battery: -15,
            info: registry(external: true, charging: false, milliamps: -1_250)).systemTotal)
    }

    func testStaleChargingFlagAfterUnplugIsNotShownAsCharging() {
        let stale = SMC.resolvePowerData(system: 13, battery: 38,
            info: registry(external: false, charging: true, milliamps: 3_167, inputMilliwatts: 60_000), adapter: 60)
        XCTAssertEqual(stale.isCharging, false)
        XCTAssertEqual(stale.batteryStatus, "On Battery")
        XCTAssertEqual(stale.powerSourceStatus, "Running on battery")
        XCTAssertEqual(menuTitle(stale, .systemTotal), "13.0 W")
        // The rate may still be the old charge power, so it cannot stand in for system draw.
        XCTAssertNil(SMC.resolvePowerData(system: nil, battery: 38,
            info: registry(external: false, charging: true, milliamps: 3_167)).systemTotal)
    }

    func testStaleChargeCurrentAfterUnplugIsNotSystemDraw() {
        let stale = SMC.resolvePowerData(system: nil, battery: nil,
            info: registry(external: false, charging: false, milliamps: 3_167))
        XCTAssertNil(stale.systemTotal)
        XCTAssertEqual(menuTitle(stale, .systemTotal), "— W")

        let settled = SMC.resolvePowerData(system: nil, battery: nil,
            info: registry(external: false, charging: false, milliamps: -1_000))
        XCTAssertEqual(menuTitle(settled, .systemTotal), "12.0 W")
    }

    // MARK: Missing sensors, sleep and wake

    func testSleepClearsTheReadingAndWakeRecordsAGap() throws {
        let model = MenuDashboardModel(energyStore: nil, activityStore: nil)
        let plugged = SMC.resolvePowerData(system: 18, battery: 38,
            info: registry(external: true, charging: true), adapter: 60)
        model.record(plugged, at: start)
        model.record(plugged, at: start.addingTimeInterval(2))
        XCTAssertEqual(menuTitle(model.reading, .systemTotal), "18.0 W · 60.0 W in")

        model.interrupt()
        XCTAssertEqual(menuTitle(model.reading, .systemTotal), "— W")
        XCTAssertNil(model.reading.batteryPercent)
        XCTAssertTrue(model.history.samples.isEmpty)

        // Unplugged during a sleep shorter than the maximum gap: still not measured time.
        let unplugged = SMC.resolvePowerData(system: 10, battery: -10,
            info: registry(external: false, charging: false))
        model.record(unplugged, at: start.addingTimeInterval(8))
        model.record(unplugged, at: start.addingTimeInterval(10))
        let summary = model.energyHistory.summary(for: .minute, mode: .systemTotal, at: start.addingTimeInterval(10))
        XCTAssertEqual(summary.coveredSeconds, 4, accuracy: 0.000_1)
        XCTAssertEqual(try XCTUnwrap(summary.wattHours), (18 * 2 + 10 * 2) / 3_600.0, accuracy: 0.000_001)
        XCTAssertEqual(menuTitle(model.reading, .systemTotal), "10.0 W")
    }

    func testSensorDropoutLeavesAGapAndRecovers() {
        let model = MenuDashboardModel(energyStore: nil, activityStore: nil)
        let good = SMC.resolvePowerData(system: 12, battery: -12, info: registry(external: false, charging: false))
        for offset in [0.0, 2.0] { model.record(good, at: start.addingTimeInterval(offset)) }
        model.record(SMC.resolvePowerData(system: nil, battery: nil, info: [:]), at: start.addingTimeInterval(4))
        XCTAssertEqual(menuTitle(model.reading, .systemTotal), "— W")
        for offset in [6.0, 8.0] { model.record(good, at: start.addingTimeInterval(offset)) }
        XCTAssertEqual(model.history.values(for: .systemTotal), [12, 12, 12, 12])
        XCTAssertEqual(model.history.samples.count, 5)
        XCTAssertEqual(model.energyHistory.summary(for: .minute, mode: .systemTotal,
            at: start.addingTimeInterval(8)).coveredSeconds, 4, accuracy: 0.000_1)
    }

    // MARK: Settings

    func testStoredSettingValuesRoundTripAndUnknownValuesAreRejected() {
        XCTAssertEqual(RefreshInterval.allCases.map(\.rawValue), [1, 2, 5, 10])
        XCTAssertEqual(RefreshInterval.allCases.map(\.label), ["1 second", "2 seconds", "5 seconds", "10 seconds"])
        for invalid in [0, -1, 3, .nan, .infinity] { XCTAssertNil(RefreshInterval(rawValue: invalid)) }
        XCTAssertEqual(DisplayMode(rawValue: "system"), .systemTotal)
        XCTAssertEqual(DisplayMode(rawValue: "battery"), .battery)
        XCTAssertNil(DisplayMode(rawValue: "adapter"))
        XCTAssertEqual(BatteryIconStyle.allCases.map(\.rawValue), ["dark", "light"])
    }

    /// Timers have 50% tolerance, so the slowest allowed tick must still count as continuous.
    func testEveryRefreshIntervalToleratesALateTimer() {
        for interval in RefreshInterval.allCases {
            let model = MenuDashboardModel(energyStore: nil, activityStore: nil)
            let reading = SMC.resolvePowerData(system: 10, battery: nil, info: [:])
            let gap = interval.rawValue * 1.5
            let maximumGap = max(15, interval.rawValue * 2.5) // Matches AppDelegate.refreshReading.
            model.record(reading, at: start, maximumGap: maximumGap)
            model.record(reading, at: start.addingTimeInterval(gap), maximumGap: maximumGap)
            XCTAssertEqual(model.energyHistory.summary(for: .minute, mode: .systemTotal,
                at: start.addingTimeInterval(gap)).coveredSeconds, gap, accuracy: 0.000_1)
        }
    }
}
