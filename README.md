# Tether

**Control who you trust.**

Tether is an accountless, end-to-end encrypted messaging application built around trusted human relationships rather than online identities.

Instead of registering an account, creating a password, or trusting a centralized messaging provider, two people establish a Tether through a private pairing process and authenticate using shared experiences.

Tether is designed for conversations that should remain between the people having them.

## Philosophy

Tether is built on three core tenets.

### 1. Keep the Trust Boundary with the User
The further sensitive information moves beyond a user's control, the more trust they must place in others. Traditional messaging platforms rely on centralized systems to manage accounts, identities, and credentials, shifting trust to a third party.

Tether keeps authentication material within the relationship: cryptographic keys on paired devices and shared experiences in the minds of the people communicating.

### 2. Remain Transport Agnostic

Security should be independent of transportation. Tether treats every communication channel as untrusted, handling authentication and encryption at the endpoints. Nostr is the current transport implementation, not a fundamental dependency.

### 3. Layered Protection

Trust a shared experience over a device. Trust a device over the carrier.

Carriers can be compromised, and devices can be stolen. Tether combines shared human experiences with device-held cryptographic secrets so that compromising the transport or possessing a paired device alone should not be sufficient to impersonate someone.

No single layer should be the sole foundation of trust.

## Features

- Accountless messaging
- End-to-end encryption
- Private QR code pairing
- Shared memory authentication
- Face ID and device authentication
- Configurable authenticated sessions
- Hybrid post-quantum encryption
- Decentralized message transport
- Encrypted in-memory message cache
- Automatic session expiration
- Manual session termination
- Replay protection
- Relay message expiration and deletion requests
- Native iOS interface

## How It Works

### 1. Create a Tether

Create a relationship with someone you trust.

Choose shared questions and establish answers based on knowledge or experiences that both participants know.

These answers become part of the relationship's cryptographic authentication material.

### 2. Pair Your Devices

Tether generates a private pairing QR code containing the information necessary to establish the relationship on another device.

The other participant scans the QR code and saves the Tether.

Pairing should occur privately, preferably in person. The pairing QR code contains sensitive cryptographic material and should not be distributed publicly.

### 3. Open a Tether

To open a conversation, authenticate using:

- Shared memory answers
- Device-level authentication, such as Face ID or a device passcode
- Cryptographic material associated with the paired relationship

Successful authentication establishes a local, time-limited session.

### 4. Communicate

Once a Tether is open, participants can exchange encrypted messages through decentralized Nostr relays.

Messages are encrypted before leaving the device and decrypted locally within an authenticated session.

Participants do not need to maintain a direct network connection with each other.

### 5. Close a Tether

A Tether can be closed manually or automatically when its session expires.

Closing a Tether discards the local session key and message cache. Opening it again requires reauthentication.

## Session Management

Each relationship has a configurable session duration:

| Duration | Intended use |
|---|---|
| 5 minutes | Quick, sensitive exchanges |
| 30 minutes | Short private conversations |
| 1 hour | Extended conversations |
| 12 hours | Ongoing communication |

Session durations represent the total authenticated session lifetime rather than an inactivity timeout.

Changing a relationship's session duration takes effect during its next session.

## Architecture

Tether separates relationship authentication, cryptographic protection, message transport, and local session management.

```text
+-----------------+             +-----------------+
|    Device A     |             |    Device B     |
|                 |             |                 |
| Shared Memories |             | Shared Memories |
| Device Auth     |             | Device Auth     |
| Local Keychain  |             | Local Keychain  |
| Session Keys    |             | Session Keys    |
| Encryption      |             | Decryption      |
+--------+--------+             +--------+--------+
         |                               |
         |      Encrypted Messages       |
         |                               |
         v                               v
+-------------------------------------------------+
|                                                 |
|              Public Nostr Relays                |
|                                                 |
|        Encrypted Packets and Public Prekeys      |
|                                                 |
+-------------------------------------------------+
```

Tether does not require:

- A Tether account
- A centralized Tether backend
- An email address
- A phone number
- A centralized identity provider
- A cloud-hosted relationship database

Public Nostr relays provide message transport without requiring access to plaintext conversations or shared memory answers.

## Cryptographic Design

Tether combines established cryptographic primitives with relationship-specific authentication.

| Component | Technology |
|---|---|
| Password-based key derivation | Argon2id |
| Cryptographic key derivation | HKDF |
| Authenticated encryption | AES-GCM |
| Classical key agreement | X25519 |
| Post-quantum key encapsulation | ML-KEM-1024 |
| Hashing | SHA-256 |
| Packet authentication | HMAC |
| Relay event signatures | Schnorr / BIP340 |
| Persistent secret storage | iOS Keychain |
| Device authentication | Apple LocalAuthentication |

### Relationship Authentication

Each Tether contains relationship-specific cryptographic material established during pairing.

Shared memory answers are processed using Argon2id to derive authentication and encryption material.

The answers themselves are not persistently stored by Tether.

The security of shared memory authentication depends on the unpredictability of the selected answers and the protection of relationship secrets.

### Hybrid Encryption

Tether combines X25519 and ML-KEM-1024 through a hybrid encryption mechanism using one-use recipient prekeys.

This design incorporates both classical and post-quantum cryptographic primitives to reduce reliance on a single key establishment algorithm.

Hybrid encryption alone does not guarantee post-quantum security or forward secrecy across the entire protocol.

### Message Authentication

Encrypted message envelopes use authenticated encryption to protect message confidentiality and integrity.

Transport packets are additionally authenticated using relationship-specific cryptographic material.

Replay protection helps prevent previously processed messages from being accepted again.

## Message Transport

Tether uses the Nostr protocol as a decentralized message transport layer.

The current implementation communicates with the following public relays:

- `wss://relay.damus.io`
- `wss://nos.lol`
- `wss://relay.primal.net`

Relays transport encrypted packets and public cryptographic prekeys.

They are not trusted with plaintext messages or shared memory answers.

Tether publishes recipient prekeys during foreground synchronization. Conversations also support manual synchronization.

Relay acceptance does not guarantee recipient delivery.

### Message Retention

Tether requests a 24-hour expiration period for relay events and issues signed deletion requests following authenticated receipt and session termination.

Relay operators may ignore expiration and deletion requests. Tether therefore does not guarantee permanent deletion of encrypted messages from external infrastructure.

## Data Storage

Tether minimizes persistent local data.

| Data | Storage |
|---|---|
| Relationship metadata | Device-only Keychain |
| Device pairing key | Device-only Keychain |
| One-time message decryption keys | Device-only Keychain |
| Active session keys | Application memory (RAM) |
| Active conversation cache | Encrypted application memory (RAM) |
| Replay protection digests | Local device storage |
| Session preferences | Local device storage |
| Encrypted transport packets | Public Nostr relays |
| Shared memory answers | Not persistently stored |

Tether does not intentionally maintain a permanent plaintext conversation history.

Session termination discards the active conversation cache and its associated session key. Swift and the underlying operating system do not guarantee complete memory zeroization.

## Threat Model

Tether is designed to reduce exposure to:

- Centralized messaging database breaches
- Interception of network traffic
- Unauthorized access to encrypted relay messages
- Message tampering
- Message replay attacks
- Casual unauthorized access to local conversations
- Long-term accumulation of local message histories
- Future quantum threats against classical key establishment

Tether does not guarantee protection against:

- Compromised or malicious operating systems
- Malware running on an authenticated device
- Screenshots or messages copied by recipients
- Compromised pairing QR codes
- Weak or publicly discoverable shared memory answers
- Offline guessing following compromise of sufficient relationship material
- Traffic analysis and network metadata correlation
- Malicious or unavailable relay operators
- Undiscovered cryptographic implementation vulnerabilities

Tether is designed to minimize trust in messaging infrastructure, not eliminate every form of trust.

## Privacy

Tether does not operate its own centralized infrastructure for collecting user accounts, contacts, or conversation histories.

However, decentralized transport does not imply anonymity.

Public relay operators may observe network addresses, event timestamps, public keys, encrypted packet sizes, and other transport metadata.

Users should not assume that the existence of a relationship or communication between devices is completely unobservable.

## Getting Started

### Requirements

- iOS 26.0 or later
- Xcode with iOS 26 SDK support
- Swift
- SwiftUI
- An Apple development signing team for physical device deployment

### Build and Run

1. Clone or download the repository.
2. Open `Tether.xcodeproj` in Xcode.
3. Allow Swift Package Manager to resolve dependencies.
4. Select your development signing team.
5. Select an iOS device or compatible simulator.
6. Build and run Tether.

Two physical iOS devices are recommended for testing pairing, authentication, and message delivery.

### Dependencies

Tether uses Apple's native frameworks wherever possible.

- **SwiftUI** — Application interface
- **CryptoKit** — Cryptographic operations
- **Security** — Keychain storage
- **LocalAuthentication** — Device authentication
- **AVFoundation** — QR code scanning
- **CoreImage** — QR code generation
- **JavaScriptCore** — Nostr event signing implementation
- **SwiftArgon2** — Argon2id key derivation

External Swift package:

https://github.com/mimiclone/argon2-swift

## Project Structure

```text
TetherIOS/
├── Tether/
│   ├── TetherApp.swift
│   ├── RootView.swift
│   ├── TetherTheme.swift
│   ├── QRCodeView.swift
│   ├── QRScannerView.swift
│   ├── Base64URL.swift
│   └── Info.plist
├── TetherTests/
│   └── MessageEnvelopeTests.swift
├── Assets.xcassets/
├── Tether.xcodeproj/
└── README.md
```

## Testing

Run the `TetherTests` target through Xcode.

Integration testing should include:

- Relationship creation and deletion
- QR code generation and pairing
- Incorrect shared memory answers
- Device authentication failures
- Session expiration and termination
- Hybrid prekey publication
- Encrypted message delivery
- Message tampering and replay rejection
- Relay connectivity failures
- Message expiration and deletion requests
- Application restart behavior

## Development Status

Tether is under active development.

The current implementation provides a foundation for accountless, relationship-based encrypted messaging.

Future development priorities include:

- Independent cryptographic security auditing
- Formal protocol specification
- Stronger protection against offline guessing
- Improved message delivery reliability
- Reduced transport metadata exposure
- Improved cryptographic key lifecycle management
- Modular application architecture
- Expanded automated testing
- Cross-platform interoperability

## Security Notice

Tether has not undergone an independent security audit.

Its current BIP340 signing implementation is unaudited and is not constant-time. Its cryptographic protocol, authentication model, key management, and transport mechanisms require further review before production use.

Until independently validated, Tether should be considered experimental security software and should not be relied upon as the sole means of protecting high-risk or mission-critical information.

## License

Tether is open-source software released under the MIT License.

Anyone is free to inspect, use, modify, and distribute the software in accordance with the license terms.

Security should not depend on the secrecy of its implementation.

See [LICENSE](LICENSE) for details.

---

**Tether - Control who you trust**
