import Foundation
import Network
import Observation

/// Finds the PC and keeps hold of it.
@MainActor @Observable
final class PCConnection {
    enum State: Equatable {
        case searching
        case connected(PCInfo)
        case failed(PCError)
    }

    private(set) var state: State = .searching
    private(set) var client: PCClient?
    @ObservationIgnored private var attempt: Task<Void, Never>?

    var info: PCInfo? {
        if case .connected(let info) = state { return info }
        return nil
    }
    var isConnected: Bool { client != nil }

    /// Joins an attempt already under way instead of starting a second one.
    func connect() async {
        if let attempt { return await attempt.value }
        if client == nil { state = .searching }
        let task = Task { await self.search() }
        attempt = task
        await task.value
        attempt = nil
    }

    func reconnect() async {
        client = nil
        await connect()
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
        let key = AppConfig.key
        var problem = PCError.offline
        if AppConfig.autoFind {
            let known = PCAddress(AppConfig.lastAddress).map { [$0] } ?? []
            if await tryAll(known, key: key, problem: &problem) { return }
            let found = await Discovery.find(seconds: 4)
            if found.blocked { problem = .localNetworkBlocked }
            if await tryAll(found.addresses.filter { !known.contains($0) }, key: key, problem: &problem) { return }
        } else {
            let manual = PCAddress(AppConfig.manualAddress).map { [$0] } ?? []
            if await tryAll(manual, key: key, problem: &problem) { return }
        }
        client = nil
        state = .failed(problem)
    }

    private func tryAll(_ addresses: [PCAddress], key: String, problem: inout PCError) async -> Bool {
        for address in addresses {
            let candidate = PCClient(address: address, key: key)
            do {
                let info = try await candidate.hello()
                client = candidate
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
