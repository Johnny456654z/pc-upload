import CryptoKit
import Foundation
import Network
import Observation

/// Another iPhone running this app.
struct PhoneTarget: Codable, Hashable, Identifiable {
    var id: String
    var name: String
}

/// Signs and checks requests with the secret key.
struct Signer: Sendable {
    private let key: SymmetricKey

    init(key: String) {
        let clean = key.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        self.key = SymmetricKey(data: Data(clean.utf8))
    }

    func sign(_ text: String) -> String {
        PCClient.hex(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key))
    }

    func matches(_ text: String, _ signature: String) -> Bool {
        let digits = Array(signature.utf8)
        guard digits.count == 64 else { return false }
        let bytes = stride(from: 0, to: 64, by: 2).compactMap { UInt8(String(decoding: digits[$0..<$0 + 2], as: UTF8.self), radix: 16) }
        return HMAC<SHA256>.isValidAuthenticationCode(Data(bytes), authenticating: Data(text.utf8), using: key)
    }
}

/// Keeps a live list of iPhones on this Wi-Fi that have Receive open.
@MainActor @Observable
final class NearbyPhones {
    private struct Record: Equatable {
        var phone: PhoneTarget
        var address: PCAddress
    }

    private(set) var phones: [PhoneTarget] = []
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

    /// A client for a phone that has proved it knows the key.
    func client(for id: String) async throws -> PCClient {
        guard let record = records.first(where: { $0.phone.id == id }) else { throw PCError.offline }
        if let known = clients[id], known.address == record.address { return known }
        let client = PCClient(address: record.address, key: AppConfig.key)
        _ = try await client.hello()
        clients[id] = client
        return client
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
