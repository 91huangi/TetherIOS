import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import SwiftArgon2

// Only used to round-trip earlier contacts in the existing Keychain container.
enum SocialCircle: String, Codable {
    case family = "Family", relatives = "Relatives", childhood = "Childhood friends"
    case adult = "Adult friends", roommates = "Roommates", partner = "Significant other"
    case coworkers = "Coworkers", other = "Other"
}

struct MemoryQuestion: Codable, Identifiable {
    var id = UUID()
    var circle: SocialCircle? = nil
    var prompt: String
    var audience: Int? = nil
}

struct Relationship: Codable, Identifiable {
    var id = UUID()
    var name: String
    var circles: [SocialCircle] = []
    var questions: [MemoryQuestion]
    var sharedSecret: Data? = nil
    var sessionVerifier: Data? = nil
    var protocolVersion: Int? = nil

    var isCurrent: Bool {
        protocolVersion == 3 && sharedSecret?.count == 32 && sessionVerifier?.count == 32 &&
            AnswerPolicy.validQuestions(questions)
    }

    // Keep local contact names, local question IDs, answers and per-answer scores out of the QR.
    private struct Pairing: Codable {
        let version: Int
        let id: UUID
        let dk: Data
        let check: Data
        let prompts: [String]
        let masks: [Int]
    }
    static let qrLimit = 2000

    func pairingData() throws -> Data {
        guard isCurrent, let dk = sharedSecret, let check = sessionVerifier else { throw TetherError.invalid }
        let setup = Pairing(version: 3, id: id, dk: dk, check: check,
                            prompts: questions.map(\.prompt), masks: questions.compactMap(\.audience))
        let data = try JSONEncoder().encode(setup)
        guard data.count <= Self.qrLimit else { throw TetherError.capacity }
        return data
    }

    static func decodePairing(_ data: Data) throws -> Relationship {
        guard data.count <= qrLimit else { throw TetherError.capacity }
        let wire = try JSONDecoder().decode(Pairing.self, from: data)
        guard wire.version == 3, wire.prompts.count == wire.masks.count else { throw TetherError.invalid }
        let questions = zip(wire.prompts, wire.masks).map { MemoryQuestion(prompt: $0.0, audience: $0.1) }
        let r = Relationship(id: wire.id, name: "", questions: questions, sharedSecret: wire.dk,
                             sessionVerifier: wire.check, protocolVersion: wire.version)
        guard r.isCurrent else { throw TetherError.invalid }
        return r
    }

    static func enroll(name: String, drafts: [QuestionDraft]) async throws -> Relationship {
        let trimmed = AnswerPolicy.trim(name)
        let questions = drafts.map(\.question)
        guard !trimmed.isEmpty, drafts.allSatisfy(\.hasAnswer), AnswerPolicy.validQuestions(questions)
        else { throw TetherError.invalid }
        let answers = Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0.answer) })
        let dk = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var r = Relationship(name: trimmed, questions: questions, sharedSecret: dk, protocolVersion: 3)
        let root = try await MessageEnvelope.sessionKey(relationship: r, answers: answers)
        r.sessionVerifier = try MessageEnvelope.verifier(root, relationship: r)
        _ = try r.pairingData()
        return r
    }

    func verifiedRoot(answers: [UUID: String]) async throws -> SymmetricKey {
        guard isCurrent else { throw TetherError.invalid }
        let key = try await MessageEnvelope.sessionKey(relationship: self, answers: answers)
        guard MessageEnvelope.matchesVerifier(key, relationship: self) else { throw TetherError.incorrectAnswers }
        return key
    }
}

enum TetherError: LocalizedError {
    case invalid, duplicate, invalidMessage, authenticationFailed, incorrectAnswers, capacity, policy

    var errorDescription: String? {
        switch self {
        case .invalid: return "The Tether setup or answers are invalid."
        case .duplicate: return "This Tether already exists."
        case .invalidMessage: return "This encrypted message is invalid."
        case .authenticationFailed: return "Could not authenticate this message."
        case .incorrectAnswers: return "The answers do not match this Tether. Please try again."
        case .capacity: return "The pairing QR is full. Shorten your questions or remove a redundant pair."
        case .policy: return "Answers must reach 80 estimated bits with no outside circle in common."
        }
    }
}

enum MessageEnvelope {
    static let sessionPrefix = "tether://inner3/"

    static func relationshipID(_ link: String) -> UUID? {
        guard link.utf8.count <= 512, link.hasPrefix(sessionPrefix) else { return nil }
        let parts = link.dropFirst(sessionPrefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        return UUID(uuidString: String(parts[0]))
    }

    static func sessionKey(relationship r: Relationship, answers: [UUID: String]) async throws -> SymmetricKey {
        guard r.protocolVersion == 3, r.sharedSecret?.count == 32,
              AnswerPolicy.validQuestions(r.questions) else { throw TetherError.invalid }
        guard AnswerPolicy.evaluate(r.questions, answers: answers).allowed else { throw TetherError.policy }
        // Ordered, length-delimited inputs. The DK is reserved for the outer layer.
        var input = Data()
        for q in r.questions {
            guard let value = answers[q.id] else { throw TetherError.invalid }
            let bytes = Data(AnswerPolicy.normalize(value).utf8)
            input.append(UInt8(bytes.count))
            input.append(bytes)
        }
        let salt = Data(SHA256.hash(data: Data(("tether/answers/v3/" + r.id.uuidString).utf8)).prefix(16))
        let argon = try Argon2(params: Argon2Params(parallelism: 4, tagLength: 32,
                    memorySize: 65_536, iterations: 3, variant: .argon2id))
        let derived = try await argon.compute(password: input, salt: salt)
        guard derived.count == 32 else { throw TetherError.invalid }
        return SymmetricKey(data: derived)
    }

    private static func checkData(_ r: Relationship) throws -> Data {
        guard let dk = r.sharedSecret, dk.count == 32 else { throw TetherError.invalid }
        var data = Data(("tether/pairing/v3/" + r.id.uuidString).utf8)
        data.append(dk)
        for q in r.questions {
            guard let mask = q.audience, Audience.valid(mask), AnswerPolicy.validPrompt(q.prompt)
            else { throw TetherError.invalid }
            let bytes = Data(AnswerPolicy.trim(q.prompt).utf8)
            data.append(UInt8(mask))
            data.append(UInt8(bytes.count))
            data.append(bytes)
        }
        return data
    }
    static func verifier(_ key: SymmetricKey, relationship: Relationship) throws -> Data {
        let data = try checkData(relationship)
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: key))
    }
    static func matchesVerifier(_ key: SymmetricKey, relationship: Relationship) -> Bool {
        guard let check = relationship.sessionVerifier, check.count == 32,
              let data = try? checkData(relationship) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(check, authenticating: data, using: key)
    }
    static func sealSession(_ message: String, relationship: Relationship, root: SymmetricKey) throws -> String {
        guard !message.isEmpty, message.utf8.count <= 256 else { throw TetherError.invalid }
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let aad = Data((sessionPrefix + relationship.id.uuidString.lowercased()).utf8)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: salt, info: aad, outputByteCount: 32)
        let sealed = try AES.GCM.seal(Data(message.utf8), using: key, authenticating: aad)
        guard let combined = sealed.combined else { throw TetherError.invalid }
        return sessionPrefix + relationship.id.uuidString.lowercased() + "/" + Base64URL.encode(salt + combined)
    }

    private struct ParsedMessage {
        let salt: Data
        let sealedBox: AES.GCM.SealedBox
    }

    private static func parseMessage(_ link: String, relationship: Relationship) throws -> ParsedMessage {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(sessionPrefix),
              relationshipID(trimmed) == relationship.id,
              let encoded = trimmed.split(separator: "/").last,
              encoded.count <= 420,
              encoded.utf8.allSatisfy({ byte in
                  (65...90).contains(byte) || (97...122).contains(byte) ||
                  (48...57).contains(byte) || byte == 45 || byte == 95
              }),
              let raw = Base64URL.decode(String(encoded)),
              (45...300).contains(raw.count) else { throw TetherError.invalidMessage }

        // Copy each validated field into a zero-based Data buffer. Explicit
        // lengths avoid passing an incomplete combined box to CryptoKit.
        let bytes = [UInt8](raw)
        let salt = Data(bytes[0..<16])
        let nonceData = Data(bytes[16..<28])
        let ciphertext = Data(bytes[28..<(bytes.count - 16)])
        let tag = Data(bytes.suffix(16))
        do {
            let nonce = try AES.GCM.Nonce(data: nonceData)
            return ParsedMessage(salt: salt,
                sealedBox: try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag))
        } catch {
            throw TetherError.invalidMessage
        }
    }

    private static func open(_ parsed: ParsedMessage, using key: SymmetricKey,
                             aad: Data) throws -> String {
        do {
            let data = try AES.GCM.open(parsed.sealedBox, using: key, authenticating: aad)
            guard let text = String(data: data, encoding: .utf8) else {
                throw TetherError.invalidMessage
            }
            return text
        } catch let error as TetherError {
            throw error
        } catch {
            throw TetherError.authenticationFailed
        }
    }

    static func openSession(_ link: String, relationship: Relationship, root: SymmetricKey) throws -> String {
        let parsed = try parseMessage(link, relationship: relationship)
        let aad = Data((sessionPrefix + relationship.id.uuidString.lowercased()).utf8)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: parsed.salt,
                                         info: aad, outputByteCount: 32)
        return try open(parsed, using: key, aad: aad)
    }



}

// A fresh random per-message salt separates AES keys across senders and launches.
// CryptoKit generates an independent random 96-bit GCM nonce inside each combined box.
enum DeviceEnvelope {
    static let prefix = "dk3:"
    private static func context(_ r: Relationship, sender: String) throws -> Data {
        guard r.isCurrent, UUID(uuidString: sender) != nil else { throw TetherError.invalid }
        return Data(("tether/outer/v3/" + r.id.uuidString + "/" + sender).utf8)
    }
    private static func messageKey(_ r: Relationship, salt: Data, context: Data) throws -> SymmetricKey {
        guard let dk = r.sharedSecret, dk.count == 32 else { throw TetherError.invalid }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: dk),
            salt: salt, info: context, outputByteCount: 32)
    }
    static func seal(_ inner: String, relationship r: Relationship, sender: String) throws -> String {
        guard MessageEnvelope.relationshipID(inner) == r.id else { throw TetherError.invalidMessage }
        let aad = try context(r, sender: sender)
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let key = try messageKey(r, salt: salt, context: aad)
        guard let combined = try AES.GCM.seal(Data(inner.utf8), using: key, authenticating: aad).combined
        else { throw TetherError.invalidMessage }
        return prefix + Base64URL.encode(salt + combined)
    }
    static func open(_ packet: String, relationship r: Relationship, sender: String) throws -> String {
        guard packet.hasPrefix(prefix), packet.utf8.count <= 760,
              let data = Base64URL.decode(String(packet.dropFirst(prefix.count))),
              (45...556).contains(data.count) else { throw TetherError.invalidMessage }
        let aad = try context(r, sender: sender)
        let key = try messageKey(r, salt: Data(data.prefix(16)), context: aad)
        let box = try AES.GCM.SealedBox(combined: Data(data.dropFirst(16)))
        let bytes = try AES.GCM.open(box, using: key, authenticating: aad)
        guard let inner = String(data: bytes, encoding: .utf8), MessageEnvelope.relationshipID(inner) == r.id
        else { throw TetherError.invalidMessage }
        return inner
    }
}
