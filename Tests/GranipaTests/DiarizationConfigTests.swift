import FluidAudio
import Testing

@testable import Granipa

@Suite struct DiarizationConfigTests {
    @Test func diarizerReusesEmbeddingsForStableSpeakerMasks() {
        guard case .maskSimilarity(let threshold) =
            DiarizationService.diarizerConfig.embedding.skipStrategy
        else {
            Issue.record("expected the maskSimilarity skip strategy")
            return
        }
        #expect(threshold == 0.95)
    }

    /// VoiceGrouping relies on fine clusters, short turns and talk-over being
    /// kept, and on the embedding of every window.
    @Test func diarizerSplitsFinelyAndKeepsShortTurns() {
        let config = DiarizationService.diarizerConfig
        #expect(config.clustering.threshold == 0.8)
        #expect(config.clustering.warmStartFa == 0.4)
        #expect(config.embedding.minSegmentDurationSeconds == 0)
        #expect(!config.postProcessing.exclusiveSegments)
        #expect(config.exposeChunkEmbeddings)
    }
}
