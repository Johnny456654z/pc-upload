import CryptoKit
import Foundation

/// A PC or iPhone this one has been connected with.
struct Peer: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var key: Data
}

/// This iPhone's own key, made on first use and kept only here. Combined with the other device's
/// public key it gives both the same signing key, so no secret is typed, built in or sent.
enum Identity {
    private static let privateKey: P256.KeyAgreement.PrivateKey = {
        if let saved = AppConfig.defaults.data(forKey: "identity"), let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: saved) { return key }
        let key = P256.KeyAgreement.PrivateKey()
        AppConfig.defaults.set(key.rawRepresentation, forKey: "identity")
        return key
    }()
    static let publicKey = privateKey.publicKey.x963Representation
    static let id = id(of: publicKey)

    static func id(of key: Data) -> String { String(PCClient.hex(SHA256.hash(data: key)).prefix(32)) }

    static func signer(for key: Data) throws -> Signer {
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: key))
        var bytes = secret.withUnsafeBytes { Data($0) }
        bytes.append(Data("pcupload-v1".utf8))
        return Signer(key: Data(SHA256.hash(data: bytes)))
    }

    /// Shown on both screens so you can tell which device is asking.
    static func code(asker: Data, answerer: Data) -> String {
        let hash = Array(SHA256.hash(data: asker + answerer))
        return String(format: "%04d", (Int(hash[0]) << 16 | Int(hash[1]) << 8 | Int(hash[2])) % 10000)
    }
}

/// Devices that have been allowed, remembered for good.
enum Remembered {
    static var all: [Peer] {
        get { AppConfig.defaults.data(forKey: "peers").flatMap { try? JSONDecoder().decode([Peer].self, from: $0) } ?? [] }
        set { AppConfig.defaults.set(try? JSONEncoder().encode(newValue), forKey: "peers") }
    }
    static func find(_ id: String) -> Peer? { all.first { $0.id == id } }
    static func add(_ peer: Peer) { all = all.filter { $0.id != peer.id } + [peer] }
    static func remove(_ id: String) { all = all.filter { $0.id != id } }
}

/// Signs and checks requests with the key shared by two devices.
struct Signer: Sendable {
    private let key: SymmetricKey

    init(key: Data) { self.key = SymmetricKey(data: key) }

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

/// A device that was found but hasn't been connected with yet.
struct Candidate: Hashable, Identifiable {
    var peer: Peer
    var address: PCAddress
    var id: String { peer.id }
    var code: String { Identity.code(asker: Identity.publicKey, answerer: peer.key) }

    /// Keeps asking until someone taps Allow on the other device, then remembers it.
    func ask() async throws {
        let end = Date.now.addingTimeInterval(120)
        var misses = 0
        while Date.now < end {
            try Task.checkCancellation()
            do {
                let reply = try await PCClient.pair(address, ask: true)
                misses = 0
                guard reply.key == peer.key else { throw PCError.notAllowed }
                if reply.state == "allowed" { return Remembered.add(peer) }
                if reply.state == "refused" { throw PCError.refused }
            } catch PCError.offline {
                misses += 1
                if misses > 3 { throw PCError.offline }
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw PCError.noAnswer
    }
}
