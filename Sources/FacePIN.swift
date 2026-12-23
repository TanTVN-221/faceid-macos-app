import CommonCrypto
import Foundation
import Security

/// Only the random salt and the derived verifier are stored in the face's Keychain item.
struct FacePIN: Codable {
    // Missing in six-digit verifiers created by version 0.6.0.
    private let digits: Int?
    static let length = 4
    var isCurrent: Bool { digits == Self.length && salt.count == 16 && digest.count == 32 }

    private let salt: Data
    private let digest: Data

    static func accepts(_ pin: String) -> Bool {
        pin.utf8.count == Self.length && pin.utf8.allSatisfy { (48...57).contains($0) }
    }

    init?(_ pin: String, confirming confirmation: String) {
        guard pin == confirmation else { return nil }
        self.init(pin)
    }

    init?(_ pin: String) {
        guard Self.accepts(pin) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        digits = Self.length
        salt = Data(bytes)
        guard let result = Self.derive(pin, salt: salt) else { return nil }
        digest = result
    }

    func matches(_ pin: String) -> Bool {
        guard isCurrent, Self.accepts(pin),
              let result = Self.derive(pin, salt: salt) else { return false }
        var different: UInt8 = 0
        for (a, b) in zip(digest, result) { different |= a ^ b }
        return different == 0
    }

    private static func derive(_ pin: String, salt: Data) -> Data? {
        var output = [UInt8](repeating: 0, count: 32)
        let status = pin.withCString { password in
            salt.withUnsafeBytes { bytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, pin.utf8.count,
                                     bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &output, 32)
            }
        }
        return status == kCCSuccess ? Data(output) : nil
    }
}

/// A profile shares its cooldown across apps and prompts. Only its own PIN
/// success or an owner-approved credential change resets the counter.
struct PINAttempts {
    let defaults: UserDefaults
    let id: String
    private var failuresKey: String { "pinFailures." + id }
    private var retryKey: String { "pinNextTry." + id }

    func remaining(now: TimeInterval = Date().timeIntervalSince1970) -> Int {
        Int(ceil(delay(now: now)))
    }

    func delay(now: TimeInterval = Date().timeIntervalSince1970) -> TimeInterval {
        // Honor any outstanding pre-upgrade delay until its original expiry.
        let deadline = max(defaults.double(forKey: retryKey), defaults.double(forKey: "pinNextTry"))
        return min(60, max(0, deadline - now))
    }

    func fail(now: TimeInterval = Date().timeIntervalSince1970) -> Int {
        let failures = min(max(0, defaults.integer(forKey: failuresKey)), 5) + 1
        let delay = min(60, 1 << failures)
        defaults.set(failures, forKey: failuresKey)
        defaults.set(now + Double(delay), forKey: retryKey)
        return delay
    }

    func clear() {
        defaults.removeObject(forKey: failuresKey)
        defaults.removeObject(forKey: retryKey)
    }
}
