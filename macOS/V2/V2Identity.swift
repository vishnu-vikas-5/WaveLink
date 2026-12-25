import Foundation
import Security
import CryptoKit

/// This Mac's long-term v2 identity: an ECDSA P-256 key in the Keychain and a self-signed
/// X.509 v3 certificate built here (macOS has no public API that makes one).
public final class V2Identity {
    public let identity: SecIdentity
    public let certDER: Data
    public var fingerprint: Data { Data(SHA256.hash(data: certDER)) }

    static let label = "WaveLink v2 identity"
    static let tag = Data("com.wavelink.v2.identity".utf8)

    init(identity: SecIdentity, certDER: Data) {
        self.identity = identity
        self.certDER = certDER
    }

    public enum IdentityError: Error { case keychain(OSStatus), keygen, sign, cert }

    public static func loadOrCreate(deviceName: String) throws -> V2Identity {
        if let existing = try? load() { return existing }
        return try create(deviceName: deviceName)
    }

    static func load() throws -> V2Identity {
        let q: [String: Any] = [kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: label, kSecReturnRef as String: true]
        var ref: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &ref)
        guard st == errSecSuccess, let r = ref else { throw IdentityError.keychain(st) }
        let cert = r as! SecCertificate
        var ident: SecIdentity?
        let s2 = SecIdentityCreateWithCertificate(nil, cert, &ident)
        guard s2 == errSecSuccess, let id = ident else { throw IdentityError.keychain(s2) }
        return V2Identity(identity: id, certDER: SecCertificateCopyData(cert) as Data)
    }

    static func create(deviceName: String) throws -> V2Identity {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: tag,
                kSecAttrLabel as String: label,
            ],
        ]
        var err: Unmanaged<CFError>?
        guard let priv = SecKeyCreateRandomKey(attrs as CFDictionary, &err),
              let pub = SecKeyCopyPublicKey(priv),
              let point = SecKeyCopyExternalRepresentation(pub, &err) as Data? else { throw IdentityError.keygen }
        let der = try buildSelfSignedCert(publicPoint: point, commonName: "WaveLink \(deviceName)") { tbs in
            guard let sig = SecKeyCreateSignature(priv, .ecdsaSignatureMessageX962SHA256, tbs as CFData, &err) as Data? else {
                throw IdentityError.sign
            }
            return sig
        }
        guard let cert = SecCertificateCreateWithData(nil, der as CFData) else { throw IdentityError.cert }
        let add: [String: Any] = [kSecClass as String: kSecClassCertificate, kSecValueRef as String: cert, kSecAttrLabel as String: label]
        let st = SecItemAdd(add as CFDictionary, nil)
        guard st == errSecSuccess || st == errSecDuplicateItem else { throw IdentityError.keychain(st) }
        var ident: SecIdentity?
        let s2 = SecIdentityCreateWithCertificate(nil, cert, &ident)
        guard s2 == errSecSuccess, let id = ident else { throw IdentityError.keychain(s2) }
        return V2Identity(identity: id, certDER: der)
    }

    // MARK: - Minimal DER encoder for one self-signed ECDSA P-256 certificate

    static func len(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var b: [UInt8] = []
        var v = n
        while v > 0 { b.insert(UInt8(v & 0xff), at: 0); v >>= 8 }
        return [0x80 | UInt8(b.count)] + b
    }
    static func tlv(_ tag: UInt8, _ c: [UInt8]) -> [UInt8] { [tag] + len(c.count) + c }
    static func seq(_ parts: [UInt8]...) -> [UInt8] { tlv(0x30, parts.flatMap { $0 }) }

    static let oidEcdsaSha256: [UInt8] = [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
    static let oidEcPublicKey: [UInt8] = [0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
    static let oidP256: [UInt8] = [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
    static let oidCN: [UInt8] = [0x06, 0x03, 0x55, 0x04, 0x03]

    /// Builds TBSCertificate, has `sign` sign it, returns the full certificate DER.
    public static func buildSelfSignedCert(publicPoint: Data, commonName: String, sign: (Data) throws -> Data) throws -> Data {
        var serial = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial)
        serial[0] = (serial[0] & 0x7F) | 0x01 // positive, non-zero first byte
        let name = seq(tlv(0x31, seq(oidCN, tlv(0x0C, Array(commonName.prefix(60).utf8)))))
        let validity = seq(tlv(0x17, Array("240101000000Z".utf8)), tlv(0x18, Array("21240101000000Z".utf8)))
        let spki = seq(seq(oidEcPublicKey, oidP256), tlv(0x03, [0x00] + [UInt8](publicPoint)))
        let tbs = seq(
            tlv(0xA0, tlv(0x02, [0x02])), // version v3
            tlv(0x02, serial),
            seq(oidEcdsaSha256),
            name,
            validity,
            name,
            spki
        )
        let sig = try sign(Data(tbs))
        return Data(seq(tbs, seq(oidEcdsaSha256), tlv(0x03, [0x00] + [UInt8](sig))))
    }
}
