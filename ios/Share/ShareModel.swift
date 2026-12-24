import AVFoundation
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// Sends what was shared, one file at a time. iOS gives share sheets very little memory,
/// so nothing is ever loaded whole.
@MainActor @Observable
final class ShareModel {
    enum Stage: Equatable { case choosing, sending, done, stopped(String) }

    let connection = PCConnection()
    let nearby = NearbyPhones()
    /// Set when sending to another iPhone instead of a PC folder.
    var phone: PhoneTarget?
    var destination: String { phone?.name ?? folder.folderName }
    private(set) var stage = Stage.choosing
    private(set) var sent = 0
    private(set) var fraction = 0.0
    private(set) var failed: [String] = []
    var folder = AppConfig.lastShareFolder

    @ObservationIgnored private var remaining: [NSItemProvider]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let close: () -> Void
    let count: Int

    init(providers: [NSItemProvider], close: @escaping () -> Void) {
        remaining = providers.filter { Self.mediaType($0) != nil }
        count = remaining.count
        self.close = close
    }

    var progress: Double { (Double(sent + failed.count) + fraction) / Double(max(count, 1)) }

    func start() {
        if phone == nil { AppConfig.lastShareFolder = folder }
        stage = .sending
        task = Task { await run() }
    }

    func cancel() {
        task?.cancel()
        close()
    }

    func finish() { close() }

    private func run() async {
        while let provider = remaining.first {
            do {
                try await send(provider)
                sent += 1
            } catch is CancellationError {
                return
            } catch PCError.offline {
                if let phone { nearby.lost(phone.id) } else { connection.markOffline() }
                stage = .stopped("The connection dropped. Nothing already sent is lost.")
                return
            } catch let error as PCError where error.stopsEverything {
                stage = .stopped(error.localizedDescription)
                return
            } catch {
                failed.append(error.localizedDescription)
            }
            fraction = 0
            remaining.removeFirst()
        }
        stage = .done
    }

    private func send(_ provider: NSItemProvider) async throws {
        let client: PCClient
        if let phone {
            client = try await nearby.client(for: phone.id)
        } else {
            if connection.client == nil { await connection.connect() }
            guard let pc = connection.client else { throw PCError.offline }
            client = pc
        }
        let group = phone == nil ? nil : UUID().uuidString
        let isPhoto = Self.mediaType(provider).flatMap { UTType($0) }?.conforms(to: .image) ?? true
        let file = try await Self.copyOut(provider)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let sender = FileSender(client: client, chunkSize: 4 * 1024 * 1024)
        try await sender.send(file: file, name: file.lastPathComponent, folder: folder, date: await Self.dateTaken(file),
                              group: group, role: group == nil ? nil : isPhoto ? "photo" : "video") { value in
            Task { @MainActor in self.fraction = value }
        }
        if let group { try await client.save(group: group, parts: 1) }
    }

    private static func mediaType(_ provider: NSItemProvider) -> String? {
        provider.registeredTypeIdentifiers.first { id in
            guard let type = UTType(id) else { return false }
            return type.conforms(to: .image) || type.conforms(to: .movie)
        }
    }

    /// The file iOS hands over disappears when the callback returns, so it's copied first.
    private static func copyOut(_ provider: NSItemProvider) async throws -> URL {
        guard let type = mediaType(provider) else { throw CocoaError(.fileReadUnknown) }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                do {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    let copy = folder.appending(path: url.lastPathComponent)
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: copy)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func dateTaken(_ file: URL) async -> Date? {
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy:MM:dd HH:mm:ss"
            return format.date(from: text)
        }
        guard let item = try? await AVURLAsset(url: file).load(.creationDate) else { return nil }
        return try? await item.load(.dateValue)
    }
}
