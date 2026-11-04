import BLECore
import SwiftUI

/// Shown every time experiment mode is switched on.
struct SafetyChecklistSheet: View {
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    private let items = [
        ("drop.triangle", "Water supply turned off"),
        ("arrow.down.to.line", "Drain hose out of the sink or drain, if you can"),
        ("circle.dashed", "Drum empty, door closed"),
        ("hand.raised", "Nothing and nobody near moving parts"),
        ("bolt", "It's plugged in, so the motor could move"),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(items, id: \.1) { item in
                        Label(item.1, systemImage: item.0)
                    }
                } header: {
                    Text("Before experimenting")
                } footer: {
                    Text("Experiment mode lets you send bytes to a device you've marked “My device”. Nobody knows what an unknown value does: it might do nothing, show an error, or start something. This list is a reminder, not a guarantee.")
                }
                Section {
                    Text("Experiment mode switches itself off whenever you leave the app.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Safety checklist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("All done, turn on") {
                        onConfirm()
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Settings: the experiment mode switch, the firmware switch and the journal.
struct ExperimentSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var showingChecklist = false
    @State private var confirmingFirmware = false

    var body: some View {
        Section {
            Toggle("Experiment mode", isOn: Binding(
                get: { app.experimentModeOn },
                set: { on in if on { showingChecklist = true } else { app.disableExperimentMode() } }))
                // Attached to the row: sheets attached to a whole Form section don't always show.
                .sheet(isPresented: $showingChecklist) {
                    SafetyChecklistSheet { app.enableExperimentMode() }
                }
            if app.experimentModeOn {
                Toggle(isOn: Binding(
                    get: { app.firmwareWritesAllowed },
                    set: { on in if on { confirmingFirmware = true } else { app.setFirmwareWritesAllowed(false) } })) {
                    VStack(alignment: .leading) {
                        Text("Allow firmware-update writes")
                        Text("Can permanently break a device").font(.caption).foregroundStyle(.red)
                    }
                }
                .alert("Allow firmware-update writes?", isPresented: $confirmingFirmware) {
                    Button("Allow until I leave the app", role: .destructive) { app.setFirmwareWritesAllowed(true) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Firmware-update channels (Nordic DFU, TI OAD, Silicon Labs OTA and others) reprogram the device. A wrong write can leave it permanently broken. Each write still needs its own confirmation.")
                }
            }
            NavigationLink("Experiment journal") { JournalView(profileID: nil) }
        } header: {
            Text("Experiment mode")
        } footer: {
            Text("Off: the app only listens and reads. On: you can send bytes to devices you've marked “My device”, one confirmed tap at a time. Both switches turn off whenever you leave the app. Snapshots and button-press tests work without it.")
        }
    }
}

/// The three things writing needs, shown plainly with what's missing.
struct ExperimentStatusView: View {
    let modeOn: Bool
    let pinned: Bool
    let connected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row(modeOn, "Experiment mode on", "Experiment mode is off (Settings)")
            row(pinned, "Marked “My device”", "Not marked “My device” (on its page)")
            row(connected, "Connected", "Not connected")
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }

    static func missing(modeOn: Bool, pinned: Bool, connected: Bool) -> String? {
        if !modeOn { return "Turn on Experiment mode in Settings to write." }
        if !pinned { return "Mark this device “My device” on its page to write to it." }
        if !connected { return "Connect to write." }
        return nil
    }

    private func row(_ ok: Bool, _ yes: String, _ no: String) -> some View {
        Label(ok ? yes : no, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle")
            .foregroundStyle(ok ? Color.green : Color.secondary)
    }
}

/// On the device page: the "My device" pin.
struct PinRow: View {
    let detail: ProfileDetail
    let live: LiveDevice?
    let onError: (String?) -> Void
    @Environment(AppModel.self) private var app
    @State private var confirming = false

    var body: some View {
        let pinned = detail.core.isPinned
        Button {
            if pinned {
                Task { onError(await app.perform { [id = detail.summary.id] in try await $0.setPinned(false, for: id) }) }
            } else {
                confirming = true
            }
        } label: {
            HStack {
                Label(pinned ? "My device" : "Mark as “My device”…", systemImage: pinned ? "pin.fill" : "pin")
                Spacer()
                if pinned { Text("Unpin").font(.callout).foregroundStyle(.secondary) }
            }
        }
        .tint(pinned ? .orange : .accentColor)
        .confirmationDialog("Is this your device?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Yes, it's mine: pin it") {
                Task { onError(await app.perform { [id = detail.summary.id] in try await $0.setPinned(true, for: id) }) }
            }
        } message: {
            Text(confirmationText)
        }
    }

    private var confirmationText: String {
        var lines = ["\(detail.summary.displayName)"]
        if let name = detail.fingerprint.name, name != detail.summary.displayName { lines.append("Advertised name: \(name)") }
        if let live { lines.append("Signal: \(live.rssi) dBm, \(DistanceEstimator.label(metres: live.estimatedMetres))") }
        lines.append("ID: \(detail.summary.peripheralIDs.map(\.short).joined(separator: ", "))")
        lines.append("")
        lines.append("Only pin a device you own. Experiment mode can send bytes to pinned devices, and writing to someone else's device (a neighbour's speaker or lock) can cause harm.")
        return lines.joined(separator: "\n")
    }
}

/// A label for a write's risk, never worded as "safe".
struct RiskLabelView: View {
    let assessment: WriteRiskAssessment

    var colour: Color {
        switch assessment.level {
        case .blocked: .red
        case .suspicious: .orange
        case .neverSeen: .yellow
        case .newValue: .blue
        case .seenExactly: .green
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(assessment.level.title, systemImage: assessment.level <= .neverSeen ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(colour)
            Text(assessment.level.meaning).font(.caption)
            ForEach(assessment.reasons, id: \.self) { Text("• " + $0).font(.caption).foregroundStyle(.secondary) }
            ForEach(assessment.reassurance, id: \.self) { Text("✓ " + $0).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colour.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A tick-box. A button rather than a switch: a switch on a sheet over the
/// live-updating Nearby screen can lose its tap when the screen behind redraws.
struct CheckboxRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(alignment: .top) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.title3)
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                Text(title).foregroundStyle(.primary)
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "ticked" : "not ticked")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
