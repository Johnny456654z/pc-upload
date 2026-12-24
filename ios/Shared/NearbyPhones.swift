import Foundation
import Network
import Observation

/// Another iPhone running this app.
struct PhoneTarget: Codable, Hashable, Identifiable {
    var id: String
    var name: String
}

/// Keeps a live list of iPhones on this Wi-Fi that have Receive open.
@MainActor @Observable
final class NearbyPhones {
    private struct Record: Equatable {
        var phone: PhoneTarget
        var address: PCAddress
    }

    private(set) var phones: [PhoneTarget] = []
    /// The phone we're waiting on for a tap on Allow.
    private(set) var asking: Candidate?
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var records: [Record] = []
    @ObservationIgnored private var quietUntil: [String: Date] = [:]
    @ObservationIgnored private var clients: [String: PCClient] = [:]
    @ObservationIgnored private var browser: NWBrowser?

    func start() {
        browser?.cancel()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_pcupload._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            var found: [Record] = []
            for result in results {
                guard case .bonjour(let txt) = result.metadata, txt["kind"] == "phone",
                      let id = txt["id"], id != AppConfig.deviceID, let ip = txt["ip"], let address = PCAddress(ip) else { continue }
                let port = txt["port"].flatMap(Int.init) ?? address.port
                let record = Record(phone: PhoneTarget(id: id, name: txt["name"] ?? "iPhone"), address: PCAddress(host: address.host, port: port))
                if !found.contains(where: { $0.phone.id == id }) { found.append(record) }
            }
            let latest = found
            MainActor.assumeIsolated {
                guard let self else { return }
                self.records = latest
                self.publish()
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func isNearby(_ id: String) -> Bool { phones.contains { $0.id == id } }

    /// A client for a phone that has already allowed this one.
    func client(for id: String) async throws -> PCClient {
        guard let record = records.first(where: { $0.phone.id == id }) else { throw PCError.offline }
        if let known = clients[id], known.address == record.address { return known }
        let reply = try await PCClient.pair(record.address, ask: false)
        guard reply.id == id else { throw PCError.offline }
        guard reply.state == "allowed", let peer = Remembered.find(id) else { throw PCError.notAllowed }
        let client = try PCClient(address: record.address, peer: peer)
        _ = try await client.hello()
        clients[id] = client
        return client
    }

    /// Makes sure both phones have allowed each other, asking the first time.
    func connect(to id: String) async throws {
        do { _ = try await client(for: id) } catch PCError.notAllowed {
            guard let record = records.first(where: { $0.phone.id == id }) else { throw PCError.offline }
            let candidate = Candidate(peer: try await PCClient.pair(record.address, ask: false).peer, address: record.address)
            guard candidate.id == id else { throw PCError.offline }
            asking = candidate
            defer { asking = nil }
            try await candidate.ask()
            _ = try await client(for: id)
        }
    }

    /// Bonjour can list a phone for a while after it has gone. Leave it alone briefly, then look again.
    func lost(_ id: String) {
        clients[id] = nil
        quietUntil[id] = .now.addingTimeInterval(5)
        publish()
        Task {
            try? await Task.sleep(for: .seconds(5.2))
            publish()
        }
    }

    private func publish() {
        let visible = records.filter { (quietUntil[$0.phone.id] ?? .distantPast) < .now }
            .map(\.phone).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        guard visible != phones else { return }
        phones = visible
        onChange?()
    }
}
