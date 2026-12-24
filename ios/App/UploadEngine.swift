import Foundation
import Observation
import Photos
import UIKit

struct UploadItem: Codable, Identifiable {
    enum State: String, Codable { case waiting, done, failed }
    var id = UUID()
    var assetID: String
    var size: Int64
    var state = State.waiting
    var error: String?
}

@MainActor @Observable
final class UploadBatch: Identifiable {
    struct Saved: Codable {
        var id: UUID
        var folder: String
        /// Set when this goes to another iPhone instead of the PC.
        var phone: PhoneTarget?
        var created: Date
        var items: [UploadItem]
    }

    let id: UUID
    let folder: String
    let phone: PhoneTarget?
    let created: Date
    let totalBytes: Int64
    private(set) var done = 0
    private(set) var failed = 0
    private(set) var doneBytes: Int64 = 0
    @ObservationIgnored private(set) var items: [UploadItem]
    /// Positions still to do, last one first.
    @ObservationIgnored private var waiting: [Int] = []

    init(_ saved: Saved) {
        id = saved.id
        folder = saved.folder
        phone = saved.phone
        created = saved.created
        items = saved.items
        totalBytes = saved.items.reduce(0) { $0 + $1.size }
        for (i, item) in items.enumerated().reversed() {
            switch item.state {
            case .waiting: waiting.append(i)
            case .done: done += 1; doneBytes += item.size
            case .failed: failed += 1; doneBytes += item.size
            }
        }
    }

    var saved: Saved { Saved(id: id, folder: folder, phone: phone, created: created, items: items) }
    var title: String { phone?.name ?? folder.folderName }
    var count: Int { items.count }
    var isFinished: Bool { done + failed == count }
    var firstError: String? { items.first { $0.state == .failed }?.error }

    func claim() -> Int? { waiting.popLast() }
    func putBack(_ i: Int) { waiting.append(i) }

    func finish(_ i: Int, error: String?) {
        items[i].state = error == nil ? .done : .failed
        items[i].error = error
        if error == nil { done += 1 } else { failed += 1 }
        doneBytes += items[i].size
    }

    func retryFailed() {
        for i in items.indices where items[i].state == .failed {
            items[i].state = .waiting
            items[i].error = nil
            waiting.append(i)
            doneBytes -= items[i].size
        }
        failed = 0
    }
}

struct ActiveUpload: Identifiable {
    enum Phase { case preparing, sending }
    let id: UUID
    let batch: UUID
    let assetID: String
    let size: Int64
    var name = ""
    var phase = Phase.preparing
    /// Share of this photo already on the PC.
    var sent = 0.0
}

struct SentRecord: Codable {
    var date: Date
    var complete: Bool
}

/// The upload queue: three photos at a time, saved to disk, and picked up again after a restart.
@MainActor @Observable
final class UploadEngine {
    private(set) var batches: [UploadBatch] = []
    private(set) var active: [ActiveUpload] = []
    private(set) var paused = false
    /// Why the queue stopped by itself, if it did.
    private(set) var problem: String?
    private(set) var speed = 0.0
    private(set) var sent: [String: SentRecord] = [:]
    /// The last photo sent to each folder, shown as that folder's picture.
    private(set) var lastPhoto: [String: String] = [:]

    @ObservationIgnored let connection: PCConnection
    @ObservationIgnored let nearby: NearbyPhones
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var meter: Task<Void, Never>?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var bytesMoved = 0.0
    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private var grace = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private let continued = ContinuedUpload()
    @ObservationIgnored private let folder = URL.applicationSupportDirectory.appending(path: "Uploads")
    @ObservationIgnored private let scratch = URL.temporaryDirectory.appending(path: "Outgoing")

    init(connection: PCConnection, nearby: NearbyPhones) {
        self.connection = connection
        self.nearby = nearby
        nearby.onChange = { [weak self] in self?.pump() }
    }

    // MARK: What the screens show

    /// The batch being worked on, or else the next one waiting.
    var current: UploadBatch? {
        if let id = active.first?.batch, let batch = batches.first(where: { $0.id == id }) { return batch }
        return batches.first { !$0.isFinished && isReachable($0) } ?? batches.first { !$0.isFinished }
    }

    /// A phone that isn't receiving right now shouldn't hold up everything behind it.
    func isReachable(_ batch: UploadBatch) -> Bool {
        batch.phone.map { nearby.isNearby($0.id) } ?? true
    }
    var isWorking: Bool { !active.isEmpty }
    var remaining: Int { batches.reduce(0) { $0 + $1.count - $1.done - $1.failed } }

    func sentBytes(_ batch: UploadBatch) -> Int64 {
        batch.doneBytes + active.filter { $0.batch == batch.id }.reduce(0) { $0 + Int64(Double($1.size) * $1.sent) }
    }

    func fraction(_ batch: UploadBatch) -> Double {
        if batch.isFinished { return 1 }
        guard batch.totalBytes > 0 else { return Double(batch.done + batch.failed) / Double(max(batch.count, 1)) }
        return min(0.999, Double(sentBytes(batch)) / Double(batch.totalBytes))
    }

    func secondsLeft(_ batch: UploadBatch) -> Double? {
        speed > 50_000 ? Double(batch.totalBytes - sentBytes(batch)) / speed : nil
    }

    // MARK: Actions

    func add(_ assets: [PHAsset], to folder: String, phone: PhoneTarget? = nil) async {
        var items: [UploadItem] = []
        for asset in assets {
            items.append(UploadItem(assetID: asset.localIdentifier, size: await SizeIndex.shared.size(of: asset)))
        }
        guard !items.isEmpty else { return }
        batches.append(UploadBatch(.init(id: UUID(), folder: folder, phone: phone, created: .now, items: items)))
        saveNow()
        resume()
    }

    func pause() {
        paused = true
        tasks.values.forEach { $0.cancel() }
    }

    func resume() {
        paused = false
        problem = nil
        pump()
        if isWorking, !inBackground { continued.begin(self) }
    }

    func retryFailed(_ batch: UploadBatch) {
        batch.retryFailed()
        resume()
    }

    func remove(_ batch: UploadBatch) {
        for upload in active where upload.batch == batch.id { tasks[upload.id]?.cancel() }
        batches.removeAll { $0.id == batch.id }
        saveNow()
    }

    /// Photos in this batch that are safely on the PC in full and unchanged since.
    func deletable(_ batch: UploadBatch) -> [PHAsset] {
        guard batch.phone == nil else { return [] }
        let ids = batch.items.filter { $0.state == .done && sent[$0.assetID]?.complete == true }.map(\.assetID)
        guard !ids.isEmpty else { return [] }
        let found = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        return found.objects(at: IndexSet(integersIn: 0..<found.count)).filter { asset in
            guard let record = sent[asset.localIdentifier] else { return false }
            return (asset.modificationDate ?? .distantPast) <= record.date
        }
    }

    // MARK: Working through the queue

    private func pump() {
        while !paused, active.count < 3, let (batch, index) = nextItem() {
            let item = batch.items[index]
            active.append(ActiveUpload(id: item.id, batch: batch.id, assetID: item.assetID, size: item.size))
            tasks[item.id] = Task {
                await self.process(batch, index)
                self.active.removeAll { $0.id == item.id }
                self.tasks[item.id] = nil
                self.saveSoon()
                self.pump()
            }
        }
        ScreenAwake.set("upload", isWorking && UploadOptions.keepAwake)
        if isWorking {
            startMeter()
        } else {
            meter?.cancel()
            meter = nil
            speed = 0
            saveNow()
            endGrace()
        }
    }

    private func nextItem() -> (UploadBatch, Int)? {
        for batch in batches where isReachable(batch) {
            if let index = batch.claim() { return (batch, index) }
        }
        return nil
    }

    private func process(_ batch: UploadBatch, _ index: Int) async {
        let item = batch.items[index]
        do {
            let started = Date.now
            let assetID = item.assetID
            let plan = await Task.detached { () -> (ExportPlan, PhotoDetails, Date?)? in
                guard let asset = PhotoLibrary.asset(assetID) else { return nil }
                return (PhotoLibrary.plan(for: asset, livePhotos: UploadOptions.livePhotos, edits: UploadOptions.edits), PhotoDetails(asset), asset.creationDate)
            }.value
            guard let (export, details, taken) = plan, !export.pieces.isEmpty else {
                batch.finish(index, error: "This photo is no longer on your iPhone.")
                return
            }
            for (n, piece) in export.pieces.enumerated() {
                try await send(piece, details: details, date: taken, batch: batch, item: item, part: n, of: export.pieces.count)
            }
            if let phone = batch.phone {
                try await nearby.client(for: phone.id).save(group: item.id.uuidString, parts: export.pieces.count)
            } else {
                sent[item.assetID] = SentRecord(date: started, complete: export.isComplete)
                // Folders above it show it too.
                var path = batch.folder
                while !path.isEmpty {
                    lastPhoto[path] = item.assetID
                    path = path.split(separator: "/").dropLast().joined(separator: "/")
                }
            }
            batch.finish(index, error: nil)
        } catch is CancellationError {
            batch.putBack(index)
        } catch PCError.offline {
            // Only phones get here: the PC is waited for instead.
            batch.putBack(index)
            if let phone = batch.phone { nearby.lost(phone.id) }
        } catch let error as PCError where error.stopsEverything {
            batch.putBack(index)
            problem = error.localizedDescription
            pause()
        } catch {
            if Task.isCancelled { batch.putBack(index) } else { batch.finish(index, error: Self.explain(error)) }
        }
    }

    private func send(_ piece: ExportPiece, details: PhotoDetails, date: Date?, batch: UploadBatch, item: UploadItem, part: Int, of parts: Int) async throws {
        let workspace = scratch.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let file = workspace.appending(path: "file")

        update(item.id) { $0.name = piece.name; $0.phase = .preparing }
        try await PhotoLibrary.export(piece.resource, to: file) { _ in }
        try Task.checkCancellation()
        // A Live Photo's clip belongs to its picture, which carries the details for both.
        var mine: PhotoDetails?
        if ["photo", "video", "editedPhoto", "editedVideo"].contains(piece.role) {
            mine = details
            await mine?.compare(with: file)
        }
        let toSend = mine
        update(item.id) { $0.phase = .sending }

        while true {
            let client: PCClient
            if let phone = batch.phone {
                client = try await nearby.client(for: phone.id)
            } else {
                client = try await connection.waitForClient()
            }
            var sender = FileSender(client: client)
            sender.transport = transport(client)
            do {
                try await sender.send(file: file, name: piece.name, folder: batch.folder, date: date,
                                      group: batch.phone == nil ? nil : item.id.uuidString,
                                      role: batch.phone == nil ? nil : piece.role,
                                      batch: batch.phone == nil ? PCClient.BatchProgress(
                                          id: batch.id.uuidString, count: batch.count, done: batch.done + batch.failed,
                                          bytes: batch.totalBytes, doneBytes: sentBytes(batch)) : nil,
                                      details: toSend, caption: batch.phone == nil ? details.caption : nil) { fraction in
                    Task { @MainActor in
                        self.update(item.id) {
                            let now = (Double(part) + fraction) / Double(parts)
                            self.bytesMoved += max(0, now - $0.sent) * Double($0.size)
                            $0.sent = max($0.sent, now)
                        }
                    }
                }
                return
            } catch PCError.offline {
                if batch.phone != nil { throw PCError.offline }
                if connection.client === client { connection.markOffline() }
            }
        }
    }

    private func update(_ id: UUID, _ change: (inout ActiveUpload) -> Void) {
        guard let i = active.firstIndex(where: { $0.id == id }) else { return }
        change(&active[i])
    }

    private static func explain(_ error: Error) -> String {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, e.code == NSFileWriteOutOfSpaceError {
            return "Your iPhone doesn't have enough free space to prepare this one."
        }
        if e.domain == PHPhotosErrorDomain { return "Couldn't get the original from iCloud. Check your internet connection." }
        return error.localizedDescription
    }

    private func startMeter() {
        guard meter == nil else { return }
        meter = Task {
            var last = bytesMoved
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let moved = bytesMoved - last
                last = bytesMoved
                speed = speed == 0 ? moved : speed * 0.8 + moved * 0.2
            }
        }
    }

    // MARK: Background

    /// While the app is suspended only iOS itself can keep sending, so chunks are handed to it.
    private func transport(_ client: PCClient) -> PCClient.Transport {
        { request, data in
            if await self.handToSystem { return try await BackgroundTransport.shared.send(request, data) }
            return try await client.upload(request, data)
        }
    }

    private var handToSystem: Bool { inBackground && !continued.isRunning }

    func enteredBackground() {
        inBackground = true
        saveNow()
        guard isWorking, grace == .invalid else { return }
        grace = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endGrace() }
    }

    func becameActive() {
        inBackground = false
        endGrace()
        if !paused { pump() }
    }

    private func endGrace() {
        guard grace != .invalid else { return }
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }

    // MARK: Saving

    func restore() {
        try? FileManager.default.removeItem(at: scratch)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: folder.appending(path: "queue.json")),
           let saved = try? decoder.decode([UploadBatch.Saved].self, from: data) {
            batches = saved.map(UploadBatch.init)
        }
        if let data = try? Data(contentsOf: folder.appending(path: "sent.json")),
           let saved = try? decoder.decode([String: SentRecord].self, from: data) {
            sent = saved
        }
        if let data = try? Data(contentsOf: folder.appending(path: "pictures.json")),
           let saved = try? decoder.decode([String: String].self, from: data) {
            lastPhoto = saved
        }
        pump()
    }

    private func saveSoon() {
        guard pendingSave == nil else { return }
        pendingSave = Task {
            try? await Task.sleep(for: .seconds(3))
            pendingSave = nil
            saveNow()
        }
    }

    private func saveNow() {
        // Finished batches older than a week drop off the list.
        batches.removeAll { $0.isFinished && $0.created < .now.addingTimeInterval(-7 * 86_400) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(batches.map(\.saved)).write(to: folder.appending(path: "queue.json"), options: .atomic)
        try? encoder.encode(sent).write(to: folder.appending(path: "sent.json"), options: .atomic)
        try? encoder.encode(lastPhoto).write(to: folder.appending(path: "pictures.json"), options: .atomic)
    }
}
