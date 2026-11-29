import CryptoKit
import Foundation
import Security

/// PKCE parameters (RFC 7636): the verifier is the base64url of a 32-byte random number (43 characters, within the legal range of 43-128),
/// challenge = base64url(SHA256(verifier)), with the method fixed to S256.
public struct PKCEPair: Equatable, Sendable {
    public let verifier: String
    public let challenge: String
    public static let method = "S256"

    public init(verifier: String) {
        self.verifier = verifier
        self.challenge = Self.challenge(for: verifier)
    }

    public static func generate() -> PKCEPair {
        PKCEPair(verifier: randomBase64URL(byteCount: 32))
    }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// CSRF `state`: newly generated for each sign-in, accepted only once.
    public static func generateState() -> String {
        randomBase64URL(byteCount: 16)
    }

    static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        // When the system random source is unavailable, do not fall back to weak randomness, otherwise state / verifier become predictable.
        guard status == errSecSuccess else {
            preconditionFailure("SecRandomCopyBytes failed with status \(status)")
        }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
