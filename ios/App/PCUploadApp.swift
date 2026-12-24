import SwiftUI

@MainActor @Observable
final class AppModel {
    enum Tab { case folders, phones, uploads, settings }

    static let shared = AppModel()
    let connection = PCConnection()
    let nearby = NearbyPhones()
    let receiver = PhoneReceiver()
    let engine: UploadEngine
    var tab = Tab.folders
    var receiving = ProcessInfo.processInfo.arguments.contains("--receive")
    /// The folder or iPhone currently being filled from the photo picker.
    var picking: PickTarget?

    private init() {
        engine = UploadEngine(connection: connection, nearby: nearby)
        if receiving { tab = .phones }
    }
}

struct PickTarget: Identifiable {
    let path: String
    var phone: PhoneTarget?
    var id: String { phone?.id ?? path }
    var title: String { phone.map { "\($0.name)" } ?? "\(path.folderName)" }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Self.styleBars()
        AppModel.shared.engine.restore()
        return true
    }

    /// Flat black bars with the same wide lettering as the rest of the app.
    private static func styleBars() {
        let quiet = UIColor(white: 0.52, alpha: 1)
        let tabs = UITabBarAppearance()
        tabs.configureWithOpaqueBackground()
        tabs.backgroundColor = .black
        tabs.shadowColor = .clear
        let font = UIFont.systemFont(ofSize: 10, weight: .semibold, width: .expanded)
        let item = tabs.stackedLayoutAppearance
        item.normal.iconColor = quiet
        item.normal.titleTextAttributes = [.foregroundColor: quiet, .font: font]
        item.selected.iconColor = .white
        item.selected.titleTextAttributes = [.foregroundColor: UIColor.white, .font: font]
        for state in [item.normal, item.selected] {
            state.badgeBackgroundColor = .white
            state.badgeTextAttributes = [.foregroundColor: UIColor.black]
        }
        UITabBar.appearance().standardAppearance = tabs
        UITabBar.appearance().scrollEdgeAppearance = tabs

        let top = UINavigationBarAppearance()
        top.configureWithOpaqueBackground()
        top.backgroundColor = .black
        top.shadowColor = .clear
        top.titleTextAttributes = [.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 18, weight: .bold, width: .expanded)]
        UINavigationBar.appearance().standardAppearance = top
        UINavigationBar.appearance().scrollEdgeAppearance = top
        UINavigationBar.appearance().compactAppearance = top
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
                .environment(model.nearby)
                .environment(model.receiver)
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active:
                model.nearby.start()
                model.engine.becameActive()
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
                .tabItem { Label("PC", systemImage: "desktopcomputer") }
                .tag(AppModel.Tab.folders)
            PhonesView()
                .tabItem { Label("iPhones", systemImage: "iphone") }
                .tag(AppModel.Tab.phones)
            UploadsView()
                .tabItem { Label("Uploads", systemImage: "arrow.up") }
                .badge(model.engine.remaining)
                .tag(AppModel.Tab.uploads)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
                .tag(AppModel.Tab.settings)
        }
        .fullScreenCover(item: $model.picking) { PickerView(target: $0).appStyle() }
        .appStyle()
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await model.connection.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}
