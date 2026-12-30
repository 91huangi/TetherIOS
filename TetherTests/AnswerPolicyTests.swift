import Foundation
import Testing
import CryptoKit
@testable import Tether

private let samples = ["HOLM", "CRAB", "TUSK", "FINE", "VOTE", "GLOW", "EPIC", "MILK", "DUCK", "JUMP"]
private func makeDrafts(_ values: [String] = samples) -> [QuestionDraft] {
    values.enumerated().map { i, value in
        QuestionDraft(prompt: "Shared memory \(i)?", answer: value,
                      audience: i == 0 ? Audience.partners.rawValue : Audience.coworkers.rawValue)
    }
}
private func evaluate(_ drafts: [QuestionDraft]) -> AnswerPolicy.Report {
    AnswerPolicy.evaluate(drafts.map(\.question),
        answers: Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0.answer) }))
}

@Suite("Answer policy")
struct AnswerPolicyTests {
    @Test func drinksAndRepository() {
        var draft = makeDrafts(["HOLM", "BANANAS"])
        draft[0].prompt = "Where do Justin and Ivan grab drinks?"
        draft[1].prompt = "What was the repo we worked on at WP Engine?"
        let first = evaluate([draft[0]])
        #expect(first.remaining == Audience.partners.rawValue)
        #expect(first.total == 8)
        let both = evaluate(draft)
        #expect(both.total == 20)
        #expect(both.independent && !both.allowed)
        draft[1].audience |= Audience.partners.rawValue
        #expect(!evaluate(draft).independent)
    }

    @Test func exactBoundary() {
        var drafts = makeDrafts()
        let strong = evaluate(drafts)
        #expect(strong.total == 80)
        #expect(strong.strong && strong.allowed)
        drafts[9].answer = "COCOA"
        let weak = evaluate(drafts)
        #expect(weak.total == 79)
        #expect(!weak.strong && !weak.allowed)
    }
    @Test func intersectionIsIndependentFromStrength() {
        var drafts = makeDrafts()
        let early = evaluate(Array(drafts.prefix(2)))
        #expect(early.independent && !early.strong)
        for i in drafts.indices { drafts[i].audience |= Audience.partners.rawValue }
        let blocked = evaluate(drafts)
        #expect(blocked.remaining == Audience.partners.rawValue)
        #expect(blocked.strong && !blocked.allowed)
        drafts[2].audience = Audience.friends.rawValue | Audience.family.rawValue
        #expect(evaluate(drafts).allowed)
        drafts[2].audience = 0
        #expect(!evaluate(drafts).allowed)
    }
    @Test func onlyPartnerIsExclusiveAndReversible() {
        let mask = Audience.privatePair.toggled(in: 31)
        #expect(mask == 32)
        #expect(Audience.friends.toggled(in: mask) == 32)
        #expect(Audience.privatePair.toggled(in: mask) == 0)
        #expect(!Audience.valid(33))
        var drafts = makeDrafts()
        drafts[0].audience = mask
        #expect(evaluate(drafts).allowed)
    }
    @Test func normalizationAndDiscounts() {
        let r = evaluate(makeDrafts(["  FoAm ", "foam", "Foam123!", "aaaaa", "abcd", "123456", "password1", "DuckDuck"]))
        #expect(r.rows.map(\.bits) == [8,0,0,0,0,0,0,8])
        #expect(AnswerPolicy.normalize("cafe\u{301}") == AnswerPolicy.normalize("CAFÉ"))
        #expect(AnswerPolicy.validAnswer("two words"))
        #expect(!AnswerPolicy.validAnswer(String(repeating: "a", count: 129)))
        #expect(AnswerPolicy.validAnswer(String(repeating: "a", count: 128)))
        let allAnswered = makeDrafts().allSatisfy(\.hasAnswer)
        #expect(allAnswered)
    }
    @Test func repeatedAnswerDoesNotRemoveLastCircle() {
        var drafts = makeDrafts()
        for i in drafts.indices { drafts[i].audience = 1 }
        drafts.append(QuestionDraft(prompt: "A different question?", answer: "hOLM", audience: 32))
        let r = evaluate(drafts)
        #expect(r.strong && !r.independent && !r.allowed)
        drafts[10].answer = "FOAM"
        drafts[10].prompt = "Name the foam?"
        #expect(!evaluate(drafts).independent)
    }
    @Test func rejectDuplicatePromptsAndIncompleteSelections() {
        var d = makeDrafts()
        d[0].prompt = d[1].prompt.uppercased()
        #expect(!evaluate(d).allowed)
        d[0].prompt = "What day?"
        d[3].audience = 0
        #expect(!evaluate(d).allowed)
        d[3].audience = 33
        #expect(!evaluate(d).allowed)
    }
    @Test func invalidEnrollmentBlocked() async {
        var weak = makeDrafts()
        weak[9].answer = "COCOA"
        await #expect(throws: (any Error).self) { try await Relationship.enroll(name: "Test", drafts: weak) }
        var overlapping = makeDrafts()
        overlapping[0].audience = Audience.coworkers.rawValue
        await #expect(throws: (any Error).self) { try await Relationship.enroll(name: "Test", drafts: overlapping) }
        var incomplete = makeDrafts()
        incomplete.append(QuestionDraft(prompt: "One more?", answer: "  ", audience: 32))
        await #expect(throws: (any Error).self) { try await Relationship.enroll(name: "Test", drafts: incomplete) }
    }
}

@Suite("Symmetric protocol", .serialized)
struct SymmetricTests {
    @Test func sessionCredentialRoundTrip() async throws {
        let a = try await Relationship.enroll(name: "LocalNickname", drafts: makeDrafts())
        #expect(a.sharedSecret?.count == 32)
        let qr = try a.pairingData()
        let serialized = String(decoding: qr, as: UTF8.self)
        #expect(!serialized.contains("LocalNickname"))
        #expect(!serialized.contains("\"HOLM\""))
        let b = try Relationship.decodePairing(qr)
        #expect(a.id == b.id && a.sharedSecret == b.sharedSecret)
        #expect(a.questions.first?.id != b.questions.first?.id)
        let answersA = Dictionary(uniqueKeysWithValues: zip(a.questions.map(\.id), samples))
        let answersB = Dictionary(uniqueKeysWithValues: zip(b.questions.map(\.id), samples.map { " " + $0.lowercased() + " " }))
        let keyA = try await a.verifiedRoot(answers: answersA)
        let keyB = try await b.verifiedRoot(answers: answersB)
        #expect(keyA == keyB)
        let sender = UUID().uuidString
        for text in ["Hi Justin", String(repeating: "é", count: 128)] {
            let inner = try MessageEnvelope.sealSession(text, relationship: a, root: keyA)
            let packet = try DeviceEnvelope.seal(inner, relationship: a, sender: sender)
            let another = try DeviceEnvelope.seal(inner, relationship: a, sender: sender)
            #expect(packet != another)
            let recovered = try DeviceEnvelope.open(packet, relationship: b, sender: sender)
            #expect(try MessageEnvelope.openSession(recovered, relationship: b, root: keyB) == text)
            var wrong = b
            wrong.sharedSecret = Data(repeating: 0, count: 32)
            #expect(throws: (any Error).self) { try DeviceEnvelope.open(packet, relationship: wrong, sender: sender) }
            #expect(throws: (any Error).self) { try DeviceEnvelope.open(packet, relationship: b, sender: UUID().uuidString) }
            var raw = try #require(Base64URL.decode(String(packet.dropFirst(DeviceEnvelope.prefix.count))))
            raw[raw.count - 1] ^= 1
            let corrupt = DeviceEnvelope.prefix + Base64URL.encode(raw)
            #expect(throws: (any Error).self) { try DeviceEnvelope.open(corrupt, relationship: b, sender: sender) }
        }
        // A v3 QR pairing must work directly with the new compact Messages transport.
        let compact = try MessageLink.compose("Hi Justin", for: a, root: keyA, marker: Data(count: 8))
        let parsed = try MessageLink.pasted(compact.body)
        let clear = try parsed.decrypt(for: b, root: keyB)
        #expect(clear.text == "Hi Justin")
        let replySender = UUID().uuidString
        let response = try MessageEnvelope.sealSession("Hi Ivan", relationship: b, root: keyB)
        let reply = try DeviceEnvelope.seal(response, relationship: b, sender: replySender)
        let recovered = try DeviceEnvelope.open(reply, relationship: a, sender: replySender)
        #expect(try MessageEnvelope.openSession(recovered, relationship: a, root: keyA) == "Hi Ivan")
        let weak = Dictionary(uniqueKeysWithValues: zip(b.questions.map(\.id), Array(samples.dropLast()) + ["COCOA"]))
        await #expect(throws: (any Error).self) { try await b.verifiedRoot(answers: weak) }
        var wrongAnswers = answersB
        wrongAnswers[b.questions[0].id] = "DIVE"
        await #expect(throws: (any Error).self) { try await b.verifiedRoot(answers: wrongAnswers) }
        var modified = b
        modified.questions[0].audience = 2
        #expect(!MessageEnvelope.matchesVerifier(keyB, relationship: modified))
        modified.sessionVerifier = nil
        #expect(!MessageEnvelope.matchesVerifier(keyB, relationship: modified))
    }

    @Test func invalidPairingRejected() throws {
        for invalid in [Data(), Data("{}".utf8), Data(repeating: 0, count: 2001)] {
            #expect(throws: (any Error).self) { try Relationship.decodePairing(invalid) }
        }
        let q = (0..<14).map { MemoryQuestion(prompt: "Prompt number \($0)?", audience: 32) }
        let r = Relationship(name: "", questions: q, sharedSecret: Data(repeating: 1, count: 32),
                             sessionVerifier: Data(repeating: 2, count: 32), protocolVersion: 3)
        let qr = try r.pairingData()
        #expect(try Relationship.decodePairing(qr).questions.count == 14)
        var payload = try #require(JSONSerialization.jsonObject(with: qr) as? [String: Any])
        for masks in [Array(repeating: 1, count: 14), [32], Array(repeating: 33, count: 14)] {
            payload["masks"] = masks
            let badQR = try JSONSerialization.data(withJSONObject: payload)
            #expect(throws: (any Error).self) { try Relationship.decodePairing(badQR) }
        }
    }
}
