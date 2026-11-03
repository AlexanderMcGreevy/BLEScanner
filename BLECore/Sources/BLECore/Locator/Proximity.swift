import Foundation

/// A rough distance from signal strength.
///
/// Signal strength falls with distance, but walls, bodies, pockets and the
/// device's own transmit power all move it by 10 dB or more, so this is a
/// ballpark ("in the room", "right here"), never a measurement.
public enum DistanceEstimator {
    /// Typical signal strength at 1 m for a phone-class transmitter.
    public static let defaultRSSIAtOneMetre = -60.0
    /// How quickly signal falls with distance (2 in open air, more indoors).
    public static let pathLossExponent = 2.2

    /// Signal strength expected at 1 m. A device that advertises its transmit
    /// power lets us correct for it. Free space alone loses about 41 dB over
    /// 1 m at 2.4 GHz, but a phone's antenna and case lose more, so in practice
    /// a 0 dBm transmitter reads about -60 at 1 m (the same as the default).
    public static func rssiAtOneMetre(txPower: Int?) -> Double {
        guard let txPower, (-40...20).contains(txPower) else { return defaultRSSIAtOneMetre }
        return Double(txPower) + defaultRSSIAtOneMetre
    }

    public static func metres(rssi: Double, txPower: Int?) -> Double {
        let exponent = (rssiAtOneMetre(txPower: txPower) - rssi) / (10 * pathLossExponent)
        return min(100, max(0.1, pow(10, exponent)))
    }

    public static func proximity(metres: Double) -> Proximity {
        switch metres {
        case ..<0.6: .immediate
        case ..<2.5: .near
        case ..<8: .room
        default: .far
        }
    }

    /// "≈ 2 m", rounded so it does not pretend to be precise.
    public static func label(metres: Double) -> String {
        switch metres {
        case ..<1: "< 1 m"
        case ..<10: "≈ \(Int(metres.rounded())) m"
        case ..<30: "≈ \(Int((metres / 5).rounded()) * 5) m"
        default: "> 30 m"
        }
    }
}

public enum Proximity: String, Sendable, CaseIterable, Comparable {
    case immediate = "Right here"
    case near = "Very close"
    case room = "Nearby"
    case far = "Far"

    private var order: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: Proximity, b: Proximity) -> Bool { a.order < b.order }
}

/// The finder's reading of one device's signal: smoothed level, peak, and
/// whether it is getting stronger, plus the beep it should make.
public struct SignalMeter: Sendable {
    public struct Sample: Sendable, Hashable {
        public var time: Date
        public var rssi: Double
    }

    /// Recent raw samples (the last `window` seconds).
    public private(set) var samples: [Sample] = []
    public private(set) var smoothed: Double?
    public private(set) var peak: Double?
    public private(set) var lastHeard: Date?

    public var window: TimeInterval = 30
    /// How much each new sample moves the smoothed value (0…1). Lower is calmer but slower.
    public var smoothing = 0.35

    public init() {}

    public mutating func add(rssi: Int, at time: Date) {
        let value = Double(rssi)
        smoothed = smoothed.map { $0 + (value - $0) * smoothing } ?? value
        peak = max(peak ?? -200, smoothed!)
        lastHeard = time
        samples.append(Sample(time: time, rssi: value))
        let cutoff = time.addingTimeInterval(-window)
        if let first = samples.firstIndex(where: { $0.time >= cutoff }), first > 0 { samples.removeFirst(first) }
    }

    public mutating func resetPeak() { peak = smoothed }

    public func isLost(now: Date, after seconds: TimeInterval = 5) -> Bool {
        lastHeard.map { now.timeIntervalSince($0) > seconds } ?? true
    }

    /// Change in dB per second over the last few seconds (least-squares slope).
    public func slope(now: Date, over seconds: TimeInterval = 4) -> Double? {
        let recent = samples.filter { now.timeIntervalSince($0.time) <= seconds }
        guard recent.count >= 4, let first = recent.first?.time else { return nil }
        let xs = recent.map { $0.time.timeIntervalSince(first) }, ys = recent.map(\.rssi)
        let n = Double(recent.count)
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        let variance = xs.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
        guard variance > 0.25 else { return nil }   // need about a second and a half of spread
        return zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / variance
    }

    public enum Trend: String, Sendable {
        case warmer = "Getting closer"
        case colder = "Getting farther"
        case steady = "Holding steady"
    }

    public func trend(now: Date) -> Trend? {
        guard let slope = slope(now: now) else { return nil }
        if slope > 1.5 { return .warmer }
        if slope < -1.5 { return .colder }
        return .steady
    }

    // MARK: Turning signal into sound

    /// 0 (barely heard, -100 dBm) … 1 (touching, -35 dBm).
    public static func strength(rssi: Double) -> Double {
        min(1, max(0, (rssi + 100) / 65))
    }

    /// Seconds between beeps: about one a second when faint, ten a second when very close.
    public static func beepInterval(strength: Double) -> TimeInterval {
        1.2 * pow(0.1 / 1.2, strength)
    }

    /// Beep pitch in Hz, rising two octaves from faint to close.
    public static func beepPitch(strength: Double) -> Double {
        440 * pow(4, strength)
    }
}

/// Finds which way a device is by turning on the spot.
///
/// Your body blocks Bluetooth well, so with the phone held flat against your
/// chest the signal is strongest when you face the device. Turning slowly
/// through a full circle and recording signal strength per compass direction
/// shows where that is.
public struct DirectionSweep: Sendable {
    public static let binCount = 24   // 15° each
    public private(set) var bins: [Double?] = Array(repeating: nil, count: binCount)
    public private(set) var counts: [Int] = Array(repeating: 0, count: binCount)

    public init() {}

    public static func bin(for heading: Double) -> Int {
        let normalised = (heading.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return Int(normalised / (360 / Double(binCount))) % binCount
    }

    public static func centre(ofBin bin: Int) -> Double { (Double(bin) + 0.5) * 360 / Double(binCount) }

    public mutating func add(heading: Double, rssi: Double) {
        let index = Self.bin(for: heading)
        counts[index] += 1
        // Running mean per direction, leaning towards recent samples once there are a few.
        let weight = max(0.25, 1 / Double(counts[index]))
        bins[index] = bins[index].map { $0 + (rssi - $0) * weight } ?? rssi
    }

    /// Share of directions with at least one sample (0…1).
    public var coverage: Double { Double(bins.compactMap { $0 }.count) / Double(Self.binCount) }

    /// Each direction averaged with its neighbours, so one lucky sample doesn't win.
    public var smoothedBins: [Double?] {
        (0..<Self.binCount).map { index in
            let values = [-1, 0, 1].compactMap { bins[(index + $0 + Self.binCount) % Self.binCount] }
            return bins[index] == nil || values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
    }

    /// Strongest minus weakest direction, in dB.
    public var contrast: Double {
        let values = smoothedBins.compactMap { $0 }
        guard let high = values.max(), let low = values.min() else { return 0 }
        return high - low
    }

    /// The compass heading (degrees) the signal is strongest from, once most of
    /// the circle is covered and the difference is big enough to mean something.
    public var bestHeading: Double? {
        guard coverage >= 0.6, contrast >= 4 else { return nil }
        let smoothed = smoothedBins
        guard let best = smoothed.indices.filter({ smoothed[$0] != nil }).max(by: { smoothed[$0]! < smoothed[$1]! }) else { return nil }
        return Self.centre(ofBin: best)
    }
}
