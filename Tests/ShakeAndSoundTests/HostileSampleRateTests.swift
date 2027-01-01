import Foundation
import Testing
@testable import ShakeAndSoundCore

@Suite("Hostile sample-rate and container regression tests")
struct HostileSampleRateTests {
    @Test("analyzePCM survives finite but absurd sample rates without trapping")
    func analyzePCMAbsurdSampleRate() {
        let pcm = ProceduralAudioSynthesizer.synthesize(
            voices: [SynthVoiceSpec(waveform: .sine, frequencyHz: 220.0)],
            durationSeconds: 0.1
        )
        for rate in [1e22, 1e300, Double.greatestFiniteMagnitude, 1e-300] {
            let analysis = ProceduralAudioSynthesizer.analyzePCM(samples: pcm, sampleRate: rate)
            #expect(analysis.fundamentalPitchHz.isFinite)
            #expect(analysis.zeroCrossingRateHz.isFinite)
        }
    }

    @Test("sonifySeismicTrace bounds the audio sample rate instead of trapping or over-allocating")
    func sonifyAbsurdSampleRate() {
        let trace = (0..<50).map { Double($0) }
        for rate in [1e300, 1e12] {
            let audio = ProceduralAudioSynthesizer.sonifySeismicTrace(
                magnitudesMg: trace,
                sampleIntervalSeconds: 0.04,
                audioSampleRate: rate
            )
            // 50 samples * 0.04 s = 2 s; at the 384 kHz ceiling that is at most 768 000 frames.
            #expect(audio.count <= 768_000)
        }
    }

    @Test("Tempo functions survive finite but absurd frame rates", arguments: [1e19, 1e300])
    func tempoAbsurdFrameRates(rate: Double) {
        let envelope = (0..<64).map { $0 % 8 == 0 ? 1.0 : 0.0 }
        #expect(TempoHapticCurveEngine.estimateTempo(energyEnvelope: envelope, frameRateHz: rate).estimatedBPM == 0.0)
        #expect(TempoHapticCurveEngine.generateSynchronizedHapticFrames(energyEnvelope: envelope, frameRateHz: rate).frames.count == 64)
        #expect(TempoHapticCurveEngine.generateRhythmicEnvelope(bpm: 120, frameRateHz: rate).isEmpty)
    }

    @Test("A motion config with values out of range does not stop the app", arguments: [-5, 0, Int.max])
    func motionConfigOutOfRange(capacity: Int) {
        var config = MotionKinematicConfig()
        config.windowCapacity = capacity
        config.maxAccelerationClampMg = .nan
        var engine = MotionKinematicsEngine(config: config)
        #expect((8...512).contains(engine.config.windowCapacity))
        for _ in 0..<20 {
            #expect(engine.ingest(rawX: 1, rawY: 2, rawZ: 3).dynamicMagnitudeMg.isFinite)
        }
    }

    @Test("Full-scale negative PCM16 decodes inside [-1, 1]")
    func pcm16NegativeFullScaleStaysInRange() throws {
        var wav = try WAVCodec.encodePCM16WAV(samples: [0.0, 0.0], sampleRate: 48_000)
        // Overwrite the first sample with Int16.min (0x8000 little-endian).
        wav[44] = 0x00
        wav[45] = 0x80
        let decoded = try WAVCodec.decodeWAV(data: wav)
        #expect(decoded.monoSamples[0] >= -1.0)
    }

    @Test("Multichannel encode rejects a sample count that is not a whole number of frames")
    func multichannelPartialFrameRejected() {
        #expect(throws: (any Error).self) {
            _ = try WAVCodec.encodePCM16WAV(samples: [0.1, 0.2, 0.3], sampleRate: 48_000, channels: 2)
        }
    }
}
