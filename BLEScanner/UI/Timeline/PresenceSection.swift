import BLECore
import Charts
import SwiftUI

/// When this device was in range, by day, over the last week.
/// Only times the app was scanning can say anything; the rest is "not scanning".
struct PresenceSection: View {
    let history: ProfileHistory?

    private struct Bar: Identifiable {
        var id: String
        var day: String
        var startHour: Double
        var endHour: Double
        var kind: PresenceTimeline.Kind
    }

    private func segments(_ history: ProfileHistory) -> [PresenceTimeline.Segment] {
        let calendar = Calendar.current
        let now = Date()
        let start = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now))!
        return PresenceTimeline.build(
            sightings: history.presenceTimes, sessions: history.scanSessions, range: DateInterval(start: start, end: now),
            presenceTolerance: 300, sessionGapTolerance: ThrottlePolicy().longestHeartbeat)
    }

    private func bars(_ segments: [PresenceTimeline.Segment]) -> [Bar] {
        var result: [Bar] = []
        for (day, daySegments) in PresenceTimeline.splitByDay(segments, calendar: .current) {
            let label = day.formatted(.dateTime.weekday(.abbreviated).day())
            for segment in daySegments {
                let start = segment.interval.start.timeIntervalSince(day) / 3600
                var end = segment.interval.end.timeIntervalSince(day) / 3600
                // A few minutes is invisible on a 24-hour axis; draw short stays at least 15 minutes wide.
                if segment.kind == .present { end = min(24, max(end, start + 0.25)) }
                result.append(Bar(id: "\(label)-\(segment.interval.start.timeIntervalSince1970)", day: label,
                                  startHour: start, endHour: end, kind: segment.kind))
            }
        }
        // Draw "in range" last so it sits on top of the grey it was widened over.
        return result.sorted { ($0.kind == .present ? 1 : 0) < ($1.kind == .present ? 1 : 0) }
    }

    private func seconds(_ kind: PresenceTimeline.Kind, _ segments: [PresenceTimeline.Segment]) -> TimeInterval {
        segments.filter { $0.kind == kind }.reduce(0) { $0 + $1.interval.duration }
    }

    private func format(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    var body: some View {
        Section {
            if let history {
                let segments = segments(history)
                Chart(bars(segments)) { bar in
                    BarMark(xStart: .value("From", bar.startHour), xEnd: .value("To", bar.endHour), y: .value("Day", bar.day),
                            height: .ratio(0.75))
                        .foregroundStyle(by: .value("State", bar.kind.rawValue))
                }
                .chartForegroundStyleScale([
                    PresenceTimeline.Kind.present.rawValue: Color.green,
                    PresenceTimeline.Kind.absent.rawValue: Color.gray,
                    PresenceTimeline.Kind.notScanning.rawValue: Color.gray.opacity(0.15),
                ])
                .chartXScale(domain: 0...24)
                .chartXAxis {
                    AxisMarks(values: [0, 6, 12, 18, 24]) { value in
                        AxisGridLine()
                        AxisValueLabel { if let hour = value.as(Int.self) { Text("\(hour):00") } }
                    }
                }
                .frame(height: 250)
                Text("This week: in range for \(format(seconds(.present, segments))) of the \(format(seconds(.present, segments) + seconds(.absent, segments))) the app was scanning.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        } header: {
            Text("Presence (last 7 days)")
        } footer: {
            Text("Green: in range. Grey: the app was scanning and didn't hear it. Pale: the app wasn't scanning, so we don't know.")
        }
    }
}
