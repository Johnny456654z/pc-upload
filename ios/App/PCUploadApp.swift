import SwiftUI

@MainActor @Observable
final class AppModel {
    enum Tab { case folders, uploads, settings }

    static let shared = AppModel()
    let connection = PCConnection()
    let engine: UploadEngine
    var tab = Tab.folders
    /// The folder currently being filled from the photo picker.
    var picking: PickTarget?

    private init() { engine = UploadEngine(connection: connection) }
}

struct PickTarget: Identifiable {
    let path: String
    var id: String { path }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AppModel.shared.engine.restore()
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        BackgroundTransport.shared.wakeCompletion = completionHandler
    }
}

@main
struct PCUploadApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.connection)
                .environment(model.engine)
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: model.engine.becameActive()
            case .background: model.engine.enteredBackground()
            default: break
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            FoldersTab()
                .tabItem { Label("Folders", systemImage: "folder.fill") }
                .tag(AppModel.Tab.folders)
            UploadsView()
                .tabItem { Label("Uploads", systemImage: "arrow.up.circle.fill") }
                .badge(model.engine.remaining)
                .tag(AppModel.Tab.uploads)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .tag(AppModel.Tab.settings)
        }
        .fullScreenCover(item: $model.picking) { PickerView(folder: $0.path) }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await model.connection.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}
