import CryptoKit
import Foundation

struct PCInfo: Codable, Equatable {
    var name: String
    var mainFolder: String
    var freeBytes: Int64
    var proof: String
}

struct RemoteFolder: Codable, Identifiable, Hashable {
    var name: String
    var path: String
    var files: Int
    var folders: Int
    var id: String { path }
}

struct FolderListing: Codable, Equatable {
    var folders: [RemoteFolder]
    var files: Int
}

enum PCError: LocalizedError, Equatable {
    case offline
    case notAllowed
    case refused
    case noAnswer
    case localNetworkBlocked
    case server(status: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .offline: "Can't reach your PC. Check that it's on, the receiver is open, and both devices are on the same Wi-Fi."
        case .notAllowed: "This iPhone isn't on the other device's allowed list. Open PC Upload and connect again."
        case .refused: "The request was turned down on the other device."
        case .noAnswer: "Nobody chose Allow on the other device. Try again when you're next to it."
        case .localNetworkBlocked: "Local network access is off. Turn it on for PC Upload in the iPhone's Settings app."
        case .server(_, let message): message
        }
    }

    /// Problems that would hit every file, so the queue should stop rather than fail one by one.
    var stopsEverything: Bool {
        switch self {
        case .notAllowed, .refused, .noAnswer, .localNetworkBlocked: true
        case .server(let status, _): status == 403 || status == 500 || status == 507
        case .offline: false
        }
    }
}

struct PCAddress: Hashable {
    static let defaultPort = 47800
    var host: String
    var port: Int

    init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    /// Accepts "192.168.1.20" or "192.168.1.20:47800".
    init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard let first = parts.first, parts.count <= 2,
              first.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { return nil }
        host = String(first)
        if parts.count == 2 {
            guard let p = Int(parts[1]), (1...65535).contains(p) else { return nil }
            port = p
        } else {
            port = Self.defaultPort
        }
    }

    var text: String { port == Self.defaultPort ? host : "\(host):\(port)" }
}

/// Talks to a PC or iPhone that has allowed this one. Every request is signed.
final class PCClient: @unchecked Sendable {
    let address: PCAddress
    private let signer: Signer
    private let session: URLSession

    init(address: PCAddress, peer: Peer) throws {
        self.address = address
        signer = try Identity.signer(for: peer.key)
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 6
        config.urlCache = nil
        config.allowsExpensiveNetworkAccess = true
        session = URLSession(configuration: config)
    }

    deinit { session.finishTasksAndInvalidate() }

    // MARK: Connecting for the first time

    struct PairBody: Codable {
        var name: String
        var key: Data
        var ask: Bool
    }
    struct PairReply: Codable {
        /// "new", "waiting", "allowed" or "refused".
        var state: String
        var id: String
        var name: String
        var key: Data
        var peer: Peer { Peer(id: id, name: name, key: key) }
    }

    /// Finds out who is at an address and, with `ask`, puts the question on its screen.
    static func pair(_ address: PCAddress, ask: Bool) async throws -> PairReply {
        var r = URLRequest(url: URL(string: "http://\(address.host):\(address.port)/v1/pair")!)
        r.httpMethod = "POST"
        r.timeoutInterval = 4
        r.httpBody = try JSONEncoder().encode(PairBody(name: AppConfig.deviceName, key: Identity.publicKey, ask: ask))
        do {
            let (data, _) = try await URLSession.shared.data(for: r)
            let reply = try JSONDecoder().decode(PairReply.self, from: data)
            guard reply.id == Identity.id(of: reply.key) else { throw PCError.notAllowed }
            return reply
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw PCError.offline
        } catch is DecodingError {
            throw PCError.server(status: 0, message: "The other device needs the latest version.")
        }
    }

    // MARK: Calls

    func hello(timeout: TimeInterval = 4) async throws -> PCInfo {
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let info: PCInfo = try await call("GET", "/v1/hello?n=\(nonce)", timeout: timeout)
        // The reply must prove that this really is the device you connected with before any photo is sent to it.
        guard info.proof == sign("hello\n\(nonce)") else { throw PCError.notAllowed }
        return info
    }

    func list(_ path: String) async throws -> FolderListing {
        try await call("POST", "/v1/folders/list", body: ["path": path], timeout: 20)
    }

    func createFolder(_ name: String, in parent: String) async throws -> RemoteFolder {
        try await call("POST", "/v1/folders/create", body: ["parent": parent, "name": name], timeout: 20)
    }

    struct Begin: Codable {
        var status: String
        var id: String
        var offset: Int64
        var name: String
    }
    struct BeginBody: Codable {
        var folder: String
        var name: String
        var size: Int64
        var sha256: String
        var modifiedMs: Int64
        /// Only used between iPhones, to rebuild a Live Photo from its files.
        var group: String?
        var role: String?
        /// Lets the PC show how far along the whole upload is.
        var batch: BatchProgress?
        /// What Photos knows that the file itself doesn't.
        var details: PhotoDetails?
        /// Goes into the file's name on the PC. Also sent with a Live Photo's clip, so both keep the same name.
        var caption: String?
    }
    struct BatchProgress: Codable {
        var id: String
        var count: Int
        var done: Int
        /// Zero when the sizes aren't known in advance.
        var bytes: Int64
        var doneBytes: Int64
    }
    struct Offset: Codable { var offset: Int64 }
    struct Finished: Codable { var name: String }

    func begin(_ body: BeginBody) async throws -> Begin {
        try await call("POST", "/v1/uploads/begin", body: body, timeout: 600)
    }

    func finish(_ id: String) async throws -> String {
        let done: Finished = try await call("POST", "/v1/uploads/\(id)/finish", timeout: 1800)
        return done.name
    }

    /// Tells the other iPhone that every file of this photo has arrived.
    func save(group: String, parts: Int) async throws {
        let _: Finished = try await call("POST", "/v1/groups/\(group)/save?parts=\(parts)", timeout: 600)
    }

    typealias Transport = @Sendable (URLRequest, Data) async throws -> (Data, URLResponse)

    func sendChunk(_ data: Data, id: String, offset: Int64, transport: Transport?) async throws -> Int64 {
        var request = self.request("PUT", "/v1/uploads/\(id)/chunk?offset=\(offset)", bodyHash: Self.hex(SHA256.hash(data: data)))
        request.timeoutInterval = 120
        let result: Offset = try await run {
            if let transport { return try await transport(request, data) }
            return try await self.session.upload(for: request, from: data)
        }
        return result.offset
    }

    func upload(_ request: URLRequest, _ data: Data) async throws -> (Data, URLResponse) {
        try await session.upload(for: request, from: data)
    }

    // MARK: Plumbing

    private struct Empty: Codable {}
    private struct Failure: Codable { var error: String? }

    private func call<T: Decodable>(_ method: String, _ target: String, timeout: TimeInterval) async throws -> T {
        try await call(method, target, body: Optional<Empty>.none, timeout: timeout)
    }

    private func call<T: Decodable, B: Encodable>(_ method: String, _ target: String, body: B?, timeout: TimeInterval) async throws -> T {
        let data = try body.map { try JSONEncoder().encode($0) } ?? Data()
        var request = self.request(method, target, bodyHash: Self.hex(SHA256.hash(data: data)))
        request.timeoutInterval = timeout
        if method != "GET" { request.httpBody = data }
        let ready = request
        return try await run { try await self.session.data(for: ready) }
    }

    private func request(_ method: String, _ target: String, bodyHash: String) -> URLRequest {
        var r = URLRequest(url: URL(string: "http://\(address.host):\(address.port)\(target)")!)
        let time = String(Int(Date().timeIntervalSince1970))
        r.httpMethod = method
        r.setValue(Identity.id, forHTTPHeaderField: "X-PU-Device")
        r.setValue(time, forHTTPHeaderField: "X-PU-Time")
        r.setValue(bodyHash, forHTTPHeaderField: "X-PU-Body")
        r.setValue(sign("\(method)\n\(target)\n\(time)\n\(bodyHash)"), forHTTPHeaderField: "X-PU-Sign")
        return r
    }

    private func run<T: Decodable>(_ work: () async throws -> (Data, URLResponse)) async throws -> T {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await work()
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw PCError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            if status == 401 { throw PCError.notAllowed }
            let message = (try? JSONDecoder().decode(Failure.self, from: data))?.error
            throw PCError.server(status: status, message: message ?? "The PC couldn't do that (error \(status)).")
        }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw PCError.server(status: 0, message: "The PC sent an unexpected reply. Update the receiver.") }
    }

    private func sign(_ text: String) -> String {
        signer.sign(text)
    }

    static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
