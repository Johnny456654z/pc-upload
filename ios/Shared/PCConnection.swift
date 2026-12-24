import Foundation
import Network
import Observation

/// Finds the PC and keeps hold of it.
@MainActor @Observable
final class PCConnection {
    enum State: Equatable {
        case searching
        /// PCs that were found but never connected with.
        case found([Candidate])
        case asking(Candidate)
        case connected(PCInfo)
        case failed(PCError)
    }

    private(set) var state: State = .searching
    private(set) var client: PCClient?
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var asking: Task<Void, Never>?

    var info: PCInfo? {
        if case .connected(let info) = state { return info }
        return nil
    }
    var isConnected: Bool { client != nil }

    /// Joins an attempt already under way instead of starting a second one.
    func connect() async {
        if asking != nil { return }
        if let attempt { return await attempt.value }
        if case .found = state {} else if client == nil { state = .searching }
        let task = Task { await self.search() }
        attempt = task
        await task.value
        attempt = nil
    }

    func reconnect() async {
        client = nil
        await connect()
    }

    /// Puts the question on the PC's screen and waits for Allow.
    func ask(_ candidate: Candidate) {
        asking?.cancel()
        state = .asking(candidate)
        asking = Task {
            do {
                try await candidate.ask()
                AppConfig.lastAddress = candidate.address.text
                await attempt?.value
                guard !Task.isCancelled else { return }
                asking = nil
                state = .searching
                await connect()
            } catch {
                guard !Task.isCancelled else { return }
                asking = nil
                state = .failed(error as? PCError ?? .offline)
            }
        }
    }

    func stopAsking() {
        asking?.cancel()
        asking = nil
        state = .searching
        Task { await connect() }
    }

    /// Checks the PC is still there and updates its free space.
    func refresh() async {
        guard let client else { return await connect() }
        if let info = try? await client.hello() {
            if self.client === client { state = .connected(info) }
        } else {
            await reconnect()
        }
    }

    func markOffline() {
        client = nil
        state = .failed(.offline)
    }

    /// Waits as long as it takes, so an upload survives the PC sleeping or Wi-Fi dropping.
    func waitForClient() async throws -> PCClient {
        while true {
            try Task.checkCancellation()
            if let client { return client }
            await connect()
            if let client { return client }
            if case .failed(let error) = state, error.stopsEverything { throw error }
            try await Task.sleep(for: .seconds(3))
        }
    }

    private func search() async {
        var problem = PCError.offline
        var new: [Candidate] = []
        if AppConfig.autoFind {
            let known = PCAddress(AppConfig.lastAddress).map { [$0] } ?? []
            if await tryAll(known, new: &new, problem: &problem) { return }
            let found = await Discovery.find(seconds: 4)
            if found.blocked { problem = .localNetworkBlocked }
            if await tryAll(found.addresses.filter { !known.contains($0) }, new: &new, problem: &problem) { return }
        } else {
            let manual = PCAddress(AppConfig.manualAddress).map { [$0] } ?? []
            if await tryAll(manual, new: &new, problem: &problem) { return }
        }
        client = nil
        // Someone may have tapped Connect while this search was still running.
        guard asking == nil else { return }
        state = new.isEmpty ? .failed(problem) : .found(new)
    }

    private func tryAll(_ addresses: [PCAddress], new: inout [Candidate], problem: inout PCError) async -> Bool {
        for address in addresses {
            do {
                let reply = try await PCClient.pair(address, ask: false)
                guard reply.state == "allowed", let peer = Remembered.find(reply.id) else {
                    if !new.contains(where: { $0.id == reply.id }) { new.append(Candidate(peer: reply.peer, address: address)) }
                    continue
                }
                let found = try PCClient(address: address, peer: peer)
                let info = try await found.hello()
                client = found
                state = .connected(info)
                AppConfig.lastAddress = address.text
                return true
            } catch let error as PCError {
                if error != .offline { problem = error }
            } catch {}
        }
        return false
    }
}

/// Bonjour search for the receiver's announcement.
enum Discovery {
    static func find(seconds: Double) async -> (addresses: [PCAddress], blocked: Bool) {
        await withCheckedContinuation { Search(seconds: seconds, continuation: $0).start() }
    }

    private final class Search: @unchecked Sendable {
        private let queue = DispatchQueue(label: "pcupload.discovery")
        private let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_pcupload._tcp", domain: nil), using: .tcp)
        private let seconds: Double
        private var continuation: CheckedContinuation<(addresses: [PCAddress], blocked: Bool), Never>?
        private var addresses: [PCAddress] = []
        private var blocked = false

        init(seconds: Double, continuation: CheckedContinuation<(addresses: [PCAddress], blocked: Bool), Never>) {
            self.seconds = seconds
            self.continuation = continuation
        }

        func start() {
            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    guard case .bonjour(let record) = result.metadata, record["kind"] != "phone", let ip = record["ip"] else { continue }
                    let address = PCAddress(host: ip, port: record["port"].flatMap(Int.init) ?? PCAddress.defaultPort)
                    if !self.addresses.contains(address) { self.addresses.append(address) }
                }
                // Leave a moment for a second network card to answer too.
                if !self.addresses.isEmpty { self.queue.asyncAfter(deadline: .now() + 0.3) { self.finish() } }
            }
            browser.stateUpdateHandler = { state in
                switch state {
                case .waiting(.dns(let code)) where code == -65570: self.blocked = true
                case .failed: self.finish()
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + seconds) { self.finish() }
            browser.start(queue: queue)
        }

        private func finish() {
            guard let continuation else { return }
            self.continuation = nil
            browser.browseResultsChangedHandler = nil
            browser.stateUpdateHandler = nil
            browser.cancel()
            continuation.resume(returning: (addresses, blocked && addresses.isEmpty))
        }
    }
}
