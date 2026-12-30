# Tether for iOS • Universal Links and Messages

**Start with [Hosting/SETUP.md](Hosting/SETUP.md)** to activate tappable links and rich previews at tethermessenger.io. Test immediately by copying a link into Open Tether link on the other paired phone.

This build keeps the supplied v3 pairings and multiword answers. It replaces Nostr publishing and polling with encrypted links sent through the system Messages composer. Update both phones. Prior relay messages are not imported. No new account or message server is required.

## Simulator to iPhone

Keep the existing pairing. Run this build on both devices with the same app identity as before.

1. In Simulator, open the paired conversation, enter a short test message and tap the QR icon beside the draft.
2. On iPhone, select **Open Tether link → Scan message QR**, scan the simulator screen and tap **Open message**. This path works without Messages, a shared clipboard or a configured domain.
3. For a separate clipboard test, use the chain icon. The copied text should begin with `https://tethermessenger.io/m#`. If you see `bplist00`, discard that copy and use the message QR. The app accepts a single percent-encoded URL pasted manually and rejects binary clipboard archives.

The message QR contains only the encrypted URL. Keep the separate pairing QR private. Displaying a QR leaves Sent unchanged. Copying a message link adds a Link Copied entry.

## Using Messages

- Open a Tether, type up to 256 UTF-8 bytes and tap Messages. A short invitation and a single HTTPS link are prefilled. Select the correct recipient in the composer. iOS and the carrier select the available transport. The app cannot force or report RCS.
- **Default** combines both directions, newest first. Received messages use the sender’s creation time, even when imported later. Outgoing messages use the local copy or submission time. If device clocks differ, the order can differ between devices.
- **Received** filters the timeline to incoming messages. **Sent** shows outgoing messages. Deleting a row removes it from all views on this device.
- **Link Copied** records each tap on the encrypted link button. It does not indicate that the link was shared. Copying the pairing setup does not add a message.
- **Submitted to Messages** records the original encrypted packet when the system reports a send, which can include queued messages. The composer allows edits. The app cannot verify final edits, recipients or delivery. Canceled and failed submissions add no entry.
- Tap an incoming link to open the matching contact. Locked sessions stage the encrypted packet locally until both layers verify. The contact name comes from the local pairing. The creation timestamp comes from the sending phone and depends on its clock. The separate import time is local. Neither field identifies the carrier account that sent or forwarded the text.
- Messages may replace the link with a generic branded preview using the provided page metadata. Actual rendering depends on the client and settings. The fallback page contains no scripts and never requests an answer or key.
- Swipe a message to delete it locally. Identical links remain suppressed after local deletion. Deleting an entire Tether removes its mailbox and duplicate history. Device lock and session expiry hide content. Encrypted history persists between sessions on this device.

## Pairing in this version

1. Update both phones. Create a new Tether on one phone and enter the partner’s local nickname.
2. Enter each question and its answer once. Answers appear as visible text during setup, pairing and unlock. Check the spelling before saving. Capitalization does not matter. Mark everyone on either side who might know it. Select **Tether Partner Only** to clear and disable the five other choices. Tap it again to re-enable them.
3. Add more Q&A pairs until strength shows **Strong** and no outside circle is marked for every credited answer. Expand earlier questions to revise a selection. Every question needs a valid answer and an explicit selection.
4. Save and reveal the QR in person. The partner selects **Create Tether from QR Code**, scans, checks the prompts and circles, and enters the answers. Both phones must pass the same checks. A scan alone does not verify matching answers. The creating phone does not receive a remote pairing acknowledgement.
5. Open the Tether using device authentication and your answers. Each device has its own session clock. The default is one hour. Settings also offer five minutes, 30 minutes and 12 hours.

Pre-v3 contacts remain visible with **Pair again** and their original questions. This version does not send, receive or decrypt older packets. Old QR codes cannot create v3 pairings. Finish any existing conversation before upgrading. Recreate the Tether once, then have the other person scan it. Remove an old contact only when ready.

## Two independent checks

| Check | Passing rule |
| --- | --- |
| Strength | Weak below 80 estimated bits. Strong at or above 80. |
| Circles | The intersection of the selected outside circles across credited answers must be empty. |

For example, mark **Significant Others** on the drinks question and **Coworkers** on the repository question. The circle check passes if those are the only selections. With contributions of 8 and 12 bits, the combined score is still Weak at 20. More questions must supply the remaining 60 estimated bits. If both answers include Significant Others, that circle remains unresolved.

For each normalized answer, the calculator sums count × log₂(length / count) across distinct Unicode scalars. It discounts common patterns, strips predictable trailing digits or symbols on words for scoring, collapses repeated blocks, ignores repeated answer signatures and checks for hints in the question. The total uses unrounded contributions and displays whole bits rounded down. A zero-credit answer cannot clear a circle. The actual key derivation still uses each complete normalized answer.

This is a text heuristic. It cannot measure the actual probability of guessing a memory. Strong does not certify 80 bits of security. The circle rule depends on honest selections and does not cover people combining knowledge across circles.

Questions have a 120-byte limit. Answers are trimmed, uppercased and normalized to NFC, with a 128-byte limit after normalization with internal spaces preserved. The pairing QR holds at most 2,000 bytes. Shorten prompts if the setup exceeds that size.

## Message format and storage

- Pairing creates a fresh random 32-byte device key per Tether. Both phones store it in device-only Keychain records. The compact QR includes the relationship ID, key, ordered questions, circle masks, version and verifier. Keep it private. It contains neither the answers nor their scores.
- The inner encryption root uses Argon2id with 64 MiB, three iterations, four lanes, a 16-byte relationship-specific salt and a 32-byte result. Inputs are the ordered normalized answers, each with a one-byte length. A keyed verifier binds the device key, relationship ID, question order, prompts and circle choices.
- Each layer uses AES-256-GCM with its own random nonce. HKDF-SHA256 derives separate 32-byte message keys using independent random 16-byte salts. The inner root comes from the answers. The outer root is the device key. Both layers are bound to the relationship and wire format. The inner layer also binds the encrypted sender marker and timestamp.
- Link v1 carries a version byte and two binary authenticated boxes encoded once in unpadded Base64URL. The 105 bytes of overhead include a random local eight-byte marker per Tether and an eight-byte timestamp. The URL runs to 511 ASCII characters at the message limit. Sender and time metadata stay inside the outer box.
- The receiving app tries the outer layer against local pairings. No public identifier is needed. Replays are suppressed using a local digest. The sender marker detects links created on this installation. Both partners share symmetric keys and neither can prove authorship to third parties.
- A separate device-derived key protects the entire mailbox, including timestamps, pending packets and deletion digests. The app uses iOS complete file protection, atomic writes and backup exclusion. Bodies remain double encrypted inside the archive. No plaintext drafts are written to disk by Tether.
- The device key is static. This version has no forward secrecy. A later compromise of both factors can expose recorded packets. Possession of the QR or complete pairing record permits offline verification of answer guesses. A session timer controls local access and cannot undo an earlier disclosure.

## Source map

| File | Responsibility |
| --- | --- |
| Tether/AnswerPolicy.swift | Normalization, scoring, circle rules and readiness |
| Tether/RelationshipSetup.swift | Live progress, question editor and enrollment |
| Tether/TetherProtocol.swift | QR record, credential checks and prior envelope helpers |
| Tether/RootView.swift | Keychain, session lifecycle, QR exchange, link routing and mailbox UI |
| Tether/MessageLink.swift | Strict HTTPS parser and compact authenticated messages |
| Tether/MessagesComposer.swift | Native Messages sheet and single-use result callback |
| Tether/Mailbox.swift | Local encrypted storage, duplicate suppression and folder transitions |
| TetherTests/UniversalLinkTests.swift | Link parsing, callback outcomes, encrypted persistence, legacy archives and timeline filtering |
| TetherTests/AnswerPolicyTests.swift | Boundary, independence, pairing and encryption tests |
| TetherTests/MessageEnvelopeTests.swift | Session duration, legacy records and malformed message tests |

## Verification on iOS

Run the TetherTests target with Product → Test. For a manual boundary check, use ten distinct sample prompts such as “Shared memory 1?” through “Shared memory 10?” and the following test-only answers in order.

`HOLM CRAB TUSK FINE VOTE GLOW EPIC MILK DUCK JUMP`

Each contributes eight bits. Mark the first answer Significant Others and the rest Coworkers. Changing JUMP to COCOA should display 79 and block pairing. Restoring JUMP gives 80. Adding Coworkers to the first answer should leave Strong visible but block pairing until that overlap is resolved. Never use these public samples for a real Tether.

Check QR scanning on two phones, try different capitalization, send messages in both directions, then close and reopen a session. Confirm an incorrect answer does not unlock it. Confirm backgrounding clears unfinished answers.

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
- **MessageUI** — System message composition and submission result
- **SwiftArgon2** — Argon2id key derivation with [argon2-swift](https://github.com/mimiclone/argon2-swift)

## Security Notice

Tether has not undergone an independent security audit.

Its cryptographic protocol, authentication model, key management and local storage require review before production use.

Until independently validated, Tether should be considered experimental security software and should not be relied upon as the sole means of protecting high-risk or mission-critical information.

## License

Tether is open-source software released under the MIT License.

Anyone is free to inspect, use, modify, and distribute the software in accordance with the license terms.

Security should not depend on the secrecy of its implementation.

See [LICENSE](LICENSE) for details.
