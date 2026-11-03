import BLECore
import Charts
import SwiftUI
import UIKit

/// Which device the finder is looking for: a live device's track ID.
struct FindTarget: Identifiable, Hashable {
    let id: UUID
}

/// Drives the finder: reads the live signal, beeps faster as it gets
/// stronger, and records signal per compass direction during a sweep.
@MainActor @Observable
final class FinderModel {
    let trackID: UUID
    private(set) var meter = SignalMeter()
    private(set) var sweep = DirectionSweep()
    private(set) var isSweeping = false
    /// Degrees turned since the sweep started (to tell when a full circle is done).
    private(set) var degreesTurned = 0.0
    private(set) var now = Date()

    let heading = HeadingProvider()
    private let beeper = Beeper()
    private let haptics = UIImpactFeedbackGenerator(style: .rigid)
    private var lastIngested = Date.distantPast
    private var lastHeading: Double?
    private var nextBeep = Date.distantPast

    init(trackID: UUID) {
        self.trackID = trackID
    }

    var strength: Double { meter.smoothed.map(SignalMeter.strength) ?? 0 }
    var isLost: Bool { meter.isLost(now: now) }

    func run(app: AppModel, sound: @escaping () -> Bool, vibration: @escaping () -> Bool) async {
        app.isFinding = true
        beeper.start()
        haptics.prepare()
        defer {
            beeper.stop()
            heading.stop()
            app.isFinding = false
        }
        while !Task.isCancelled {
            now = Date()
            ingest(app.live.devices[trackID])
            if !isLost, now >= nextBeep, let smoothed = meter.smoothed {
                let level = SignalMeter.strength(rssi: smoothed)
                if sound() { beeper.beep(pitch: SignalMeter.beepPitch(strength: level)) }
                if vibration() { haptics.impactOccurred(intensity: 0.3 + 0.7 * level) }
                nextBeep = now.addingTimeInterval(SignalMeter.beepInterval(strength: level))
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    /// Takes the samples that arrived since last time (a few per second).
    private func ingest(_ device: LiveDevice?) {
        guard let device else { return }
        for sample in device.rssiHistory where sample.time > lastIngested {
            meter.add(rssi: sample.rssi, at: sample.time)
            lastIngested = sample.time
            if isSweeping, let heading = heading.heading, let smoothed = meter.smoothed {
                sweep.add(heading: heading, rssi: smoothed)
            }
        }
        if isSweeping, let current = heading.heading {
            if let lastHeading {
                var delta = current - lastHeading
                if delta > 180 { delta -= 360 }
                if delta < -180 { delta += 360 }
                degreesTurned += abs(delta)
            }
            lastHeading = current
        }
    }

    func startSweep() {
        sweep = DirectionSweep()
        degreesTurned = 0
        lastHeading = nil
        isSweeping = true
        heading.start()
    }

    func stopSweep() {
        isSweeping = false
        heading.stop()
    }

    func resetPeak() { meter.resetPeak() }
}

/// "Find this device": a hot/cold meter with beeps, plus a compass sweep.
struct FinderView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("finder.sound") private var sound = true
    @AppStorage("finder.vibration") private var vibration = true
    @State private var model: FinderModel

    init(trackID: UUID) {
        _model = State(initialValue: FinderModel(trackID: trackID))
    }

    var body: some View {
        let device = app.live.devices[model.trackID]
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 4) {
                        Text(device?.displayName ?? "Device").font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                        if let device {
                            Text(device.name == nil ? device.kind : device.category.rawValue)
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    MeterRing(model: model, txPower: device?.advertisement.txPowerLevel)
                    TrendLabel(model: model)
                    SignalSparkline(samples: model.meter.samples, now: model.now)
                    if let peak = model.meter.peak {
                        HStack {
                            Label("Strongest so far: \(Int(peak)) dBm", systemImage: "arrow.up.to.line")
                            Spacer()
                            Button("Reset") { model.resetPeak() }.buttonStyle(.bordered).controlSize(.small)
                        }
                        .font(.callout)
                    }
                    DirectionCard(model: model)
                    tips
                }
                .padding()
            }
            .navigationTitle("Find")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .topBarLeading) {
                    Toggle(isOn: $sound) { Label("Sound", systemImage: sound ? "speaker.wave.2.fill" : "speaker.slash") }
                    Toggle(isOn: $vibration) { Label("Vibration", systemImage: vibration ? "iphone.radiowaves.left.and.right" : "iphone.slash") }
                }
            }
            .toggleStyle(.button)
        }
        .task {
            await model.run(app: app, sound: { UserDefaults.standard.object(forKey: "finder.sound") as? Bool ?? true },
                            vibration: { UserDefaults.standard.object(forKey: "finder.vibration") as? Bool ?? true })
        }
    }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Tips").font(.headline)
            Text("• Move slowly and pause for a second at each step: the signal jumps around, and the reading needs a moment to settle.")
            Text("• Faster, higher beeps mean a stronger signal. If it fades, step back to where it was strongest and try another direction.")
            Text("• Close up, check low and high: under cushions, in bags, behind furniture. A device in a pocket or bag can seem twice as far away as it is.")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The big hot/cold ring.
struct MeterRing: View {
    let model: FinderModel
    let txPower: Int?

    var body: some View {
        let lost = model.isLost
        let strength = model.strength
        let colour = lost ? Color.secondary : Color(hue: 0.33 * strength, saturation: 0.85, brightness: 0.9)
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.15), lineWidth: 22)
            Circle()
                .trim(from: 0, to: lost ? 0 : max(0.02, strength))
                .stroke(colour, style: StrokeStyle(lineWidth: 22, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: strength)
            VStack(spacing: 4) {
                if lost {
                    Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Lost the signal").font(.headline)
                    Text("Go back to where it was strongest").font(.caption).foregroundStyle(.secondary)
                } else if let smoothed = model.meter.smoothed {
                    let metres = DistanceEstimator.metres(rssi: smoothed, txPower: txPower)
                    Text(DistanceEstimator.label(metres: metres)).font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                    Text(DistanceEstimator.proximity(metres: metres).rawValue).font(.headline).foregroundStyle(colour)
                    Text("\(Int(smoothed)) dBm").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                    Text("Listening…").font(.caption).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .padding(30)
        }
        .frame(width: 240, height: 240)
        .accessibilityElement(children: .combine)
    }
}

struct TrendLabel: View {
    let model: FinderModel

    var body: some View {
        let trend = model.isLost ? nil : model.meter.trend(now: model.now)
        let (image, colour): (String, Color) = switch trend {
        case .warmer: ("arrow.up.circle.fill", .green)
        case .colder: ("arrow.down.circle.fill", .orange)
        case .steady: ("equal.circle.fill", .secondary)
        case nil: ("ellipsis.circle", .secondary)
        }
        Label(trend?.rawValue ?? "Move to see the trend", systemImage: image)
            .font(.title3.weight(.semibold))
            .foregroundStyle(colour)
            .contentTransition(.symbolEffect(.replace))
    }
}

struct SignalSparkline: View {
    let samples: [SignalMeter.Sample]
    let now: Date

    var body: some View {
        Chart(samples, id: \.time) { sample in
            LineMark(x: .value("Seconds ago", sample.time.timeIntervalSince(now)), y: .value("dBm", sample.rssi))
                .interpolationMethod(.monotone)
        }
        .chartXScale(domain: -30...0)
        .chartYScale(domain: -100 ... -30)
        .chartXAxisLabel("last 30 seconds")
        .chartYAxis { AxisMarks(values: [-90, -70, -50]) }
        .frame(height: 110)
    }
}

/// Turn on the spot to find which way the signal comes from.
struct DirectionCard: View {
    let model: FinderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Direction").font(.headline)
                Spacer()
                if model.isSweeping {
                    Button("Stop") { model.stopSweep() }.buttonStyle(.bordered)
                    Button("Start over") { model.startSweep() }.buttonStyle(.bordered)
                }
            }
            if !model.heading.isAvailable {
                Text("This device has no compass, so it can't point the way. (The Simulator doesn't have one.)")
                    .font(.callout).foregroundStyle(.secondary)
            } else if !model.isSweeping {
                Text("Hold the phone flat against your chest and turn slowly on the spot, a full circle in about 20 seconds. Your body blocks Bluetooth, so the signal is strongest when you face the device.")
                    .font(.callout).foregroundStyle(.secondary)
                Button { model.startSweep() } label: {
                    Label("Find direction", systemImage: "location.north.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else {
                HStack(alignment: .center, spacing: 16) {
                    CompassRose(sweep: model.sweep, heading: model.heading.heading ?? 0)
                        .frame(width: 150, height: 150)
                    VStack(alignment: .leading, spacing: 6) {
                        if let best = model.sweep.bestHeading, let heading = model.heading.heading {
                            let turn = Self.relative(best - heading)
                            Image(systemName: "arrow.up")
                                .font(.system(size: 44, weight: .bold))
                                .foregroundStyle(.green)
                                .rotationEffect(.degrees(turn))
                                .animation(.easeOut(duration: 0.2), value: turn)
                            Text(abs(turn) < 20 ? "Straight ahead" : (turn > 0 ? "Turn right \(Int(abs(turn)))°" : "Turn left \(Int(abs(turn)))°"))
                                .font(.headline)
                            Text("Strongest \(Int(model.sweep.contrast)) dB above the weakest direction.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if model.sweep.coverage >= 0.6 {
                            Text("No clear direction yet").font(.headline)
                            Text("The signal is about the same all round. Walk a few steps and sweep again, or it may be very close.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Keep turning slowly…").font(.headline)
                            ProgressView(value: model.sweep.coverage).frame(maxWidth: 140)
                            Text("\(Int(model.degreesTurned))° turned").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding()
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    /// An angle folded into -180…180.
    static func relative(_ degrees: Double) -> Double {
        var value = degrees.truncatingRemainder(dividingBy: 360)
        if value > 180 { value -= 360 }
        if value < -180 { value += 360 }
        return value
    }
}

/// Signal strength per compass direction, drawn relative to where the phone points (up = ahead).
struct CompassRose: View {
    let sweep: DirectionSweep
    let heading: Double

    var body: some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2
            let bins = sweep.smoothedBins
            let values = bins.compactMap { $0 }
            let low = values.min() ?? -100, high = values.max() ?? -30
            let span = max(1, high - low)
            let width = 360 / Double(DirectionSweep.binCount)
            for (index, value) in bins.enumerated() {
                let start = Double(index) * width - heading - 90
                var wedge = Path()
                wedge.move(to: centre)
                wedge.addArc(center: centre, radius: radius, startAngle: .degrees(start), endAngle: .degrees(start + width), clockwise: false)
                wedge.closeSubpath()
                if let value {
                    let level = (value - low) / span
                    context.fill(wedge, with: .color(Color(hue: 0.33 * level, saturation: 0.8, brightness: 0.9).opacity(0.35 + 0.65 * level)))
                } else {
                    context.fill(wedge, with: .color(.secondary.opacity(0.12)))
                }
            }
            // Where the phone is pointing.
            var ahead = Path()
            ahead.move(to: CGPoint(x: centre.x, y: centre.y - radius - 2))
            ahead.addLine(to: CGPoint(x: centre.x - 7, y: centre.y - radius + 12))
            ahead.addLine(to: CGPoint(x: centre.x + 7, y: centre.y - radius + 12))
            ahead.closeSubpath()
            context.fill(ahead, with: .color(.primary))
            context.fill(Path(ellipseIn: CGRect(x: centre.x - 4, y: centre.y - 4, width: 8, height: 8)), with: .color(.primary))
        }
        .accessibilityLabel("Signal strength by direction")
    }
}
