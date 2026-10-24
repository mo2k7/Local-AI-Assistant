import Foundation
import Testing
@testable import AIAgentApp

/// Flip and Quiz (reference/NotesPanel.logic.md `fcFlip`, `fcStep`, `fcMark`).
@Suite("T08 flashcard deck")
struct FlashcardDeckStateTests {
    struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    @Test func flipModeFlipsAndWraps() {
        var deck = FlashcardDeckState(count: 8)
        #expect(deck.progress == "1 of 8")
        #expect(deck.currentCard == 0)
        deck.flip()
        #expect(deck.showsAnswer)
        deck.step(1)
        #expect(!deck.showsAnswer)       // a new card shows its question
        #expect(deck.progress == "2 of 8")
        deck.step(-2)
        #expect(deck.progress == "8 of 8")
        #expect(deck.currentCard == 7)
    }

    @Test func shuffleReordersAndRestarts() {
        var deck = FlashcardDeckState(count: 8)
        deck.step(3)
        var generator = SeededGenerator(state: 42)
        deck.shuffle(using: &generator)
        #expect(deck.progress == "1 of 8")
        #expect(Set(deck.order) == Set(0..<8))
        #expect(deck.order != Array(0..<8))
    }

    @Test func quizRevealsMarksAndScores() {
        var deck = FlashcardDeckState(count: 3)
        deck.setMode(.quiz)
        #expect(deck.progress == "Card 1 of 3 · 0 right")
        deck.mark(gotIt: true)           // can't mark before the answer shows
        #expect(deck.right == 0)
        deck.flip()
        #expect(deck.shown)
        deck.flip()                      // reveal can't be turned back
        #expect(deck.shown)
        deck.mark(gotIt: true)
        #expect(deck.progress == "Card 2 of 3 · 1 right")
        deck.flip(); deck.mark(gotIt: false)
        deck.flip(); deck.mark(gotIt: true)
        #expect(deck.done)
        #expect(deck.currentCard == nil)
        #expect(deck.progress == "2 of 3 right")
        #expect(deck.missed == [1])
    }

    @Test func reviewMissedRunsOnlyTheMissedCards() {
        var deck = FlashcardDeckState(count: 4)
        deck.setMode(.quiz)
        for k in 0..<4 { deck.flip(); deck.mark(gotIt: k % 2 == 0) }
        #expect(deck.missed == [1, 3])
        deck.reviewMissed()
        #expect(!deck.done)
        #expect(deck.progress == "Card 1 of 2 · 0 right")
        #expect(deck.currentCard == 1)
        deck.flip(); deck.mark(gotIt: true)
        #expect(deck.currentCard == 3)
        deck.startOver()
        #expect(deck.progress == "Card 1 of 4 · 0 right")
    }

    @Test func switchingModeStartsThatModeOver() {
        var deck = FlashcardDeckState(count: 5)
        deck.step(2); deck.flip()
        deck.setMode(.quiz)
        deck.setMode(.flip)
        #expect(deck.progress == "1 of 5")
        #expect(!deck.showsAnswer)
    }

    @Test func anEmptyDeckDoesNothing() {
        var deck = FlashcardDeckState(count: 0)
        deck.flip(); deck.step(1)
        #expect(deck.currentCard == nil)
    }
}
