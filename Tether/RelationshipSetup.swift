import SwiftUI
import Foundation

private struct AnswerProgress: View {
    let report: AnswerPolicy.Report

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(report.strong ? "Strong" : "Weak", systemImage: report.strong ? "checkmark.shield.fill" : "shield")
                    .foregroundStyle(report.strong ? Color.green : Color.orange)
                Spacer()
                Text("\(report.total) / \(AnswerPolicy.threshold) estimated bits").monospacedDigit()
            }.font(.subheadline.bold())
            ProgressView(value: Double(min(report.total, AnswerPolicy.threshold)), total: Double(AnswerPolicy.threshold))
                .tint(report.strong ? Color.green : TetherTheme.electricBlue)
            if report.independent {
                Label("No outside circle marked on every answer", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if report.rows.contains(where: { $0.bits > 0 }) && report.remaining != Audience.outside {
                Text("Choose a memory unknown to \(Audience.labels(report.remaining)).")
            } else {
                Text("Each outside circle must miss at least one answer.")
            }
        }.font(.footnote).accessibilityElement(children: .combine)
    }
}

private struct AnswerEditor: View {
    @Binding var draft: QuestionDraft
    let contribution: AnswerPolicy.Contribution

    var body: some View {
        Group {
            TextField("Shared question", text: $draft.prompt, axis: .vertical)
            if AnswerPolicy.trim(draft.prompt).utf8.count > 120 {
                Text("Shorten this question to 120 bytes.").font(.caption).foregroundStyle(.red)
            }
            TextField("Your answer", text: $draft.answer)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .privacySensitive()
            if !draft.answer.isEmpty && !draft.hasAnswer {
                Text("Enter a nonblank answer of up to 128 bytes.").foregroundStyle(.red).font(.caption)
            }
            if let reason = contribution.reason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
            Text("Who else might know this answer?").font(.subheadline.bold())
            Text("Include people on either side. Select all that apply.").font(.caption).foregroundStyle(.secondary)
            ForEach(Audience.allCases) { option in
                let selected = draft.audience & option.rawValue != 0
                let disabled = draft.audience == Audience.privatePair.rawValue && option != .privatePair
                Button {
                    draft.audience = option.toggled(in: draft.audience)
                } label: {
                    HStack {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? TetherTheme.electricBlue : Color.secondary)
                        Text(option.label).foregroundStyle(Color.primary)
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .disabled(disabled).opacity(disabled ? 0.35 : 1)
                    .accessibilityValue(selected ? "Selected" : "Not selected")
            }
        }
    }
}

struct RelationshipSetup: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var name = ""
    @State private var drafts = [QuestionDraft()]
    @State private var expanded: UUID?
    @State private var error: String?
    @State private var preparing = false
    @State private var operation = UUID()
    @State private var saved: Relationship?
    var save: (Relationship) throws -> Void

    private var report: AnswerPolicy.Report {
        let answers = Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0.answer) })
        return AnswerPolicy.evaluate(drafts.map(\.question), answers: answers)
    }
    private var ready: Bool {
        !AnswerPolicy.trim(name).isEmpty && report.allowed
    }
    private var guidance: String {
        if AnswerPolicy.trim(name).isEmpty { return "Enter your partner’s name." }
        for (index, d) in drafts.enumerated() {
            let n = index + 1
            if !AnswerPolicy.validPrompt(d.prompt) { return "Enter question \(n) in 120 bytes or fewer." }
            if drafts.prefix(index).contains(where: { AnswerPolicy.normalize($0.prompt) == AnswerPolicy.normalize(d.prompt) }) {
                return "Question \(n) repeats a previous question."
            }
            if !d.hasAnswer { return "Enter answer \(n). Capitalization doesn’t matter." }
            if !Audience.valid(d.audience) { return "Mark who could know answer \(n)." }
        }
        if !report.strong {
            let missing = AnswerPolicy.threshold - report.total
            return "Add another Q&A. You need \(missing) more estimated \(missing == 1 ? "bit" : "bits")."
        }
        if !report.independent { return "Add another Q&A that excludes \(Audience.labels(report.remaining))." }
        return "Ready to pair in person. Your QR will contain the device key. Keep it private."
    }

    var body: some View {
        NavigationStack {
            if let saved {
                PairingExportView(relationship: saved)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            } else {
                editor
                    .navigationTitle("Create Tether").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { clear(); dismiss() }
                    } }
                    .onAppear { expanded = drafts.first?.id }
                    .onChange(of: scenePhase) { _, phase in if phase == .background { clear() } }
                    .onDisappear { clear() }
            }
        }
    }

    private var editor: some View {
        let summary = report
        return ScrollViewReader { proxy in
            Form {
                Section("Your partner") {
                    TextField("Name or nickname", text: $name).textContentType(.name)
                    Text("Choose memories you both recall. Answers ignore case. Estimated bits measure character patterns and can overstate how private a memory is.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach($drafts) { $draft in
                    if let index = drafts.firstIndex(where: { $0.id == draft.id }), index < summary.rows.count {
                        question($draft, number: index + 1, credit: summary.rows[index])
                            .id(draft.id)
                    }
                }
                Section {
                    Button {
                        let next = QuestionDraft()
                        drafts.append(next)
                        expanded = next.id
                        error = nil
                    } label: { Label("Add another Q&A", systemImage: "plus.circle.fill") }
                    Text(guidance).font(.footnote).foregroundStyle(.secondary)
                    if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                    Button { Task { await finish() } } label: {
                        HStack {
                            Spacer()
                            if preparing { ProgressView() } else { Text("Save and pair devices").bold() }
                            Spacer()
                        }
                    }.buttonStyle(.borderedProminent).disabled(!ready || preparing)
                }
            }
            .disabled(preparing)
            .onChange(of: drafts.count) { old, new in
                if new > old, let id = drafts.last?.id {
                    withAnimation { proxy.scrollTo(id, anchor: .top) }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                AnswerProgress(report: summary).padding(.horizontal, 20).padding(.vertical, 12)
                    .background(.regularMaterial)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden).tetherScreenBackground()
        }
    }

    private func question(_ binding: Binding<QuestionDraft>, number: Int,
                          credit: AnswerPolicy.Contribution) -> some View {
        let item = binding.wrappedValue
        let id = item.id
        return Section {
            DisclosureGroup(isExpanded: Binding(get: { expanded == id }, set: { expanded = $0 ? id : nil })) {
                AnswerEditor(draft: binding, contribution: credit)
                if drafts.count > 1 {
                    Button("Remove Q&A", role: .destructive) {
                        drafts.removeAll { $0.id == id }
                        expanded = drafts.last?.id
                        error = nil
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Question \(number)").font(.headline)
                        Spacer()
                        Text("+\(credit.bits, specifier: "%.1f") bits").monospacedDigit().font(.subheadline.bold())
                            .foregroundStyle(TetherTheme.electricBlue)
                    }
                    if expanded != id {
                        Text(item.prompt).lineLimit(2)
                        Text(item.hasAnswer && item.audience != 0 ? Audience.labels(item.audience) : "Incomplete")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
    private func clear() {
        operation = UUID()
        preparing = false
        for i in drafts.indices { drafts[i].clearAnswers() }
    }
    private func finish() async {
        guard ready, !preparing else { return }
        let token = UUID()
        operation = token
        preparing = true
        error = nil
        defer { if operation == token { preparing = false } }
        do {
            let r = try await Relationship.enroll(name: name, drafts: drafts)
            guard token == operation, scenePhase == .active else { return }
            try save(r)
            clear()
            saved = r
        } catch { if token == operation { self.error = error.localizedDescription } }
    }
}
