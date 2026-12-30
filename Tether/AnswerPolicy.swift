import Foundation

// Raw values are stable wire bits. The private option excludes all outside groups.
enum Audience: Int, CaseIterable, Identifiable, Sendable {
    case friends = 1, family = 2, coworkers = 4, followers = 8, partners = 16, privatePair = 32
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .friends: "Friends"
        case .family: "Family"
        case .coworkers: "Coworkers"
        case .followers: "Social Followers"
        case .partners: "Significant Others"
        case .privatePair: "Tether Partner Only"
        }
    }
    static let outside = 31
    static func valid(_ mask: Int) -> Bool { (1...outside).contains(mask) || mask == privatePair.rawValue }
    static func labels(_ mask: Int) -> String {
        allCases.filter { mask & $0.rawValue != 0 }.map(\.label).joined(separator: ", ")
    }
    func toggled(in mask: Int) -> Int {
        if self == .privatePair { return mask == rawValue ? 0 : rawValue }
        guard mask != Self.privatePair.rawValue else { return mask }
        return mask ^ rawValue
    }
}

struct QuestionDraft: Identifiable {
    var id = UUID()
    var prompt = ""
    var answer = ""
    var audience = 0

    var question: MemoryQuestion {
        MemoryQuestion(id: id, prompt: AnswerPolicy.trim(prompt), audience: audience)
    }
    var hasAnswer: Bool { AnswerPolicy.validAnswer(answer) }
    mutating func clearAnswers() { answer = "" }
}

enum AnswerPolicy {
    static let threshold = 80
    static func trim(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    static func normalize(_ value: String) -> String {
        trim(value).uppercased().precomposedStringWithCanonicalMapping
    }
    // Validates an answer string: must be non-empty and no longer than 128 UTF-8 bytes.
    // Answers can now include spaces and multiple words.
    static func validAnswer(_ value: String) -> Bool {
        let v = normalize(value)
        return !v.isEmpty && v.utf8.count <= 128
    }
    static func validPrompt(_ prompt: String) -> Bool {
        let p = trim(prompt)
        return !p.isEmpty && p.utf8.count <= 120
    }
    static func validQuestions(_ questions: [MemoryQuestion]) -> Bool {
        !questions.isEmpty && Set(questions.map(\.id)).count == questions.count &&
        Set(questions.map { normalize($0.prompt) }).count == questions.count &&
        questions.allSatisfy { validPrompt($0.prompt) && Audience.valid($0.audience ?? 0) } &&
        questions.reduce(Audience.outside) { $0 & ($1.audience ?? 0) } == 0
    }

    struct Contribution {
        let bits: Double
        let reason: String?
    }
    struct Report {
        let rows: [Contribution]
        let remaining: Int
        let complete: Bool
        var total: Int { Int(floor(rows.reduce(0.0) { $0 + $1.bits } + 1e-9)) }
        var strong: Bool { total >= AnswerPolicy.threshold }
        var independent: Bool { remaining == 0 }
        var allowed: Bool { complete && strong && independent }
    }

    // Estimate only. Frequencies describe text, not the distribution of human memories.
    // Keep scoring independent from the bytes used for key derivation.
    private static let common: Set<String> = [
        "PASSWORD","PASSCODE","P@SSWORD","LETMEIN","ILOVEYOU","WELCOME","ADMIN",
        "CHANGEME","SECRET","TETHER","QWERTY","QWERTYUIOP","ASDFGHJKL","MONKEY",
        "FOOTBALL","BASEBALL","DRAGON","SUNSHINE","PRINCESS","TRUSTNOONE"
    ]
    private static let runs = ["ABCDEFGHIJKLMNOPQRSTUVWXYZ", "01234567890",
                               "QWERTYUIOPASDFGHJKLZXCVBNM", "1QAZ2WSX3EDC4RFV"]
    private static func score(_ answer: String, prompt: String, seen: inout Set<String>) -> Contribution {
        guard validAnswer(answer) else { return Contribution(bits: 0, reason: nil) }
        let original = normalize(answer)
        var value = original
        var reason: String?
        // Strip easy suffixes from words, then collapse periodic strings to one unit.
        if value.contains(where: \.isLetter) {
            while let last = value.last, last.isNumber || last.isPunctuation || last.isSymbol {
                value.removeLast()
                reason = "Common suffix discounted"
            }
        }
        let chars = Array(value)
        if chars.count >= 2 {
            for width in 1...(chars.count / 2) where chars.count.isMultiple(of: width) {
                let part = String(chars.prefix(width))
                if String(repeating: part, count: chars.count / width) == value {
                    value = part
                    reason = "Repeated block counted once"
                    break
                }
            }
        }
        let signature = value.filter { $0.isLetter || $0.isNumber }
        let token = signature.isEmpty ? value : signature
        guard !common.contains(token), !common.contains(value),
              !runs.contains(where: { $0.contains(token) || $0.contains(String(token.reversed())) }) else {
            return Contribution(bits: 0, reason: "Common answer or sequence")
        }
        if token.count >= 3 && normalize(prompt).filter({ $0.isNumber || $0.isLetter }).contains(token) {
            return Contribution(bits: 0, reason: "Answer appears in the question")
        }
        guard seen.insert(token).inserted else { return Contribution(bits: 0, reason: "Repeated answer") }
        let points = Array(value.unicodeScalars)
        let counts = Dictionary(grouping: points, by: { $0 }).values.map(\.count).sorted()
        let n = Double(points.count)
        let information = counts.reduce(0.0) { sum, count in
            sum + Double(count) * log2(n / Double(count))
        }
        let bits = information
        return Contribution(bits: bits, reason: bits == 0 ? "No variation" : reason)
    }

    static func evaluate(_ questions: [MemoryQuestion], answers: [UUID: String]) -> Report {
        var seen = Set<String>()
        var remaining = Audience.outside
        var complete = !questions.isEmpty
        var prompts = Set<String>()
        var rows: [Contribution] = []
        for q in questions {
            let mask = q.audience ?? 0
            let answer = answers[q.id] ?? ""
            let unique = prompts.insert(normalize(q.prompt)).inserted
            if !validPrompt(q.prompt) || !unique || !validAnswer(answer) || !Audience.valid(mask) { complete = false }
            let row = unique || trim(q.prompt).isEmpty
                ? score(answer, prompt: q.prompt, seen: &seen)
                : Contribution(bits: 0, reason: "Repeated question")
            rows.append(row)
            // An empty selection or a zero-credit answer cannot eliminate a circle.
            if row.bits > 0 && Audience.valid(mask) && validPrompt(q.prompt) { remaining &= mask }
        }
        return Report(rows: rows, remaining: remaining,
                      complete: complete && Set(questions.map(\.id)).count == questions.count)
    }
}
