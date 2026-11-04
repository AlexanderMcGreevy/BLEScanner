import BLECore
import SwiftUI

/// Everything about one write target, for the confirmation sheet and the stepper.
struct WriteTarget: Hashable {
    var deviceName: String
    var peripheralID: UUID
    var target: CharacteristicRef
    var characteristicID: String
    var serviceLabel: String
    var userDescription: String?
    var supportedTypes: [WriteType]

    func request(_ bytes: Data, _ type: WriteType) -> WriteRequest {
        WriteRequest(peripheralID: peripheralID, target: target, characteristicID: characteristicID, bytes: bytes, writeType: type)
    }
}

extension GATTModel {
    func writeTarget(_ id: String, app: AppModel) -> WriteTarget? {
        guard let characteristic = characteristic(id), let service = service(of: id), let target = refs[id] else { return nil }
        let name = app.live.device(forPeripheral: peripheralID)?.displayName ?? "This device"
        return WriteTarget(deviceName: name, peripheralID: peripheralID, target: target, characteristicID: id,
                           serviceLabel: "\(Labels.service(service.uuid)) (\(service.uuid))",
                           userDescription: characteristic.userDescription,
                           supportedTypes: WriteType.supported(by: characteristic.properties))
    }
}

/// E2: compose a value for one writable characteristic, confirm it, send it, see what changed.
struct WritePanelView: View {
    let model: GATTModel
    let characteristicID: String
    var prefill: Data?
    var prefillType: WriteType?

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("experiment.autoSnapshot") private var autoSnapshot = true
    @State private var hex = ""
    @State private var writeType = WriteType.withResponse
    @State private var assessment: WriteRiskAssessment?
    @State private var maximumLength: Int?
    @State private var knownHere: [KnownCommand] = []
    @State private var confirming: WriteRequest?
    @State private var lastResult: WriteResult?
    @State private var lastRecord: ExperimentRecord?
    @State private var lastChanges: [SnapshotComparison.Change]?
    @State private var showingStepper = false
    /// The confirmation sheet's tick-box. Kept here so screen refreshes behind the sheet can't reset it.
    @State private var acknowledged = false

    /// Worked out once: reading it live would redraw this screen with every packet heard.
    @State private var target: WriteTarget?
    private var parsed: Result<Data, HexInput.Problem> { HexInput.parse(hex, maximumLength: maximumLength) }
    private var bytes: Data? { try? parsed.get() }
    private var missing: String? {
        ExperimentStatusView.missing(modeOn: app.experimentModeOn, pinned: model.isPinned, connected: model.isConnected)
    }

    static let quickFills: [[UInt8]] = [[0x00], [0x01], [0xFF], [0x00, 0x00], [0x01, 0x00]]

    var body: some View {
        NavigationStack {
            Form {
                if let target {
                    Section {
                        LabeledContent("Device", value: target.deviceName)
                        LabeledContent("Characteristic") {
                            VStack(alignment: .trailing) {
                                Text(target.userDescription ?? Labels.characteristic(target.target.characteristicUUID))
                                Text(target.target.characteristicUUID).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        LabeledContent("Service", value: target.serviceLabel).font(.callout)
                        ExperimentStatusView(modeOn: app.experimentModeOn, pinned: model.isPinned, connected: model.isConnected)
                    }
                    typeSection(target)
                    valueSection
                    if let assessment, bytes != nil {
                        Section("Write risk") { RiskLabelView(assessment: assessment) }
                    }
                    Section {
                        CheckboxRow(title: "Snapshot before and after", isOn: $autoSnapshot)
                        Button {
                            if let bytes {
                                acknowledged = false
                                confirming = target.request(bytes, writeType)
                            }
                        } label: {
                            Label("Review and send…", systemImage: "paperplane").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(bytes == nil || missing != nil || model.isWriting)
                        if let missing { Text(missing).font(.caption).foregroundStyle(.orange) }
                        Button("Step through values…") { showingStepper = true }
                            .disabled(missing != nil)
                    } footer: {
                        Text("Every write is one tap and one confirmation. The value is read back before and after, and any notifications in the next two seconds are shown. Everything is saved in the journal.")
                    }
                    if model.isWriting {
                        Section { ProgressView("Sending and watching for a reaction…") }
                    }
                    if let lastResult {
                        WriteResultSection(result: lastResult, record: lastRecord, changes: lastChanges, onPutBack: { before in
                            hex = Hex.spaced(before)
                        })
                    }
                    if let lastRecord {
                        AnnotationSection(record: lastRecord)
                    }
                } else {
                    Text("This characteristic isn't on the connected device any more.")
                }
            }
            .navigationTitle("Write")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $confirming) { request in
                if let target, let assessment {
                    ConfirmWriteSheet(target: target, request: request, assessment: assessment,
                                      firmwareAllowed: app.firmwareWritesAllowed, acknowledged: $acknowledged) {
                        send(request, acknowledged: acknowledged)
                    }
                }
            }
            .navigationDestination(isPresented: $showingStepper) {
                if let target {
                    StepperView(model: model, target: target, writeType: writeType, autoSnapshotDefault: autoSnapshot)
                }
            }
        }
        .task {
            target = model.writeTarget(characteristicID, app: app)
            if let prefill { hex = Hex.spaced(prefill) }
            let types = target?.supportedTypes ?? []
            writeType = prefillType.flatMap { types.contains($0) ? $0 : nil } ?? types.first ?? .withResponse
            await refreshFacts()
        }
        .onChange(of: hex) { Task { await refreshAssessment() } }
        .onChange(of: writeType) { Task { await refreshFacts() } }
    }

    private func typeSection(_ target: WriteTarget) -> some View {
        Section {
            if target.supportedTypes.count > 1 {
                Picker("Write type", selection: $writeType) {
                    ForEach(target.supportedTypes, id: \.self) { Text($0.label).tag($0) }
                }
            } else if let only = target.supportedTypes.first {
                LabeledContent("Write type", value: only.label)
            }
            Text(writeType.explanation).font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("How to send")
        } footer: {
            if target.supportedTypes.count > 1 {
                Text("This characteristic accepts both. “With response” is the default because the device's answer tells you something.")
            }
        }
    }

    private var valueSection: some View {
        Section {
            TextField("Bytes in hex, e.g. 01 00", text: $hex)
                .font(.body.monospaced())
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            switch parsed {
            case .success(let data):
                ValueView(data: data)
                Text("\(data.count) byte\(data.count == 1 ? "" : "s")" + (maximumLength.map { " of at most \($0)" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            case .failure(let problem):
                if !hex.isEmpty { Text(problem.message).font(.caption).foregroundStyle(.red) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(Self.quickFills, id: \.self) { value in
                        Button(Hex.spaced(Data(value))) { hex = Hex.spaced(Data(value)) }
                    }
                    ForEach(knownHere) { command in
                        Button { hex = Hex.spaced(command.bytes) } label: {
                            Label(Hex.spaced(command.bytes), systemImage: "checkmark.seal")
                        }
                        .tint(.green)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .font(.caption.monospaced())
            }
        } header: {
            Text("Value")
        } footer: {
            if !knownHere.isEmpty { Text("Green values are known commands for this characteristic.") }
        }
    }

    private func refreshFacts() async {
        guard let session = model.activeSession else { return }
        maximumLength = await app.writer.maximumWriteLength(writeType, on: session)
        if let target {
            knownHere = ((try? await app.persistence.gateFacts(forPeripheral: model.peripheralID))?.known ?? KnownCommands())
                .written(to: target.target)
        }
        await refreshAssessment()
    }

    private func refreshAssessment() async {
        guard let target, let bytes, let session = model.activeSession else { return }
        assessment = await app.writer.assess(target.request(bytes, writeType), on: session)
    }

    private func send(_ request: WriteRequest, acknowledged: Bool) {
        guard let assessment else { return }
        let token = app.writer.mintToken(for: request, shownLevel: assessment.level, acknowledged: acknowledged)
        Task {
            let (result, record) = await model.runExperiment(request, token: token, app: app, autoSnapshot: autoSnapshot)
            lastResult = result
            lastRecord = record
            if let record { lastChanges = await changes(around: record, app: app) } else { lastChanges = nil }
        }
    }
}

/// What changed anywhere on the device between the snapshots taken around a write.
@MainActor
func changes(around record: ExperimentRecord, app: AppModel) async -> [SnapshotComparison.Change]? {
    guard let beforeID = record.beforeSnapshotID, let afterID = record.afterSnapshotID,
          let before = try? await app.persistence.snapshot(beforeID),
          let after = try? await app.persistence.snapshot(afterID) else { return nil }
    return SnapshotComparison.compare(before, after)
}


extension WriteRequest: @retroactive Identifiable {
    public var id: String { "\(peripheralID)-\(characteristicID)-\(bytes.base64EncodedString())-\(writeType.rawValue)" }
}

/// The confirmation for one write. No "don't ask again".
struct ConfirmWriteSheet: View {
    let target: WriteTarget
    let request: WriteRequest
    let assessment: WriteRiskAssessment
    let firmwareAllowed: Bool
    @Binding var acknowledged: Bool
    let onSend: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var blockedByFirmwareSetting: Bool { assessment.level == .blocked && !firmwareAllowed }
    private var canSend: Bool { !blockedByFirmwareSetting && (!assessment.needsAcknowledgement || acknowledged) }

    var body: some View {
        NavigationStack {
            Form {
                WriteSummarySection(target: target, request: request)
                Section("Write risk") {
                    RiskLabelView(assessment: assessment)
                    if blockedByFirmwareSetting {
                        Text("Blocked. To send it anyway, turn on “Allow firmware-update writes” in Settings (it resets when you leave the app).")
                            .font(.callout).foregroundStyle(.red)
                    } else if assessment.needsAcknowledgement {
                        CheckboxRow(title: "I understand nobody has shown this is safe", isOn: $acknowledged)
                    }
                }
            }
            .navigationTitle("Send this?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        onSend()
                        dismiss()
                    }
                    .disabled(!canSend)
                }
            }
        }
        .presentationDetents([.large])
    }
}

/// The full target and bytes, shown whenever a write is about to happen.
struct WriteSummarySection: View {
    let target: WriteTarget
    let request: WriteRequest

    var body: some View {
        Section("What will be sent") {
            LabeledContent("Device", value: target.deviceName)
            LabeledContent("Device ID") { Text(target.peripheralID.short).monospaced() }
            LabeledContent("Service", value: target.serviceLabel).font(.callout)
            VStack(alignment: .leading, spacing: 2) {
                Text("Characteristic").font(.caption).foregroundStyle(.secondary)
                Text(target.target.label)
                if let description = target.userDescription { Text("The device calls it “\(description)”").font(.caption) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Bytes").font(.caption).foregroundStyle(.secondary)
                ValueView(data: request.bytes)
            }
            LabeledContent("Write type", value: request.writeType.label)
        }
    }
}

/// What came back from a write: success or the exact error, before/after, notifications.
struct WriteResultSection: View {
    let result: WriteResult
    let record: ExperimentRecord?
    /// Everything that changed on the device between the snapshots around the write.
    var changes: [SnapshotComparison.Change]?
    var onPutBack: ((Data) -> Void)?

    var body: some View {
        Section("Result") {
            switch result {
            case .refused(let refusal):
                Label(refusal.message, systemImage: "hand.raised.fill").foregroundStyle(.orange)
                Text("Nothing was sent.").font(.caption).foregroundStyle(.secondary)
            case .sent, .failed:
                if let record { ExperimentOutcomeView(record: record) }
            }
            if let changes {
                VStack(alignment: .leading, spacing: 6) {
                    Text(changes.isEmpty ? "Nothing else on the device changed."
                         : changes.count == 1 ? "1 characteristic changed:" : "\(changes.count) characteristics changed:")
                        .font(.caption.weight(.semibold))
                    ForEach(changes) { change in
                        HStack(alignment: .top) {
                            Text(Labels.characteristic(change.target.characteristicUUID)).font(.caption2)
                            Spacer()
                            HighlightedHex(data: change.before, highlight: change.changedIndices)
                            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                            HighlightedHex(data: change.after, highlight: change.changedIndices)
                        }
                    }
                }
            }
            if let record, let before = record.before, let onPutBack {
                Button("Put the previous value back…") { onPutBack(before) }
                Text("Fills in the value read before this write. It still needs its own confirmation, and it isn't a true undo: the device may already have acted on the write.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The outcome, read-backs and notifications of one experiment.
struct ExperimentOutcomeView: View {
    let record: ExperimentRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(record.outcome.title, systemImage: record.outcome.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .foregroundStyle(record.outcome.succeeded ? .green : .red)
                .font(.subheadline.weight(.semibold))
            if let explanation = record.outcome.explanation {
                Text(explanation.meaning).font(.caption)
            }
            if let domain = record.outcome.errorDomain, let code = record.outcome.errorCode {
                Text("\(domain) \(code)" + (record.outcome.errorMessage.map { ": \($0)" } ?? ""))
                    .font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if record.before != nil || record.after != nil {
                HStack(alignment: .top) {
                    VStack(alignment: .leading) {
                        Text("Before").font(.caption2).foregroundStyle(.secondary)
                        HighlightedHex(data: record.before, highlight: SnapshotComparison.changedBytes(record.before, record.after))
                    }
                    Spacer()
                    VStack(alignment: .leading) {
                        Text("After").font(.caption2).foregroundStyle(.secondary)
                        HighlightedHex(data: record.after, highlight: SnapshotComparison.changedBytes(record.before, record.after))
                    }
                }
                Text(record.before == record.after ? "The value didn't change." : "The value changed (orange bytes).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if record.notificationsAfter.isEmpty {
                Text("No notifications in the next two seconds.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Notifications that followed:").font(.caption).foregroundStyle(.secondary)
                ForEach(Array(record.notificationsAfter.enumerated()), id: \.offset) { _, notification in
                    HStack {
                        Text(String(format: "+%.1fs", notification.timestamp.timeIntervalSince(record.timestamp)))
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        Text(Labels.characteristic(notification.target.characteristicUUID)).font(.caption2)
                        Spacer()
                        Text(Hex.spaced(notification.value)).font(.caption.monospaced())
                    }
                }
            }
        }
    }
}

/// Hex with some bytes highlighted (the ones that changed).
struct HighlightedHex: View {
    let data: Data?
    let highlight: Set<Int>

    var body: some View {
        if let data, !data.isEmpty {
            [UInt8](data).enumerated().reduce(Text("")) { text, element in
                let byte = Text(String(format: "%02X", element.element) + " ")
                    .foregroundStyle(highlight.contains(element.offset) ? Color.orange : Color.primary)
                    .fontWeight(highlight.contains(element.offset) ? .bold : .regular)
                return text + byte
            }
            .font(.caption.monospaced())
            .textSelection(.enabled)
        } else {
            Text(data == nil ? "(not readable)" : "(empty)").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The owner's tags and note on a journal entry.
struct AnnotationSection: View {
    let record: ExperimentRecord
    @Environment(AppModel.self) private var app
    @State private var tags: Set<ExperimentRecord.Tag> = []
    @State private var note = ""
    @State private var loadedFor: UUID?

    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(ExperimentRecord.Tag.allCases) { tag in
                        Button(tag.rawValue) {
                            if tags.contains(tag) { tags.remove(tag) } else { tags.insert(tag) }
                            save()
                        }
                        .buttonStyle(.bordered)
                        .tint(tags.contains(tag) ? .accentColor : .secondary)
                        .controlSize(.small)
                    }
                }
            }
            TextField("What happened? (screen, sound, beep, anything)", text: $note, axis: .vertical)
                .lineLimit(2...5)
                .onSubmit(save)
            Button("Save note", action: save).disabled(note == record.note && Set(record.tags) == tags)
        } header: {
            Text("What did the device do?")
        } footer: {
            Text("This is how bytes get meaning. Saved with the experiment in the journal.")
        }
        .onAppear(perform: load)
        .onChange(of: record.id) { load() }
    }

    private func load() {
        guard loadedFor != record.id else { return }
        loadedFor = record.id
        tags = Set(record.tags)
        note = record.note
    }

    private func save() {
        let id = record.id, tags = ExperimentRecord.Tag.allCases.filter(tags.contains), note = note
        Task { await app.perform { try await $0.annotateExperiment(id, tags: tags, note: note) } }
    }
}
