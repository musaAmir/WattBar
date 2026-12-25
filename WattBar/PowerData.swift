import AppKit

/// Missing sensors stay unavailable rather than becoming misleading zero readings.
struct PowerReading {
    let systemTotal: Float?
    let batteryRate: Float?
    let batteryPercent: Int?
    let isCharging: Bool?
    let isOnExternalPower: Bool?
    let adapterInput: Float?

    static let unavailable = PowerReading(systemTotal: nil, batteryRate: nil,
        batteryPercent: nil, isCharging: nil, isOnExternalPower: nil, adapterInput: nil)

    static func resolve(system: Double?, battery: Double?, voltageMV: Double?, currentMA: Double?,
                        percent: Double?, isCharging: Bool?, externalPower: Bool?,
                        adapterWatts: Double? = nil, inputMilliwatts: Double? = nil) -> PowerReading {
        func valid(_ value: Double?) -> Float? {
            guard let value, value.isFinite, value >= 0, value <= Double(Float.greatestFiniteMagnitude) else { return nil }
            return Float(value)
        }
        let calculated: Float?
        if let voltageMV, let currentMA, voltageMV.isFinite, voltageMV > 0, currentMA.isFinite {
            calculated = valid(voltageMV * abs(currentMA) / 1_000_000)
        } else { calculated = nil }
        let measured = battery.flatMap { valid(abs($0)) }
        let batteryRate = measured ?? calculated
        // Only estimate system draw when the registry confirms battery operation.
        let onBattery = externalPower == false && isCharging == false
        // Positive registry current is left over from charging, so it is not what the Mac is drawing.
        let drain = measured ?? ((currentMA ?? 0) <= 0 ? calculated : nil)
        let total = valid(system) ?? (onBattery ? drain : nil)
        // Only use measured DC input. AdapterDetails.Watts is a rating, and PPBR is battery transfer.
        func validInput(_ watts: Double?) -> Float? {
            guard let watts, watts <= 1000 else { return nil } // Reject unsigned error sentinels.
            return valid(watts)
        }
        let input = validInput(adapterWatts) ?? validInput(inputMilliwatts.map { $0 / 1000 })
        let batteryPercent = percent.flatMap { $0.isFinite ? Int(min(100, max(0, $0))) : nil }
        return PowerReading(systemTotal: total, batteryRate: batteryRate, batteryPercent: batteryPercent,
                            // The charging flag can lag behind an unplug.
                            isCharging: externalPower == false && isCharging == true ? false : isCharging,
                            isOnExternalPower: externalPower, adapterInput: input)
    }

    static func hasBattery(installed: Bool?, maximumCapacity: Double?) -> Bool {
        if let installed { return installed }
        return (maximumCapacity ?? 0) > 0
    }

    static func watts(_ value: Float?) -> String {
        guard let value, value.isFinite else { return "— W" }
        return String(format: "%.1f W", value)
    }

    /// The power item shows the wattage as text only; 1.3.0 regressed by adding a bolt icon.
    static func configureMenuBarButton(_ button: NSButton) {
        button.title = watts(nil)
        button.image = nil
        button.imagePosition = .noImage
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }

    func updateMenuBarButton(_ button: NSButton, mode: DisplayMode) {
        let value = mode == .systemTotal ? systemTotal : batteryRate
        let watts = Self.watts(value)
        let input = adapterInput.map { Self.watts($0) }
        let newTitle = watts + (input.map { " · \($0) in" } ?? "")
        let label = "\(mode.label): \(watts)" + (input.map { ", Adapter input: \($0)" } ?? "")
        button.setAccessibilityLabel(label)
        if adapterInput != nil {
            button.toolTip = label
        } else {
            button.toolTip = value == nil ? "This power sensor is unavailable on this Mac." : mode.label
        }
        if button.title != newTitle {
            button.title = newTitle
            button.needsDisplay = true
        }
    }

    var adapterConnected: Bool { isOnExternalPower ?? isCharging ?? false }

    var powerSourceStatus: String {
        if adapterConnected { return "Connected to power" }
        return isOnExternalPower == false ? "Running on battery" : "Power source unavailable"
    }

    var batteryStatus: String {
        if isCharging == true { return "Charging" }
        guard let isOnExternalPower else { return "Power source unavailable" }
        if !isOnExternalPower { return "On Battery" }
        return isCharging == false ? "Plugged In · Not Charging" : "Plugged In"
    }
}

/// Keeps at most one sensor read queued. A read already running may have seen the
/// old power source, so a change during it asks for one more read when it finishes.
struct SensorReadGate {
    private var inFlight = false
    private var rereadRequested = false

    mutating func begin(rereadIfBusy: Bool = false) -> Bool {
        guard inFlight else {
            inFlight = true
            return true
        }
        if rereadIfBusy { rereadRequested = true }
        return false
    }

    /// The running read's result will be thrown away, so another is owed when it finishes.
    mutating func discardCurrentRead() {
        if inFlight { rereadRequested = true }
    }

    /// Returns whether another read is owed.
    mutating func finish() -> Bool {
        defer { inFlight = false; rereadRequested = false }
        return rereadRequested
    }
}

/// SMC float values are little endian; integer and fixed-point values are big endian.
/// Decode bytes explicitly, without unaligned pointer loads or unchecked copies.
enum SMCValueDecoder {
    static func decode(type: String, bytes: [UInt8]) -> Double? {
        let value: Double
        switch (type, bytes.count) {
        case ("flt ", 4):
            let bits = bytes.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << ($1.offset * 8) }
            value = Double(Float(bitPattern: bits))
        case ("ui8 ", 1): value = Double(bytes[0])
        case ("ui16", 2): value = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case ("ui32", 4): value = Double(bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        default:
            let chars = Array(type)
            guard bytes.count == 2, chars.count == 4,
                  chars[1] == "p", chars[0] == "s" || chars[0] == "f",
                  let integer = Int(String(chars[2]), radix: 16),
                  let fraction = Int(String(chars[3]), radix: 16),
                  integer + fraction == (chars[0] == "s" ? 15 : 16) else { return nil }
            let bits = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
            let raw = chars[0] == "s" ? Double(Int16(bitPattern: bits)) : Double(bits)
            value = raw / pow(2, Double(fraction))
        }
        return value.isFinite ? value : nil
    }
}

enum DisplayMode: String, CaseIterable {
    case systemTotal = "system"
    case battery = "battery"
    var label: String { self == .systemTotal ? "System Total" : "Battery" }
}

enum BatteryIconStyle: String, CaseIterable {
    case dark = "dark"
    case light = "light"
    var label: String { self == .dark ? "Black Background" : "White Background" }
}

enum RefreshInterval: Double, CaseIterable {
    case oneSecond = 1, twoSeconds = 2, fiveSeconds = 5, tenSeconds = 10
    var label: String { "\(Int(rawValue)) \(self == .oneSecond ? "second" : "seconds")" }
}

/// A short, bounded history of actual readings. Missing values retain their place
/// in time so a graph can leave gaps instead of implying measured zero power.
struct PowerHistory {
    struct Sample {
        let date: Date
        let systemTotal: Float?
        let batteryRate: Float?
    }

    static let window: TimeInterval = 60
    private static let maximumSamples = 120
    private(set) var samples: [Sample] = []

    mutating func record(_ reading: PowerReading, at date: Date = Date()) {
        if let latest = samples.last, date < latest.date {
            samples.removeAll(keepingCapacity: true)
        }
        let cutoff = date.addingTimeInterval(-Self.window)
        samples.removeAll { $0.date < cutoff }

        func valid(_ value: Float?) -> Float? {
            guard let value, value.isFinite, value >= 0 else { return nil }
            return value
        }
        samples.append(Sample(date: date, systemTotal: valid(reading.systemTotal),
                              batteryRate: valid(reading.batteryRate)))
        if samples.count > Self.maximumSamples {
            samples.removeFirst(samples.count - Self.maximumSamples)
        }
    }

    /// Valid measurements for statistics; use `samples` when drawing time gaps.
    func values(for mode: DisplayMode) -> [Float] {
        samples.compactMap { mode == .systemTotal ? $0.systemTotal : $0.batteryRate }
    }
}
