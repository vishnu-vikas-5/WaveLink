import Foundation
import CryptoKit
import Security

public final class SecurityManager {
    public static let shared = SecurityManager()

    public func generatePairingPin() -> String {
        let pin = Int.random(in: 100_000...999_999)
        return String(format: "%06d", pin)
    }

    public func verifyPairingPin(expectedPin: String, receivedPin: String) -> Bool {
        return expectedPin.trimmingCharacters(in: .whitespaces) == receivedPin.trimmingCharacters(in: .whitespaces)
    }

    public func computeSHA256(data: Data) -> String {
        return SHA256.hash(data: data).map { String(format: "%02hhx", $0) }.joined()
    }
}
