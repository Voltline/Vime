import Foundation
@_spi(M8Survey) @testable import VimeCore

@main struct M8Replay {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let user = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: false)
        let model = try ChineseLanguageModel(bundle: Bundle(url: root)!)
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        _ = try model.scores(context: "", candidates: ["早餐", "出门"])
        JapaneseCandidateWorker.modelQueue.sync { storage.useChinese(model) }
        let engine = RimeEngine(data: root.appendingPathComponent("RimeData.bundle"), userDirectory: user,
                                resetRequests: KeyboardLearningResetRequests(defaults: UserDefaults(suiteName: UUID().uuidString)!), permitsLearning: true)
        defer { RimeEngine.closeUserDictionaries() }
        let input = ChineseInputSession(engine: engine)
        input.leftContextProvider = { "" }
        input.setChineseLanguageModel(true)
        func settle() async throws {
            for _ in 0..<1000 {
                if input.candidatesAreCurrent { return }
                try await Task.sleep(for: .milliseconds(2))
            }
            throw NSError(domain: "SessionTimeout", code: 1)
        }
        while let row = readLine() {
            let parts = row.split(separator: " ")
            let keys = String(parts[1])
            let goal = String(parts[2])
            input.reset(preservingContext: false)
            try await settle()
            for key in keys {
                _ = input.type(String(key))
                try await Task.sleep(for: .milliseconds(12))
            }
            try await settle()
            // Require the same menu at both samples. No UI or simulated selection.
            try await Task.sleep(for: .milliseconds(50))
            var token = input.stripPresentations.first?.selectionToken
            var changes = 0
            while changes < 4 {
                try await Task.sleep(for: .milliseconds(300))
                let latest = input.stripPresentations.first?.selectionToken
                if token == latest { break }
                token = latest
                changes += 1
            }
            guard changes < 4, input.raw == keys, let token,
                  case .list(_, let items) = input.shadowMenu(for: token) else {
                print(parts[0], "unstable")
                continue
            }
            let m = M8MenuBreakdown(items, visible: Array(items.indices.prefix(3)))
            let full = M8MenuBreakdown(items, visible: Array(items.indices))
            let hit = items.indices.contains { i in
                (1...2).contains(i) && items[i].coversInput && items[i].text == goal &&
                [.edit, .sentence].contains(items[i].rule)
            }
            print(parts[0], m.reason.rawValue, m.hasRimeFlag ? 1 : 0,
                  m.uniqueKnownBackInMultiple ? 1 : 0, m.extraSuggestionsOffscreen ? 1 : 0,
                  m.couldSkipToLiteral ? 1 : 0, full.couldSkipToLiteral ? 1 : 0,
                  hit ? 1 : 0, changes)
            fflush(stdout)
        }
        input.reset(preservingContext:false)
        JapaneseCandidateWorker.modelQueue.sync { storage.release() }
    }
}
