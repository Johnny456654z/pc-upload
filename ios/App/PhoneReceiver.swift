import CryptoKit
import Foundation
import Network
import Observation
import Photos

/// Lets this iPhone receive, speaking the same language as the PC receiver.
/// iOS only allows this while the app is open, so it lives as long as the Receive screen.
@MainActor @Observable
final class PhoneReceiver {
    enum State: Equatable { case off, starting, ready, failed(String), noPhotoAccess }

    static let port = 47801
    /// Another iPhone asking to be allowed.
    struct Question: Equatable {
        var peer: Peer
        var code: String
    }

    private(set) var state = State.off
    private(set) var question: Question?
    private(set) var saved = 0
    /// Photos whose added text couldn't be kept.
    private(set) var withoutText = 0
    private(set) var bytes: Int64 = 0
    private(set) var lastArrival: Date?

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var refresher: Task<Void, Never>?
    @ObservationIgnored private var patience: Task<Void, Never>?
    @ObservationIgnored private var refused: (id: String, at: Date)?
    @ObservationIgnored private let store = PhoneStore()

    func start() async {
        guard listener == nil else { return }
        state = .starting
        let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard access == .authorized || access == .limited else {
            state = .noPhotoAccess
            return
        }
        guard listener == nil else { return }
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: UInt16(Self.port))!)
            listener.service = service()
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.changed(state) }
            }
            let store = store
            listener.newConnectionHandler = { [weak self] connection in
                let peer = PeerConnection(connection, store: store, pair: { [weak self] body in
                    guard let self else { throw ReceiveError(status: 500, message: "Receiving has stopped.") }
                    return try await self.pair(body)
                }, report: { [weak self] event in
                    Task { @MainActor in self?.note(event) }
                })
                Task.detached { await peer.serve() }
            }
            listener.start(queue: .main)
            self.listener = listener
            // The Wi-Fi address can change, so keep the announcement current.
            refresher = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard let self, let listener = self.listener else { return }
                    listener.service = self.service()
                }
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func stop() {
        refresher?.cancel()
        listener?.cancel()
        listener = nil
        question = nil
        state = .off
    }

    /// iOS closes the listener in the background, so open a new one on return.
    func restart() async {
        guard state != .off else { return }
        stop()
        await start()
    }

    private func pair(_ body: PCClient.PairBody) throws -> PCClient.PairReply {
        guard (try? Identity.signer(for: body.key)) != nil else { throw ReceiveError(status: 400, message: "The other iPhone needs the latest version.") }
        let id = Identity.id(of: body.key)
        func reply(_ state: String) -> PCClient.PairReply {
            .init(state: state, id: Identity.id, name: AppConfig.deviceName, key: Identity.publicKey)
        }
        if Remembered.find(id) != nil { return reply("allowed") }
        guard body.ask else { return reply("new") }
        if let refused, refused.id == id, refused.at.timeIntervalSinceNow > -5 { return reply("refused") }
        if let question, question.peer.id != id { return reply("waiting") } // One question at a time.
        if question == nil {
            let name = String(body.name.filter { !$0.isNewline }.prefix(40))
            question = Question(peer: Peer(id: id, name: name.isEmpty ? "iPhone" : name, key: body.key),
                                code: Identity.code(asker: body.key, answerer: Identity.publicKey))
        }
        // The other phone asks every second. If it stops, so does the question.
        patience?.cancel()
        patience = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { question = nil }
        }
        return reply("waiting")
    }

    func answer(_ allow: Bool) {
        guard let peer = question?.peer else { return }
        if allow { Remembered.add(peer) } else { refused = (peer.id, .now) }
        patience?.cancel()
        question = nil
    }

    func resetCount() {
        saved = 0
        withoutText = 0
        bytes = 0
        lastArrival = nil
    }

    private func changed(_ new: NWListener.State) {
        switch new {
        case .ready: state = .ready
        case .failed(let error), .waiting(let error):
            state = .failed(error == .dns(-65570) ? PCError.localNetworkBlocked.localizedDescription : "Couldn't start receiving. Check that Wi-Fi is on.")
        default: break
        }
    }

    private func note(_ event: PeerConnection.Event) {
        lastArrival = .now
        switch event {
        case .bytes(let count): bytes += count
        case .saved: saved += 1
        case .lostText: withoutText += 1
        }
    }

    private func service() -> NWListener.Service {
        let record = NWTXTRecord([
            "v": "1", "kind": "phone", "id": AppConfig.deviceID, "name": AppConfig.deviceName,
            "ip": Self.wifiAddress() ?? "", "port": String(Self.port)
        ])
        return NWListener.Service(name: "\(AppConfig.deviceName) \(AppConfig.deviceID.prefix(4))", type: "_pcupload._tcp", domain: nil, txtRecord: record)
    }

    /// Wi-Fi first, then this iPhone's own hotspot.
    static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [String: String] = [:]
        var next = list
        while let entry = next?.pointee {
            next = entry.ifa_next
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found[String(cString: entry.ifa_name)] = String(cString: host)
        }
        return found["en0"] ?? found["bridge100"] ?? found.filter { $0.key.hasPrefix("en") }.sorted { $0.key < $1.key }.first?.value
    }
}

/// One sender's connection: a small HTTP server that streams chunks straight to disk.
final class PeerConnection: @unchecked Sendable {
    enum Event: Sendable { case bytes(Int64), saved, lostText }

    private struct Request {
        var method = ""
        var target = ""
        var headers: [String: String] = [:]
        var length: Int64 = 0
        var path: String { String(target.split(separator: "?", maxSplits: 1).first ?? "") }
        func query(_ name: String) -> String? { URLComponents(string: target)?.queryItems?.first { $0.name == name }?.value }
    }
    private struct Closed: Error {}
    private struct Hello: Codable {
        var name: String
        var mainFolder: String
        var freeBytes: Int64
        var proof: String
    }
    private struct Problem: Codable {
        var error: String
        var offset: Int64?
    }
    private struct Offset: Codable { var offset: Int64 }

    private let connection: NWConnection
    private let store: PhoneStore
    private let pair: @Sendable (PCClient.PairBody) async throws -> PCClient.PairReply
    private let report: @Sendable (Event) -> Void
    private var buffer = Data()

    init(_ connection: NWConnection, store: PhoneStore,
         pair: @escaping @Sendable (PCClient.PairBody) async throws -> PCClient.PairReply, report: @escaping @Sendable (Event) -> Void) {
        self.connection = connection
        self.store = store
        self.pair = pair
        self.report = report
    }

    func serve() async {
        connection.start(queue: DispatchQueue(label: "pcupload.peer"))
        defer { connection.cancel() }
        do {
            while true {
                let request = try await readHead()
                do {
                    try await answer(request)
                } catch let problem as ReceiveError {
                    try await reply(Problem(error: problem.message, offset: problem.offset), status: problem.status)
                    // The rest of a refused body is unread, so this connection can't be reused.
                    return
                }
            }
        } catch {}
    }

    private func answer(_ r: Request) async throws {
        if r.method == "POST", r.path == "/v1/pair" {
            guard r.length <= 4096, let body = try? JSONDecoder().decode(PCClient.PairBody.self, from: try await read(Int(r.length))) else {
                throw ReceiveError(status: 400, message: "The request was unreadable.")
            }
            return try await reply(try await pair(body))
        }
        guard let peer = Remembered.find(r.headers["x-pu-device"] ?? ""), let signer = try? Identity.signer(for: peer.key) else {
            throw ReceiveError(status: 401, message: "This iPhone hasn't been allowed yet.")
        }
        let hash = r.headers["x-pu-body"] ?? "", time = r.headers["x-pu-time"] ?? ""
        guard signer.matches("\(r.method)\n\(r.target)\n\(time)\n\(hash)", r.headers["x-pu-sign"] ?? "") else {
            throw ReceiveError(status: 401, message: "This iPhone couldn't be recognized.")
        }
        let allowed: Double = r.target.contains("/chunk?") ? 172_800 : 900
        guard let sent = Double(time), abs(Date.now.timeIntervalSince1970 - sent) < allowed else {
            throw ReceiveError(status: 403, message: "The clocks on the two iPhones don't match. Set both to automatic time.")
        }

        let parts = r.path.split(separator: "/").map(String.init)
        switch (r.method, parts.count, parts.last ?? "") {
        case ("GET", 2, "hello"):
            let proof = signer.sign("hello\n\(r.query("n") ?? "")")
            try await reply(Hello(name: AppConfig.deviceName, mainFolder: "Photos", freeBytes: PhoneStore.freeBytes(), proof: proof))
        case ("POST", 3, "begin"):
            guard r.length <= 65_536 else { throw ReceiveError(status: 413, message: "Request too large.") }
            let body = try await read(Int(r.length))
            guard PCClient.hex(SHA256.hash(data: body)) == hash, let begin = try? JSONDecoder().decode(PCClient.BeginBody.self, from: body) else {
                throw ReceiveError(status: 400, message: "The request was unreadable.")
            }
            try await reply(await store.begin(begin))
        case ("PUT", 4, "chunk"):
            guard let offset = r.query("offset").flatMap(Int64.init), r.length <= 67_108_864 else {
                throw ReceiveError(status: 400, message: "Bad chunk.")
            }
            let file = try await store.prepareChunk(parts[2], offset: offset, length: r.length)
            try await receive(into: file, from: offset, count: r.length, hash: hash)
            try await reply(Offset(offset: offset + r.length))
        case ("POST", 4, "finish"):
            try await reply(await store.finish(parts[2]))
        case ("POST", 4, "save"):
            let result = try await store.save(parts[2], expecting: r.query("parts").flatMap(Int.init) ?? 0)
            if result.added { report(.saved) }
            if !result.keptText { report(.lostText) }
            try await reply(PCClient.Finished(name: ""))
        default:
            throw ReceiveError(status: 404, message: "Not found.")
        }
    }

    private func receive(into file: URL, from offset: Int64, count: Int64, hash: String) async throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        var digest = SHA256()
        var left = count
        do {
            while left > 0 {
                let piece = try await some(upTo: Int(min(left, 1 << 18)))
                digest.update(data: piece)
                try handle.write(contentsOf: piece)
                left -= Int64(piece.count)
                report(.bytes(Int64(piece.count)))
            }
            guard PCClient.hex(digest.finalize()) == hash else { throw ReceiveError(status: 422, message: "Part of the file was damaged on the way.") }
        } catch {
            // Drop a half-received chunk so the next attempt starts clean.
            try? handle.truncate(atOffset: UInt64(offset))
            throw error
        }
    }

    // MARK: HTTP

    private func readHead() async throws -> Request {
        let end = Data("\r\n\r\n".utf8)
        while buffer.range(of: end) == nil {
            guard buffer.count < 32_768 else { throw Closed() }
            buffer.append(try await more())
        }
        let split = buffer.range(of: end)!
        let lines = String(decoding: buffer[buffer.startIndex..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        buffer = Data(buffer[split.upperBound...])
        var request = Request()
        let first = lines[0].split(separator: " ")
        guard first.count == 3 else { throw Closed() }
        request.method = String(first[0])
        request.target = String(first[1])
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            request.headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        request.length = max(0, request.headers["content-length"].flatMap(Int64.init) ?? 0)
        return request
    }

    private func read(_ count: Int) async throws -> Data {
        var data = Data()
        while data.count < count { data.append(try await some(upTo: count - data.count)) }
        return data
    }

    private func some(upTo limit: Int) async throws -> Data {
        if buffer.isEmpty { return try await more(limit) }
        let piece = Data(buffer.prefix(limit))
        buffer = Data(buffer.dropFirst(piece.count))
        return piece
    }

    private func more(_ limit: Int = 1 << 16) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, _, error in
                if let data, !data.isEmpty { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? Closed()) }
            }
        }
    }

    private func reply<T: Encodable>(_ value: T, status: Int = 200) async throws {
        let body = try JSONEncoder().encode(value)
        let head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n"
            + (status == 200 ? "" : "Connection: close\r\n") + "\r\n"
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
}
