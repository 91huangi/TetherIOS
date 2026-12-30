import Foundation
import CryptoKit
import Testing
@testable import Tether

@Suite("Universal Links and Messages callbacks")
struct UniversalLinkTests {
    private func pair() throws -> (Relationship, SymmetricKey) {
        var r = Relationship(name: "Test", questions: [MemoryQuestion(prompt: "Shared memory?", audience: 32)],
                             sharedSecret: Data(repeating: 9, count: 32), protocolVersion: 3)
        let key = SymmetricKey(size: .bits256)
        r.sessionVerifier = try MessageEnvelope.verifier(key, relationship: r)
        return (r, key)
    }

    @Test func fullSizeAndFormattedLink() throws {
        let (r, key) = try pair()
        let other = try Relationship.decodePairing(r.pairingData())
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        for text in ["A", "A phrase with spaces", String(repeating: "🌊", count: 64)] {
            let link = try MessageLink.compose(text, for: r, root: key, marker: Data(repeating: 1, count: 8), now: time)
            #expect(link.address.count < 520)
            #expect(link.frame.count == 105 + text.utf8.count)
            let parsed = try MessageLink.pasted(link.body)
            #expect(parsed == link)
            let url = try #require(URL(string: link.address))
            #expect(url.host == "tethermessenger.io")
            #expect(url.path == "/m")
            #expect(url.query == nil)
            #expect(try MessageLink(address: url.absoluteString) == link)
            let decoded = try parsed.decrypt(for: other, root: key)
            #expect(decoded.text == text)
            #expect(decoded.created == time)
        }
        #expect(throws: (any Error).self) {
            try MessageLink.compose(String(repeating: "a", count: 257), for: r, root: key, marker: Data(count: 8))
        }
    }

    @Test func copiedAndScannedMessage() throws {
        let (r, root) = try pair()
        let partner = try Relationship.decodePairing(r.pairingData())
        let link = try MessageLink.compose("Hi", for: r, root: root, marker: Data(count: 8))
        let scanned = try #require(String(data: link.addressBytes, encoding: .utf8))
        #expect(scanned.hasPrefix(MessageLink.prefix))
        #expect(scanned.utf8.count == 172)
        #expect(try MessageLink(address: scanned).decrypt(for: partner, root: root).text == "Hi")
        let encoded = try #require(scanned.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        #expect(try MessageLink.pasted(encoded) == link)
        #expect(try MessageLink.pasted(scanned.replacingOccurrences(of: "#", with: "%23")) == link)
        #expect(throws: LinkError.clipboardArchive) { try MessageLink.pasted("bplist00%FF" + encoded) }
        for bad in [encoded.replacingOccurrences(of: "%", with: "%25"), scanned + " " + encoded,
                    "https://example.com/?url=" + encoded, scanned + "%00", scanned + "%20"] {
            #expect(throws: (any Error).self) { try MessageLink.pasted(bad) }
        }
    }

    @Test func rejectTamperingAndForeignLinks() throws {
        let (r, root) = try pair()
        let (unrelated, wrong) = try pair()
        let link = try MessageLink.compose("Sample", for: r, root: root, marker: Data(count: 8))
        for address in [link.address + "=", link.address.replacingOccurrences(of: "https:", with: "http:"),
                        link.address.replacingOccurrences(of: ".io/", with: ".io.example/"),
                        link.address.replacingOccurrences(of: "/m#", with: "/wrong#"),
                        MessageLink.prefix, link.address + "?", MessageLink.prefix + String(repeating: "x", count: 600)] {
            #expect(throws: (any Error).self) { try MessageLink(address: address) }
        }
        #expect(throws: (any Error).self) { try link.senderMarker(for: unrelated) }
        #expect(throws: (any Error).self) { try link.decrypt(for: r, root: wrong) }
        var damaged = link.frame
        damaged[damaged.count - 1] ^= 1
        #expect(throws: (any Error).self) { try MessageLink(frame: damaged).senderMarker(for: r) }
    }

    @Test func interleavedTimelineAndCopiedStatus() throws {
        let (r, key) = try pair()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = try Mailbox(r, directory: dir)
        func time(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }
        let copied = try box.prepare("copied", root: key)
        let submitted = try box.prepare("sent", root: key)
        try box.finish(copied, result: .copied, now: time(300))
        try box.finish(copied, result: .copied, now: time(500))
        try box.finish(submitted, result: .sent, now: time(100))
        let middle = try MessageLink.compose("received", for: r, root: key,
            marker: Data(repeating: 1, count: 8), now: time(200))
        let delayed = try MessageLink.compose("delayed", for: r, root: key,
            marker: Data(repeating: 1, count: 8), now: time(50))
        try box.stage(middle, now: time(400))
        try box.stage(delayed, now: time(600))
        let pending = MailItem(delayed, folder: .pending, at: time(600))
        for filter in MailFilter.allCases { #expect(filter.items(in: [pending]).isEmpty) }
        let opened = try box.opened(root: key)
        #expect(opened.rejected == 0)
        let rows = try Mailbox(r, directory: dir).opened(root: key).items
        #expect(MailFilter.allCases.map(\.rawValue) == ["Default", "Received", "Sent"])
        #expect(MailFilter.combined.items(in: rows).map(\.id) == [copied.id, middle.id, submitted.id, delayed.id])
        #expect(MailFilter.received.items(in: rows).map(\.id) == [middle.id, delayed.id])
        let sent = MailFilter.sent.items(in: rows)
        #expect(sent.map(\.id) == [copied.id, submitted.id])
        #expect(sent.compactMap(\.status) == ["Link Copied", "Submitted to Messages"])
        #expect(rows.map(\.timestamp) == [time(300), time(200), time(100), time(50)])
        try box.remove([copied.id])
        try box.finish(copied, result: .copied)
        let after = try box.opened(root: key).items
        #expect(MailFilter.sent.items(in: after).map(\.id) == [submitted.id])
        #expect(after.count == 3)
    }

    @Test func legacyMailAndReceivedTime() throws {
        let (r, key) = try pair()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = try Mailbox(r, directory: dir)
        let marker = Data(repeating: 4, count: 8)
        let created = Date(timeIntervalSince1970: 42)
        let received = try MessageLink.compose("before", for: r, root: key, marker: marker, now: created)
        let sent = try MessageLink.compose("after", for: r, root: key, marker: marker)
        struct LegacyArchive: Encodable {
            let marker: Data
            let items: [MailItem]
            let removed = Set<String>()
        }
        let items = [MailItem(received, folder: .inbox, at: Date(timeIntervalSince1970: 99)),
                     MailItem(sent, folder: .outbox, at: Date(timeIntervalSince1970: 77))]
        let old = try JSONEncoder().encode(LegacyArchive(marker: marker, items: items))
        #expect(!String(decoding: old, as: UTF8.self).contains("submission"))
        #expect(!String(decoding: old, as: UTF8.self).contains("senderDate"))
        let aad = Data(("tether/mail/v1/" + r.id.uuidString).utf8)
        let secret = try #require(r.sharedSecret)
        let storage = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret),
            salt: Data(r.id.uuidString.utf8), info: aad, outputByteCount: 32)
        let sealed = try AES.GCM.seal(old, using: storage, authenticating: aad)
        let file = dir.appendingPathComponent("TetherMail").appendingPathComponent(r.id.uuidString + ".box")
        try #require(sealed.combined).write(to: file)
        let rows = try box.opened(root: key).items
        #expect(rows.map(\.id) == [sent.id, received.id])
        #expect(rows.first?.status == "Submitted to Messages")
        #expect(rows.last?.senderDate == created)
        #expect(rows.last?.recorded == Date(timeIntervalSince1970: 99))
        let migrated = try Data(contentsOf: file)
        _ = try box.opened(root: key)
        #expect(try Data(contentsOf: file) == migrated)
    }

    @Test func onlySentInsertsOnce() throws {
        let (r, root) = try pair()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = try Mailbox(r, directory: dir)
        let link = try box.prepare("private test message", root: root)
        let other = try box.prepare("private test message", root: root)
        #expect(link.id != other.id)
        try box.finish(link, result: .cancelled)
        try box.finish(link, result: .failed)
        #expect(try box.opened(root: root).items.isEmpty)
        try box.finish(link, result: .sent)
        try box.finish(link, result: .sent)
        #expect(throws: (any Error).self) { try box.stage(link) }
        let reopened = try Mailbox(r, directory: dir)
        let items = try reopened.opened(root: root).items
        #expect(items.count == 1)
        #expect(items.first?.folder == .outbox)
        let path = dir.appendingPathComponent("TetherMail").appendingPathComponent(r.id.uuidString + ".box")
        let bytes = try Data(contentsOf: path)
        #expect(bytes.range(of: Data("private test message".utf8)) == nil)
        #expect(bytes.range(of: link.frame) == nil)
        try box.erase()
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }

    @Test func lockedInboxDedupAndDeletion() throws {
        let (r, root) = try pair()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try Mailbox(r, directory: dir.appendingPathComponent("sender"))
        let b = try Mailbox(Relationship.decodePairing(r.pairingData()), directory: dir.appendingPathComponent("recipient"))
        let link = try a.prepare("hello", root: root)
        try b.stage(link)
        try b.stage(link)
        #expect(try b.hasPending())
        #expect(throws: (any Error).self) { try b.opened(root: SymmetricKey(size: .bits256)) }
        let items = try b.opened(root: root).items
        #expect(items.count == 1)
        #expect(items.first?.folder == .inbox)
        #expect(try !b.hasPending())
        try b.remove([link.id])
        try b.stage(link)
        #expect(try b.opened(root: root).items.isEmpty)
    }
}

#if canImport(MessageUI)
import MessageUI

@Suite("System composer delegate")
struct ComposerCallbackTests {
    @MainActor @Test func completionIsOneShot() {
        let scenarios: [(MessageComposeResult, Submission)] = [
            (.sent, .sent), (.failed, .failed), (.cancelled, .cancelled)
        ]
        for (result, expected) in scenarios {
            var callbacks: [Submission] = []
            let coordinator = MessagesComposer.Coordinator { callbacks.append($0) }
            coordinator.complete(result)
            coordinator.complete(.sent)
            #expect(callbacks == [expected])
        }
    }
}
#endif
