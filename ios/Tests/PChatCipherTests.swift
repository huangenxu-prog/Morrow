import Foundation
import CryptoKit

enum TestFailure: Error { case expectedRejection }
@main struct PChatCipherTests {
    static func require(_ result: Bool, _ message: String) {
        guard result else { fatalError(message) }
    }
    static func rejects(_ message: String, _ action: () throws -> Void) {
        do { try action() } catch { return }
        fatalError("accepted invalid input: " + message)
    }
    static func main() throws {
        let secret = PChatCipher.generateSecret()
        require(secret.count == 32, "key length")
        let a = try PChatCipher(secret: secret)
        let b = try PChatCipher(secret: secret)
        let wrong = try PChatCipher(secret: PChatCipher.generateSecret())
        require(a.fingerprint == b.fingerprint, "fingerprint mismatch")
        require(a.fingerprint != wrong.fingerprint, "fingerprint collision")
        rejects("short key") { _ = try PChatCipher(secret: Data(repeating: 1, count: 16)) }

        let text = Data("仅供双方阅读的私密消息".utf8)
        let encrypted = try a.seal(text, purpose: .message, id: "message-001", author: "1", kind: "text")
        let again = try a.seal(text, purpose: .message, id: "message-001", author: "1", kind: "text")
        require(encrypted != again, "nonce reuse")
        require(encrypted.range(of: text) == nil, "plaintext in envelope")
        let decoded = try b.open(encrypted, purpose: .message, id: "message-001", author: "1", kind: "text")
        require(decoded == text, "round trip")
        rejects("wrong key") { _ = try wrong.open(encrypted, purpose: .message, id: "message-001", author: "1", kind: "text") }
        rejects("wrong author") { _ = try b.open(encrypted, purpose: .message, id: "message-001", author: "2", kind: "text") }
        rejects("wrong ID") { _ = try b.open(encrypted, purpose: .message, id: "message-002", author: "1", kind: "text") }
        rejects("wrong kind") { _ = try b.open(encrypted, purpose: .message, id: "message-001", author: "1", kind: "emoji") }
        rejects("wrong purpose") { _ = try b.open(encrypted, purpose: .feedText, id: "message-001", author: "1", kind: "text") }
        rejects("plaintext fallback") { _ = try b.open(text, purpose: .message, id: "message-001", author: "1", kind: "text") }
        for index in [0, 4, 16, encrypted.count - 1] {
            var tampered = encrypted
            tampered[index] ^= 1
            rejects("tampering") { _ = try b.open(tampered, purpose: .message, id: "message-001", author: "1", kind: "text") }
        }
        rejects("truncation") { _ = try b.open(Data(encrypted.dropLast()), purpose: .message, id: "message-001", author: "1", kind: "text") }

        for (kind, count) in [("image", 2 * 1024 * 1024), ("audio", 10 * 1024 * 1024), ("video", 50 * 1024 * 1024)] {
            var fixture = Data(repeating: 0xA5, count: count)
            fixture[0] = 0x12
            let sealed = try a.seal(fixture, purpose: .media, id: "media-" + kind, author: "2", kind: kind)
            require(sealed.count == fixture.count + 32, "media overhead")
            let clear = try b.open(sealed, purpose: .media, id: "media-" + kind, author: "2", kind: kind)
            require(clear == fixture, "media integrity")
        }
        rejects("oversize media") { _ = try a.seal(Data(repeating: 0, count: 50 * 1024 * 1024 + 1), purpose: .media, id: "oversize", author: "1", kind: "video") }
        print("PCHAT_CIPHER_TESTS_OK")
    }
}
