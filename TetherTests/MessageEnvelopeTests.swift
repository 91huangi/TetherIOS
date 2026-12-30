import Foundation
import CryptoKit
import Testing
@testable import Tether

@Suite("Relationship sessions")
struct RelationshipSessionTests {
    @Test @MainActor func oneHourAndManualLock() {
        let sessions = RelationshipSessions()
        let first = UUID()
        let second = UUID()
        let key = SymmetricKey(size: .bits256)
        defer { sessions.end(first) }
        sessions.start(first, key: key)
        #expect(sessions.remainingSeconds(first) == 3600)
        #expect(sessions.key(first) != nil)
        #expect(sessions.key(second) == nil)
        sessions.end(first)
        #expect(sessions.key(first) == nil)
        #expect(sessions.remainingSeconds(first) == 0)
    }

    @Test @MainActor func expiredCredentialIsUnavailable() {
        let sessions = RelationshipSessions(lifetime: .zero)
        let id = UUID()
        sessions.start(id, key: SymmetricKey(size: .bits256))
        #expect(sessions.key(id) == nil)
        #expect(!sessions.isActive(id))
    }

}

@Suite("Local contact settings")
struct PartnerContactTests {
    @Test func legacyPhoneIsIgnored() throws {
        let old = """
        {"id":"550e8400-e29b-41d4-a716-446655440000","name":"Sample","circles":[],"questions":[],"phoneNumber":"+1 512 555 0100"}
        """
        let relationship = try JSONDecoder().decode(Relationship.self, from: Data(old.utf8))
        #expect(relationship.name == "Sample")
        #expect(!relationship.isCurrent)
        #expect(throws: (any Error).self) { try relationship.pairingData() }
        #expect(!String(decoding: try JSONEncoder().encode(relationship), as: UTF8.self).contains("phoneNumber"))
    }

    @MainActor @Test func durationAppliesToNextSession() throws {
        let id = UUID()
        let sessions = RelationshipSessions()
        defer { sessions.end(id); UserDefaults.standard.removeObject(forKey: "tether.sessionDuration." + id.uuidString) }
        #expect(sessions.preference(id) == .oneHour)
        let key = SymmetricKey(size: .bits256)
        sessions.start(id, key: key)
        let deadline = sessions.entries[id]?.deadline
        sessions.setPreference(.fiveMinutes, for: id)
        #expect(sessions.entries[id]?.deadline == deadline)
        sessions.start(id, key: key)
        #expect(sessions.remainingSeconds(id) <= 300)
        #expect(sessions.remainingSeconds(id) > 290)
        #expect(RelationshipSessions().preference(id) == .fiveMinutes)
    }
}

@Suite("Decryption failure handling")
struct DecryptionFailureTests {
    @Test func wrongSessionKeyDoesNotDecrypt() throws {
        let relationship = Relationship(name: "Sample", circles: [], questions: [])
        let key = SymmetricKey(size: .bits256)
        let link = try MessageEnvelope.sealSession("Sample", relationship: relationship, root: key)
        let wrong = SymmetricKey(size: .bits256)
        #expect(throws: (any Error).self) {
            try MessageEnvelope.openSession(link, relationship: relationship, root: wrong)
        }
        #expect(try MessageEnvelope.openSession(link, relationship: relationship, root: key) == "Sample")
    }

    @Test func malformedMessagesFailGracefully() throws {
        let relationship = Relationship(name: "Sample", circles: [], questions: [])
        let key = SymmetricKey(size: .bits256)
        let base = MessageEnvelope.sessionPrefix + relationship.id.uuidString.lowercased() + "/"
        for malformed in ["", base + "abc", base + "%20", base + String(repeating: "A", count: 900)] {
            #expect(throws: (any Error).self) {
                try MessageEnvelope.openSession(malformed, relationship: relationship, root: key)
            }
        }
    }

    @Test func corruptSessionCiphertextFails() throws {
        let relationship = Relationship(name: "Sample", circles: [], questions: [])
        let key = SymmetricKey(size: .bits256)
        let link = try MessageEnvelope.sealSession("Sample", relationship: relationship, root: key)
        let encoded = try #require(link.split(separator: "/").last)
        var data = try #require(Base64URL.decode(String(encoded)))
        data[data.index(before: data.endIndex)] ^= 1
        let altered = MessageEnvelope.sessionPrefix + relationship.id.uuidString.lowercased() + "/" + Base64URL.encode(data)
        #expect(throws: (any Error).self) {
            try MessageEnvelope.openSession(altered, relationship: relationship, root: key)
        }
    }
}
