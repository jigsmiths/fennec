import Foundation
import Synchronization

/// Works on UTF-16 so match offsets line up with NSString ranges for highlighting.
public enum FuzzyMatcher {
    public struct Candidate: Sendable {
        public let text: String
        let chars: [UInt16]
        let nameStart: Int

        public init(_ text: String) {
            self.text = text
            chars = Array(text.utf16)
            nameStart = (chars.lastIndex(of: slash) ?? -1) + 1
        }
    }

    /// Space-separated terms; a candidate must match every one.
    public struct Query: Sendable {
        let text: String
        let terms: [[UInt16]]

        public init(_ text: String) {
            self.text = text
            terms = text.split(separator: " ").map { $0.utf16.map(asciiLowercased) }
        }

        public var isEmpty: Bool { terms.isEmpty }
    }

    public struct Match: Sendable, Equatable {
        public let score: Int
        public let utf16Offsets: [Int]
    }

    public struct Ranked: Sendable {
        public let index: Int
        public let match: Match
    }

    public struct Scope: Sendable {
        public let indices: [Int]
        public let ignoredUTF16Prefix: Int

        public init(indices: [Int], ignoredUTF16Prefix: Int) {
            self.indices = indices
            self.ignoredUTF16Prefix = ignoredUTF16Prefix
        }
    }

    public struct SearchState: Sendable {
        enum Matched: Sendable {
            case all
            case indices([Int])
        }

        let queryText: String
        let ignoredUTF16Prefix: Int
        let matched: Matched
        let candidateCount: Int
    }

    public struct SearchResult: Sendable {
        public let top: [Ranked]
        public let matchCount: Int
        public let state: SearchState
    }

    private static let slash = UInt16(UInt8(ascii: "/"))
    private static let delimiters: Set<UInt16> = Set("-_. ".utf16)

    private static let matchScore = 16
    private static let boundaryBonus = 10
    private static let delimiterBonus = 9
    private static let camelBonus = 8
    private static let consecutiveBonus = 5
    private static let gapStartPenalty = 3
    private static let gapExtensionPenalty = 1
    private static let filenameBonus = 20

    private static let chunkSize = 16_384

    public static func match(_ query: Query, _ candidate: Candidate, ignoredUTF16Prefix: Int = 0) -> Match? {
        var scratch = [Int](repeating: 0, count: query.terms.map(\.count).max() ?? 0)
        var offsets: [Int] = []
        let score = self.score(
            query, candidate, ignoredUTF16Prefix: ignoredUTF16Prefix, scratch: &scratch,
            positions: { offsets += $0 })
        guard let score else { return nil }
        if query.terms.count > 1 { offsets = Array(Set(offsets)).sorted() }
        return Match(score: score, utf16Offsets: offsets)
    }

    /// The best `limit` matches, highest score first, shorter text breaking ties. An empty query keeps input order.
    public static func rank(_ query: Query, in candidates: [Candidate], limit: Int) -> [Ranked] {
        search(query, in: candidates, limit: limit).top
    }

    public static func search(
        _ query: Query, in candidates: [Candidate], limit: Int, after previous: SearchState? = nil,
        scope: Scope? = nil
    ) -> SearchResult {
        let ignored = scope?.ignoredUTF16Prefix ?? 0
        let inScope = scope?.indices ?? Array(candidates.indices)
        if query.isEmpty {
            let top = inScope.prefix(limit).map { Ranked(index: $0, match: Match(score: 0, utf16Offsets: [])) }
            return SearchResult(
                top: top, matchCount: inScope.count,
                state: SearchState(
                    queryText: query.text, ignoredUTF16Prefix: ignored, matched: .all,
                    candidateCount: candidates.count))
        }

        let scan: [Int]
        if let previous, case .indices(let matched) = previous.matched, query.text.hasPrefix(previous.queryText),
           previous.ignoredUTF16Prefix == ignored, previous.candidateCount <= candidates.count {
            let firstAdded = partitioningIndex(inScope.count) { inScope[$0] < previous.candidateCount }
            scan = matched + inScope[firstAdded...]
        } else {
            scan = inScope
        }

        let chunkCount = max(1, (scan.count + chunkSize - 1) / chunkSize)
        let results = Mutex([Chunk](repeating: Chunk(), count: chunkCount))
        let maxTerm = query.terms.map(\.count).max() ?? 0
        DispatchQueue.concurrentPerform(iterations: chunkCount) { chunk in
            var scratch = [Int](repeating: 0, count: maxTerm)
            var result = Chunk()
            let start = chunk * chunkSize
            for index in scan[start..<min(start + chunkSize, scan.count)] {
                let candidate = candidates[index]
                guard let score = score(
                    query, candidate, ignoredUTF16Prefix: ignored, scratch: &scratch, positions: nil)
                else { continue }
                result.matched.append(index)
                result.offer(Scored(score: score, length: candidate.chars.count, index: index), limit: limit)
            }
            results.withLock { $0[chunk] = result }
        }
        let chunks = results.withLock { $0 }

        var matched: [Int] = []
        matched.reserveCapacity(chunks.reduce(0) { $0 + $1.matched.count })
        var best: [Scored] = []
        for chunk in chunks {
            matched += chunk.matched
            best += chunk.top
        }
        best.sort(by: Scored.ranksBefore)
        let top = best.prefix(limit).compactMap { scored in
            match(query, candidates[scored.index], ignoredUTF16Prefix: ignored)
                .map { Ranked(index: scored.index, match: $0) }
        }
        return SearchResult(
            top: top, matchCount: matched.count,
            state: SearchState(
                queryText: query.text, ignoredUTF16Prefix: ignored, matched: .indices(matched),
                candidateCount: candidates.count))
    }

    private static func partitioningIndex(_ count: Int, _ isBefore: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if isBefore(mid) { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private struct Scored {
        let score: Int
        let length: Int
        let index: Int

        static func ranksBefore(_ a: Scored, _ b: Scored) -> Bool {
            if a.score != b.score { return a.score > b.score }
            if a.length != b.length { return a.length < b.length }
            return a.index < b.index
        }
    }

    private struct Chunk {
        var matched: [Int] = []
        var top: [Scored] = []

        mutating func offer(_ scored: Scored, limit: Int) {
            if top.count == limit {
                guard let worst = top.last, Scored.ranksBefore(scored, worst) else { return }
                top.removeLast()
            }
            let position = partitioningIndex(top.count) { Scored.ranksBefore(top[$0], scored) }
            top.insert(scored, at: position)
        }
    }

    private static func score(
        _ query: Query, _ candidate: Candidate, ignoredUTF16Prefix: Int, scratch: inout [Int],
        positions: (([Int]) -> Void)?
    ) -> Int? {
        var total = 0
        for term in query.terms {
            if candidate.nameStart > ignoredUTF16Prefix,
               fzfV1Align(term, candidate.chars, from: candidate.nameStart, into: &scratch) {
                total += score(scratch, term.count, candidate.chars) + filenameBonus
            } else if fzfV1Align(term, candidate.chars, from: ignoredUTF16Prefix, into: &scratch) {
                total += score(scratch, term.count, candidate.chars)
                    + (scratch[0] >= candidate.nameStart ? filenameBonus : 0)
            } else {
                return nil
            }
            positions?(Array(scratch[0..<term.count]))
        }
        return total
    }

    private static func fzfV1Align(
        _ term: [UInt16], _ chars: [UInt16], from start: Int, into positions: inout [Int]
    ) -> Bool {
        guard !term.isEmpty, start < chars.count else { return false }
        var j = 0
        var end = -1
        for i in start..<chars.count where asciiLowercased(chars[i]) == term[j] {
            j += 1
            if j == term.count {
                end = i
                break
            }
        }
        guard end >= 0 else { return false }
        j = term.count - 1
        var i = end
        while j >= 0 {
            if asciiLowercased(chars[i]) == term[j] {
                positions[j] = i
                j -= 1
            }
            i -= 1
        }
        return true
    }

    private static func score(_ positions: [Int], _ count: Int, _ chars: [UInt16]) -> Int {
        var score = 0
        var previous = -2
        var runBonus = 0
        for position in positions[0..<count] {
            let bonus = self.bonus(at: position, chars)
            if position == previous + 1 {
                runBonus = max(runBonus, bonus)
                score += matchScore + max(bonus, runBonus, consecutiveBonus)
            } else {
                if previous >= 0 {
                    score -= gapStartPenalty + gapExtensionPenalty * (position - previous - 2)
                }
                runBonus = bonus
                score += matchScore + bonus
            }
            previous = position
        }
        return score
    }

    private static func bonus(at position: Int, _ chars: [UInt16]) -> Int {
        guard position > 0 else { return boundaryBonus }
        let before = chars[position - 1], current = chars[position]
        if before == slash { return boundaryBonus }
        if delimiters.contains(before) { return delimiterBonus }
        if isLower(before), isUpper(current) { return camelBonus }
        return 0
    }

    private static func isUpper(_ c: UInt16) -> Bool { c >= 65 && c <= 90 }
    private static func isLower(_ c: UInt16) -> Bool { c >= 97 && c <= 122 }

    static func asciiLowercased(_ c: UInt16) -> UInt16 { isUpper(c) ? c + 32 : c }
}
