import Foundation
@testable import VimeCore

struct Example: Decodable {
    let id: String
    let layout: String
    let actions: [String]
}

struct Frame: Encodable {
    let action: String
    let preedit: String
    let candidates: [String]
    let edits: [String]
    let syllables: [String]
}

@main struct LegacyProbe {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let cases = try JSONDecoder().decode([Example].self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        var output: [String: [Frame]] = [:]
        for sample in cases {
            let session: any KeyboardInputSession
            if let layout = ChineseKeyboardLayout(rawValue: sample.layout) {
                guard let data = RimeEngine.bundledData else { fatalError("RimeData.bundle missing") }
                let chinese = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: home,
                                                                      permitsLearning: false))
                chinese.setChineseLayout(layout)
                chinese.setChineseLanguageModel(false)
                session = chinese
            } else if sample.layout == "korean" {
                session = KoreanInputSession(learning: KoreanPersonalLearningStore(directory: nil), permitsLearning: false)
            } else {
                precondition(["kana", "romaji", "english"].contains(sample.layout))
                session = KeyboardSession(permitsLearning: false)
                if sample.layout == "english" { _ = session.activateEnglish() }
            }
            session.updateIntelligence(ranking: .engine, suggestionsEnabled: false)
            session.setLiveConversion(false)
            session.leftContextProvider = { "" }
            var frames: [Frame] = []
            var writes: [KeyboardEdit] = []
            session.onCommittedEdits = { writes += $0.edits }
            session.prepareForInput()
            for key in sample.actions {
                writes.removeAll()
                switch key {
                case ":back": writes += session.backspace()
                case ":confirm": writes += session.confirmAll()
                case ":reset": session.reset(preservingContext: false)
                default:
                    if key.hasPrefix(":syllable=") {
                        writes += session.chooseLeadingSyllable(String(key.dropFirst(10)))
                    } else if key.hasPrefix(":pick=") {
                        let index = Int(key.dropFirst(6))!
                        guard let token = session.stripPresentations.dropFirst(index).first?.selectionToken
                            else { fatalError("Missing pick in \(sample.id)") }
                        writes += session.chooseCandidate(token)
                    } else {
                        precondition(!key.hasPrefix(":"))
                        writes += session.type(key)
                    }
                }
                let end = Date().addingTimeInterval(3)
                while !session.candidatesAreCurrent {
                    precondition(Date() < end, "Candidate timeout: \(sample.id)")
                    try await Task.sleep(nanoseconds: 1_000_000)
                }
                let edits = writes.map { edit in
                    switch edit {
                    case .insert(let text): return text
                    case .deleteBackward: return ":delete"
                    case .returnKey: return ":return"
                    default: fatalError("Unexpected edit: \(edit)")
                    }
                }
                if !writes.isEmpty { session.didApplyEdits(writes) }
                frames.append(Frame(action: key, preedit: session.markedText?.text ?? "",
                                    candidates: session.stripPresentations.prefix(5).map(\.text),
                                    edits: edits, syllables: session.leadingSyllables))
            }
            session.onCommittedEdits = nil
            session.reset(preservingContext: false)
            output[sample.id] = frames
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(output).write(to: URL(fileURLWithPath: args[2]))
    }
}
