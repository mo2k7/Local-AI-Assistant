//
//  PhrasingSignature.swift
//  AIAgentCore — Services module (Phase 2 P2.3 — IntentDonation feedback loop)
//
//  Normalises a raw Siri query into a canonical *phrasing signature* so
//  lexically-different but semantically-equivalent variants collide
//  onto the same bucket:
//
//      "find my resume"       → ["find", "resume"]
//      "find the resume"      → ["find", "resume"]
//      "where's my resume"    → ["resume", "where's"]
//
//  The signature is intentionally coarse — we only need a stable
//  bucket key that `UserPhrasingLearner` can count against and a
//  Jaccard similarity that tells `IntentDonor` whether a new query
//  "looks like" a prior one.  Nothing here is locale-aware yet; when
//  we ship non-English Siri support this needs a proper tokenizer.
//
//  Spec refs: docs/superpowers/specs/2026-04-16-siri-intents-design.md
//             §A.2 P2.3 "donate only when user-count threshold met".
//

import Foundation

// MARK: - PhrasingSignature

/// Canonicalised phrasing signature computed from a raw query.
///
/// Two signatures are considered *similar* when their Jaccard similarity
/// (|A ∩ B| / |A ∪ B|) meets a caller-supplied threshold — typically
/// ``IntentDonor/signatureSimilarityThreshold`` (0.6).
///
/// Signatures are `Hashable` so they can be used as dictionary keys in
/// `UserPhrasingLearner` and `Codable` so they can be persisted into
/// App Group UserDefaults.
public struct PhrasingSignature: Hashable, Codable, Sendable {

    /// Lowercased, stopword-stripped, deduplicated, sorted tokens that
    /// form the canonical representation of the source query.
    ///
    /// Sorting guarantees stability regardless of word order so
    /// "find resume" and "resume find" share a signature.
    public let tokens: [String]

    // MARK: - Stopwords

    /// English stopwords stripped during signature construction.
    ///
    /// Kept in sync with the spec (§A.2 P2.3).  Exposed so tests can
    /// assert against the canonical list without depending on private
    /// state.
    public static let stopwords: Set<String> = [
        "a", "an", "the",
        "my", "your", "his", "her", "its",
        "please", "can", "could", "would",
        "to", "for", "from", "of", "in", "on", "at",
        "and", "or", "but"
    ]

    // MARK: - Init

    /// Designated initialiser used by decoders and tests that want to
    /// hand-roll a signature.  The caller is responsible for
    /// normalisation; prefer ``init(from:)`` for raw user input.
    public init(tokens: [String]) {
        self.tokens = tokens
    }

    /// Build a signature from raw user query text.
    ///
    /// Normalisation pipeline:
    /// 1. Lowercase (Unicode-aware via `localizedLowercase`).
    /// 2. Split on any non-alphanumeric character (whitespace,
    ///    punctuation, contractions).  Apostrophes inside a token are
    ///    preserved so "where's" survives as a single token.
    /// 3. Strip stopwords.
    /// 4. Deduplicate while preserving the first occurrence.
    /// 5. Sort lexicographically for stable order-insensitive hashing.
    public init(from rawQuery: String) {
        let lowered = rawQuery.localizedLowercase
        let split = lowered.split(whereSeparator: Self.isSeparator)
        var seen = Set<String>()
        var collected: [String] = []
        for piece in split {
            let token = String(piece)
            if token.isEmpty { continue }
            if Self.stopwords.contains(token) { continue }
            if seen.insert(token).inserted {
                collected.append(token)
            }
        }
        self.tokens = collected.sorted()
    }

    // MARK: - Similarity

    /// Jaccard similarity between two signatures.
    ///
    /// - Returns: `|A ∩ B| / |A ∪ B|` in [0, 1].  Two empty signatures
    ///   are considered perfectly similar (returns 1.0) — there is no
    ///   useful information to disagree about.
    public func similarity(to other: PhrasingSignature) -> Double {
        let a = Set(tokens)
        let b = Set(other.tokens)
        if a.isEmpty && b.isEmpty { return 1.0 }
        let intersection = a.intersection(b).count
        let union = a.union(b).count
        guard union > 0 else { return 0.0 }
        return Double(intersection) / Double(union)
    }

    // MARK: - Separator predicate

    /// Tokens break on anything that isn't a letter, number, or
    /// apostrophe.  Keeping apostrophes inside the token lets
    /// contractions like "where's" stay a single unit — this matters
    /// for cases where the contracted form is the distinctive word.
    private static func isSeparator(_ char: Character) -> Bool {
        if char == "'" { return false }
        return !char.isLetter && !char.isNumber
    }
}

// MARK: - Debug description

extension PhrasingSignature: CustomStringConvertible {
    public var description: String {
        "PhrasingSignature(\(tokens.joined(separator: ",")))"
    }
}
