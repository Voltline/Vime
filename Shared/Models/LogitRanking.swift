import Foundation

/// The few likeliest tokens of a model step without sorting the whole
/// vocabulary: next-word suggestions look at 40 of 8,192–12,288 tokens.
nonisolated enum LogitRanking {
    /// Indices of the `count` largest logits that `include` accepts, largest
    /// first; equal logits keep the lower index first.
    static func top(_ logits: [Float], count: Int, include: (Int) -> Bool = { _ in true }) -> [Int] {
        guard count > 0 else { return [] }
        var best: [Int] = []
        best.reserveCapacity(count + 1)
        for index in logits.indices where include(index) {
            let value = logits[index]
            if best.count == count, value <= logits[best[count - 1]] { continue }
            // After the last entry at least as large: ties stay in index order.
            var low = 0, high = best.count
            while low < high {
                let middle = (low + high) / 2
                if logits[best[middle]] >= value { low = middle + 1 } else { high = middle }
            }
            best.insert(index, at: low)
            if best.count > count { best.removeLast() }
        }
        return best
    }
}
