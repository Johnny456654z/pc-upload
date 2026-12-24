import CryptoKit
import Foundation

/// Sends one file: checksum, then chunks from wherever the PC left off, then a final check.
struct FileSender {
    let client: PCClient
    var chunkSize = 16 * 1024 * 1024
    var transport: PCClient.Transport?

    func send(file: URL, name: String, folder: String, date: Date?, group: String? = nil, role: String? = nil,
              batch: PCClient.BatchProgress? = nil, details: PhotoDetails? = nil, caption: String? = nil,
              progress: @escaping @Sendable (Double) -> Void) async throws {
        let size = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let body = PCClient.BeginBody(
            folder: folder, name: name, size: size, sha256: try Self.checksum(file),
            modifiedMs: Int64((date ?? .now).timeIntervalSince1970 * 1000), group: group, role: role, batch: batch, details: details, caption: caption)
        var attempt = 1
        while true {
            do {
                try await sendOnce(file, body, progress)
                return
            } catch PCError.server(let status, _) where [404, 409, 422].contains(status) && attempt < 4 {
                // The PC and phone disagree about where they are. Asking again settles it.
                attempt += 1
            }
        }
    }

    private func sendOnce(_ file: URL, _ body: PCClient.BeginBody, _ progress: @Sendable (Double) -> Void) async throws {
        let begun = try await client.begin(body)
        if begun.status == "have" {
            progress(1)
            return
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset = begun.offset
        try handle.seek(toOffset: UInt64(offset))
        while offset < body.size {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount: chunkSize), !data.isEmpty else { break }
            offset = try await client.sendChunk(data, id: begun.id, offset: offset, transport: transport)
            progress(Double(offset) / Double(max(body.size, 1)))
        }
        _ = try await client.finish(begun.id)
        progress(1)
    }

    static func checksum(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var more = true
        while more {
            try Task.checkCancellation()
            try autoreleasepool {
                if let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
                    hash.update(data: data)
                } else {
                    more = false
                }
            }
        }
        return PCClient.hex(hash.finalize())
    }
}
