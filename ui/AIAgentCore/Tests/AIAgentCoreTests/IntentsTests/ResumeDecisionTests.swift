// ResumeDecisionTests.swift
// Part of AIAgentCoreTests — verifies the §4.9 resume / clean-start rules.
//
// Tests cover: no-session, aged-session, continuation filler, topic
// divergence, happy-path resume, and the two heuristic helpers
// (`isContinuationLike`, `sharesTopicWith`).

import XCTest
@testable import AIAgentCore

final class ResumeDecisionTests: XCTestCase {

    // Reusable fixtures
    private let sessionID = UUID()

    // MARK: decide — top-level rules

    func test_decide_noSuspendedSession_cleanStart() {
        let ctx = ResumeDecision.Context(
            newQuery: "find my resume",
            suspendedSessionID: nil,
            suspendedSessionAge: nil,
            suspendedSessionLastAction: "searching for resume"
        )
        XCTAssertEqual(ResumeDecision.decide(ctx), .cleanStartNew)
    }

    func test_decide_suspendedOld_cleanStart() {
        let ctx = ResumeDecision.Context(
            newQuery: "continue",
            suspendedSessionID: sessionID,
            suspendedSessionAge: 999,                    // > default 300
            suspendedSessionLastAction: "searching files",
            maxAgeSeconds: 300
        )
        XCTAssertEqual(ResumeDecision.decide(ctx), .cleanStartNew)
    }

    func test_decide_suspendedAtExactlyMaxAge_resumes() {
        // Rule uses strict `> maxAgeSeconds`, so equal is still in-window.
        let ctx = ResumeDecision.Context(
            newQuery: "continue",
            suspendedSessionID: sessionID,
            suspendedSessionAge: 300,
            suspendedSessionLastAction: "searching files",
            maxAgeSeconds: 300
        )
        XCTAssertEqual(
            ResumeDecision.decide(ctx),
            .resumeExisting(sessionID: sessionID, newMessageAppends: false)
        )
    }

    func test_decide_continueKeyword_resume_noAppend() {
        let ctx = ResumeDecision.Context(
            newQuery: "continue",
            suspendedSessionID: sessionID,
            suspendedSessionAge: 10,
            suspendedSessionLastAction: "searching files"
        )
        XCTAssertEqual(
            ResumeDecision.decide(ctx),
            .resumeExisting(sessionID: sessionID, newMessageAppends: false)
        )
    }

    func test_decide_emptyQuery_resume_noAppend() {
        let ctx = ResumeDecision.Context(
            newQuery: "   ",
            suspendedSessionID: sessionID,
            suspendedSessionAge: 10,
            suspendedSessionLastAction: "searching files"
        )
        XCTAssertEqual(
            ResumeDecision.decide(ctx),
            .resumeExisting(sessionID: sessionID, newMessageAppends: false)
        )
    }

    func test_decide_shortRelevantQuery_resume_withAppend() {
        let ctx = ResumeDecision.Context(
            newQuery: "check the budget folder too",
            suspendedSessionID: sessionID,
            suspendedSessionAge: 20,
            suspendedSessionLastAction: "searching the budget spreadsheet"
        )
        XCTAssertEqual(
            ResumeDecision.decide(ctx),
            .resumeExisting(sessionID: sessionID, newMessageAppends: true)
        )
    }

    func test_decide_completelyDifferentTopic_cleanStart() {
        let ctx = ResumeDecision.Context(
            newQuery: "play jazz music",
            suspendedSessionID: sessionID,
            suspendedSessionAge: 15,
            suspendedSessionLastAction: "searching for resume"
        )
        XCTAssertEqual(ResumeDecision.decide(ctx), .cleanStartNew)
    }

    func test_decide_similarTopicWithinWindow_resume() {
        let ctx = ResumeDecision.Context(
            newQuery: "also rename resume files",
            suspendedSessionID: sessionID,
            suspendedSessionAge: 60,
            suspendedSessionLastAction: "searching resume documents"
        )
        // "resume" is shared -> resume. `also` is continuation-like so this
        // is routed by rule 3 (no append); both outcomes are valid resumes —
        // but per rule ordering we expect Rule 3 (no append) to fire first.
        XCTAssertEqual(
            ResumeDecision.decide(ctx),
            .resumeExisting(sessionID: sessionID, newMessageAppends: false)
        )
    }

    func test_decide_noLastAction_cannotProveDivergence_resumes() {
        // Without a `lastAction` we can't apply rule 4; we fall through to
        // rule 5 and resume.
        let ctx = ResumeDecision.Context(
            newQuery: "play jazz music",
            suspendedSessionID: sessionID,
            suspendedSessionAge: 10,
            suspendedSessionLastAction: nil
        )
        XCTAssertEqual(
            ResumeDecision.decide(ctx),
            .resumeExisting(sessionID: sessionID, newMessageAppends: true)
        )
    }

    func test_decide_emptyLastAction_cannotProveDivergence_resumes() {
        let ctx = ResumeDecision.Context(
            newQuery: "play jazz music",
            suspendedSessionID: sessionID,
            suspendedSessionAge: 10,
            suspendedSessionLastAction: ""
        )
        XCTAssertEqual(
            ResumeDecision.decide(ctx),
            .resumeExisting(sessionID: sessionID, newMessageAppends: true)
        )
    }

    func test_decide_customMaxAge_respected() {
        let ctx = ResumeDecision.Context(
            newQuery: "continue",
            suspendedSessionID: sessionID,
            suspendedSessionAge: 65,
            suspendedSessionLastAction: "searching files",
            maxAgeSeconds: 60   // tighter window
        )
        XCTAssertEqual(ResumeDecision.decide(ctx), .cleanStartNew)
    }

    // MARK: isContinuationLike — table-driven

    func test_isContinuationLike_variousPhrases() {
        let positive: [String] = [
            "continue", "Continue", "  continue  ",
            "keep going",
            "keep doing that",
            "go on",
            "proceed",
            "that",
            "it",
            "yes",
            "ok",
            "okay",
            "sure",
            "do it",
            "what about",
            "and also",
            "also",
            "",                 // empty is continuation
            "   ",              // whitespace only
            "continue please",  // prefix match
            "also rename it"    // prefix match
        ]
        for q in positive {
            XCTAssertTrue(
                ResumeDecision.isContinuationLike(q),
                "Expected `\(q)` to be continuation-like"
            )
        }

        let negative: [String] = [
            "find my resume",
            "what is the weather",
            "search for notes about 2026",
            "continuepleasewithoutspace", // must be exact or space-bounded prefix
            "itinerary for Tokyo"         // starts with "it" but bounded
        ]
        for q in negative {
            XCTAssertFalse(
                ResumeDecision.isContinuationLike(q),
                "Expected `\(q)` to NOT be continuation-like"
            )
        }
    }

    // MARK: sharesTopicWith — stopword filter + overlap

    func test_sharesTopicWith_overlappingNoun_returnsTrue() {
        XCTAssertTrue(
            ResumeDecision.sharesTopicWith(
                "rename resume documents",
                lastAction: "searching for resume"
            )
        )
    }

    func test_sharesTopicWith_noOverlap_returnsFalse() {
        XCTAssertFalse(
            ResumeDecision.sharesTopicWith(
                "play jazz music",
                lastAction: "searching for resume"
            )
        )
    }

    func test_sharesTopicWith_stopwordsIgnored() {
        // Both strings share only stopwords / short words.
        XCTAssertFalse(
            ResumeDecision.sharesTopicWith(
                "the and for",
                lastAction: "the and for"
            )
        )
        // One shares a stopword plus a real noun: real noun wins.
        XCTAssertTrue(
            ResumeDecision.sharesTopicWith(
                "the quarterly budget",
                lastAction: "searching quarterly reports"
            )
        )
    }

    func test_sharesTopicWith_nilLastAction_returnsFalse() {
        XCTAssertFalse(ResumeDecision.sharesTopicWith("anything", lastAction: nil))
    }

    func test_sharesTopicWith_emptyLastAction_returnsFalse() {
        XCTAssertFalse(ResumeDecision.sharesTopicWith("anything", lastAction: ""))
    }

    // MARK: contentTokens helper

    func test_contentTokens_lowercasedAndFiltered() {
        let tokens = ResumeDecision.contentTokens("The Budget Report for 2026 Q2")
        // "the" and "for" are stopwords; "Q2" is too short.
        XCTAssertTrue(tokens.contains("budget"))
        XCTAssertTrue(tokens.contains("report"))
        XCTAssertTrue(tokens.contains("2026"))
        XCTAssertFalse(tokens.contains("the"))
        XCTAssertFalse(tokens.contains("for"))
        XCTAssertFalse(tokens.contains("q2"))
    }

    func test_contentTokens_splitsOnNonAlphanumerics() {
        let tokens = ResumeDecision.contentTokens("file-names/with_punctuation!")
        XCTAssertTrue(tokens.contains("names"))
        XCTAssertTrue(tokens.contains("punctuation"))
    }

    // MARK: Context default value

    func test_context_defaultMaxAgeIs300() {
        XCTAssertEqual(ResumeDecision.Context.defaultMaxAgeSeconds, 300)
    }

    func test_context_initUsesDefaultMaxAge() {
        let ctx = ResumeDecision.Context(
            newQuery: "x",
            suspendedSessionID: nil,
            suspendedSessionAge: nil,
            suspendedSessionLastAction: nil
        )
        XCTAssertEqual(ctx.maxAgeSeconds, 300)
    }
}
