//
//  PhrasingSignatureTests.swift
//  AIAgentCoreTests — Services (Phase 2 P2.3)
//

import XCTest
@testable import AIAgentCore

final class PhrasingSignatureTests: XCTestCase {

    // MARK: - Normalisation

    func test_init_stripsStopwords() {
        let sig = PhrasingSignature(from: "find my resume")
        XCTAssertEqual(sig.tokens, ["find", "resume"])
    }

    func test_init_stripsMultipleStopwords() {
        // "can", "you", "please", "find", "the", "resume", "for", "me"
        // "you" and "me" aren't in the stopword set (spec-exact); every
        // other filler word is.  Result should be the content-bearing
        // words sorted.
        let sig = PhrasingSignature(from: "can you please find the resume for me")
        XCTAssertEqual(sig.tokens, ["find", "me", "resume", "you"])
    }

    func test_init_lowercases() {
        let sig = PhrasingSignature(from: "FIND Resume")
        XCTAssertEqual(sig.tokens, ["find", "resume"])
    }

    func test_sortedTokensMakeStable_orderInsensitive() {
        let a = PhrasingSignature(from: "find resume")
        let b = PhrasingSignature(from: "resume find")
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.tokens, b.tokens)
    }

    func test_init_deduplicatesRepeatedWords() {
        let sig = PhrasingSignature(from: "resume resume resume")
        XCTAssertEqual(sig.tokens, ["resume"])
    }

    func test_init_stripsPunctuation() {
        let sig = PhrasingSignature(from: "find, my resume!")
        XCTAssertEqual(sig.tokens, ["find", "resume"])
    }

    func test_init_preservesContractions() {
        // "where's" should stay one token — stripping the apostrophe
        // would merge it with neighbours and produce misleading tokens.
        let sig = PhrasingSignature(from: "where's my resume")
        XCTAssertEqual(sig.tokens.sorted(), ["resume", "where's"])
    }

    func test_init_emptyQuery_producesEmptyTokens() {
        let sig = PhrasingSignature(from: "")
        XCTAssertEqual(sig.tokens, [])
    }

    func test_init_onlyStopwords_producesEmptyTokens() {
        let sig = PhrasingSignature(from: "the my a an")
        XCTAssertEqual(sig.tokens, [])
    }

    // MARK: - Jaccard similarity

    func test_similarity_identical_is1() {
        let a = PhrasingSignature(from: "find my resume")
        let b = PhrasingSignature(from: "find resume")
        XCTAssertEqual(a.similarity(to: b), 1.0, accuracy: 0.001)
    }

    func test_similarity_disjoint_is0() {
        let a = PhrasingSignature(from: "find resume")
        let b = PhrasingSignature(from: "send email")
        XCTAssertEqual(a.similarity(to: b), 0.0, accuracy: 0.001)
    }

    func test_similarity_overlap_jaccard() {
        // tokens("find resume") = {find, resume}
        // tokens("find document") = {find, document}
        // intersection = {find} (1), union = {find, resume, document} (3)
        // jaccard = 1/3
        let a = PhrasingSignature(from: "find resume")
        let b = PhrasingSignature(from: "find document")
        XCTAssertEqual(a.similarity(to: b), 1.0 / 3.0, accuracy: 0.001)
    }

    func test_similarity_partialOverlap_threeTokens() {
        // {find, my, resume} → after stopword strip: {find, resume}
        // {where, is, resume} → after stopword strip: {where, is, resume}
        //   (neither "where" nor "is" are stopwords in our list)
        // intersection = {resume} (1)
        // union = {find, resume, where, is} (4)
        // jaccard = 1/4
        let a = PhrasingSignature(from: "find my resume")
        let b = PhrasingSignature(from: "where is resume")
        XCTAssertEqual(a.similarity(to: b), 1.0 / 4.0, accuracy: 0.001)
    }

    func test_similarity_emptyPair_is1() {
        let a = PhrasingSignature(from: "the a an")
        let b = PhrasingSignature(from: "my your")
        XCTAssertEqual(a.similarity(to: b), 1.0, accuracy: 0.001)
    }

    func test_similarity_isSymmetric() {
        let a = PhrasingSignature(from: "find my resume")
        let b = PhrasingSignature(from: "pull up resume")
        XCTAssertEqual(a.similarity(to: b), b.similarity(to: a), accuracy: 0.001)
    }

    // MARK: - Codable

    func test_codable_roundtrips() throws {
        let original = PhrasingSignature(from: "find my resume please")
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PhrasingSignature.self, from: data)
        XCTAssertEqual(decoded, original)
    }

    // MARK: - Hashable

    func test_hashable_sameSignature_sameHash() {
        let a = PhrasingSignature(from: "find my resume")
        let b = PhrasingSignature(from: "please find the resume")
        // Both reduce to {find, resume}
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.hashValue, b.hashValue)
    }
}
