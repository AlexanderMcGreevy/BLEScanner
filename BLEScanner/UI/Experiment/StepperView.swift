import BLECore
import SwiftUI

/// E5: try a series of values on one characteristic, one tap per value.
/// Nothing advances or sends by itself; leaving the screen ends the session.
struct StepperView: View {
    enum ModeChoice: String, CaseIterable, Identifiable {
        case countUp = "Count up (1 byte)"
        case bitWalk = "One bit at a time"
        case list = "My own list"
        var id: String { rawValue }
    }

    let model: GATTModel
    let target: WriteTarget
    let writeType: WriteType
    let autoSnapshotDefault: Bool

    @Environment(AppModel.self) private var app
    @State private var choice = ModeChoice.countUp
    @State private var startHex = "00"
    @State private var bitBytes = 1
    @State private var listText = ""
    @State private var session: StepperSession?
    @State private var confirmedOpening = false
    @State private var assessment: WriteRiskAssessment?
    @State private var lastResult: WriteResult?
    @State private var lastRecord: ExperimentRecord?
    @State private var lastChanges: [SnapshotComparison.Change]?
    @State private var autoSnapshot = true

    private var mode: StepperMode? {
        switch choice {
        case .countUp: (try? HexInput.parse(startHex).get()).flatMap(\.first).map { .countUp(from: $0) }
        case .bitWalk: .bitWalk(byteCount: bitBytes)
        case .list:
            .list(listText.split(whereSeparator: \.isNewline).compactMap { try? HexInput.parse(String($0)).get() })
        }
    }

    var body: some View {
        Form {
            if session != nil, confirmedOpening {
                running
            } else {
                setup
            }
        }
        .navigationTitle("Stepper")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { autoSnapshot = autoSnapshotDefault }
        // Leaving the screen ends the session.
        .onDisappear { session = nil; confirmedOpening = false }
    }

    private var setup: some View {
        Group {
            WriteSummarySection(target: target, request: target.request(Data([0x00]), writeType))
            Section {
                Picker("Values", selection: $choice) {
                    ForEach(ModeChoice.allCases) { Text($0.rawValue).tag($0) }
                }
                switch choice {
                case .countUp:
                    TextField("Start at (hex)", text: $startHex).font(.body.monospaced())
                case .bitWalk:
                    Stepper("\(bitBytes) byte\(bitBytes == 1 ? "" : "s") wide", value: $bitBytes, in: 1...4)
                case .list:
                    TextField("One value per line, e.g. A0 01", text: $listText, axis: .vertical)
                        .font(.body.monospaced()).lineLimit(3...10)
                }
                if let values = mode?.values, !values.isEmpty {
                    Text("\(values.count) values: " + values.prefix(6).map(Hex.spaced).joined(separator: ", ") + (values.count > 6 ? ", …" : ""))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                CheckboxRow(title: "Snapshot before and after each", isOn: $autoSnapshot)
            } header: {
                Text("Which values")
            } footer: {
                Text("Each value is sent only when you tap Send, and a value can't be sent twice from here. There is no automatic advance and no timer.")
            }
            Section {
                Button("I've checked the target: start") {
                    guard let mode else { return }
                    session = StepperSession(mode: mode)
                    confirmedOpening = true
                    Task { await refreshAssessment() }
                }
                .disabled(mode?.values.isEmpty ?? true)
            } footer: {
                Text("This is the one confirmation for the stepper. After it, each Send button tap counts as the confirmation for that one value, and the full target stays on screen.")
            }
        }
    }

    @ViewBuilder
    private var running: some View {
        let current = self.session?.current
        Section {
            Label("These values are unexplored. Nobody has shown they're safe.", systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.orange)
        }
        if let current {
            WriteSummarySection(target: target, request: target.request(current, writeType))
        }
        Section {
            HStack {
                Text("Value \((self.session?.index ?? 0) + 1) of \(self.session?.values.count ?? 0)")
                Spacer()
                Text("Sent: \(self.session?.sendCount ?? 0)").monospacedDigit()
            }
            .font(.callout)
            if let assessment { RiskLabelView(assessment: assessment) }
            if assessment?.level == .blocked, !app.firmwareWritesAllowed {
                Text("Blocked: firmware-update channel. Turn on “Allow firmware-update writes” in Settings to continue.")
                    .font(.caption).foregroundStyle(.red)
            } else if assessment?.needsAcknowledgement ?? true {
                CheckboxRow(title: "I understand nobody has shown this value is safe", isOn: Binding(
                    get: { self.session?.acknowledged ?? false },
                    set: { self.session?.setAcknowledged($0) }))
            }
            Button {
                send()
            } label: {
                Label(self.session?.currentWasSent ?? false ? "Sent" : "Send", systemImage: "paperplane.fill")
                    .font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canSend)
            HStack {
                Button("Back") { self.session?.back(); Task { await refreshAssessment() } }
                    .disabled((self.session?.index ?? 0) == 0)
                Spacer()
                Button("Stop", role: .destructive) { self.session?.stop() }
                Spacer()
                Button("Next value") { self.session?.next(); Task { await refreshAssessment() } }
                    .disabled((self.session?.index ?? 0) + 1 >= (self.session?.values.count ?? 0))
            }
            .buttonStyle(.bordered)
            if self.session?.isStopped ?? false {
                Text("Stopped. Go back to start a new session.").font(.caption).foregroundStyle(.secondary)
            }
        }
        if let lastResult {
            WriteResultSection(result: lastResult, record: lastRecord, changes: lastChanges)
        }
        if let lastRecord { AnnotationSection(record: lastRecord) }
    }

    private var canSend: Bool {
        guard let session, !model.isWriting, model.isConnected, app.experimentModeOn, model.isPinned else { return false }
        if assessment?.level == .blocked, !app.firmwareWritesAllowed { return false }
        return session.canSend(needsAcknowledgement: assessment?.needsAcknowledgement ?? true)
    }

    private func refreshAssessment() async {
        guard let current = session?.current, let connection = model.activeSession else { return }
        assessment = await app.writer.assess(target.request(current, writeType), on: connection)
    }

    /// One tap, one write: mints a fresh token for exactly this value and sends it.
    private func send() {
        guard var session, let current = session.current, let assessment,
              session.markSent(needsAcknowledgement: assessment.needsAcknowledgement) else { return }
        let acknowledged = session.acknowledged
        self.session = session
        let request = target.request(current, writeType)
        let token = app.writer.mintToken(for: request, shownLevel: assessment.level, acknowledged: acknowledged)
        Task {
            let (result, record) = await model.runExperiment(request, token: token, app: app, autoSnapshot: autoSnapshot,
                                                             stepperSessionID: session.id)
            lastResult = result
            lastRecord = record
            if let record { lastChanges = await changes(around: record, app: app) } else { lastChanges = nil }
        }
    }
}
