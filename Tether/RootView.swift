import SwiftUI
import Foundation
import Security
import LocalAuthentication
import CryptoKit
import UIKit
import Combine

// Device-only Keychain storage. Use update/add so a failed write cannot
// delete an existing record.
private enum RelationshipStorage {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "org.tether.relationships.v1",
         kSecAttrAccount as String: "relationships"]
    }

    static func load() throws -> [Relationship] {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return try JSONDecoder().decode([Relationship].self, from: data)
    }

    static func save(_ relationships: [Relationship]) throws {
        let data = try JSONEncoder().encode(relationships)
        var status = SecItemUpdate(query as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

struct RootView: View {
    @State private var relationships: [Relationship] = []
    @State private var showCreate = false
    @State private var error: String?
    @State private var loaded = false
    @EnvironmentObject private var sessions: RelationshipSessions
    @State private var showImport = false
    @Environment(\.scenePhase) private var nativePhase

    @State private var path: [UUID] = []
    @State private var incoming: [URL] = []
    @State private var importText = ""
    @State private var pasteSheet = false
    @State private var scanMessage = false
    @State private var pasteError: String?
    @State private var alertText: String?
    @StateObject private var routing = MessageRouting()

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    VStack(spacing: 8) {
                        Image("TetherLogoExact")
                            .resizable().aspectRatio(contentMode: .fit)
                            .frame(width: 96, height: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .shadow(color: TetherTheme.deepInk.opacity(0.18), radius: 10, y: 6)
                            .accessibilityHidden(true)
                        Text("Tether").font(.title2.bold())
                            .foregroundStyle(TetherTheme.deepInk)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(14)
                }
                .listRowBackground(Color.clear)

                Section("Your Tethers") {
                    if relationships.isEmpty {
                        Text("Create a Tether with someone you trust.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(relationships) { relationship in
                        NavigationLink(value: relationship.id) {
                            HStack(spacing: 12) {
                                Image(systemName: "person.crop.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(TetherTheme.electricBlue)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(relationship.name).font(.headline)
                                    if sessions.isActive(relationship.id) {
                                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                                            let seconds = sessions.remainingSeconds(relationship.id)
                                            Text(SessionDuration.remainingLabel(seconds))
                                                .monospacedDigit()
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    } else {
                                        Text(relationship.isCurrent ? "Closed" : "Pair again")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .onDelete(perform: delete)
                }
                Section {
                    Button { pasteSheet = true } label: {
                        Label("Open Tether link", systemImage: "link")
                    }.disabled(!loaded)
                    Button { showCreate = true } label: {
                        Label("Create Tether", systemImage: "plus.circle")
                    }
                    .disabled(!loaded)
                    Button { showImport = true } label: {
                        Label("Create Tether from QR Code", systemImage: "qrcode.viewfinder")
                    }
                    .disabled(!loaded)
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .scrollContentBackground(.hidden)
            .tetherScreenBackground()
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showCreate) {
                RelationshipSetup { relationship in
                    try persist(relationships + [relationship])
                }
            }
            .sheet(isPresented: $showImport) {
                ImportRelationshipView { relationship in
                    guard !relationships.contains(where: { $0.id == relationship.id }) else { throw TetherError.duplicate }
                    try persist(relationships + [relationship])
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let relationship = relationships.first(where: { $0.id == id }) {
                    if relationship.isCurrent {
                        MessengerView(relationship: relationship, updateContact: { name in
                            try updateContact(for: id, name: name)
                        }).id(id)
                    } else {
                        List {
                            Section("Pair again") {
                                Text("This Tether uses an earlier format. Create a new pair together.")
                                Button("Create a new Tether") { showCreate = true }
                            }
                            Section("Previous questions") {
                                ForEach(relationship.questions) { Text($0.prompt) }
                            }
                        }.navigationTitle(relationship.name)
                    }
                }
            }
            .sheet(isPresented: $pasteSheet, onDismiss: { importText = ""; pasteError = nil }) {
                NavigationStack {
                    Form {
                        Section("Encrypted link") {
                            TextField("Paste the link or full message", text: $importText, axis: .vertical)
                                .lineLimit(2...6).textInputAutocapitalization(.never).autocorrectionDisabled()
                            if let pasteError { Text(pasteError).foregroundStyle(.red) }
                        }
                        Button {
                            pasteError = nil
                            importText = ""
                            scanMessage = true
                        } label: { Label("Scan message QR", systemImage: "qrcode.viewfinder") }
                        Button("Open message") {
                            do { try route(MessageLink.pasted(importText)) }
                            catch { pasteError = error.localizedDescription }
                        }.disabled(importText.isEmpty)
                    }
                    .sheet(isPresented: $scanMessage) {
                        NavigationStack {
                            QRScannerView { raw in
                                guard scanMessage else { return }
                                scanMessage = false
                                do {
                                    // Never paste an unrecognized QR (including a pairing secret) into the form.
                                    importText = try MessageLink(address: raw).address
                                } catch {
                                    pasteError = "Scan the message QR beside the draft. Pairing QR codes are for setup."
                                }
                            }
                            .navigationTitle("Scan message QR")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { scanMessage = false }
                            } }
                        }
                    }
                    .navigationTitle("Open Tether link")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { pasteSheet = false }
                    } }
                }
            }
        }
        .environmentObject(routing)
        .onOpenURL { url in
            incoming.append(url)
            drainLinks()
        }
        .task { reload(); drainLinks() }
        .onChange(of: nativePhase) { _, phase in
            if phase == .active {
                if !loaded { reload() }
                drainLinks()
            }
        }
        .onChange(of: routing.composing) { _, presenting in if !presenting { drainLinks() } }
        .alert("Tether link", isPresented: Binding(get: { alertText != nil },
                set: { if !$0 { alertText = nil } })) {
            Button("OK", role: .cancel) { alertText = nil }
        } message: { Text(alertText ?? "") }
    }

    private func drainLinks() {
        guard nativePhase == .active, loaded, !routing.composing else { return }
        while !incoming.isEmpty {
            let next = incoming.removeFirst()
            do { try route(MessageLink(address: next.absoluteString)) }
            catch { alertText = error.localizedDescription }
        }
    }

    private func route(_ link: MessageLink) throws {
        guard let match = relationships.first(where: { r in
            r.isCurrent && (try? link.senderMarker(for: r)) != nil
        }) else { throw LinkError.noContact }
        let inserted = try Mailbox(match).stage(link)
        showCreate = false
        showImport = false
        pasteSheet = false
        routing.open(match.id, message: link.id, duplicate: !inserted)
        if path != [match.id] { path = [match.id] }
    }

    private func reload() {
        do {
            relationships = try RelationshipStorage.load()
            loaded = true
            error = nil
        } catch {
            loaded = false
            self.error = "Could not read saved Tethers. Unlock your device and reopen the app."
        }
    }

    private func persist(_ updated: [Relationship]) throws {
        try RelationshipStorage.save(updated)
        relationships = updated
        error = nil
    }

    private func updateRelationship(_ id: UUID, change: (inout Relationship) throws -> Void) throws -> Relationship {
        guard let index = relationships.firstIndex(where: { $0.id == id }) else { throw TetherError.invalid }
        var updated = relationships
        try change(&updated[index])
        _ = try updated[index].pairingData()
        try persist(updated)
        return updated[index]
    }

    private func updateContact(for id: UUID, name: String) throws -> Relationship {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw TetherError.invalid }
        return try updateRelationship(id) { $0.name = trimmedName }
    }

    private func delete(at offsets: IndexSet) {
        var updated = relationships
        let removed = offsets.map { relationships[$0] }
        updated.remove(atOffsets: offsets)
        do {
            try persist(updated)
            for r in removed {
                sessions.end(r.id)
                if r.isCurrent {
                    do { try Mailbox(r).erase() }
                    catch { self.error = "Contact removed. Its protected mailbox could not be deleted." }
                }
                let old: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: "org.tether.pq.prekeys.v1",
                    kSecAttrAccount as String: r.id.uuidString]
                SecItemDelete(old as CFDictionary)
            }
        } catch { self.error = "Could not delete the Tether." }
    }
}

// URL routing never unlocks a session and never carries plaintext.
@MainActor
private final class MessageRouting: ObservableObject {
    struct Request {
        let contact: UUID
        let message: String
        let duplicate: Bool
        let token = UUID()
    }
    @Published var request: Request?
    @Published var composing = false
    func open(_ contact: UUID, message: String, duplicate: Bool) {
        request = Request(contact: contact, message: message, duplicate: duplicate)
    }
}

private struct MessengerView: View {
    @EnvironmentObject private var sessions: RelationshipSessions
    @EnvironmentObject private var routing: MessageRouting
    @Environment(\.scenePhase) private var phase
    @State var relationship: Relationship
    let updateContact: (String) throws -> Relationship
    @State private var records: [MailItem] = []
    @State private var answers: [UUID: String] = [:]
    @State private var draft = ""
    @State private var error: String?
    @State private var notice: String?
    @State private var unlocking = false
    @State private var attempt = UUID()
    @State private var context: LAContext?
    @State private var settings = false
    @State private var awaiting = false
    @State private var selected = MailFilter.combined
    @State private var outgoing: MessageLink?
    #if targetEnvironment(simulator)
    @State private var testMessage: MessageLink?
    #endif
    @State private var focusedID: String?
    private struct OutgoingSave {
        let link: MessageLink
        let result: Submission
        let recorded = Date()
    }
    @State private var failedSave: OutgoingSave?
    @FocusState private var writing: Bool

    private var unlocked: Bool { sessions.isActive(relationship.id) }
    private var canUnlock: Bool {
        relationship.isCurrent && relationship.questions.allSatisfy {
            AnswerPolicy.validAnswer(answers[$0.id] ?? "")
        }
    }
    private var visible: [MailItem] { selected.items(in: records) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SessionIndicator(relationshipID: relationship.id).font(.caption)
                Spacer()
                if unlocked {
                    Button("Lock") { sessions.end(relationship.id); clear() }.font(.subheadline.bold())
                }
            }.padding(.horizontal).padding(.vertical, 10)
            Divider()
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal).padding(.top, 8)
            }
            if failedSave != nil {
                Button("Retry saving to Sent") {
                    if let pending = failedSave { recordSubmission(pending) }
                }.font(.subheadline.bold()).padding(6)
            }
            if phase != .active {
                Spacer()
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
                Spacer()
            } else if unlocked {
                mail
            } else {
                unlockForm
            }
        }
        .navigationTitle(relationship.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { settings = true } label: { Image(systemName: "person.crop.circle") }
                    .accessibilityLabel("Contact settings")
            }
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                RelationshipDetail(relationship: relationship, updateContact: { name in
                    let updated = try updateContact(name); relationship = updated; return updated
                }).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { settings = false } } }
            }
        }
        #if targetEnvironment(simulator)
        .sheet(item: $testMessage) { link in
            NavigationStack {
                ScrollView {
                    VStack(spacing: 16) {
                        Text("On the paired phone, choose Open Tether link → Scan message QR, then Open message.")
                        QRCodeView(data: link.addressBytes)
                            .aspectRatio(1, contentMode: .fit)
                            .padding(20).background(Color.white)
                        Text("This code carries the encrypted message link. Showing it leaves Sent unchanged.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.padding()
                }
                .navigationTitle("Message QR")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { testMessage = nil }
                } }
            }
        }
        #endif
        .sheet(item: $outgoing, onDismiss: { routing.composing = false }) { link in
            MessagesComposer(link: link) { result in
                outgoing = nil
                switch result {
                case .sent, .copied:
                    draft = ""
                    recordSubmission(OutgoingSave(link: link, result: result))
                case .cancelled:
                    notice = "Canceled. Nothing was added to Sent."
                case .failed:
                    error = "Messages couldn’t submit this message. Try again."
                }
            }.interactiveDismissDisabled()
        }
        .onAppear { followLink(); refresh() }
        .onChange(of: routing.request?.token) { _, _ in followLink() }
        .onChange(of: sessions.entries[relationship.id] != nil) { _, active in
            if !active { clear() }
            refresh()
        }
        .onChange(of: phase) { _, value in
            if value == .background { clear() }
            if value == .active { sessions.prune(); refresh() }
        }
        .onDisappear { clear() }
    }

    private var unlockForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: awaiting ? "tray.full.fill" : "lock.fill")
                    .font(.largeTitle).foregroundStyle(TetherTheme.electricBlue)
                Text(awaiting ? "New encrypted message" : "Open Tether").font(.title2.bold())
                Text("Answer your shared questions to open your mailbox for \(sessions.preference(relationship.id).label).")
                    .foregroundStyle(.secondary)
                ForEach(relationship.questions) { q in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(q.prompt).font(.subheadline.weight(.medium))
                        TextField("Answer, any capitalization", text: Binding(
                            get: { answers[q.id] ?? "" }, set: { answers[q.id] = $0 })).privacySensitive()
                            .textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                Button { Task { await unlock() } } label: {
                    HStack { Spacer(); if unlocking { ProgressView() } else { Text("Open Tether").bold() }; Spacer() }
                }.buttonStyle(.borderedProminent).disabled(!canUnlock || unlocking)
            }.padding(24)
        }
    }

    private var mail: some View {
        VStack(spacing: 0) {
            Picker("Mailbox", selection: $selected) {
                ForEach(MailFilter.allCases, id: \.self) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 10)
            if let notice {
                Text(notice).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            }
            if visible.isEmpty {
                Spacer()
                switch selected {
                case .combined:
                    ContentUnavailableView("No messages yet", systemImage: "bubble.left.and.bubble.right",
                        description: Text("Send a message or open a link from \(relationship.name)."))
                case .received:
                    ContentUnavailableView("No received messages", systemImage: "tray",
                        description: Text("Open an encrypted link from \(relationship.name) to add a message."))
                case .sent:
                    ContentUnavailableView("No sent messages", systemImage: "paperplane",
                        description: Text("Send through Messages or copy an encrypted link to see it here."))
                }
                Spacer()
            } else {
                messageList
            }
            Divider()
            composer
        }
    }

    private var messageList: some View {
        let rows = visible
        return ScrollViewReader { proxy in
            List {
                ForEach(rows) { item in
                    row(item).id(item.id)
                }.onDelete { offsets in
                    let ids = Set(offsets.map { rows[$0].id })
                    do {
                        try Mailbox(relationship).remove(ids)
                        records.removeAll { ids.contains($0.id) }
                    } catch { self.error = "Couldn’t delete this item." }
                }
            }.listStyle(.plain).scrollDismissesKeyboard(.interactively)
            .onChange(of: focusedID, initial: true) { _, id in
                if let id { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    private func row(_ item: MailItem) -> some View {
        let outgoing = item.folder == .outbox
        let opened = sessions.entries[relationship.id].flatMap { entry in
            unlocked ? try? MessageLink(frame: item.frame).decrypt(for: relationship, root: entry.key) : nil
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(outgoing ? "For \(relationship.name)" : relationship.name,
                      systemImage: outgoing ? "paperplane.fill" : "envelope.open.fill")
                    .foregroundStyle(TetherTheme.electricBlue).font(.subheadline.bold())
                Spacer()
                Text(item.timestamp
                    .formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: opened?.text ?? "Unable to verify this message.").textSelection(.enabled)
            if let status = item.status {
                Text(status)
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Imported \(item.recorded.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 7)
        .listRowBackground(item.id == focusedID ? TetherTheme.electricBlue.opacity(0.08) : Color.clear)
    }

    private var composer: some View {
        let count = draft.utf8.count
        let invalid = AnswerPolicy.trim(draft).isEmpty || count > MessageLink.maximumBytes
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Private message for \(relationship.name)", text: $draft, axis: .vertical)
                .lineLimit(1...5).focused($writing).autocorrectionDisabled()
                .padding(12).background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
            HStack {
                Text("\(count) / 256 bytes").monospacedDigit().font(.caption)
                    .foregroundStyle(count > 256 ? Color.red : Color.secondary)
                Spacer()
                #if targetEnvironment(simulator)
                Button { prepare(.qr) } label: { Image(systemName: "qrcode").padding(6) }
                    .accessibilityLabel("Show message QR").disabled(invalid)
                #endif
                Button { prepare(.copy) } label: { Image(systemName: "link").padding(6) }
                    .accessibilityLabel("Copy encrypted link").disabled(invalid || failedSave != nil)
                Button { prepare(.messages) } label: {
                    Label("Messages", systemImage: "message.fill").font(.subheadline.bold())
                }.buttonStyle(.borderedProminent).disabled(invalid || failedSave != nil)
            }
            Text("Choose the recipient in Messages. Only this Tether can open the link.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal).padding(.vertical, 12)
    }

    private enum Destination {
        case copy, messages
        #if targetEnvironment(simulator)
        case qr
        #endif
    }

    private func prepare(_ destination: Destination) {
        guard phase == .active, outgoing == nil, let root = sessions.key(relationship.id) else { return }
        notice = nil
        error = nil
        do {
            let link = try Mailbox(relationship).prepare(draft, root: root)
            switch destination {
            #if targetEnvironment(simulator)
            case .qr:
                writing = false
                testMessage = link
            #endif
            case .copy:
                // Supply bytes matching the advertised type across the Simulator clipboard bridge.
                UIPasteboard.general.setItems([["public.utf8-plain-text": link.addressBytes]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                recordSubmission(OutgoingSave(link: link, result: .copied))
            case .messages where MessagesComposer.available:
                writing = false
                routing.composing = true
                outgoing = link
            case .messages:
                error = "Messages is unavailable. Use the link button to copy and share instead."
            }
        } catch { self.error = "Unable to prepare the encrypted link." }
    }

    private func recordSubmission(_ pending: OutgoingSave) {
        let copied = pending.result == .copied
        let retrying = failedSave != nil
        do {
            try Mailbox(relationship).finish(pending.link, result: pending.result, now: pending.recorded)
            failedSave = nil
            error = nil
            notice = copied && !retrying ? "Link copied for two minutes." : nil
            if selected == .received { selected = .sent }
            refresh()
            focusedID = pending.link.id
        } catch {
            failedSave = pending
            self.error = copied
                ? "The link was copied, but the message couldn’t be saved. Retry saving without copying again."
                : "Messages accepted the send, but the message couldn’t be saved. Retry saving without resending."
        }
    }

    private func followLink() {
        guard let request = routing.request, request.contact == relationship.id else { return }
        settings = false
        if selected == .sent { selected = .received }
        focusedID = request.message
        notice = request.duplicate ? "Already opened or removed. No duplicate was added." : nil
        routing.request = nil
        refresh()
    }

    private func refresh() {
        do {
            let box = try Mailbox(relationship)
            guard let key = sessions.key(relationship.id) else {
                records = []
                awaiting = try box.hasPending()
                return
            }
            let result = try box.opened(root: key)
            records = result.items
            if result.rejected > 0 { error = "A message could not be verified and was discarded." }
            awaiting = false
        } catch { self.error = "Could not open encrypted mailbox." }
    }
    private func unlock() async {
        guard canUnlock, !unlocking else { return }
        let token = UUID(); attempt = token; unlocking = true; error = nil
        let entered = answers; let auth = LAContext(); context = auth
        defer { if attempt == token { unlocking = false; context = nil; answers.removeAll() } }
        do {
            guard try await auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open this Tether for \(sessions.preference(relationship.id).label)"), attempt == token, phase == .active else { return }
            let key = try await relationship.verifiedRoot(answers: entered)
            guard attempt == token, phase == .active else { return }
            sessions.start(relationship.id, key: key)
            refresh()
        } catch { if attempt == token { self.error = (error as? TetherError)?.localizedDescription ?? "Authentication failed. Try again." } }
    }
    private func clear() {
        #if targetEnvironment(simulator)
        testMessage = nil
        #endif
        attempt = UUID(); context?.invalidate(); context = nil; unlocking = false
        answers.removeAll(); draft = ""; writing = false; records.removeAll(); notice = nil; error = nil
    }
}

private struct RelationshipDetail: View {
    @EnvironmentObject private var sessions: RelationshipSessions
    @State var relationship: Relationship
    let updateContact: (String) throws -> Relationship
    @State private var error: String?
    @State private var showEditContact = false

    init(relationship: Relationship,
         updateContact: @escaping (String) throws -> Relationship) {
        _relationship = State(initialValue: relationship)
        self.updateContact = updateContact
    }

    var body: some View {
        List {
            Section("Contact") {
                Button("Edit contact details") { showEditContact = true }
            }
            Section {
                Text(sessions.preference(relationship.id).label).font(.headline)
                Slider(value: Binding(
                    get: { Double(sessions.preference(relationship.id).rawValue) },
                    set: { value in
                        if let duration = SessionDuration(rawValue: Int(value.rounded())) {
                            sessions.setPreference(duration, for: relationship.id)
                        }
                    }), in: 0...3, step: 1)
                    .accessibilityLabel("Session duration")
                    .accessibilityValue(sessions.preference(relationship.id).label)
                HStack {
                    Text("5 min"); Spacer(); Text("30 min"); Spacer(); Text("1 hr"); Spacer(); Text("12 hr")
                }.font(.caption2).foregroundStyle(.secondary)
            } header: {
                Text("Session duration")
            } footer: {
                Text("Changes only take effect on the subsequent session. Your current session is unchanged.")
            }
            Section("Pair devices") {
                NavigationLink {
                    PairingExportView(relationship: relationship)
                } label: { Label("Show pairing QR", systemImage: "qrcode") }
            }
            Section("Shared questions") {
                ForEach(relationship.questions) { question in
                    VStack(alignment: .leading) {
                        Text(question.prompt)
                        Text(Audience.labels(question.audience ?? 0))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle(relationship.name)
        .scrollContentBackground(.hidden)
        .tetherScreenBackground()
        .sheet(isPresented: $showEditContact) {
            EditPartnerContactView(name: relationship.name) { name in
                relationship = try updateContact(name)
            }
        }
    }
}

enum SessionDuration: Int, CaseIterable {
    case fiveMinutes, thirtyMinutes, oneHour, twelveHours
    static func remainingLabel(_ seconds: Int) -> String {
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d remaining", seconds / 3600, (seconds / 60) % 60, seconds % 60)
        }
        return String(format: "%02d:%02d remaining", seconds / 60, seconds % 60)
    }

    var seconds: Int { [300, 1800, 3600, 43200][rawValue] }
    var label: String { ["5 minutes", "30 minutes", "1 hour", "12 hours"][rawValue] }
}

@MainActor
final class RelationshipSessions: ObservableObject {
    struct Entry {
        let key: SymmetricKey
        let deadline: ContinuousClock.Instant
    }

    private let lifetime: Duration?
    private let defaults: UserDefaults
    @Published private var preferences: [UUID: SessionDuration] = [:]
    @Published private(set) var entries: [UUID: Entry] = [:]
    private var expiryTasks: [UUID: Task<Void, Never>] = [:]

    init(lifetime: Duration? = nil, defaults: UserDefaults = .standard) {
        self.lifetime = lifetime
        self.defaults = defaults
    }

    private func preferenceKey(_ id: UUID) -> String { "tether.sessionDuration." + id.uuidString }

    func preference(_ id: UUID) -> SessionDuration {
        if let value = preferences[id] { return value }
        guard let raw = defaults.object(forKey: preferenceKey(id)) as? Int else { return .oneHour }
        return SessionDuration(rawValue: raw) ?? .oneHour
    }

    func setPreference(_ duration: SessionDuration, for id: UUID) {
        defaults.set(duration.rawValue, forKey: preferenceKey(id))
        preferences[id] = duration
    }

    func isActive(_ id: UUID) -> Bool { remainingSeconds(id) > 0 }

    func remainingSeconds(_ id: UUID) -> Int {
        guard let entry = entries[id] else { return 0 }
        let interval = ContinuousClock.now.duration(to: entry.deadline)
        guard interval > .zero else { return 0 }
        let parts = interval.components
        return Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0)
    }

    func key(_ id: UUID) -> SymmetricKey? {
        guard isActive(id) else { end(id); return nil }
        return entries[id]?.key
    }

    func start(_ id: UUID, key: SymmetricKey) {
        end(id)
        let deadline = ContinuousClock.now.advanced(by: lifetime ?? .seconds(preference(id).seconds))
        entries[id] = Entry(key: key, deadline: deadline)
        expiryTasks[id] = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) }
            catch { return }
            guard let self, self.entries[id]?.deadline == deadline else { return }
            self.end(id)
        }
    }

    func end(_ id: UUID) {
        expiryTasks.removeValue(forKey: id)?.cancel()
        entries.removeValue(forKey: id)
    }

    func prune() {
        for id in Array(entries.keys) where !isActive(id) { end(id) }
    }
}

private struct SessionIndicator: View {
    @EnvironmentObject private var sessions: RelationshipSessions
    let relationshipID: UUID

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let seconds = sessions.remainingSeconds(relationshipID)
            if seconds > 0 {
                Label(SessionDuration.remainingLabel(seconds),
                      systemImage: "link")
                    .monospacedDigit()
                    .foregroundStyle(TetherTheme.ocean)
            } else {
                Label("Closed · \(sessions.preference(relationshipID).label) session", systemImage: "link.badge.plus")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct PairingExportView: View {
    let relationship: Relationship
    @State private var revealed = false
    @State private var error: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Form {
            Section {
                Label("Pair with \(relationship.name)", systemImage: "qrcode")
                    .font(.headline)
                Text("Have your partner open Tether and tap Create Tether from QR Code. Reveal the setup only in person.")
                if revealed, let data = try? relationship.pairingData() {
                    QRCodeView(data: data).frame(maxHeight: 280)
                    Text("For simulator testing, copy the setup and paste it into the other simulator.")
                        .font(.caption)
                    Button("Copy test setup") {
                        UIPasteboard.general.setItems(
                            [["public.utf8-plain-text": data.base64EncodedData()]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                    }
                    Button("Hide setup") { revealed = false }
                } else {
                    Button("Reveal pairing QR") {
                        Task {
                            let context = LAContext()
                            error = nil
                            do {
                                revealed = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                    localizedReason: "Reveal pairing setup") && phase == .active
                            } catch {
                                revealed = false
                                self.error = "Device authentication failed. Unlock your device and try again."
                            }
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Pair Tether")
        .onDisappear { revealed = false }
        .onChange(of: phase) { _, value in if value == .background { revealed = false } }
    }
}

private struct ImportRelationshipView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var encoded = ""
    @State private var showScanner = false
    @State private var scanned: Relationship?
    @State private var answers: [UUID: String] = [:]
    @State private var busy = false
    @State private var attempt = UUID()
    @State private var error: String?
    @Environment(\.scenePhase) private var scenePhase
    let save: (Relationship) throws -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Partner") {
                    TextField("Name or nickname", text: $name).textContentType(.name)
                }
                Section("In-person setup") {
                    Button("Scan pairing QR") { reset(); showScanner = true }
                    TextField("Paste test setup", text: $encoded, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Load setup") {
                        reset()
                        if encoded.utf8.count <= 3000, let data = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)) { load(data) }
                        else { error = "Invalid pairing setup." }
                    }
                }
                if let scanned {
                    Section("Shared answers") {
                        Text("Check the questions and circles together. Enter the same answers in any capitalization to finish pairing.")
                            .font(.footnote).foregroundStyle(.secondary)
                        ForEach(scanned.questions) { q in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(q.prompt).font(.subheadline.bold())
                                Text(Audience.labels(q.audience ?? 0)).font(.caption).foregroundStyle(.secondary)
                                TextField("Answer", text: Binding(
                                    get: { answers[q.id] ?? "" }, set: { answers[q.id] = $0 })).privacySensitive()
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                        }
                        let report = AnswerPolicy.evaluate(scanned.questions, answers: answers)
                        Text("\(report.strong ? "Strong" : "Weak") · \(report.total) / 80 estimated bits")
                            .font(.subheadline.bold())
                        if report.complete && !report.independent {
                            Text("Check your answers. No outside circle may know every credited answer.")
                                .foregroundStyle(.secondary)
                        }
                        Button { Task { await confirm(scanned) } } label: {
                            if busy { ProgressView() } else { Text("Verify and save Tether") }
                        }.disabled(busy || AnswerPolicy.trim(name).isEmpty || !report.allowed)
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .disabled(busy)
            .navigationTitle("Create Tether from QR Code")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { reset(); dismiss() } } }
            .sheet(isPresented: $showScanner) {
                QRScannerView { code in
                    showScanner = false
                    load(Data(code.utf8))
                }
            }
            .onChange(of: scenePhase) { _, phase in if phase == .background { reset(); encoded = "" } }
            .onDisappear { reset() }
        }
    }

    private func reset() {
        busy = false
        attempt = UUID()
        scanned = nil
        answers.removeAll()
        error = nil
    }

    private func load(_ data: Data) {
        reset()
        do { scanned = try Relationship.decodePairing(data); encoded = "" }
        catch { self.error = "Invalid or older setup. Scan a new pairing QR from this version of Tether." }
    }

    private func confirm(_ relationship: Relationship) async {
        let trimmed = AnswerPolicy.trim(name)
        guard !busy, !trimmed.isEmpty, scanned?.id == relationship.id else { return }
        let token = UUID()
        attempt = token
        busy = true
        error = nil
        defer { if token == attempt { busy = false } }
        do {
            _ = try await relationship.verifiedRoot(answers: answers)
            guard token == attempt, scenePhase == .active else { return }
            var copy = relationship
            copy.name = trimmed
            try save(copy)
            reset()
            dismiss()
        } catch { if token == attempt { self.error = error.localizedDescription } }
    }
}

// MARK: - Local contact name
private struct EditPartnerContactView: View {
    @Environment(\.dismiss) private var dismiss
    @State var name: String
    @State private var error: String?
    let save: (String) throws -> Void

    init(name: String, save: @escaping (String) throws -> Void) {
        _name = State(initialValue: name)
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name or nickname", text: $name).textContentType(.name)
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Edit contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try save(name.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
                        catch { self.error = "Could not update contact details." }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

