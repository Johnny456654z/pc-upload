import Foundation

/// Settings shared by the app and the share sheet.
enum AppConfig {
    private static let baseGroup = "group.com.pcupload.app"

    /// Sideloading tools often rename the app group, and some drop it. Without one, the share
    /// sheet still works from the values built into the app.
    static let defaults: UserDefaults = {
        let renamed = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        for group in renamed + [baseGroup]
        where FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil {
            if let shared = UserDefaults(suiteName: group) { return shared }
        }
        return .standard
    }()

    static var builtInKey: String { info("PUSecret") }

    static var key: String {
        get { text("key") ?? builtInKey }
        set { defaults.set(newValue, forKey: "key") }
    }
    static var autoFind: Bool {
        get { defaults.object(forKey: "autoFind") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoFind") }
    }
    static var manualAddress: String {
        get { text("manualAddress") ?? "" }
        set { defaults.set(newValue, forKey: "manualAddress") }
    }
    static var lastAddress: String {
        get { text("lastAddress") ?? info("PUAddress") }
        set { defaults.set(newValue, forKey: "lastAddress") }
    }
    static var lastShareFolder: String {
        get { text("lastShareFolder") ?? "" }
        set { defaults.set(newValue, forKey: "lastShareFolder") }
    }

    /// Tells iPhones apart, so this one never lists itself.
    static var deviceID: String {
        if let id = text("deviceID") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "deviceID")
        return id
    }
    static var deviceName: String {
        get { text("deviceName") ?? "iPhone \(deviceID.prefix(4))" }
        set { defaults.set(String(newValue.trimmingCharacters(in: .whitespaces).prefix(40)), forKey: "deviceName") }
    }

    private static func text(_ name: String) -> String? {
        guard let value = defaults.string(forKey: name), !value.isEmpty else { return nil }
        return value
    }
    private static func info(_ name: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: name) as? String ?? ""
    }
}

extension Int64 {
    /// "48.6 GB"
    var fileSize: String { formatted(.byteCount(style: .file)) }
}

extension String {
    /// "Vacation/Italy" reads better as "Italy".
    var folderName: String { split(separator: "/").last.map(String.init) ?? self }
}
