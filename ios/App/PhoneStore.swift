import CryptoKit
import Foundation
import Photos

struct ReceiveError: Error {
    var status: Int
    var message: String
    var offset: Int64?
}

/// Holds arriving files until every part of a photo is here and checked, then adds it to Photos.
actor PhoneStore {
    private struct Part {
        var body: PCClient.BeginBody
        var file: URL
    }
    private struct Memory: Codable {
        var groups: Set<String> = []
        /// Checksum of each file already saved, and the photo it became.
        var files: [String: String] = [:]
    }

    private let folder = URL.cachesDirectory.appending(path: "Incoming")
    private let memoryFile = URL.applicationSupportDirectory.appending(path: "received.json")
    private var open: [String: PCClient.BeginBody] = [:]
    private var ready: [String: Part] = [:]
    /// Parts skipped because Photos already has them, by group.
    private var skipped: [String: Set<String>] = [:]
    /// Photos already here that couldn't take newly added text, by group.
    private var lostText: Set<String> = []
    private var memory = Memory()

    init() {
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? files.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: memoryFile), let saved = try? JSONDecoder().decode(Memory.self, from: data) { memory = saved }
        // Half-finished files are kept for a week so they can resume. Finished ones from an earlier run get sent again.
        for file in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if file.pathExtension != "part" || changed < .now.addingTimeInterval(-7 * 86_400) { try? files.removeItem(at: file) }
        }
    }

    nonisolated static func freeBytes() -> Int64 {
        let values = try? URL.cachesDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    func begin(_ body: PCClient.BeginBody) async throws -> PCClient.Begin {
        guard let group = body.group, let role = body.role, body.size >= 0, body.sha256.count == 64 else {
            throw ReceiveError(status: 400, message: "The other iPhone needs the latest version of the app.")
        }
        let id = String(PCClient.hex(SHA256.hash(data: Data("\(group)\n\(role)\n\(body.size)\n\(body.sha256)".utf8))).prefix(32))
        if ready[id] != nil { return .init(status: "have", id: id, offset: body.size, name: body.name) }
        if alreadyInPhotos(body.sha256) {
            skipped[group, default: []].insert(id)
            // The photo is here, but text may have been added to it since.
            if let details = body.details, details.hasText, let photo = memory.files[body.sha256],
               await !PhotoDetails.addMissing(details, to: photo) { lostText.insert(group) }
            return .init(status: "have", id: id, offset: body.size, name: body.name)
        }
        var offset = length(part(id))
        if offset > body.size {
            try? FileManager.default.removeItem(at: part(id))
            offset = 0
        }
        // Adding to Photos briefly needs room for a second copy.
        guard Self.freeBytes() > (body.size - offset) + body.size + 200_000_000 else {
            throw ReceiveError(status: 507, message: "The other iPhone doesn't have enough free space.")
        }
        open[id] = body
        return .init(status: "upload", id: id, offset: offset, name: body.name)
    }

    /// Where to write the next chunk, or an error saying where to resume.
    func prepareChunk(_ id: String, offset: Int64, length count: Int64) throws -> URL {
        guard let body = open[id] else { throw ReceiveError(status: 404, message: "This upload needs to start again.") }
        let file = part(id)
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let have = length(file)
        guard have == offset else { throw ReceiveError(status: 409, message: "Resuming from a different point.", offset: have) }
        guard offset + count <= body.size else { throw ReceiveError(status: 400, message: "More data than expected.") }
        return file
    }

    func finish(_ id: String) throws -> PCClient.Finished {
        guard let body = open[id] else { throw ReceiveError(status: 404, message: "This upload needs to start again.") }
        let file = part(id)
        guard length(file) == body.size else { throw ReceiveError(status: 409, message: "The file isn't complete yet.", offset: length(file)) }
        guard try FileSender.checksum(file) == body.sha256 else {
            try? FileManager.default.removeItem(at: file)
            throw ReceiveError(status: 422, message: "The file didn't match the original.")
        }
        let ext = (body.name as NSString).pathExtension.filter { $0.isLetter || $0.isNumber }
        let done = folder.appending(path: "\(id).\(ext.isEmpty || ext == "part" ? "dat" : ext)")
        try? FileManager.default.removeItem(at: done)
        try FileManager.default.moveItem(at: file, to: done)
        ready[id] = Part(body: body, file: done)
        open[id] = nil
        return .init(name: body.name)
    }

    /// Adds a photo once all its files are here.
    func save(_ group: String, expecting count: Int) async throws -> (added: Bool, keptText: Bool) {
        if memory.groups.contains(group) { return (false, true) } // Saved before, but the reply got lost.
        let parts = ready.filter { $0.value.body.group == group }
        guard count > 0, parts.count + (skipped[group]?.count ?? 0) >= count else {
            throw ReceiveError(status: 409, message: "Receiving was interrupted. Send this one again.")
        }
        let main = parts.values.filter { $0.body.role?.hasPrefix("edited") == false }
        let edited = parts.values.filter { $0.body.role?.hasPrefix("edited") == true }
        var added = false, keptText = lostText.remove(group) == nil
        do {
            for set in [main, edited] {
                guard let (id, kept) = try await Self.addToPhotos(set.map { ($0.body, $0.file) }) else { continue }
                added = true
                if !kept { keptText = false }
                for part in set { memory.files[part.body.sha256] = id }
            }
        } catch {
            throw ReceiveError(status: 400, message: "The other iPhone couldn't add this to Photos.")
        }
        memory.groups.insert(group)
        skipped[group] = nil
        for (id, part) in parts {
            try? FileManager.default.removeItem(at: part.file)
            ready[id] = nil
        }
        try? JSONEncoder().encode(memory).write(to: memoryFile, options: .atomic)
        return (added, keptText)
    }

    private static func addToPhotos(_ parts: [(PCClient.BeginBody, URL)]) async throws -> (id: String, keptText: Bool)? {
        let types: [String: PHAssetResourceType] = [
            "photo": .photo, "video": .video, "pairedVideo": .pairedVideo, "alternatePhoto": .alternatePhoto,
            "editedPhoto": .photo, "editedVideo": .video, "editedPairedVideo": .pairedVideo
        ]
        let typed = parts.compactMap { part in types[part.0.role ?? ""].map { ($0, part.0, part.1) } }
        guard typed.contains(where: { $0.0 == .photo || $0.0 == .video }) else { return nil }
        var id: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            if let ms = parts.first?.0.modifiedMs, ms > 0 { request.creationDate = Date(timeIntervalSince1970: Double(ms) / 1000) }
            for (type, body, file) in typed {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = body.name
                request.addResource(with: type, fileURL: file, options: options)
            }
            id = request.placeholderForCreatedAsset?.localIdentifier
        }
        guard let id else { return nil }
        // Added afterwards, so that trouble with a caption can never cost the photo itself.
        guard let details = typed.compactMap({ $0.1.details }).first else { return (id, true) }
        let kept = await PhotoDetails.save(details, to: id)
        return (id, kept)
    }

    private func alreadyInPhotos(_ sha: String) -> Bool {
        guard let id = memory.files[sha] else { return false }
        if PhotoLibrary.asset(id) != nil { return true }
        memory.files[sha] = nil
        return false
    }

    private func part(_ id: String) -> URL { folder.appending(path: "\(id).part") }

    private func length(_ file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
