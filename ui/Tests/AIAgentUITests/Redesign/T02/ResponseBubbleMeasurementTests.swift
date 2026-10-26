import Testing
@testable import AIAgentApp

@Suite("Response bubble geometry admission")
struct ResponseBubbleMeasurementTests {
    @Test
    func onlyVisibleWaveRevealMeasuresText() {
        for bits in 0..<64 {
            let timeline = bits & 1 != 0
            let active = bits & 2 != 0
            let wave = bits & 4 != 0
            let reduced = bits & 8 != 0
            let guarded = bits & 16 != 0
            let plain = bits & 32 != 0
            let expected = !timeline && active && wave && !reduced && !guarded && !plain
            #expect(ResponseBubbleMeasurementPolicy.shouldMeasure(
                isTimeline: timeline, isActiveStreamingRow: active, isWaveReveal: wave,
                reduceMotion: reduced, guardedStreamingEffects: guarded,
                showPlainTextStreamingContent: plain) == expected)
        }
    }

    @Test
    func completedTimelineNeverInstallsMeasurement() {
        #expect(!ResponseBubbleMeasurementPolicy.shouldMeasure(
            isTimeline: true, isActiveStreamingRow: false, isWaveReveal: true,
            reduceMotion: false, guardedStreamingEffects: false,
            showPlainTextStreamingContent: false))
    }
}
