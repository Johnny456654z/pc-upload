import AppIntents
import Foundation
import Photos
import UniformTypeIdentifiers

/// An error Shortcuts can show in words.
struct ShortcutProblem: Error, CustomLocalizedStringResourceConvertible {
    let text: String
    var localizedStringResource: LocalizedStringResource { "\(text)" }
}

// MARK: Choices

struct FolderEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "PC Folder"
    static let defaultQuery = FolderQuery()
    /// Path inside the main folder, like "Vacation/Italy".
    let id: String
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(id.replacingOccurrences(of: "/", with: " › "))", image: .init(systemName: "folder.fill"))
    }
}

struct FolderQuery: EntityStringQuery {
    /// A saved shortcut keeps working even if the PC is off when it's opened.
    func entities(for ids: [String]) async throws -> [FolderEntity] { ids.map { FolderEntity(id: $0) } }

    func suggestedEntities() async throws -> [FolderEntity] {
        let client = try await Self.pc()
        do {
            let top = try await client.list("").folders
            var found: [FolderEntity] = []
            for folder in top {
                found.append(FolderEntity(id: folder.path))
                if folder.folders > 0 { found += try await client.list(folder.path).folders.map { FolderEntity(id: $0.path) } }
            }
            return found
        } catch { throw ShortcutProblem(text: error.localizedDescription) }
    }

    /// Typing a new name works too. The PC creates the folder when the first file arrives.
    func entities(matching text: String) async throws -> [FolderEntity] {
        let typed = text.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "/")
        var found = ((try? await suggestedEntities()) ?? []).filter { $0.id.localizedCaseInsensitiveContains(typed) }
        if !typed.isEmpty, !found.contains(where: { $0.id.caseInsensitiveCompare(typed) == .orderedSame }) { found.append(FolderEntity(id: typed)) }
        return found
    }

    @MainActor static func pc() async throws -> PCClient {
        let connection = AppModel.shared.connection
        if connection.client == nil { await connection.connect() }
        if let client = connection.client { return client }
        if case .found = connection.state { throw ShortcutProblem(text: "Open PC Upload and connect to your PC first.") }
        if case .failed(let problem) = connection.state { throw ShortcutProblem(text: problem.localizedDescription) }
        throw ShortcutProblem(text: PCError.offline.localizedDescription)
    }
}

struct PhoneEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "iPhone"
    static let defaultQuery = PhoneQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", image: .init(systemName: "iphone")) }
}

struct PhoneQuery: EntityQuery {
    func entities(for ids: [String]) async throws -> [PhoneEntity] {
        let nearby = await Self.nearby()
        return ids.map { id in PhoneEntity(id: id, name: nearby.first { $0.id == id }?.name ?? "iPhone") }
    }
    func suggestedEntities() async throws -> [PhoneEntity] {
        await Self.nearby().map { PhoneEntity(id: $0.id, name: $0.name) }
    }

    /// Gives phones a few seconds to answer, since the app may have only just been started.
    @MainActor static func nearby() async -> [PhoneTarget] {
        let list = AppModel.shared.nearby
        if list.phones.isEmpty { list.start() }
        for _ in 0..<20 where list.phones.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
        return list.phones
    }
}

enum MediaKind: String, AppEnum {
    case everything, photos, videos
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Media"
    static let caseDisplayRepresentations: [MediaKind: DisplayRepresentation] = [
        .everything: "photos and videos", .photos: "photos", .videos: "videos"
    ]
}

enum Period: String, AppEnum {
    case day, week, month, always
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Period"
    static let caseDisplayRepresentations: [Period: DisplayRepresentation] = [
        .day: "the last day", .week: "the last week", .month: "the last month", .always: "any time"
    ]
    var start: Date? {
        switch self {
        case .day: .now.addingTimeInterval(-86_400)
        case .week: .now.addingTimeInterval(-7 * 86_400)
        case .month: .now.addingTimeInterval(-31 * 86_400)
        case .always: nil
        }
    }
}

// MARK: Actions

struct SendNewPhotosIntent: AppIntent {
    static let title: LocalizedStringResource = "Send New Photos to PC"
    static let description = IntentDescription("Sends photos and videos that haven't been sent to your PC yet. Opens the app, so it can handle thousands.")
    static let openAppWhenRun = true

    @Parameter(title: "Folder") var folder: FolderEntity
    @Parameter(title: "Send", default: .everything) var kind: MediaKind
    @Parameter(title: "Taken in", default: .week) var period: Period

    static var parameterSummary: some ParameterSummary {
        Summary("Send new \(\.$kind) from \(\.$period) to \(\.$folder)")
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard access == .authorized || access == .limited else {
            throw ShortcutProblem(text: "Allow PC Upload to access Photos in the iPhone's Settings app.")
        }
        let model = AppModel.shared
        let skip = Set(model.engine.sent.keys).union(model.engine.queuedForPC)
        let start = period.start, kind = kind
        let fresh = await Task.detached { () -> [PHAsset] in
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            if let start { options.predicate = NSPredicate(format: "creationDate >= %@", start as NSDate) }
            let result = PHAsset.fetchAssets(with: options)
            return result.objects(at: IndexSet(integersIn: 0..<result.count)).filter { asset in
                let isPhoto = asset.mediaType == .image && kind != .videos
                let isVideo = asset.mediaType == .video && kind != .photos
                return (isPhoto || isVideo) && !skip.contains(asset.localIdentifier)
            }
        }.value
        guard !fresh.isEmpty else { return .result(value: 0, dialog: "Nothing new to send.") }
        await model.engine.add(fresh, to: folder.id)
        model.tab = .uploads
        return .result(value: fresh.count, dialog: "Sending \(fresh.count) to \(folder.id.folderName).")
    }
}

struct SendFilesToPCIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Files to PC"
    static let description = IntentDescription("Sends photos, videos or any other files to a folder on your PC without opening the app. Best for smaller batches, because iOS limits how long this can run.")

    @Parameter(title: "Files", supportedTypeIdentifiers: ["public.item"], inputConnectionBehavior: .connectToPreviousIntentResult)
    var files: [IntentFile]
    @Parameter(title: "Folder") var folder: FolderEntity

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$files) to \(\.$folder)") }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let client = try await FolderQuery.pc()
        try await FileBatch.send(files, client: client, folder: folder.id, toPhone: false)
        return .result(value: files.count, dialog: "Sent \(files.count) to \(folder.id.folderName).")
    }
}

struct SendToPhoneIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Photos to iPhone"
    static let description = IntentDescription("Sends photos and videos to another iPhone that has Receive open in PC Upload.")

    @Parameter(title: "Photos", supportedTypeIdentifiers: ["public.image", "public.movie"], inputConnectionBehavior: .connectToPreviousIntentResult)
    var files: [IntentFile]
    @Parameter(title: "iPhone") var phone: PhoneEntity

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$files) to \(\.$phone)") }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let target = phone
        guard await PhoneQuery.nearby().contains(where: { $0.id == target.id }) else {
            throw ShortcutProblem(text: "\(target.name) isn't receiving. Open PC Upload on it and tap Receive.")
        }
        let client: PCClient
        do { client = try await AppModel.shared.nearby.client(for: target.id) }
        catch PCError.notAllowed { throw ShortcutProblem(text: "Open PC Upload and connect to \(target.name) once first.") }
        catch { throw ShortcutProblem(text: "Couldn't connect to \(target.name).") }
        try await FileBatch.send(files, client: client, folder: "", toPhone: true)
        return .result(value: files.count, dialog: "Sent \(files.count) to \(target.name).")
    }
}

struct CreatePCFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "Create PC Folder"
    static let description = IntentDescription("Makes a folder on your PC and passes it to the next action. If it already exists, that one is used.")

    @Parameter(title: "Name") var name: String
    @Parameter(title: "Inside") var parent: FolderEntity?

    static var parameterSummary: some ParameterSummary { Summary("Create PC folder \(\.$name) inside \(\.$parent)") }

    func perform() async throws -> some IntentResult & ReturnsValue<FolderEntity> {
        let client = try await FolderQuery.pc()
        let inside = parent?.id ?? "", wanted = name
        do {
            return .result(value: FolderEntity(id: try await client.createFolder(wanted, in: inside).path))
        } catch PCError.server(status: 409, message: _) {
            let existing = try? await client.list(inside).folders.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
            guard let existing else { throw ShortcutProblem(text: "Couldn't use the folder \(wanted).") }
            return .result(value: FolderEntity(id: existing.path))
        } catch { throw ShortcutProblem(text: error.localizedDescription) }
    }
}

struct ReceiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Receive on This iPhone"
    static let description = IntentDescription("Opens PC Upload ready to receive from another iPhone.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        AppModel.shared.tab = .phones
        AppModel.shared.receiving = true
        return .result()
    }
}

struct UploadShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SendNewPhotosIntent(), phrases: ["Send new photos with \(.applicationName)", "Back up photos with \(.applicationName)"],
                    shortTitle: "Send New Photos", systemImageName: "arrow.up.circle.fill")
        AppShortcut(intent: ReceiveIntent(), phrases: ["Receive with \(.applicationName)"],
                    shortTitle: "Receive", systemImageName: "square.and.arrow.down.fill")
    }
}

// MARK: Sending

private enum FileBatch {
    static func send(_ files: [IntentFile], client: PCClient, folder: String, toPhone: Bool) async throws {
        for (n, file) in files.enumerated() {
            do {
                try await send(file, client: client, folder: folder, toPhone: toPhone)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ShortcutProblem(text: "Sent \(n) of \(files.count). \(error.localizedDescription)")
            }
        }
    }

    private static func send(_ file: IntentFile, client: PCClient, folder: String, toPhone: Bool) async throws {
        let original = file.fileURL
        let scoped = original?.startAccessingSecurityScopedResource() ?? false
        defer { if scoped { original?.stopAccessingSecurityScopedResource() } }
        // Some actions pass data rather than a file.
        let temporary = URL.temporaryDirectory.appending(path: UUID().uuidString)
        if original == nil { try file.data.write(to: temporary) }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let source = original ?? temporary

        let type = file.type ?? UTType(filenameExtension: (file.filename as NSString).pathExtension)
        let group = toPhone ? UUID().uuidString : nil
        let role = toPhone ? (type?.conforms(to: .movie) == true ? "video" : "photo") : nil
        try await FileSender(client: client).send(file: source, name: file.filename, folder: folder, date: await MediaDate.taken(source),
                                                  group: group, role: role) { _ in }
        if let group { try await client.save(group: group, parts: 1) }
    }
}
