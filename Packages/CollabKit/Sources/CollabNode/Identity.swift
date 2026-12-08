import CollabCore
import Crypto
import Foundation
import HummingbirdTLS
import Security
import X509

struct Identity {
    let fingerprint: String
    let tls: TLSConfiguration

    init(config: NodeConfig, secrets: SecretStore) throws {
        let file = config.dataDir.appendingPathComponent("tls-cert.der")
        let key: P256.Signing.PrivateKey
        if let pem = try secrets.get("tls.key") {
            key = try .init(pemRepresentation: String(decoding: pem, as: UTF8.self))
        } else {
            guard !FileManager.default.fileExists(atPath: file.path) else { throw CollabError.notFound }
            key = .init()
            try secrets.set("tls.key", Data(key.pemRepresentation.utf8))
        }
        let der: Data
        let signingKey = Certificate.PrivateKey(key)
        if FileManager.default.fileExists(atPath: file.path) {
            der = try Data(contentsOf: file)
            guard try Certificate(derEncoded: Array(der)).publicKey == signingKey.publicKey else { throw CollabError.notPaired }
        } else {
            let name = try DistinguishedName { CommonName(config.name) }
            let now = Date()
            let cert = try Certificate(version: .v3, serialNumber: .init(), publicKey: signingKey.publicKey,
                notValidBefore: now - 60, notValidAfter: Calendar(identifier: .gregorian).date(byAdding: .year, value: 10, to: now)!,
                issuer: name, subject: name, signatureAlgorithm: .ecdsaWithSHA256, extensions: .init(),
                issuerPrivateKey: signingKey)
            der = try Data(cert.serializeAsPEM().derBytes)
            try der.write(to: file, options: .atomic)
        }
        fingerprint = Self.digest(der)
        let cert = try NIOSSLCertificate(bytes: Array(der), format: .der)
        let privateKey = try NIOSSLPrivateKey(bytes: Array(key.pemRepresentation.utf8), format: .pem)
        var tls = TLSConfiguration.makeServerConfiguration(certificateChain: [.certificate(cert)], privateKey: .privateKey(privateKey))
        tls.minimumTLSVersion = .tlsv13
        self.tls = tls
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension KeychainSecretStore {
    func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
    }

    func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}

extension SecretStore {
    func string(_ key: String) throws -> String? { try get(key).flatMap { String(data: $0, encoding: .utf8) } }
    func put(_ key: String, _ value: String) throws { try set(key, Data(value.utf8)) }
}

func randomToken() -> String {
    Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
}
