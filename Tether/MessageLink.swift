import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

enum LinkError: LocalizedError {
    case invalid, noContact, selfLink, unavailable, clipboardArchive
    var errorDescription: String? {
        switch self {
        case .clipboardArchive: "The clipboard contains an Apple property list. Copy the original https://tethermessenger.io/m# link or scan the message QR."
        case .invalid: "This Tether link is incomplete or could not be verified."
        case .noContact: "No matching Tether. Check that you paired on this device and copied the whole link."
        case .selfLink: "This link was created on this device. Send it to your Tether partner."
        case .unavailable: "The protected mailbox is unavailable. Unlock your phone and try again."
        }
    }
}

// One unpadded Base64URL fragment. Nothing identifying the pair appears in the clear.
// Frame = format || outer(header || inner(UTF8)). Each box = salt || nonce || ciphertext || tag.
// Header = sender's per-pair installation marker (8) || creation time (UInt64, network order).
struct MessageLink: Identifiable, Equatable {
    static let prefix = "https://tethermessenger.io/m#"
    static let maximumBytes = 256
    private static let format: UInt8 = 1
    private static let overhead = 1 + 16 + 2 * (16 + 12 + 16)
    let frame: Data
    var id: String { Base64URL.encode(Data(SHA256.hash(data: frame))) }
    var address: String { Self.prefix + Base64URL.encode(frame) }
    var addressBytes: Data { Data(address.utf8) }
    var body: String { "Open this private message in Tether.\n" + address }

    init(address: String) throws {
        guard address.utf8.count <= 512, address.hasPrefix(Self.prefix) else { throw LinkError.invalid }
        let token = String(address.dropFirst(Self.prefix.count))
        guard let raw = Base64URL.decode(token), Base64URL.encode(raw) == token else { throw LinkError.invalid }
        try self.init(frame: raw)
    }

    init(frame: Data) throws {
        guard frame.first == Self.format,
              (Self.overhead + 1 ... Self.overhead + Self.maximumBytes).contains(frame.count)
        else { throw LinkError.invalid }
        self.frame = Data(frame)
    }

    static func pasted(_ input: String) throws -> MessageLink {
        guard input.utf8.count <= 2048 else { throw LinkError.invalid }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // Never deserialize clipboard archives. Only undo one layer of URL encoding on a whole token.
        guard !text.hasPrefix("bplist") else { throw LinkError.clipboardArchive }
        let links = text.split(whereSeparator: { $0.isWhitespace }).compactMap { word -> String? in
            let value = String(word)
            guard let decoded = value.removingPercentEncoding, decoded.hasPrefix(prefix) else { return nil }
            return decoded
        }
        guard links.count == 1 else { throw LinkError.invalid }
        return try MessageLink(address: links[0])
    }

    private static func context(_ r: Relationship, _ layer: String) -> Data {
        Data("tether/link/1/\(layer)/\(r.id.uuidString)".utf8)
    }
    private static func deviceKey(_ r: Relationship) throws -> SymmetricKey {
        guard r.isCurrent, let dk = r.sharedSecret else { throw LinkError.noContact }
        return SymmetricKey(data: dk)
    }
    private static func seal(_ bytes: Data, key: SymmetricKey, aad: Data) throws -> Data {
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let fresh = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: salt, info: aad, outputByteCount: 32)
        guard let box = try AES.GCM.seal(bytes, using: fresh, authenticating: aad).combined else {
            throw LinkError.invalid
        }
        return salt + box
    }
    private static func open(_ bytes: Data, key: SymmetricKey, aad: Data) throws -> Data {
        guard bytes.count > 44 else { throw LinkError.invalid }
        let fresh = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: Data(bytes.prefix(16)),
                                           info: aad, outputByteCount: 32)
        let box = try AES.GCM.SealedBox(combined: Data(bytes.dropFirst(16)))
        return try AES.GCM.open(box, using: fresh, authenticating: aad)
    }

    static func compose(_ text: String, for r: Relationship, root: SymmetricKey, marker: Data,
                        now: Date = Date()) throws -> MessageLink {
        let bytes = Data(text.utf8)
        guard marker.count == 8, !AnswerPolicy.trim(text).isEmpty, bytes.count <= maximumBytes,
              now.timeIntervalSince1970 >= 0, now.timeIntervalSince1970 < 253402300800,
              MessageEnvelope.matchesVerifier(root, relationship: r) else { throw LinkError.invalid }
        var seconds = UInt64(now.timeIntervalSince1970).bigEndian
        let header = marker + withUnsafeBytes(of: &seconds) { Data($0) }
        let inner = try seal(bytes, key: root, aad: context(r, "answer") + header)
        let outer = try seal(header + inner, key: deviceKey(r), aad: context(r, "device"))
        return try MessageLink(frame: Data([format]) + outer)
    }

    // Try locally paired keys so the public link needs no permanent routing tag.
    private func unwrap(_ r: Relationship) throws -> Data {
        try Self.open(Data(frame.dropFirst()), key: Self.deviceKey(r), aad: Self.context(r, "device"))
    }
    func senderMarker(for r: Relationship) throws -> Data {
        Data(try unwrap(r).prefix(8))
    }
    func decrypt(for r: Relationship, root: SymmetricKey) throws -> (text: String, created: Date) {
        let envelope = try unwrap(r)
        let header = Data(envelope.prefix(16))
        let time = header.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let bytes = try Self.open(Data(envelope.dropFirst(16)), key: root, aad: Self.context(r, "answer") + header)
        guard time < 253402300800, let text = String(data: bytes, encoding: .utf8),
              !AnswerPolicy.trim(text).isEmpty else { throw LinkError.invalid }
        return (text, Date(timeIntervalSince1970: TimeInterval(time)))
    }
}
