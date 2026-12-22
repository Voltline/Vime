// Standalone Swift stress test. Compile alongside Personalization/Model/*.swift.
// All policies see identical histories. No decision changes future feedback.
import Foundation

struct Stream {
    var x: UInt64
    mutating func draw() -> Double {
        x = x &* 6364136223846793005 &+ 1442695040888963407
        return Double(x >> 11) / 9007199254740992
    }
}

@main struct Aging {
    struct Row {
        let wanted: Bool
        let scores: [Double]
    }

    static func run(_ cohort: Range<Int>, daily: Int) -> [Row] {
        var rows = [Row]()
        for user in cohort {
            var rng = Stream(x: UInt64(user + 1))
            var model = PersonalBehaviorModel()
            let c = model.config
            let initial = 0.25 + 0.75 * rng.draw()
            for i in 0..<(180 * daily) {
                let day = Double(i) / Double(daily)
                let a = user % 5 == 0 && day >= 90 ? 1.25 - initial : initial
                let q = 0.20 + 0.7 * rng.draw()
                let d = 0.1 + 0.3 * rng.draw()
                let second = rng.draw() < 0.6
                let slot: BehaviorBackSlot = second ? .second : .third
                let v = second ? c.visibilitySlotSecond : c.visibilitySlotThird
                let wanted = rng.draw() < q * v * a
                let prediction = model.predict(for: .init(correctionKind: .spellingEdit, lengthBucket: .short,
                    spellingForm: .fullPinyin, slot: slot, publicCorrectProb: q, displacedStandardMass: d,
                    publicWouldShow: true, timestampDays: day))
                let beta = model.snapshot.acceptanceByKind[.spellingEdit] ?? BehaviorDiscountedBeta()
                let post = beta.posterior(priorAlpha: c.acceptancePriorStrength * c.publicAcceptancePrior,
                    priorBeta: c.acceptancePriorStrength * (1 - c.publicAcceptancePrior), at: day,
                    longHalfLifeDays: c.acceptanceLongHalfLifeDays, shortHalfLifeDays: c.acceptanceShortHalfLifeDays)
                let warm = post.effectiveN >= c.minEffectiveExposureToSuppress
                let base = q * v * c.publicAcceptancePrior * c.gainPerAcceptedHit
                    - (1 - q * c.publicAcceptancePrior) * d * c.baseDisplaceCost - v * c.baseVisualDistraction
                let current = prediction.shouldSuppressBackSlot
                rows.append(Row(wanted: wanted, scores: [
                    current ? 0 : 1, current && base >= c.publicMinUtility ? 0 : 1,
                    q * v, warm ? q * post.mean : 1, warm ? q * v * post.mean : 1,
                    q * v * a, warm ? q * v : 1
                ]))
                // A non-click is not automatically an explicit dismissal.
                if wanted || rng.draw() < 0.20 {
                    _ = model.recordFeedback(.init(eventID: UInt64(i), correctionKind: .spellingEdit,
                        lengthBucket: .short, spellingForm: .fullPinyin, slot: slot, wasExposed: true,
                        publicCorrectProb: q, outcome: wanted ? .accepted : .explicitDismiss, timestampDays: day))
                }
            }
        }
        return rows
    }

    // Compare on identical held-out users, resampling whole histories, not events.
    static func compare(_ rows: [Row], daily: Int, cuts: [Double], policy: Int, reference: Int) {
        var blocks = [[Int]]()
        let size = 180 * daily
        for start in stride(from: 0, to: rows.count, by: size) {
            var totals = [0, 0, 0, 0]
            for row in rows[start..<(start + size)] {
                let change = (row.scores[policy] < cuts[policy] ? 1 : 0)
                    - (row.scores[reference] < cuts[reference] ? 1 : 0)
                if row.wanted { totals[0] -= change; totals[1] += 1 }
                else { totals[2] += change; totals[3] += 1 }
            }
            blocks.append(totals)
        }
        var rng = Stream(x: 9482)
        var keep = [Double](), remove = [Double]()
        for _ in 0..<2000 {
            var total = [0,0,0,0]
            for _ in blocks.indices {
                let block = blocks[Int(rng.draw() * Double(blocks.count))]
                for i in total.indices { total[i] += block[i] }
            }
            keep.append(100 * Double(total[0]) / Double(total[1]))
            remove.append(100 * Double(total[2]) / Double(total[3]))
        }
        keep.sort()
        remove.sort()
        print(policy, "vs", reference, String(format: "95%% intervals pp kept [%.2f,%.2f] removed [%.2f,%.2f]",
              keep[50], keep[1949], remove[50], remove[1949]))
    }

    static func main() {
        for daily in [1, 3] {
            let train = run(0..<120, daily: daily)
            let test = run(120..<240, daily: daily)
            let wanted = test.filter { $0.wanted }.count
            print("daily", daily, "total", test.count, "wanted", wanted)
            var cuts = [Double]()
            for (i, label) in ["current", "guard", "public", "qa", "qva", "oracle", "warmPublic"].enumerated() {
                let positive = train.compactMap { $0.wanted ? $0.scores[i] : nil }.sorted()
                let cut = i < 2 ? 0.5 : positive[positive.count / 50]
                cuts.append(cut)
                let moved = test.filter { $0.scores[i] < cut }
                let lost = moved.filter { $0.wanted }.count
                print(label, String(format: "cut %.4f kept %.2f removed %.2f", cut,
                    100 - 100 * Double(lost) / Double(wanted),
                    100 * Double(moved.count - lost) / Double(test.count - wanted)))
            }
            for policy in [3, 4] {
                for reference in [2, 6] {
                    compare(test, daily: daily, cuts: cuts, policy: policy, reference: reference)
                }
            }
        }
    }
}
