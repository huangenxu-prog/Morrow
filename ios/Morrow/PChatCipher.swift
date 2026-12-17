import Foundation
import CryptoKit

// Versioned, authenticated encryption building block. This file deliberately
// has no networking, logging, or plaintext fallback. Integration is gated on
// pairing, durable retries, and server-side ciphertext-only writes.
enum PChatCryptoError: Error {
    case invalidKey, invalidContext, invalidEnvelope, sizeLimit
}

enum PChatPurpose: String {
    case message, media, profileName, feedText, feedComment, voiceMetadata
}

struct PChatCipher {
    private let master: SymmetricKey
    private static let magic = Data([0x50, 0x43, 0x48, 0x01]) // PCH, version 1
    private static let overhead = 4 + 12 + 16
    private static let maxBytes = 50 * 1024 * 1024

    init(secret: Data) throws {
        guard secret.count == 32 else { throw PChatCryptoError.invalidKey }
        master = SymmetricKey(data: secret)
    }

    // Generate on-device only; exchange via a trusted independent channel.
    static func generateSecret() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    // A human-verifiable fingerprint, not an authentication secret.
    var fingerprint: String {
        let digest = master.withUnsafeBytes { SHA256.hash(data: Data($0)) }
        return digest.prefix(16).map { String(format: "%02X", $0) }.joined()
    }

    private func key(_ purpose: PChatPurpose) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: master,
                              salt: Data("PChat/E2EE/v1".utf8),
                              info: Data(purpose.rawValue.utf8),
                              outputByteCount: 32)
    }

    // Length-prefixed context prevents ambiguous concatenation. Callers must
    // provide a stable unique object ID and the authenticated author's slot.
    private func aad(_ purpose: PChatPurpose, id: String, author: String, kind: String) throws -> Data {
        guard ["1", "2"].contains(author), !id.isEmpty, !kind.isEmpty else {
            throw PChatCryptoError.invalidContext
        }
        var bytes = Self.magic
        for value in [purpose.rawValue, id, author, kind] {
            let part = Data(value.utf8)
            guard part.count <= 256 else { throw PChatCryptoError.invalidContext }
            var count = UInt32(part.count).bigEndian
            withUnsafeBytes(of: &count) { bytes.append(contentsOf: $0) }
            bytes.append(part)
        }
        return bytes
    }

    func seal(_ plaintext: Data, purpose: PChatPurpose, id: String, author: String, kind: String) throws -> Data {
        guard !plaintext.isEmpty, plaintext.count <= Self.maxBytes else {
            throw PChatCryptoError.sizeLimit
        }
        let context = try aad(purpose, id: id, author: author, kind: kind)
        // CryptoKit generates a fresh 96-bit nonce. Persist the resulting
        // envelope before an idempotent network send; do not reseal retries.
        let box = try AES.GCM.seal(plaintext, using: key(purpose), authenticating: context)
        guard let combined = box.combined else { throw PChatCryptoError.invalidEnvelope }
        var result = Self.magic
        result.append(combined)
        return result
    }

    func open(_ envelope: Data, purpose: PChatPurpose, id: String, author: String, kind: String) throws -> Data {
        guard envelope.count > Self.overhead,
              envelope.count <= Self.maxBytes + Self.overhead,
              envelope.prefix(Self.magic.count) == Self.magic else {
            throw PChatCryptoError.invalidEnvelope
        }
        let context = try aad(purpose, id: id, author: author, kind: kind)
        let box = try AES.GCM.SealedBox(combined: Data(envelope.dropFirst(Self.magic.count)))
        return try AES.GCM.open(box, using: key(purpose), authenticating: context)
    }
}
