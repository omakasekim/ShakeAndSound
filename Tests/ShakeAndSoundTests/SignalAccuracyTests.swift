import Foundation
import Testing
@testable import ShakeAndSoundCore

/// Expected values are worked out from the input signal, not taken from an earlier run.
@Suite("Signal analysis accuracy")
struct SignalAccuracyTests {
    private func tone(_ hz: Double, amplitude: Double = 0.5, seconds: Double = 0.25, rate: Double = 48_000) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(amplitude * sin(2.0 * Double.pi * hz * Double($0) / rate)) }
    }

    private func analyze(_ samples: [Float], rate: Double = 48_000) -> AcousticSignalAnalysis {
        ProceduralAudioSynthesizer.analyzePCM(samples: samples, sampleRate: rate)
    }

    @Test("Pitch is right over the whole range, without octave errors", arguments: [8_000.0, 16_000, 44_100, 48_000, 96_000])
    func pitchAcrossRange(rate: Double) {
        for hz in [70.0, 100, 220, 440, 700, 800, 900, 950, 1_000] {
            let pitch = Double(analyze(tone(hz, rate: rate), rate: rate).fundamentalPitchHz)
            #expect(abs(pitch - hz) / hz < 0.015, "\(hz) Hz at \(rate) Hz was reported as \(pitch) Hz")
        }
    }

    @Test("Tones outside the pitch range have no pitch", arguments: [40.0, 60, 1_500, 3_000, 5_000])
    func pitchOutsideRange(hz: Double) {
        #expect(analyze(tone(hz)).fundamentalPitchHz == 0.0)
    }

    @Test("Noise, silence and a constant level have no pitch")
    func pitchOfUnpitchedSignals() {
        let noise = ProceduralAudioSynthesizer.synthesize(
            voices: [SynthVoiceSpec(waveform: .whiteNoise, amplitude: 0.5, envelope: .organFlat)], durationSeconds: 0.25)
        #expect(analyze(noise).fundamentalPitchHz == 0.0)
        #expect(analyze([Float](repeating: 0.0, count: 12_000)).fundamentalPitchHz == 0.0)
        #expect(analyze([Float](repeating: 0.5, count: 12_000)).fundamentalPitchHz == 0.0)
    }

    @Test("A tone lights up the band that contains its frequency", arguments: [100.0, 440, 1_000, 3_000, 9_000])
    func toneFallsIntoItsBand(hz: Double) throws {
        let analysis = analyze(tone(hz))
        let edges = SpectrumAnalyzer.bandEdgesHz(sampleRate: 48_000)
        let loudest = try #require(analysis.frequencyBands.indices.max { analysis.frequencyBands[$0] < analysis.frequencyBands[$1] })
        // A tone near an edge may be shared with the neighbouring band.
        #expect(edges[loudest] * 0.95 <= hz && hz <= edges[loudest + 1] * 1.05)
        let farBands = analysis.frequencyBands.enumerated().filter { abs($0.offset - loudest) > 3 }.map(\.element)
        #expect(farBands.allSatisfy { $0 < 0.1 })
        #expect(abs(Double(analysis.spectralCentroid) - hz) / hz < 0.02)
    }

    @Test("Band energies add up to the power of the signal")
    func bandLevelIsCalibrated() {
        // A sine of amplitude 0.5 has a level of -9.03 dBFS. 1 kHz lies well inside its band.
        let loudest = analyze(tone(1_100)).frequencyBands.max() ?? 0
        let level = Double(loudest) * 55.0 - 55.0
        #expect(abs(level - 20.0 * log10(0.5 / 2.0.squareRoot())) < 0.3)
    }

    @Test("Spectrum of tiny and damaged buffers stays finite", arguments: [1, 2, 3, 17, 511, 1_024, 2_047, 2_049])
    func spectrumOfShortBuffers(count: Int) {
        var samples = tone(1_000, seconds: 0.1).prefix(count).map { $0 }
        samples[count / 2] = .nan
        let spectrum = SpectrumAnalyzer.analyze(samples: samples, sampleRate: 48_000)
        #expect(spectrum.bands.count == 16)
        #expect(spectrum.bands.allSatisfy { $0.isFinite && $0 >= 0.02 && $0 <= 1.0 })
        #expect(spectrum.centroidHz.isFinite)
    }

    @Test("The end of a buffer counts as well", arguments: [2_600, 3_071, 4_800])
    func spectrumCoversTheWholeBuffer(count: Int) {
        // Silence, then a 3 kHz tone in the last 500 samples.
        let samples = (0..<count).map { $0 < count - 500 ? Float(0) : Float(sin(2 * Double.pi * 3_000 * Double($0) / 48_000)) }
        let spectrum = SpectrumAnalyzer.analyze(samples: samples, sampleRate: 48_000)
        #expect(abs(spectrum.centroidHz - 3_000) < 200)
        #expect((spectrum.bands.max() ?? 0) > 0.4)
    }

    @Test("The limiter has no jump and never turns a louder sample into a quieter one")
    func limiterIsContinuous() {
        // One second of a rising ramp, produced with a square wave of growing gain.
        var previous: Float = 0.0
        for step in 1...300 {
            let gain = Double(step) / 150.0
            let voice = SynthVoiceSpec(waveform: .square, frequencyHz: 100, amplitude: 1.0, envelope: .organFlat)
            let pcm = ProceduralAudioSynthesizer.synthesize(
                voices: [voice], durationSeconds: 0.02, sampleRate: 8_000, masterGain: gain)
            let level = pcm.max() ?? 0
            #expect(level >= previous, "gain \(gain): \(level) after \(previous)")
            #expect(level - previous < 0.02)
            #expect(level <= 1.0)
            previous = level
        }
    }

    @Test("A tone above half the sample rate is silent instead of a wrong tone")
    func noAliasTone() {
        let pcm = ProceduralAudioSynthesizer.synthesize(
            voices: [SynthVoiceSpec(waveform: .sine, frequencyHz: 7_000, amplitude: 0.8)],
            durationSeconds: 0.1, sampleRate: 8_000)
        #expect(pcm.count == 800)
        #expect(pcm.allSatisfy { $0 == 0.0 })
    }

    @Test("Tempo is not halved at the upper end of the range", arguments: [40.0, 41, 128, 200, 218, 219, 220])
    func tempoAtRangeLimits(bpm: Double) {
        let envelope = TempoHapticCurveEngine.generateRhythmicEnvelope(bpm: bpm, durationSeconds: 20)
        let estimate = TempoHapticCurveEngine.estimateTempo(energyEnvelope: envelope, frameRateHz: 100)
        #expect(abs(estimate.estimatedBPM - bpm) < 0.5)
        #expect(estimate.estimatedBPM <= 220.0)
    }

    @Test("The pattern of a long trace is that of its event, not of its quiet end", arguments: [64, 128, 300, 1_000, 4_096])
    func longTraceKeepsItsPattern(count: Int) {
        let gravity = Vector3D(x: 110.0, y: -75.0, z: 980.0)
        for pattern in ShakePatternKind.allCases {
            let trace = ShakeAndSoundBenchmarkSuite.generateSyntheticMotionTrace(
                pattern: pattern, sampleCount: count, gravityVectorMg: gravity)
            #expect(trace.count == count)
            var engine = MotionKinematicsEngine(config: MotionKinematicConfig(initialGravityMg: gravity))
            #expect(engine.analyzeTrace(samples: trace).dominantPattern == pattern)
        }
    }

    @Test("An accelerometer at rest is idle without a given gravity", arguments: [
        Vector3D(x: 0, y: 0, z: 980), Vector3D(x: 110, y: -75, z: 980), Vector3D(x: -1_000, y: 0, z: 0)
    ])
    func restWithoutKnownGravity(gravity: Vector3D) {
        var engine = MotionKinematicsEngine()
        let rest = engine.analyzeTrace(samples: Array(repeating: gravity, count: 100))
        #expect(rest.dominantPattern == .idle)
        #expect(rest.triggeredSampleCount == 0)
        #expect(rest.peakDynamicPGA < 0.001)

        // The same after a reset, and a shake is still found.
        engine.reset()
        let shake = ShakeAndSoundBenchmarkSuite.generateSyntheticMotionTrace(
            pattern: .rhythmicLateralShake, sampleCount: 64, gravityVectorMg: gravity)
        #expect(engine.analyzeTrace(samples: shake).dominantPattern == .rhythmicLateralShake)
    }

    @Test("Samples that already lack gravity are not changed")
    func linearSamplesKeepTheirFirstValue() {
        var engine = MotionKinematicsEngine()
        #expect(engine.ingest(rawX: 40, rawY: 0, rawZ: 0).dynamicMagnitudeMg > 25)
    }

    @Test("A-weighting matches the table of IEC 61672", arguments: [(100.0, -19.1), (250, -8.6), (1_000, 0.0), (2_500, 1.3), (8_000, -1.1)])
    func aWeightingTable(hz: Double, decibels: Double) {
        #expect(abs(20.0 * log10(TempoHapticCurveEngine.aWeightingLinearGain(frequencyHz: hz)) - decibels) < 0.1)
    }
}
