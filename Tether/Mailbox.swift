import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

enum Submission: String, Codable { case sent, copied, cancelled, failed }
// Keep the existing folder names on disk. Default is a filter, never a stored folder.
enum Folder: String, Codable { case pending, inbox, outbox }

enum MailFilter: String, CaseIterable {
    case combined = "Default", received = "Received", sent = "Sent"

    func items(in ordered: [MailItem]) -> [MailItem] {
        ordered.filter { item in
            switch item.folder {
            case .pending: false
            case .inbox: self != .sent
            case .outbox: self != .received
            }
        }
    }
}

struct MailItem: Codable, Identifiable {
    let id: String
    let frame: Data
    var folder: Folder
    let recorded: Date
    // Optional so older archives decode without rewriting the encrypted message frames.
    let submission: Submission?
    var senderDate: Date?
    var timestamp: Date { senderDate ?? recorded }
    var status: String? {
        guard folder == .outbox else { return nil }
        return submission == .copied ? "Link Copied" : "Submitted to Messages"
    }

    init(_ link: MessageLink, folder: Folder, at date: Date, submission: Submission? = nil) {
        self.submission = submission
        id = link.id
        frame = link.frame
        self.folder = folder
        recorded = date
    }
}

// The entire index is protected under an independent device-derived key. Even after
// opening that index, each body is still a doubly encrypted link packet.
struct Mailbox {
    private struct Archive: Codable {
        var marker = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0.prefix(8)) }
        var items: [MailItem] = []
        var removed: Set<String> = []
    }
    private let location: URL
    private let key: SymmetricKey
    private let aad: Data
    private let relationship: Relationship

    init(_ r: Relationship, directory: URL? = nil) throws {
        guard r.isCurrent, let secret = r.sharedSecret else { throw LinkError.noContact }
        relationship = r
        let base = try directory ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent("TetherMail", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        #endif
        location = folder.appendingPathComponent(r.id.uuidString + ".box")
        aad = Data(("tether/mail/v1/" + r.id.uuidString).utf8)
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret),
            salt: Data(r.id.uuidString.utf8), info: aad, outputByteCount: 32)
    }

    private func load() throws -> Archive {
        do {
            let data = try Data(contentsOf: location)
            let box = try AES.GCM.SealedBox(combined: data)
            let plain = try AES.GCM.open(box, using: key, authenticating: aad)
            return try JSONDecoder().decode(Archive.self, from: plain)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Archive()
        }
    }
    private func save(_ archive: Archive) throws {
        let data = try JSONEncoder().encode(archive)
        guard let sealed = try AES.GCM.seal(data, using: key, authenticating: aad).combined else {
            throw LinkError.unavailable
        }
        #if os(iOS)
        try sealed.write(to: location, options: [.atomic, .completeFileProtection])
        #else
        try sealed.write(to: location, options: .atomic)
        #endif
    }

    func prepare(_ text: String, root: SymmetricKey) throws -> MessageLink {
        let archive = try load()
        let link = try MessageLink.compose(text, for: relationship, root: root, marker: archive.marker)
        // Persist the local marker, never the draft or an unsubmitted outbox item.
        try save(archive)
        return link
    }

    @discardableResult
    func finish(_ link: MessageLink, result: Submission, now: Date = Date()) throws -> Bool {
        guard result == .sent || result == .copied else { return false }
        var archive = try load()
        guard try link.senderMarker(for: relationship) == archive.marker else { throw LinkError.invalid }
        guard !archive.removed.contains(link.id), !archive.items.contains(where: { $0.id == link.id })
        else { return false }
        archive.items.insert(MailItem(link, folder: .outbox, at: now, submission: result), at: 0)
        try save(archive)
        return true
    }

    @discardableResult
    func stage(_ link: MessageLink, now: Date = Date()) throws -> Bool {
        let marker = try link.senderMarker(for: relationship)
        var archive = try load()
        guard marker != archive.marker else { throw LinkError.selfLink }
        guard !archive.removed.contains(link.id), !archive.items.contains(where: { $0.id == link.id })
        else { return false }
        archive.items.insert(MailItem(link, folder: .pending, at: now), at: 0)
        try save(archive)
        return true
    }

    func hasPending() throws -> Bool { try load().items.contains { $0.folder == .pending } }

    func opened(root: SymmetricKey) throws -> (items: [MailItem], rejected: Int) {
        guard MessageEnvelope.matchesVerifier(root, relationship: relationship) else { throw LinkError.invalid }
        var archive = try load()
        var rejected = 0
        var changed = false
        // Backfill existing received timestamps on unlock. Sorting never needs plaintext.
        archive.items = archive.items.compactMap { item in
            guard item.folder == .pending || (item.folder == .inbox && item.senderDate == nil)
            else { return item }
            guard let message = try? MessageLink(frame: item.frame).decrypt(for: relationship, root: root)
            else {
                // Preserve existing rows if reading a legacy record fails.
                guard item.folder == .pending else { return item }
                rejected += 1
                changed = true
                return nil
            }
            var verified = item
            verified.folder = .inbox
            verified.senderDate = message.created
            changed = true
            return verified
        }
        if changed { try save(archive) }
        // Swift's stable sort keeps insertion order when both timestamps tie.
        let ordered = archive.items.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp > $1.timestamp }
            return $0.recorded > $1.recorded
        }
        return (ordered, rejected)
    }

    func remove(_ ids: Set<String>) throws {
        var archive = try load()
        archive.items.removeAll { ids.contains($0.id) }
        archive.removed.formUnion(ids)
        try save(archive)
    }

    func erase() throws {
        do { try FileManager.default.removeItem(at: location) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }
}
