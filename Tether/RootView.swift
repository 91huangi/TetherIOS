import SwiftUI
import Foundation
import Security
import LocalAuthentication
import CryptoKit
import SwiftArgon2
import UIKit
import Combine
import JavaScriptCore

// Relationship metadata is stored in the device-only Keychain.
// Answers, drafts and session keys are never encoded.
enum SocialCircle: String, CaseIterable, Codable, Identifiable {
    case family = "Family"
    case relatives = "Relatives"
    case childhood = "Childhood friends"
    case adult = "Adult friends"
    case roommates = "Roommates"
    case partner = "Significant other"
    case coworkers = "Coworkers"
    case other = "Other"

    var id: String { rawValue }
}

struct MemoryQuestion: Codable, Identifiable {
    var id = UUID()
    var circle: SocialCircle?
    var prompt: String
}

struct Relationship: Codable, Identifiable {
    var id = UUID()
    var name: String
    var circles: [SocialCircle]
    var questions: [MemoryQuestion]
    var sharedSecret: Data? = nil
    var sessionVerifier: Data? = nil
    func pairingData() throws -> Data {
        try JSONEncoder().encode(self)
    }


}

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

    var body: some View {
        NavigationStack {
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
                        NavigationLink {
                            MessengerView(relationship: relationship, enablePairing: {
                                try enablePairing(for: relationship)
                            }, updateContact: { name in
                                try updateContact(for: relationship.id, name: name)
                            })
                        } label: {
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
                                        Text(relationship.sharedSecret == nil ? "Pairing needed" : "Closed")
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
            .task { reload() }
            .task(id: nativePhase) {
                guard nativePhase == .active else { return }
                while !Task.isCancelled {
                    for r in relationships { try? await NativeTransport.sync(r) }
                    try? await Task.sleep(for: .seconds(20))
                }
            }

        }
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
        guard try updated[index].pairingData().count <= 2000 else { throw TetherError.invalid }
        try persist(updated)
        return updated[index]
    }

    private func enablePairing(for relationship: Relationship) throws -> Relationship {
        try updateRelationship(relationship.id) { item in
            guard item.sharedSecret == nil else { throw TetherError.invalid }
            item.sharedSecret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        }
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
        do { try persist(updated); removed.forEach { sessions.end($0.id); NativeTransport.remove($0) } }
        catch { self.error = "Could not delete the Tether." }
    }
}

private struct QuestionDraft: Identifiable {
    var id = UUID()
    var circle: SocialCircle?
    var prompt = ""
    var answer = ""
    var confirmation = ""

    var isValid: Bool {
        let value = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            prompt.utf8.count <= 120 && value.utf8.count <= 128 &&
            !value.isEmpty && !value.contains(where: \.isWhitespace) &&
            value.uppercased() == confirmation.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    var question: MemoryQuestion {
        MemoryQuestion(id: id, circle: circle, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    mutating func clearAnswers() {
        answer = ""
        confirmation = ""
    }
}

private struct RelationshipSetup: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var name = ""
    @State private var selected: Set<SocialCircle> = []
    @State private var drafts: [QuestionDraft] = []
    @State private var step = 0
    @State private var error: String?
    @State private var savedRelationship: Relationship?
    @State private var preparedRelationship: Relationship?
    @State private var preparing = false
    @State private var setupOperation = UUID()
    var save: (Relationship) throws -> Void

    private var circles: [SocialCircle] { SocialCircle.allCases.filter { selected.contains($0) } }
    private var validQuestions: Bool {
        drafts.count >= 3 && drafts.allSatisfy(\.isValid) &&
        Set(drafts.map { $0.question.prompt.lowercased() }).count == drafts.count
    }

    var body: some View {
        NavigationStack {
            if let savedRelationship {
                PairingExportView(relationship: savedRelationship)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }
                        }
                    }
            } else {
                Form {
                    Section {
                        Label("Step \(step + 1) of 3", systemImage: "link")
                            .foregroundStyle(TetherTheme.electricBlue)
                        Text("Set up shared questions to authenticate your Tether.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    switch step {
                    case 0:
                        Section("Your partner") {
                            TextField("Name or nickname", text: $name).textContentType(.name)
                        }
                        Section("Shared social circles") {
                            ForEach(SocialCircle.allCases) { circle in
                                Toggle(circle.rawValue, isOn: Binding(
                                    get: { selected.contains(circle) },
                                    set: { enabled in
                                        if enabled { selected.insert(circle) }
                                        else { selected.remove(circle) }
                                    }))
                            }
                            Text("Choose at least two circles you share.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    case 1:
                        ForEach($drafts) { $draft in
                            Section(draft.circle?.rawValue ?? "Private shared memory") {
                                TextField("Custom question (up to 120 bytes)", text: $draft.prompt, axis: .vertical)
                                Text(draft.circle == nil ?
                                     "Choose a memory only the two of you share." :
                                     "Choose something people outside this circle would be unlikely to know.")
                                    .font(.caption).foregroundStyle(.secondary)
                                TextField("One-word answer", text: $draft.answer)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                TextField("Confirm answer", text: $draft.confirmation)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                            }
                        }
                        Section {
                            Button("Add another private question") {
                                drafts.append(QuestionDraft(circle: nil))
                            }
                            .disabled(drafts.count >= 12)
                        }
                    default:
                        Section("Pair devices") {
                            Label("In-person pairing", systemImage: "qrcode.viewfinder")
                            Text("Save this setup to open the pairing QR screen. Your partner can scan your QR from their Tether home screen.")
                            Text("The QR contains the shared device secret. Keep it private.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if let error { Section { Text(error).foregroundStyle(.red) } }
                    Section {
                        Button(step == 2 ? "Save and pair devices" : "Continue") { Task { await advance() } }
                            .disabled(preparing || (step == 0 ? selected.count < 2 || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty :
                                        step == 1 ? !validQuestions : false))
                        if preparing { ProgressView() }
                        if step > 0 {
                            Button("Back") { preparedRelationship = nil; step -= 1 }
                                .disabled(preparing)
                        }
                    }
                }
                .disabled(preparing)
                .scrollContentBackground(.hidden)
                .tetherScreenBackground()
                .navigationTitle("Create Tether")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { setupOperation = UUID(); clearAnswers(); dismiss() }
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                            setupOperation = UUID()
                            clearAnswers()
                            preparedRelationship = nil
                            preparing = false
                            if step == 2 { step = 1 }
                        }
                }
                .onDisappear {
                    setupOperation = UUID()
                    clearAnswers()
                }
            }
        }
    }

    @MainActor private func advance() async {
        error = nil
        switch step {
        case 0:
            let existing = drafts
            drafts = circles.map { circle in
                existing.first(where: { $0.circle == circle }) ?? QuestionDraft(circle: circle)
            } + existing.filter { $0.circle == nil }
            if !drafts.contains(where: { $0.circle == nil }) { drafts.append(QuestionDraft(circle: nil)) }
            step = 1
        case 1:
            guard validQuestions, !preparing else { return }
            preparing = true
            let token = UUID()
            setupOperation = token
            defer { if setupOperation == token { preparing = false } }
            do {
                var relationship = Relationship(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    circles: circles, questions: drafts.map(\.question),
                    sharedSecret: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
                let answers = Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0.answer) })
                let root = try await MessageEnvelope.sessionKey(relationship: relationship, answers: answers)
                guard setupOperation == token, scenePhase == .active else { return }
                relationship.sessionVerifier = MessageEnvelope.verifier(root)
                guard try relationship.pairingData().count <= 2000 else {
                    self.error = "The setup is too long for a QR code. Shorten the questions."
                    return
                }
                preparedRelationship = relationship
                clearAnswers()
                step = 2
            } catch { if setupOperation == token { self.error = "Unable to prepare the Tether." } }
        default:
            guard let relationship = preparedRelationship else { return }
            do {
                try save(relationship)
                savedRelationship = relationship
                preparedRelationship = nil
            } catch { self.error = "Unable to save setup. Please try again." }
        }
    }

    private func clearAnswers() {
        for index in drafts.indices { drafts[index].clearAnswers() }
    }
}

// Native conversation. Plaintext is derived only while the session is unlocked.
private struct MessengerView: View {
    @EnvironmentObject private var sessions: RelationshipSessions
    @Environment(\.scenePhase) private var phase
    @State var relationship: Relationship
    let enablePairing: () throws -> Relationship
    let updateContact: (String) throws -> Relationship
    @State private var records: [NativeRecord] = []
    @State private var answers: [UUID: String] = [:]
    @State private var draft = ""
    @State private var error: String?
    @State private var unlocking = false
    @State private var attempt = UUID()
    @State private var context: LAContext?
    @State private var settings = false
    @State private var refreshing = false
    @FocusState private var composing: Bool

    private var unlocked: Bool { sessions.isActive(relationship.id) }
    private var canUnlock: Bool {
        relationship.sharedSecret?.count == 32 && relationship.questions.count >= 3 &&
        relationship.questions.allSatisfy { q in
            let v = (answers[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !v.isEmpty && !v.contains(where: \.isWhitespace) && v.utf8.count <= 128
        }
    }
    private var ordered: [NativeRecord] {
        records.sorted { $0.event.created_at == $1.event.created_at ? $0.id < $1.id : $0.event.created_at < $1.event.created_at }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SessionIndicator(relationshipID: relationship.id).font(.caption)
                Spacer()
                if unlocked { Button("Close Tether") { sessions.end(relationship.id); clear() }.font(.caption) }
            }.padding(.horizontal).padding(.vertical, 8)
            Divider()
            if relationship.sharedSecret == nil {
                ContentUnavailableView("Pairing needed", systemImage: "qrcode", description: Text("Open contact settings to finish pairing."))
            } else if unlocked {
                if phase == .active { thread } else { Spacer(); Image(systemName: "link.badge.plus").font(.largeTitle); Spacer() }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Image(systemName: "link.badge.plus").font(.largeTitle).foregroundStyle(TetherTheme.electricBlue)
                        Text("Open Tether").font(.title2.bold())
                        Text("Answer your shared questions to read and send messages for \(sessions.preference(relationship.id).label).").foregroundStyle(.secondary)
                        ForEach(relationship.questions) { q in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(q.prompt).font(.subheadline.weight(.medium))
                                TextField("One-word answer", text: Binding(get: { answers[q.id] ?? "" }, set: { answers[q.id] = $0 }))
                                    .textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                        }
                        Button { Task { await unlock() } } label: {
                            HStack { Spacer(); if unlocking { ProgressView() } else { Text("Open Tether").bold() }; Spacer() }
                        }.buttonStyle(.borderedProminent).disabled(!canUnlock || unlocking)
                        Text("\(records.count) encrypted messages on this device").font(.caption).foregroundStyle(.secondary)
                    }.padding(24)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).padding(8) }
        }
        .navigationTitle(relationship.name).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Menu {
            Button("Contact settings", systemImage: "person.crop.circle") { settings = true }
            Button("Sync messages", systemImage: "arrow.clockwise") { Task { await sync() } }
            if unlocked { Button(role: .destructive) { sessions.end(relationship.id); clear() } label: { Label("Close Tether", systemImage: "link.badge.plus") } }
        } label: { Image(systemName: "ellipsis.circle") } } }
        .sheet(isPresented: $settings) {
            NavigationStack {
                RelationshipDetail(relationship: relationship, enablePairing: {
                    let updated = try enablePairing(); relationship = updated; return updated
                }, updateContact: { name in
                    let updated = try updateContact(name); relationship = updated; return updated
                }).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { settings = false } } }
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            reload()
            while !Task.isCancelled { await sync(); try? await Task.sleep(for: .seconds(10)) }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled { reload(); try? await Task.sleep(for: .seconds(1)) }
        }
        .onChange(of: sessions.entries[relationship.id] != nil) { _, active in if !active { records.removeAll(); clear(); reload() } }
        .onChange(of: phase) { _, value in if value == .background { clear() }; if value == .active { sessions.prune() } }
        .onDisappear { clear() }
    }
    private var thread: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if ordered.isEmpty { Text("No messages yet. Send a private message to start.").font(.subheadline).foregroundStyle(.secondary).padding(24) }
                        ForEach(ordered) { record in bubble(record) }
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding()
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: records.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            if refreshing { Text("Syncing…").font(.caption2).foregroundStyle(.secondary) }
            Divider()
            HStack(alignment: .center, spacing: 10) {
                TextField("Message", text: $draft).focused($composing)
                    .submitLabel(.send).onSubmit { send() }
                    .padding(10).frame(maxWidth: .infinity)
                    .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 20))
                Button { send() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                    .buttonStyle(.plain).foregroundStyle(TetherTheme.electricBlue)
                    .fixedSize().layoutPriority(1)
                    .accessibilityLabel("Send message").disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.utf8.count > 256)
            }.padding(.horizontal).padding(.vertical, 8)
            if draft.utf8.count > 220 { Text("\(draft.utf8.count) / 256 bytes").font(.caption2).foregroundStyle(draft.utf8.count > 256 ? Color.red : Color.secondary) }
        }
    }
    private func bubble(_ record: NativeRecord) -> some View {
        let text = sessions.entries[relationship.id].flatMap { entry in
            unlocked ? (try? MessageEnvelope.openSession(record.link, relationship: relationship, root: entry.key)) : nil
        }
        return HStack {
            if record.outgoing { Spacer(minLength: 48) }
            VStack(alignment: record.outgoing ? .trailing : .leading, spacing: 4) {
                Text(text ?? "Unable to decrypt message")
                    .padding(12).foregroundStyle(record.outgoing ? Color.white : Color.primary)
                    .background(record.outgoing ? TetherTheme.electricBlue : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 17))
                Text(Date(timeIntervalSince1970: Double(record.event.created_at)).formatted(date: .abbreviated, time: .shortened) + (record.outgoing ? (record.accepted ? " · Sent" : " · Queued") : ""))
                    .font(.caption2).foregroundStyle(.secondary)
            }.contextMenu {
                if record.outgoing {
                    Button("Copy encrypted packet", systemImage: "doc.on.doc") { UIPasteboard.general.string = record.event.content }
                }
            }
            if !record.outgoing { Spacer(minLength: 48) }
        }
    }
    private func reload() {
        do { records = try NativeTransport.load(relationship) }
        catch { self.error = "Could not read encrypted message cache." }
    }
    private func sync() async {
        guard !refreshing, relationship.sharedSecret != nil else { return }
        refreshing = true; defer { refreshing = false }
        do { try await NativeTransport.sync(relationship); reload() }
        catch { if !Task.isCancelled { self.error = "Could not synchronize messages." } }
    }
    private func send() {
        guard draft.utf8.count <= 256 else { return }
        guard phase == .active, let key = sessions.key(relationship.id), !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            let link = try MessageEnvelope.sealSession(draft, relationship: relationship, root: key)
            try NativeTransport.enqueue(link, relationship)
            draft = ""; error = nil; reload()
            Task { await sync() }
        } catch { self.error = error.localizedDescription + " Your draft has been kept." }
    }
    private func unlock() async {
        guard canUnlock, !unlocking else { return }
        let token = UUID(); attempt = token; unlocking = true; error = nil
        let entered = answers; let auth = LAContext(); context = auth
        defer { if attempt == token { unlocking = false; context = nil; answers.removeAll() } }
        do {
            guard try await auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open this Tether for \(sessions.preference(relationship.id).label)"), attempt == token, phase == .active else { return }
            let key = try await MessageEnvelope.sessionKey(relationship: relationship, answers: entered)
            guard attempt == token, phase == .active else { return }
            guard MessageEnvelope.matchesVerifier(key, relationship: relationship) else { throw TetherError.incorrectAnswers }
            sessions.start(relationship.id, key: key)
            reload()
        } catch { if attempt == token { self.error = (error as? TetherError)?.localizedDescription ?? "Authentication failed. Try again." } }
    }
    private func clear() {
        attempt = UUID(); context?.invalidate(); context = nil; unlocking = false
        answers.removeAll(); draft = ""; composing = false; error = nil
    }
}

private struct RelationshipDetail: View {
    @EnvironmentObject private var sessions: RelationshipSessions
    @State var relationship: Relationship
    let enablePairing: () throws -> Relationship
    let updateContact: (String) throws -> Relationship
    @State private var error: String?
    @State private var showEditContact = false

    init(relationship: Relationship, enablePairing: @escaping () throws -> Relationship,
         updateContact: @escaping (String) throws -> Relationship) {
        _relationship = State(initialValue: relationship)
        self.enablePairing = enablePairing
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
                if relationship.sharedSecret != nil {
                    NavigationLink {
                        PairingExportView(relationship: relationship)
                    } label: { Label("Show pairing QR", systemImage: "qrcode") }
                } else {
                    Button("Set up pairing") {
                        do { relationship = try enablePairing() }
                        catch { self.error = "Could not prepare the pairing QR." }
                    }
                }
            }
            Section("Shared circles") {
                ForEach(relationship.circles) { Text($0.rawValue) }
            }
            Section("Shared questions") {
                ForEach(relationship.questions) { question in
                    VStack(alignment: .leading) {
                        Text(question.prompt)
                        Text(question.circle?.rawValue ?? "Private shared memory")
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
        NativeTransport.beginSession(id, root: key)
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
        if entries.removeValue(forKey: id) != nil { NativeTransport.endSession(id) }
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

private enum TetherError: LocalizedError {
    case invalid, duplicate, invalidMessage, authenticationFailed, incorrectAnswers, noPrekey

    var errorDescription: String? {
        switch self {
        case .noPrekey: return "Waiting for your partner’s encryption keys. Ask them to open Tether, then try again."
        case .invalid: return "The Tether setup or answers are invalid."
        case .duplicate: return "This Tether already exists."
        case .invalidMessage: return "This encrypted message is invalid."
        case .authenticationFailed: return "Could not decrypt this message. Check that you opened the matching Tether."
        case .incorrectAnswers: return "The answers do not match this Tether. Please try again."
        }
    }
}

enum MessageEnvelope {
    // Existing wire format and KDF labels must remain unchanged for compatibility.
    static let sessionPrefix = "tether://sms2/"

    static func relationshipID(_ link: String) -> UUID? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 512,
              let url = URL(string: trimmed),
              url.scheme == "tether", url.host == "sms2" else { return nil }
        guard url.query == nil, url.fragment == nil, url.user == nil, url.password == nil, url.port == nil else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2 else { return nil }
        return UUID(uuidString: String(parts[0]))
    }

    static func sessionKey(relationship: Relationship, answers: [UUID: String]) async throws -> SymmetricKey {
        let salt = Data(SHA256.hash(data: Data(("Tether SMS2 session " + relationship.id.uuidString.lowercased()).utf8)).prefix(16))
        guard let secret = relationship.sharedSecret, secret.count == 32,
              relationship.questions.count >= 3 else { throw TetherError.invalid }
        var components = [relationship.id.uuidString.lowercased()]
        for question in relationship.questions {
            guard let answer = answers[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                  !answer.isEmpty, !answer.contains(where: \.isWhitespace) else { throw TetherError.invalid }
            components.append(question.prompt)
            components.append(answer)
        }
        var password = secret
        password.append(try JSONEncoder().encode(components))
        let argon = try Argon2(params: Argon2Params(parallelism: 4, tagLength: 32,
                    memorySize: 65_536, iterations: 3, variant: .argon2id))
        let derived = try await argon.compute(password: password, salt: salt)
        guard derived.count == 32 else { throw TetherError.invalid }
        return SymmetricKey(data: derived)
    }

    private static let verifierContext = Data("Tether SMS2 credential check".utf8)

    static func verifier(_ key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: verifierContext, using: key))
    }

    static func matchesVerifier(_ key: SymmetricKey, relationship: Relationship) -> Bool {
        guard let verifier = relationship.sessionVerifier else { return true }
        guard verifier.count == 32 else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(verifier,
            authenticating: verifierContext, using: key)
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

private struct PairingExportView: View {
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
                            [["public.utf8-plain-text": data.base64EncodedString()]],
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
                    Button("Scan pairing QR") { showScanner = true }
                    TextField("Paste test setup", text: $encoded, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Load setup") {
                        if let data = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)) { load(data) }
                        else { error = "Invalid pairing setup." }
                    }
                }
                if let scanned {
                    Section("Questions") {
                        Text("Confirm these questions with your partner in person. Matching answers are checked during decryption.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(scanned.questions) { Text($0.prompt) }
                        Button("Save Tether") {
                            var copy = scanned
                            copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            do { try save(copy); dismiss() }
                            catch { self.error = "Unable to save. This Tether may already exist." }
                        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Create Tether from QR Code")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .sheet(isPresented: $showScanner) {
                QRScannerView { code in
                    showScanner = false
                    load(Data(code.utf8))
                }
            }
            .onChange(of: scenePhase) { _, phase in if phase == .background { encoded = ""; scanned = nil } }
        }
    }

    private func load(_ data: Data) {
        scanned = nil
        guard data.count <= 2000, let candidate = try? JSONDecoder().decode(Relationship.self, from: data),
              candidate.sharedSecret?.count == 32,
              candidate.sessionVerifier == nil || candidate.sessionVerifier?.count == 32,
              Set(candidate.circles.map(\.rawValue)).count >= 2,
              (3...12).contains(candidate.questions.count),
              Set(candidate.questions.map(\.id)).count == candidate.questions.count,
              candidate.questions.allSatisfy({ !$0.prompt.isEmpty && $0.prompt.utf8.count <= 120 }) else {
            error = "Invalid pairing setup."
            return
        }
        scanned = candidate
        encoded = ""
        error = nil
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

// MARK: - Native Nostr transport (ciphertext only)

private struct NativeEvent: Codable, Identifiable {
    let id: String
    let pubkey: String
    let created_at: Int
    let kind: Int
    let tags: [[String]]
    let content: String
    let sig: String
}
private struct NativePacket: Codable {
    let device: String
    let link: String
    let mac: String
}
private struct NativeRecord: Codable, Identifiable {
    var id: String { event.id }
    let event: NativeEvent
    let link: String
    let outgoing: Bool
    var accepted: Bool
}

@MainActor
private enum NativeTransport {
    static let relays = ["wss://relay.damus.io", "wss://nos.lol", "wss://relay.primal.net"]
    static var device: String {
        if let s = UserDefaults.standard.string(forKey: "nativeDeviceID") { return s }
        let s = UUID().uuidString; UserDefaults.standard.set(s, forKey: "nativeDeviceID"); return s
    }
    nonisolated static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
    static func mac(_ r: Relationship, _ text: String) -> String {
        guard let secret = r.sharedSecret else { return "" }
        return hex(Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: secret))))
    }
    static func mailbox(_ r: Relationship) -> String { mac(r, "tether/nostr/mailbox/v1") }
    static func file(_ r: Relationship) throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("NativeCiphertext")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var folder = dir; var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
        return dir.appendingPathComponent(r.id.uuidString + ".json")
    }
    // Session cache keys and ciphertext never reach persistent storage.
    private struct Cache { let key: SymmetricKey; var sealed: Data }
    private static var caches: [UUID: Cache] = [:]
    private static var active = Set<UUID>()
    private static var roots: [UUID: SymmetricKey] = [:]
    private static var migrated = Set<UUID>()
    // Only signed deletion requests and opaque digests survive local session end in RAM.
    private struct Cleanup { let relationship: UUID; let request: NativeEvent; let digest: String; var acknowledged = false; var ended = false }
    private static var cleanup: [String: Cleanup] = [:]
    private static var receipts: [UUID: [String: NativeEvent]] = [:]
    private static var sentReceipts = Set<String>()
    private static let retention = 86400
    private static func tombstoneKey(_ id: UUID) -> String { "tether.erased.v1." + id.uuidString }
    private static func digest(_ link: String) -> String { hex(Data(SHA256.hash(data: Data(link.utf8)))) }
    private static func seen(_ id: UUID) -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: tombstoneKey(id)) ?? []) }
    private static func remember(_ records: [NativeRecord], _ id: UUID) {
        var hashes = seen(id); hashes.formUnion(records.map { digest($0.link) })
        UserDefaults.standard.set(Array(hashes), forKey: tombstoneKey(id))
    }
    private static func migrate(_ r: Relationship) throws {
        guard !migrated.contains(r.id) else { return }
        let u = try file(r)
        if FileManager.default.fileExists(atPath: u.path) {
            let old = try JSONDecoder().decode([NativeRecord].self, from: Data(contentsOf: u))
            remember(old, r.id)
            try FileManager.default.removeItem(at: u)
        }
        migrated.insert(r.id)
    }
    private static func read(_ id: UUID) throws -> [NativeRecord] {
        guard let cache = caches[id] else { return [] }
        return try JSONDecoder().decode([NativeRecord].self, from: AES.GCM.open(AES.GCM.SealedBox(combined: cache.sealed), using: cache.key))
    }
    static func load(_ r: Relationship) throws -> [NativeRecord] { try migrate(r); return try read(r.id) }
    static func save(_ records: [NativeRecord], _ r: Relationship) throws {
        if active.contains(r.id) { remember(records, r.id) }
        let key = caches[r.id]?.key ?? SymmetricKey(size: .bits256)
        guard let sealed = try AES.GCM.seal(JSONEncoder().encode(records), using: key).combined else { throw TetherError.invalid }
        caches[r.id] = Cache(key: key, sealed: sealed)
    }
    static func beginSession(_ id: UUID, root: SymmetricKey) {
        roots[id] = root
        active.insert(id)
        if let records = try? read(id) { remember(records, id) }
    }
    static func endSession(_ id: UUID) {
        active.remove(id)
        roots.removeValue(forKey: id)
        for eventID in Array(cleanup.keys) where cleanup[eventID]?.relationship == id { cleanup[eventID]?.ended = true }
        if let records = try? read(id) { remember(records, id) }
        caches.removeValue(forKey: id)
    }
    static func remove(_ r: Relationship) { deleted.insert(r.id); endSession(r.id); if let u = try? file(r) { try? FileManager.default.removeItem(at: u) }; purgePrekeys(r) }
    static func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]), as: UTF8.self)
    }
    private static func publishRequest(_ event: NativeEvent) throws -> String {
        try json(["EVENT", JSONSerialization.jsonObject(with: JSONEncoder().encode(event))])
    }
    static func makeEvent(_ link: String, _ r: Relationship) throws -> NativeEvent {
        let packet = NativePacket(device: device, link: link, mac: mac(r, "packet/v1|" + device + "|" + link))
        let content = String(decoding: try JSONEncoder().encode(packet), as: UTF8.self)
        let secret = hex(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        let time = Int(Date().timeIntervalSince1970)
        let event = try signEvent(content, kind: 1, tags: [["t", mailbox(r)], ["expiration", String(time + retention)]], secret: secret, time: time)
        if link.hasPrefix("pq1:") {
            let deletion = try signEvent("", kind: 5, tags: [["e", event.id], ["k", "1"]], secret: secret, time: time)
            cleanup[event.id] = Cleanup(relationship: r.id, request: deletion, digest: digest(link))
        }
        return event
    }
    private static func signEvent(_ content: String, kind: Int, tags: [[String]], secret: String, time: Int) throws -> NativeEvent {
        guard let js = JSContext() else { throw TetherError.invalid }
        let hash: @convention(block) (String) -> String = { s in
            var bytes = [UInt8](); var i = s.startIndex
            while i < s.endIndex { let j = s.index(i, offsetBy: 2); guard let b = UInt8(s[i..<j], radix: 16) else { return "" }; bytes.append(b); i = j }
            return NativeTransport.hex(Data(SHA256.hash(data: Data(bytes))))
        }
        js.setObject(hash, forKeyedSubscript: "sha" as NSString)
        js.evaluateScript(nostrSigner)
        let aux = hex(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        guard let pub = js.objectForKeyedSubscript("pub")?.call(withArguments: [secret])?.toString(), pub.count == 64 else { throw TetherError.invalid }
        let serialized = try json([0, pub, time, kind, tags, content])
        let id = hex(Data(SHA256.hash(data: Data(serialized.utf8))))
        guard let sig = js.objectForKeyedSubscript("sign")?.call(withArguments: [secret, id, aux])?.toString(), sig.count == 128 else { throw TetherError.invalid }
        return NativeEvent(id: id, pubkey: pub, created_at: time, kind: kind, tags: tags, content: content, sig: sig)
    }
    static func exchange(_ relay: String, request: String, publishing: String? = nil) async -> ([NativeEvent], Bool) {
        guard let url = URL(string: relay) else { return ([], false) }
        let socket = URLSession.shared.webSocketTask(with: url); socket.maximumMessageSize = 65536; socket.resume()
        let timeout = Task { try? await Task.sleep(for: .seconds(8)); socket.cancel(with: .goingAway, reason: nil) }
        defer { timeout.cancel(); socket.cancel(with: .goingAway, reason: nil) }
        var events: [NativeEvent] = []
        do {
            try await socket.send(.string(request))
            while events.count < 500 {
                let response = try await socket.receive()
                guard case .string(let s) = response, let a = try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [Any], let type = a.first as? String else { continue }
                if type == "OK", a.count >= 3, a[1] as? String == publishing { return (events, a[2] as? Bool == true) }
                if type == "EOSE" || type == "CLOSED" { break }
                if type == "EVENT", a.count == 3, let d = try? JSONSerialization.data(withJSONObject: a[2]), let e = try? JSONDecoder().decode(NativeEvent.self, from: d) { events.append(e) }
            }
        } catch { }
        return (events, false)
    }
    static func enqueue(_ link: String, _ r: Relationship) throws {
        guard active.contains(r.id) else { throw TetherError.invalid }
        var records = try load(r); let event = try makeEvent(try hybridSeal(link, r), r)
        records.append(NativeRecord(event: event, link: link, outgoing: true, accepted: false)); try save(records, r)
    }
    static var syncing = Set<UUID>()
    static var deleted = Set<UUID>()
    static func sync(_ r: Relationship) async throws {
        guard !Task.isCancelled, !deleted.contains(r.id), r.sharedSecret?.count == 32, syncing.insert(r.id).inserted else { return }
        defer { syncing.remove(r.id) }
        for record in try load(r).filter({ $0.outgoing && !$0.accepted }) {
            guard active.contains(r.id), try load(r).contains(where: { $0.id == record.id }) else { continue }
            var accepted = record.accepted
            if !accepted {
                let request = try publishRequest(record.event)
                for relay in relays {
                    guard active.contains(r.id), try load(r).contains(where: { $0.id == record.id }) else { break }
                    let (_, ok) = await exchange(relay, request: request, publishing: record.id); accepted = accepted || ok
                }
            }
            guard !Task.isCancelled, !deleted.contains(r.id) else { return }
            var latest = try load(r)
            if let i = latest.firstIndex(where: { $0.id == record.id }) { latest[i].accepted = accepted; try save(latest, r) }
        }
        let request = try json(["REQ", "tether", ["kinds": [1], "#t": [mailbox(r)], "limit": 500] as [String: Any]])
        for relay in relays {
            let (events, _) = await exchange(relay, request: request)
            guard !Task.isCancelled, !deleted.contains(r.id) else { return }
            var latest = try load(r); var ids = Set(latest.map(\.id)); var links = Set(latest.map(\.link))
            for e in events {
                guard e.created_at >= Int(Date().timeIntervalSince1970) - retention, e.created_at <= Int(Date().timeIntervalSince1970) + 300, e.kind == 1, e.tags.contains(["t", mailbox(r)]), e.content.utf8.count < 12000,
                      let p = try? JSONDecoder().decode(NativePacket.self, from: Data(e.content.utf8)), p.device != device,
                      p.mac == mac(r, "packet/v1|" + p.device + "|" + p.link)
                      else { continue }
                if p.link.hasPrefix("receipt:") {
                    let hash = String(p.link.dropFirst(8))
                    for id in Array(cleanup.keys) where cleanup[id]?.relationship == r.id && cleanup[id]?.digest == hash { cleanup[id]?.acknowledged = true }
                    continue
                }
                if p.link.hasPrefix("prekey1:") { acceptPrekey(p, r); continue }
                guard active.contains(r.id), !ids.contains(e.id), p.link.hasPrefix("pq1:"),
                      let inner = try? hybridOpen(p.link, r), !seen(r.id).contains(digest(inner)), !links.contains(inner) else { continue }
                ids.insert(e.id); links.insert(inner); latest.append(NativeRecord(event: e, link: inner, outgoing: false, accepted: true))
            }
            try save(latest, r)
            // Acknowledge only messages adopted by an authenticated session, not volatile locked inboxes.
            if active.contains(r.id) {
                for record in latest where !record.outgoing {
                    let hash = digest((try JSONDecoder().decode(NativePacket.self, from: Data(record.event.content.utf8))).link)
                    if !sentReceipts.contains(hash), receipts[r.id]?[hash] == nil { receipts[r.id, default: [:]][hash] = try makeEvent("receipt:" + hash, r) }
                }
            }
        }
        try await publishPrekeys(r)
        for event in Array(receipts[r.id, default: [:]].values) {
            let request = try publishRequest(event)
            var accepted = false
            for relay in relays { let (_, ok) = await exchange(relay, request: request, publishing: event.id); accepted = accepted || ok }
            if accepted { let hash = String((try JSONDecoder().decode(NativePacket.self, from: Data(event.content.utf8))).link.dropFirst(8)); sentReceipts.insert(hash); receipts[r.id]?.removeValue(forKey: hash) }
        }
        for (id, item) in Array(cleanup) where item.relationship == r.id {
            if item.request.created_at + retention < Int(Date().timeIntervalSince1970) { cleanup.removeValue(forKey: id); continue }
            guard item.ended && item.acknowledged else { continue }
            let request = try publishRequest(item.request)
            var all = true
            for relay in relays { let (_, ok) = await exchange(relay, request: request, publishing: item.request.id); all = all && ok }
            if all { cleanup.removeValue(forKey: id) }
        }
    }

    // One-use recipient prekeys are stored on this device only, never backed up.
    private struct PQPublic: Codable {
        let id: String; let device: String; let expiry: Int; let kem: Data; let dh: Data
    }
    private struct PQPrivate: Codable { let pub: PQPublic; let seed: Data; let dh: Data }
    private struct PQWire: Codable { let id: String; let recipient: String; let sender: String; let kem: Data; let dh: Data; let box: Data }
    private static var peers: [UUID: [String: PQPublic]] = [:]
    private static var advertised: [String: NativeEvent] = [:]
    private static var publishedAt: [UUID: Date] = [:]
    private static func pqQuery(_ r: Relationship) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.tether.pq.prekeys.v1", kSecAttrAccount as String: r.id.uuidString]
    }
    private static func privateKeys(_ r: Relationship) throws -> [PQPrivate] {
        var q = pqQuery(r); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else { throw TetherError.invalid }
        return try JSONDecoder().decode([PQPrivate].self, from: data)
    }
    private static func storeKeys(_ keys: [PQPrivate], _ r: Relationship) throws {
        let q = pqQuery(r); let data = try JSONEncoder().encode(keys)
        var status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound { var item = q; item[kSecValueData as String] = data; item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; status = SecItemAdd(item as CFDictionary, nil) }
        guard status == errSecSuccess else { throw TetherError.invalid }
    }
    private static func purgePrekeys(_ r: Relationship) { SecItemDelete(pqQuery(r) as CFDictionary); peers.removeValue(forKey: r.id) }
    private static func usedKey(_ r: Relationship) -> String { "tether.pq.used." + r.id.uuidString }
    private static func used(_ r: Relationship) -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: usedKey(r)) ?? []) }
    private static func acceptPrekey(_ packet: NativePacket, _ r: Relationship) {
        guard let data = Data(base64Encoded: String(packet.link.dropFirst(8))), let pub = try? JSONDecoder().decode(PQPublic.self, from: data), pub.device == packet.device, UUID(uuidString: pub.id) != nil, pub.kem.count == 1568, pub.dh.count == 32, pub.expiry > Int(Date().timeIntervalSince1970), pub.expiry <= Int(Date().timeIntervalSince1970) + 86400, !used(r).contains(pub.id) else { return }
        peers[r.id, default: [:]][pub.id] = pub
    }
    private static func publishPrekeys(_ r: Relationship) async throws {
        let now = Int(Date().timeIntervalSince1970)
        if publishedAt[r.id].map({ Date().timeIntervalSince($0) < 120 }) == true { return }
        var keys = try privateKeys(r).filter { $0.pub.expiry > now }
        while keys.count < 4 {
            let kem = try MLKEM1024.PrivateKey(); let dh = Curve25519.KeyAgreement.PrivateKey()
            let pub = PQPublic(id: UUID().uuidString, device: device, expiry: now + 86400, kem: kem.publicKey.rawRepresentation, dh: dh.publicKey.rawRepresentation)
            keys.append(PQPrivate(pub: pub, seed: kem.seedRepresentation, dh: dh.rawRepresentation))
        }
        try storeKeys(keys, r)
        var any = false
        for item in keys {
            guard !Task.isCancelled, !deleted.contains(r.id) else { return }
            let event: NativeEvent
            if let old = advertised[item.pub.id] { event = old } else {
                event = try makeEvent("prekey1:" + JSONEncoder().encode(item.pub).base64EncodedString(), r); advertised[item.pub.id] = event
            }
            let req = try publishRequest(event)
            for relay in relays { let (_, ok) = await exchange(relay, request: req, publishing: event.id); any = any || ok }
        }
        if any { publishedAt[r.id] = Date() }
    }
    private static func hybridAAD(_ r: Relationship, _ pub: PQPublic, _ sender: String, _ kem: Data, _ dh: Data) -> Data {
        Data(("tether/pq1|" + r.id.uuidString + "|" + pub.id + "|" + pub.device + "|" + sender + "|" + pub.kem.base64EncodedString() + "|" + pub.dh.base64EncodedString() + "|" + kem.base64EncodedString() + "|" + dh.base64EncodedString()).utf8)
    }
    private static func hybridKey(_ r: Relationship, _ pq: SymmetricKey, _ dh: SharedSecret, _ aad: Data) throws -> SymmetricKey {
        guard let secret = r.sharedSecret, secret.count == 32 else { throw TetherError.invalid }
        let material = pq.withUnsafeBytes { Data($0) } + dh.withUnsafeBytes { Data($0) }
        return HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: material), salt: secret, info: aad, outputByteCount: 32)
    }
    private static func hybridSeal(_ link: String, _ r: Relationship) throws -> String {
        guard let pub = peers[r.id]?.values.filter({ $0.expiry > Int(Date().timeIntervalSince1970) && !used(r).contains($0.id) }).sorted(by: { $0.id < $1.id }).first else { throw TetherError.noPrekey }
        let encapsulation = try MLKEM1024.PublicKey(rawRepresentation: pub.kem).encapsulate()
        let dh = Curve25519.KeyAgreement.PrivateKey(); let publicDH = dh.publicKey.rawRepresentation
        let shared = try dh.sharedSecretFromKeyAgreement(with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: pub.dh))
        let aad = hybridAAD(r, pub, device, encapsulation.encapsulated, publicDH)
        let key = try hybridKey(r, encapsulation.sharedSecret, shared, aad)
        guard let box = try AES.GCM.seal(Data(link.utf8), using: key, authenticating: aad).combined else { throw TetherError.invalid }
        let wire = PQWire(id: pub.id, recipient: pub.device, sender: device, kem: encapsulation.encapsulated, dh: publicDH, box: box)
        var consumed = used(r); consumed.insert(pub.id); UserDefaults.standard.set(Array(consumed), forKey: usedKey(r)); peers[r.id]?.removeValue(forKey: pub.id)
        return "pq1:" + (try JSONEncoder().encode(wire)).base64EncodedString()
    }
    private static func hybridOpen(_ link: String, _ r: Relationship) throws -> String {
        guard let data = Data(base64Encoded: String(link.dropFirst(4))), let wire = try? JSONDecoder().decode(PQWire.self, from: data), wire.recipient == device, wire.kem.count == 1568, wire.dh.count == 32, wire.box.count <= 600 else { throw TetherError.invalid }
        var keys = try privateKeys(r)
        guard let i = keys.firstIndex(where: { $0.pub.id == wire.id && $0.pub.expiry > Int(Date().timeIntervalSince1970) }) else { throw TetherError.invalid }
        let item = keys[i]; let kem = try MLKEM1024.PrivateKey(
            seedRepresentation: item.seed,
            publicKey: nil
        )
        let dh = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: item.dh)
        let aad = hybridAAD(r, item.pub, wire.sender, wire.kem, wire.dh)
        let shared = try dh.sharedSecretFromKeyAgreement(with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: wire.dh))
        let key = try hybridKey(r, kem.decapsulate(wire.kem), shared, aad)
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: wire.box), using: key, authenticating: aad)
        guard let inner = String(data: plain, encoding: .utf8) else { throw TetherError.invalid }
        guard let root = roots[r.id] else { throw TetherError.invalid }
        _ = try MessageEnvelope.openSession(inner, relationship: r, root: root)
        keys.remove(at: i); try storeKeys(keys, r); advertised.removeValue(forKey: item.pub.id); publishedAt.removeValue(forKey: r.id)
        return inner
    }

    // Prototype BIP340 signer. No private key leaves this process. Not audited or constant-time.
    static let nostrSigner = """
    const P=0xfffffffffffffffffffffffffffffffffffffffffffffffffffffffefffffc2fn,N=0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141n;
    const G=[0x79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798n,0x483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8n];
    const mod=(x,m=P)=>(x%m+m)%m, h=x=>x.toString(16).padStart(64,'0'), b=x=>BigInt('0x'+x);
    function pow(a,n){let r=1n;while(n){if(n&1n)r=mod(r*a);a=mod(a*a);n>>=1n}return r}
    function add(a,c){if(!a)return c;if(!c)return a;if(a[0]===c[0]&&mod(a[1]+c[1])===0n)return null;let s=a[0]===c[0]?mod(3n*a[0]*a[0]*pow(mod(2n*a[1]),P-2n)):mod((c[1]-a[1])*pow(mod(c[0]-a[0]),P-2n));let x=mod(s*s-a[0]-c[0]);return [x,mod(s*(a[0]-x)-a[1])]}
    function mul(k){let a=null,c=G;while(k){if(k&1n)a=add(a,c);c=add(c,c);k>>=1n}return a}
    function tag(t,x){let a=sha(Array.from(t).map(c=>c.charCodeAt(0).toString(16).padStart(2,'0')).join(''));return sha(a+a+x)}
    function pub(s){let d=b(s);if(d===0n||d>=N)throw Error('key');return h(mul(d)[0])}
    function sign(s,m,a){let d=b(s),p=mul(d);if(p[1]&1n)d=N-d;let t=h(d^b(tag('BIP0340/aux',a))),k=mod(b(tag('BIP0340/nonce',t+h(p[0])+m)),N);if(!k)throw Error('nonce');let r=mul(k);if(r[1]&1n)k=N-k;let e=mod(b(tag('BIP0340/challenge',h(r[0])+h(p[0])+m)),N);return h(r[0])+h(mod(k+e*d,N))}
    """
}
