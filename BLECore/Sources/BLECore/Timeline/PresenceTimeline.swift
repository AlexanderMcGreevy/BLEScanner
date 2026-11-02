import Foundation

/// Turns stored sightings and scan sessions into "present / absent / not
/// scanning" stretches of time.
///
/// The app only hears devices while it is open and scanning, so time outside
/// a scan session is shown as "not scanning", never as "absent".
public enum PresenceTimeline {
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case present = "In range"
        case absent = "Not in range"
        case notScanning = "Not scanning"
    }

    public struct Segment: Sendable, Hashable {
        public var kind: Kind
        public var interval: DateInterval
        public init(kind: Kind, interval: DateInterval) {
            self.kind = kind
            self.interval = interval
        }
    }

    /// - Parameters:
    ///   - sightings: times the device was stored as seen.
    ///   - sessions: periods the app was scanning.
    ///   - range: the window to describe.
    ///   - presenceTolerance: sightings closer together than this count as one
    ///     continuous stay. Should be more than the throttle's longest heartbeat.
    ///   - sessionGapTolerance: gaps between scan sessions shorter than this
    ///     are treated as no gap.
    public static func build(sightings: [Date], sessions: [DateInterval], range: DateInterval,
                             presenceTolerance: TimeInterval, sessionGapTolerance: TimeInterval) -> [Segment] {
        let scanning = mergeIntervals(sessions, joiningGapsBelow: sessionGapTolerance, within: range)

        // Group close sightings into stays. A single sighting still gets a
        // small visible width (half the tolerance on each side, clipped).
        var stays: [DateInterval] = []
        let half = presenceTolerance / 2
        for time in sightings.sorted() {
            let start = time.addingTimeInterval(-min(half, 60)), end = time.addingTimeInterval(min(half, 60))
            if let last = stays.last, time.timeIntervalSince(last.end) <= presenceTolerance {
                stays[stays.count - 1] = DateInterval(start: last.start, end: max(last.end, end))
            } else {
                stays.append(DateInterval(start: start, end: end))
            }
        }
        let present = mergeIntervals(stays, joiningGapsBelow: 0, within: range)

        // Cut the range at every boundary and classify each piece by its midpoint.
        var cuts = Set([range.start, range.end])
        for interval in scanning + present { cuts.insert(interval.start); cuts.insert(interval.end) }
        let points = cuts.filter { $0 >= range.start && $0 <= range.end }.sorted()

        var segments: [Segment] = []
        for (a, b) in zip(points, points.dropFirst()) where b > a {
            let mid = a.addingTimeInterval(b.timeIntervalSince(a) / 2)
            let kind: Kind = present.contains { $0.contains(mid) } ? .present
                : scanning.contains { $0.contains(mid) } ? .absent : .notScanning
            if let last = segments.last, last.kind == kind, last.interval.end == a {
                segments[segments.count - 1].interval = DateInterval(start: last.interval.start, end: b)
            } else {
                segments.append(Segment(kind: kind, interval: DateInterval(start: a, end: b)))
            }
        }
        return segments
    }

    /// Splits segments at midnight so each day can be drawn as one row.
    public static func splitByDay(_ segments: [Segment], calendar: Calendar = .current) -> [(day: Date, segments: [Segment])] {
        var byDay: [Date: [Segment]] = [:]
        for segment in segments {
            var start = segment.interval.start
            while start < segment.interval.end {
                let day = calendar.startOfDay(for: start)
                let nextDay = calendar.date(byAdding: .day, value: 1, to: day)!
                let end = min(nextDay, segment.interval.end)
                byDay[day, default: []].append(Segment(kind: segment.kind, interval: DateInterval(start: start, end: end)))
                start = end
            }
        }
        return byDay.keys.sorted().map { ($0, byDay[$0]!) }
    }

    static func mergeIntervals(_ intervals: [DateInterval], joiningGapsBelow gap: TimeInterval, within range: DateInterval) -> [DateInterval] {
        var result: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            let start = max(interval.start, range.start), end = min(interval.end, range.end)
            guard end > start else { continue }
            if let last = result.last, start.timeIntervalSince(last.end) <= gap {
                result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, end))
            } else {
                result.append(DateInterval(start: start, end: end))
            }
        }
        return result
    }
}
