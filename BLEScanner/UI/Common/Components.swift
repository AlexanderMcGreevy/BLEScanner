import BLECore
import SwiftUI

extension DeviceCategory {
    var systemImage: String {
        switch self {
        case .audio: "hifispeaker.fill"
        case .lighting: "lightbulb.fill"
        case .sensor: "thermometer.medium"
        case .tracker: "tag.fill"
        case .phoneOrWearable: "iphone"
        case .unknown: "questionmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .audio: .purple
        case .lighting: .yellow
        case .sensor: .teal
        case .tracker: .orange
        case .phoneOrWearable: .blue
        case .unknown: .gray
        }
    }
}

struct CategoryIcon: View {
    let category: DeviceCategory

    var body: some View {
        Image(systemName: category.systemImage)
            .font(.title3)
            .foregroundStyle(category.tint)
            .frame(width: 32)
    }
}

/// Four bars, like the phone's own signal icon. RSSI is in dBm: -50 is strong, -90 is weak.
struct SignalBars: View {
    let rssi: Int

    private var bars: Int {
        switch rssi {
        case (-60)...: 4
        case (-70)...: 3
        case (-80)...: 2
        case (-90)...: 1
        default: 0
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(index < bars ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(width: 4, height: CGFloat(5 + index * 4))
            }
        }
        .accessibilityLabel("Signal \(bars) of 4 bars")
    }
}

struct StatusBanner: View {
    let message: String
    var systemImage = "exclamationmark.triangle.fill"

    var body: some View {
        Label(message, systemImage: systemImage)
            .font(.callout)
            .foregroundStyle(.orange)
    }
}

struct Tag: View {
    let text: String
    var color: Color = .accentColor

    init(_ text: String, color: Color = .accentColor) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Raw hex in a monospaced font, selectable so it can be copied.
struct HexText: View {
    let data: Data

    var body: some View {
        Text(data.isEmpty ? "(empty)" : Hex.spaced(data))
            .font(.system(.footnote, design: .monospaced))
            .textSelection(.enabled)
    }
}

extension UUID {
    /// First 8 characters, enough to tell devices apart on screen.
    var short: String { String(uuidString.prefix(8)) }
}

enum Labels {
    static func company(_ id: UInt16?) -> String? {
        guard let id else { return nil }
        let label = BluetoothNames.companyIDLabel(id)
        if let name = BluetoothNames.bundled.companyName(id) { return "\(name) (\(label))" }
        return "Unregistered company \(label)"
    }

    static func service(_ uuid: String) -> String {
        BluetoothNames.bundled.serviceName(uuid) ?? "Unknown service"
    }

    static func characteristic(_ uuid: String) -> String {
        BluetoothNames.bundled.characteristicName(uuid) ?? "Unknown characteristic"
    }

    static func descriptor(_ uuid: String) -> String {
        BluetoothNames.bundled.descriptorName(uuid) ?? "Unknown descriptor"
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
