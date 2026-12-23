import Foundation
@testable import VimeCore

/// Next-token log probabilities after each word, for build_table.py: VimeML's
/// distribution over the first 1024 ordinary tokens after "<bos> word".
/// Usage: extract <Resources dir> <words.txt> <out.f32>
@main struct Extract {
    static func main() throws {
        let args = CommandLine.arguments
        let model = try ChineseLanguageModel(bundle: Bundle(path: args[1])!)
        let words = try String(contentsOfFile: args[2], encoding: .utf8).split(separator: "\n").map(String.init)
        let probe = (7..<Int32(7 + VimeKVBatchLanguageModel.maximumAllowed)).filter {
            !ChineseLanguageModel.reservedTokens.contains($0)
        }
        var out = Data()
        for word in words {
            let ids = [ChinesePrefixScoring.bos] + (try model.tokenizer.encode(word))
            let values = try model.batch.prompt(ids, allowed: probe).logProbabilities
            values.withUnsafeBytes { out.append(contentsOf: $0) }
            model.batch.forgetPrefix()
        }
        try out.write(to: URL(fileURLWithPath: args[3]))
        print("words", words.count, "per word", probe.count)
    }
}
