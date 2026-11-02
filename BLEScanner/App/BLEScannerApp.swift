import SwiftUI

@main
struct BLEScannerApp: App {
    @State private var app: AppModel?
    @State private var startupError: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if let app {
                    RootView().environment(app)
                } else if let startupError {
                    ContentUnavailableView("Couldn't open the database", systemImage: "exclamationmark.triangle",
                                           description: Text(startupError))
                } else {
                    ProgressView("Opening…")
                }
            }
            .task {
                // Unit tests run inside the app; they build their own in-memory stores.
                guard app == nil, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
                do {
                    let model = try await AppModel.make()
                    app = model
                    await model.launch()
                } catch {
                    startupError = error.localizedDescription
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in app?.scenePhaseChanged(phase) }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            Tab("Nearby", systemImage: "dot.radiowaves.left.and.right") { NearbyView() }
            Tab("Profiles", systemImage: "list.star") { ProfilesView() }
            Tab("Settings", systemImage: "gearshape") { SettingsView() }
        }
    }
}

/// Where a tap in a list leads.
enum DeviceRoute: Hashable {
    /// From the Nearby list: the profile may not be resolved yet.
    case peripheral(UUID)
    case profile(UUID)
}
