#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Session 6 · The mic keeps the words the owner saw. A fake recognizer stands in for
/// `PushToTalk` (which drops an utterance when its final result times out, is empty, or is
/// cancelled); the grace before the words heard are used is a manual pause.
@MainActor
private final class FakeSpeech: ComposerSpeechEngine {
    let callbacks: ComposerVoice.Callbacks
    var isListening = false
    var calls: [String] = []

    init(_ callbacks: ComposerVoice.Callbacks) { self.callbacks = callbacks }

    func begin(source: TalkSource) { isListening = true; calls.append("begin") }
    func end() { calls.append("end") }
    func cancel() { isListening = false; calls.append("cancel") }

    func partial(_ text: String) { callbacks.onPartial(text) }
    func final(_ text: String) { isListening = false; callbacks.onFinal(text) }
    func dropped() { isListening = false; callbacks.onDropped() }
}

@MainActor
@Suite("Composer voice keeps the words heard")
struct ComposerVoiceTests {
    private final class Made: @unchecked Sendable {
        var speech: FakeSpeech?
        var inserted: [String] = []
    }

    private func voice() -> (ComposerVoice, () -> FakeSpeech?, ManualPause, () -> [String]) {
        let pause = ManualPause()
        let made = Made()
        let voice = ComposerVoice(engine: { callbacks in
            let speech = FakeSpeech(callbacks)
            made.speech = speech
            return speech
        }, sleep: { await pause.sleep($0) })
        voice.onFinal = { made.inserted.append($0) }
        return (voice, { made.speech }, pause, { made.inserted })
    }

    @Test func theFinalWordsLandWhenTheyArrive() async {
        let (voice, speech, _, inserted) = voice()
        voice.begin(fromKey: false)
        speech()?.partial("book a table for")
        voice.end()
        #expect(voice.isFinishing && voice.showsLiveWords && voice.partial == "book a table for",
                "the words heard stay on screen after release")
        #expect(inserted().isEmpty)
        speech()?.final("Book a table for two.")
        #expect(inserted() == ["Book a table for two."])
        #expect(!voice.showsLiveWords && voice.partial.isEmpty)
    }

    @Test func noFinalAtAllStillKeepsTheWordsHeard() async {
        let (voice, speech, pause, inserted) = voice()
        voice.begin(fromKey: true)
        speech()?.partial("remind me at noon")
        voice.end()
        #expect(await eventually(5) { pause.sleepers == 1 })
        pause.end()  // the grace ends: the recognizer never answered
        #expect(await eventually(5) { inserted() == ["remind me at noon"] })
        #expect(!voice.showsLiveWords)
        speech()?.final("Remind me at noon.")  // too late: nothing lands twice
        #expect(inserted() == ["remind me at noon"])
    }

    @Test func anEmptyFinalKeepsTheWordsHeard() async {
        let (voice, speech, _, inserted) = voice()
        voice.begin(fromKey: false)
        speech()?.partial("open the budget")
        speech()?.partial("")  // the recognizer's last partial came back empty
        voice.end()
        speech()?.final("   ")
        #expect(inserted() == ["open the budget"])
    }

    @Test func escapeCancelsAndInsertsNothing() async {
        let (voice, speech, pause, inserted) = voice()
        voice.begin(fromKey: false)
        speech()?.partial("delete everything")
        voice.cancel()
        #expect(speech()?.calls.last == "cancel" && !voice.showsLiveWords)
        speech()?.final("Delete everything.")
        pause.end()
        for _ in 0..<5 { await Task.yield() }
        #expect(inserted().isEmpty)

        voice.begin(fromKey: false)  // Esc while finishing also drops the words
        speech()?.partial("never mind")
        voice.end()
        voice.cancel()
        pause.end()
        for _ in 0..<5 { await Task.yield() }
        #expect(inserted().isEmpty)
    }

    @Test func nothingHeardInsertsNothingAndANewUtteranceLandsTheLastOneFirst() async {
        let (voice, speech, _, inserted) = voice()
        voice.begin(fromKey: false)
        voice.end()
        #expect(!voice.isFinishing && inserted().isEmpty, "nothing heard: the field stays editable")
        speech()?.final("Yes.")  // a quick word can have no partial at all
        #expect(inserted() == ["Yes."])
        speech()?.final("Yes.")
        #expect(inserted() == ["Yes."], "once")

        voice.begin(fromKey: false)
        speech()?.partial("first thought")
        voice.end()
        speech()?.isListening = false  // the recognizer is done; its final is still on the way
        voice.begin(fromKey: false)
        #expect(inserted() == ["Yes.", "first thought"], "the earlier words land before a new utterance")
        #expect(voice.isTalking)
    }

    @Test func aDroppedUtteranceLandsTheWordsHeardAtOnce() async {
        let (voice, speech, pause, inserted) = voice()
        voice.begin(fromKey: false)
        speech()?.partial("move the invoices")
        voice.end()
        speech()?.dropped()  // the recognizer failed or timed out after release
        #expect(inserted() == ["move the invoices"], "no wait for the grace")
        #expect(!voice.showsLiveWords)
        pause.end()
        for _ in 0..<5 { await Task.yield() }
        #expect(inserted() == ["move the invoices"], "the grace never lands them twice")

        voice.begin(fromKey: true)  // a drop while still held (an error mid-sentence)
        speech()?.partial("and the receipts")
        speech()?.dropped()
        #expect(inserted() == ["move the invoices", "and the receipts"] && !voice.isTalking)
        voice.end()  // the release after it changes nothing
        #expect(inserted().count == 2 && !voice.showsLiveWords)
    }

    @Test func theComposerWaitsLongerThanComputerUseForTheFinalWords() {
        #expect(ComposerVoice.finalTimeout > PushToTalk.finalTimeoutSeconds)
        #expect(ComposerVoice.finalGrace > .seconds(ComposerVoice.finalTimeout))
        #expect(ComposerVoice.maxUtterance > PushToTalk.maxSessionSeconds)
    }

    @Test func theViewGoingAwayKeepsTheWordsHeard() {
        let (voice, speech, _, inserted) = voice()
        voice.begin(fromKey: false)
        speech()?.partial("half a sentence")
        voice.stopKeepingWords()
        #expect(inserted() == ["half a sentence"] && speech()?.calls.last == "end")
    }
}
#endif
