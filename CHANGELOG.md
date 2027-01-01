# Changelog

All notable changes to `ShakeAndSound` are documented in this file.

## [0.4.1] - 2027-01-02

### Fixed
- `MotionKinematicsEngine` reported an accelerometer at rest as a strong shake unless the direction of gravity was given: the 1 g that it always reads counted as motion at first. A first sample of about 1 g is now taken as gravity. Samples without gravity, as the seismograph uses them, are treated as before.
- The spectrum left out the end of a buffer, up to 1,023 samples. A sound that was only there did not show up.
- `estimateTempo`, `generateSynchronizedHapticFrames` and `generateRhythmicEnvelope` crashed with absurdly high frame rates.
- A `MotionKinematicConfig` that was changed after it was made, or read from a file, could hold values out of range; a negative `windowCapacity` crashed the engine.

## [0.4.0] - 2026-12-24

### Security and privacy
- The Xcode project copied `ShakeAndSound/Resources/.env`, and with it a Gemini API key, into every built app. The file is now excluded and the bundle is no longer searched for a key. Enter the key once in Settings or set `GEMINI_API_KEY`.
- Removed a partial API key and personal file paths from the source.
- The Gemini key is sent in a header instead of the URL.
- The app said that no audio leaves the Mac without making sure of it. Speech is now recognized on the device; Apple's servers are only used after opting in.
- Summaries start with the on-device engine. The app says when a transcript will be sent to Google.
- Permission texts name everything the microphone is used for. The settings show the real microphone permission instead of a fixed "active".

### Fixed
- Text already committed after a pause was repeated in the next segment. Transcription stopped silently when a recognition task ended or failed; it is now restarted, or the recording stops with a message.
- After an edit in the text view, newly recognized speech was invisible and missing from copies and summaries.
- The audio thread read main-actor state, and sound classification ran on the main thread. Both now run on a queue of their own.
- A second click while a permission was pending started a second recording. A failed start left the microphone tap installed. Unplugging the microphone left the app "recording" nothing.
- Pitch: 800 to 1000 Hz was reported an octave too low, tones above 1 kHz as subharmonics and 60 Hz as 1000 Hz.
- The "16-band spectrum" was the level of 16 consecutive time slices. It is now an FFT spectrum, and `spectralCentroid` is in Hz.
- The limiter dropped from 0.95 to 0.74 as soon as a sample exceeded 0.95, which distorted loud audio.
- Tones above half the sample rate were synthesized as other tones; they are now silent, and the CLI refuses them.
- `estimateTempo` halved tempos close to its upper limit (220 BPM was reported as 111 BPM).
- `analyzeTrace` described the last window, so long traces with a tap were reported as idle. Traces are no longer cut to 2048 samples or extended to 16.
- The on-device summary listed the time of day as each speaker's words and counted headers as speech. It called Korean text "neutral", for which macOS has no sentiment model.
- Gemini answers in several parts were cut to the first part; truncated and refused answers were not recognized as such.
- Snoring and clapping were never reported because of wrong classifier labels.
- The seismogram export invented a trace when there was no data.
- Sidebar text was black on dark in the light appearance; the style picker ran out of its frame.

### Changed
- Coughs and typing were said to be "blocked" but never were. The app now says that it only points them out.
- The seismograph no longer adds random noise and no longer labels input activity as milligravity.
- Transcript times show hours, minutes and seconds.
- `synth --output` does not replace an existing file without `--force`.
- README and app texts rewritten to match what the code does.

### Added
- Saving the transcript to a file; a question before clearing it or quitting with one.
- 28 tests (51 in total) with expected values worked out from the input.

## [0.3.0] - 2026-12-22

### Changed
- `WAVCodec.encodePCM16WAV` writes into a preallocated PCM buffer instead of appending to `Data` per sample: 60 s 48 kHz stereo encode 64 ms -> 6.7 ms (release, Apple silicon). Output bytes are unchanged.
- `WAVCodec.decodeWAV` reads samples with unaligned little-endian loads into a preallocated buffer: 60 s stereo decode 15.3 ms -> 7.7 ms.
- CI now builds the Swift package and runs `swift test` on macOS.

### Fixed
- `ProceduralAudioSynthesizer.analyzePCM` and `estimateFundamentalPitch` trapped on finite sample rates large enough to overflow `Int` (for example `1e22`); rates above 384 kHz are now rejected.
- `sonifySeismicTrace` trapped or tried to allocate an unbounded buffer for very large `audioSampleRate`; it now returns an empty buffer above 384 kHz, matching `synthesize`.
- PCM16 decoding mapped `-32768` to `-1.00003`; samples are now clamped to `[-1, 1]`.
- Multichannel `encodePCM16WAV` accepted a sample count that was not a multiple of the channel count and wrote a malformed file; it now throws `WAVCodecError.partialFrame`. Buffers too large for a RIFF data chunk throw `WAVCodecError.audioBufferTooLarge` instead of trapping.

### Tests
- Added `HostileSampleRateTests` (4 regression tests; 23 tests total).

## [0.2.0] - 2026-11-20

### Added
- **DSP Motion Kinematics & Gesture Pattern Recognition (`MotionKinematicsEngine`)**:
  - Dual-stage gravity isolation using a first-order low-pass IIR filter to track static 3-axis tilt vectors (`isolatedGravityMg`) and a DC-blocking high-pass filter to extract pure dynamic linear acceleration (`linearAccelerationMg`).
  - Real-time 3-axis jerk derivation (`jerkMgPerSec`), leaky velocity integration (`velocityEstimateMmPerSec`), and geophysical Arias Intensity integration (`ariasIntensityMmPerSec`).
  - Sliding-window zero-crossing rate (ZCR), crest factor, autocorrelation dominant oscillation frequency, and inter-peak valley separation analysis.
  - Deterministic classification of physical kinetic regimes (`ShakePatternKind`: `idle`, `micro_tremor`, `single_tap_impact`, `double_tap_impulse`, `rhythmic_lateral_shake`, `seismic_shear_wave`) integrated into `SeismographService`.
- **Procedural Polyphonic Audio Synthesis & RIFF/WAVE Codec (`ProceduralAudioSynthesizer`, `WAVCodec`)**:
  - Polyphonic procedural waveform synthesizer supporting `sine`, `triangle`, `sawtooth`, `square`, `white_noise`, and `seismic_fm` oscillators with chirp frequency sweeps, ADSR envelopes, and soft-knee `tanh` limiting.
  - Seismic-to-audio sonification (`sonifySeismicTrace` and `SeismographService.exportRecentSeismicSonificationWAV`) mapping dynamic PGA and STA/LTA energy ratios into frequency-modulated audio buffers.
  - Hardware-independent `vDSP` acoustic feature extraction (`ProceduralAudioSynthesizer.analyzePCM` and `AudioWaveformEngine.analyzeSamples`) with parabolic lag interpolation for sub-sample autocorrelation pitch ($F_0$) recovery.
  - Standards-compliant 16-bit Little-Endian Linear PCM RIFF `.wav` encoder and 16-bit/32-bit float decoder (`WAVCodec`) with chunk validation and malformed container rejection.
- **Beat/Tempo Synchronization & Adaptive Haptic/Audio Curves (`TempoHapticCurveEngine`)**:
  - Positive spectral/energy flux onset detector with adaptive local thresholding, refractory debouncing, and median-clustered inter-onset interval (IOI) BPM estimation (`40..220 BPM`).
  - Monotonic transfer curves (`linear`, `exponential`, `logarithmic`, `sCurveSigmoid`, and IEC 61672 A-weighted `equalLoudnessContour`) paired with a stateful attack/release dynamic range compressor and beat-aligned haptic transient frame generator.
- **Headless CLI Verification & JSON Benchmark Harness (`shakeandsound-cli`, `ShakeAndSoundTelemetry`)**:
  - Swift Package Manager manifest (`Package.swift`) exposing `ShakeAndSoundCore`, `shakeandsound-cli`, and the `ShakeAndSoundTests` automated test suite alongside the Xcode application project.
  - CLI subcommands (`analyze-motion`, `synth`, `tempo-curve`, `benchmark`) with structured `--json` output and WAV file export.
- **Hostile-Input Hardening & Automated Test Suite**:
  - Comprehensive sanitization against `NaN`, `+/-Infinity`, subnormal values, extreme acceleration outliers, invalid sample rates, and truncated RIFF chunks across all DSP pipelines, verified by 19 automated unit and property tests.

## [0.1.0] - 2026-11-08

### Added
- Native macOS SwiftUI workstation combining chassis seismometry (`SeismographService`), `AVAudioEngine` + `Accelerate` vDSP spectrum analysis (`AudioWaveformEngine`), `SoundAnalysis` artifact suppression (`AudioClassifierService`), bilingual `Speech` transcription with pitch-based speaker diarization (`SpeechTranscriptionService`), and conversation summarization (`SummarizationService`).
