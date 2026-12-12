// Derived from FlorisBoard's StatisticalGlideTypingClassifier
// (app/src/main/kotlin/dev/patrickgold/florisboard/ime/text/gestures/
// StatisticalGlideTypingClassifier.kt), Copyright (C) 2025 The FlorisBoard
// Contributors, licensed under the Apache License, Version 2.0; see
// Shared/Resources/ThirdPartyNotices.txt. Vime's changes: ported to Swift;
// exact-count resampling; scores in log space; frequency as a weighted log
// prior over wordfreq frequencies; the layout given as key centers.

import CoreGraphics
import Foundation

/// Finds the words whose ideal path over the keys (straight lines between
/// the letters' key centers) best matches a glide, by shape and location,
/// weighted by how common each word is.
public nonisolated struct GlideTypingClassifier: Sendable {
    public struct Layout: Equatable, Sendable {
        /// Centers of the letter keys a–z (index 0–25); nil for a missing key.
        var centers: [CGPoint?]
        /// The letter keys' size, to scale distances to the keyboard.
        var keySize: CGSize

        public init(centers: [Character: CGPoint], keySize: CGSize) {
            var list = [CGPoint?](repeating: nil, count: 26)
            for (letter, center) in centers {
                guard let index = GlideLexicon.letters(of: String(letter)).first else { continue }
                list[Int(index)] = center
            }
            self.centers = list
            self.keySize = keySize
        }

        /// Smaller side of a key: the unit for location distances.
        var radius: Float { Float(min(keySize.width, keySize.height)) }
    }

    public struct Candidate: Equatable, Sendable {
        public let text: String
        let score: Float
        /// The word's natural-log frequency, for the alternatives' filter.
        var logFrequency: Float = 0
    }

    struct Parameters: Sendable {
        /// Resolution both paths are compared at.
        var samplingPoints = 200
        /// Standard deviation of the shape distance (summed over the samples
        /// of paths scaled to a unit box) between glides of the same word.
        var shapeStd: Float = 22.08
        /// Standard deviation of the mean location distance, in key radii.
        var locationStd: Float = 0.5109
        /// Largest difference between glide and ideal path length kept, in key radii.
        var lengthThreshold: Float = 8.42
        /// Weight of the natural-log word frequency against the two distances;
        /// tuned on synthetic glides (GlideTypingTests), where 0.25 ranks best.
        var frequencyWeight: Float = 0.25
        /// Keys nearest the glide's ends whose words are considered.
        var extremityKeys = 2
        /// Standard deviation, in key radii, of the distance between the
        /// glide's ends and the word's first and last key: shape and mean
        /// location barely tell neighbors apart in a short glide ("us" from
        /// "is", "am" from "an"), its ends do. 0 leaves it out.
        var endpointStd: Float = 1
        /// Alternatives scoring more than this below the best are dropped.
        var alternativeMargin: Float = 6
        /// A capitalized word rarer than this natural-log frequency (about
        /// 1 in 300,000 words) is offered only when it scores best, so
        /// "keyboard" is not followed by "Kierkegaard".
        var rareNameLogFrequency: Float = -12.6
    }

    let layout: Layout
    let lexicon: GlideLexicon
    var parameters = Parameters()

    public init(layout: Layout) { self.init(layout: layout, lexicon: .shared) }

    init(layout: Layout, lexicon: GlideLexicon = .shared, parameters: Parameters = Parameters()) {
        self.layout = layout
        self.lexicon = lexicon
        self.parameters = parameters
    }

    /// Drops points closer than a quarter key to the previous one, as the
    /// raw touch stream oversamples slow movement.
    func filtered(_ points: [CGPoint]) -> [CGPoint] {
        let threshold = Float(layout.keySize.width) / 4
        var result: [CGPoint] = []
        for point in points {
            if let last = result.last, Self.distance(last, point) <= threshold { continue }
            result.append(point)
        }
        if let last = points.last, let kept = result.last, kept != last, result.count > 1 {
            result[result.count - 1] = last
        }
        return result
    }

    /// The most likely words for a glide, best first.
    public func candidates(for points: [CGPoint], limit: Int = 5) -> [Candidate] {
        let gesture = filtered(points)
        guard gesture.count >= 2, let first = gesture.first, let last = gesture.last else { return [] }
        let n = parameters.samplingPoints
        let radius = layout.radius
        let user = Self.resample(gesture, count: n)
        let userNormalized = Self.normalized(user)
        let userLength = Self.length(gesture)
        let lengthLimit = parameters.lengthThreshold * radius
        let shapeScale = 1 / (2 * parameters.shapeStd * parameters.shapeStd)
        let locationStd = parameters.locationStd * radius
        let locationScale = 1 / (2 * locationStd * locationStd)
        let endpointStd = parameters.endpointStd * radius
        let endpointScale = endpointStd > 0 ? 1 / (2 * endpointStd * endpointStd) : 0

        var best: [Candidate] = []
        var ideal: [CGPoint] = []
        ideal.reserveCapacity(64)
        for start in nearestKeys(to: first) {
            for end in nearestKeys(to: last) {
                let startDistance = layout.centers[start].map { Self.distance($0, first) } ?? 0
                let endDistance = layout.centers[end].map { Self.distance($0, last) } ?? 0
                let endpoint = -(startDistance * startDistance + endDistance * endDistance) * endpointScale
                for word in lexicon.words(first: start, last: end) {
                    // Both distance terms only lower the score: frequency and
                    // endpoints alone bound it.
                    let prior = parameters.frequencyWeight * word.logFrequency + endpoint
                    if best.count >= limit + 4, prior <= best[best.count - 1].score { continue }
                    var bestScore = -Float.infinity
                    for loops in [false, true] {
                        guard idealPath(for: word.letters, loops: loops, into: &ideal) else { break }
                        guard abs(Self.length(ideal) - userLength) < lengthLimit else { continue }
                        let path = Self.resample(ideal, count: n)
                        let location = Self.locationDistance(path, user)
                        // The shape term only lowers the score, so a word whose
                        // score without it cannot enter the full list (or beat
                        // its other path) needs no shape at all.
                        let bound = prior - location * location * locationScale
                        let floor = best.count >= limit + 4 ? best[best.count - 1].score : -Float.infinity
                        guard bound > max(floor, bestScore) else { continue }
                        let shape = Self.shapeDistance(Self.normalized(path), userNormalized)
                        bestScore = max(bestScore, bound - shape * shape * shapeScale)
                    }
                    guard bestScore > -.infinity else { continue }
                    Self.insert(Candidate(text: word.text, score: bestScore, logFrequency: word.logFrequency),
                                into: &best, limit: limit + 4)
                }
            }
        }
        return Array(filteredAlternatives(best).prefix(limit))
    }

    /// Keeps the best word and the alternatives close enough to it that are
    /// not rare names.
    func filteredAlternatives(_ ranked: [Candidate]) -> [Candidate] {
        guard let top = ranked.first else { return [] }
        return [top] + ranked.dropFirst().filter { candidate in
            guard top.score - candidate.score <= parameters.alternativeMargin else { return false }
            return candidate.text.first?.isUppercase != true || candidate.logFrequency >= parameters.rareNameLogFrequency
        }
    }

    // MARK: - Pruning and ideal paths

    private func nearestKeys(to point: CGPoint) -> [Int] {
        layout.centers.enumerated()
            .compactMap { index, center in center.map { (index, Self.distance($0, point)) } }
            .sorted { $0.1 < $1.1 }
            .prefix(parameters.extremityKeys)
            .map(\.0)
    }

    /// Straight lines between the letters' key centers. A doubled letter adds
    /// the same point again, or with `loops` a small loop on the key, so
    /// "pool" and "poll" differ. Returns false when `loops` adds nothing.
    private func idealPath(for letters: [UInt8], loops: Bool, into path: inout [CGPoint]) -> Bool {
        path.removeAll(keepingCapacity: true)
        let dx = layout.keySize.width / 4, dy = layout.keySize.height / 4
        var previous: UInt8?
        var looped = false
        for letter in letters {
            guard let center = layout.centers[Int(letter)] else { continue }
            if loops, previous == letter {
                path += [CGPoint(x: center.x + dx, y: center.y + dy), CGPoint(x: center.x + dx, y: center.y - dy),
                         CGPoint(x: center.x - dx, y: center.y - dy), CGPoint(x: center.x - dx, y: center.y + dy)]
                looped = true
            } else {
                path.append(center)
            }
            previous = letter
        }
        return !loops || looped
    }

    // MARK: - Geometry

    static func distance(_ a: CGPoint, _ b: CGPoint) -> Float {
        Float(hypot(a.x - b.x, a.y - b.y))
    }

    static func length(_ points: [CGPoint]) -> Float {
        zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    /// `count` points evenly spaced along the path, from its first to its last point.
    static func resample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        guard let first = points.first, count > 1 else { return Array(repeating: points.first ?? .zero, count: count) }
        let total = length(points)
        guard total > 0 else { return Array(repeating: first, count: count) }
        let step = total / Float(count - 1)
        var result = [first]
        result.reserveCapacity(count)
        var travelled: Float = 0
        var next = step
        for (a, b) in zip(points, points.dropFirst()) {
            let segment = distance(a, b)
            guard segment > 0 else { continue }
            while next <= travelled + segment, result.count < count - 1 {
                let t = CGFloat((next - travelled) / segment)
                result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                next += step
            }
            travelled += segment
        }
        while result.count < count { result.append(points[points.count - 1]) }
        return result
    }

    /// Scaled so the bounding box's longer side is 1, centered on the origin.
    static func normalized(_ points: [CGPoint]) -> [CGPoint] {
        var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let side = max(maxX - minX, maxY - minY, 0.00001)
        let cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
        return points.map { CGPoint(x: ($0.x - cx) / side, y: ($0.y - cy) / side) }
    }

    /// Sum of the distances between corresponding points.
    static func shapeDistance(_ a: [CGPoint], _ b: [CGPoint]) -> Float {
        zip(a, b).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    /// Mean Manhattan distance between corresponding points, halved.
    static func locationDistance(_ a: [CGPoint], _ b: [CGPoint]) -> Float {
        let total = zip(a, b).reduce(Float(0)) { $0 + Float(abs($1.0.x - $1.1.x) + abs($1.0.y - $1.1.y)) }
        return total / Float(max(1, a.count)) / 2
    }

    private static func insert(_ candidate: Candidate, into list: inout [Candidate], limit: Int) {
        if let existing = list.firstIndex(where: { $0.text == candidate.text }) {
            guard list[existing].score < candidate.score else { return }
            list.remove(at: existing)
        }
        guard list.count < limit || candidate.score > list[list.count - 1].score else { return }
        let index = list.firstIndex { $0.score < candidate.score } ?? list.count
        list.insert(candidate, at: index)
        if list.count > limit { list.removeLast() }
    }
}
