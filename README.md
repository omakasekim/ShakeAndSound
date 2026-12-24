# ShakeAndSound

A native macOS app and Swift library for sound and motion signals. The app transcribes speech, shows level, spectrum and pitch of the microphone, names sounds, summarizes transcripts and draws input activity as a seismogram. The library and its command-line tool analyze motion traces, synthesize and analyze audio, read and write WAV files and estimate tempo.

It uses only Apple frameworks: SwiftUI, AVFoundation, Accelerate (vDSP), SoundAnalysis, Speech and NaturalLanguage.

## What it does and does not do

- **Seismograph:** Macs offer no public accelerometer interface, so the app does not measure vibration. It turns key presses, pointer movement and window moves inside the app, and the microphone level during a recording, into impulses with fixed weights and runs them through an STA/LTA trigger. The values are relative, not milligravity. Only the fact that a key was pressed is used, never which one.
- **Motion library:** `MotionKinematicsEngine` works on real 3-axis acceleration samples in mg, if you have them from another source. The CLI generates its own test traces.
- **Speakers:** up to three speakers are told apart by average pitch alone. People with a similar pitch are not separated, and nobody is identified. You can pick the speaker by hand.
- **Noise notice:** coughs, sneezes, typing, applause and similar sounds are pointed out. They are not removed from the audio or the transcript.
- **Haptics:** the library computes haptic intensity and sharpness frames; it does not play them.

## Privacy

| Data | Where it goes |
| :--- | :--- |
| Speech | Recognized on this Mac. A language without on-device recognition is refused unless you allow Apple's servers in Settings; then its audio is sent to Apple. |
| Transcript | Kept in memory until you save it to a file. The app asks before clearing it and before quitting. |
| Summary, default engine | Made on this Mac. |
| Summary with Gemini | Only if you choose it: the whole transcript is sent to Google. |
| Gemini API key | Stored unencrypted in the app's preferences and sent to Google in a request header. |

Audio is never written to disk.

---

## What's New in v0.3.0

- **Faster WAV codec:** `WAVCodec.encodePCM16WAV` quantizes into a preallocated PCM buffer and appends it in one copy, and `decodeWAV` reads samples with unaligned little-endian loads into a preallocated buffer. On a 60 s 48 kHz stereo buffer (release build, Apple silicon) encode went from 64 ms to 6.7 ms and decode from 15.3 ms to 7.7 ms. Output is byte-identical to v0.2.0.
- **Sample-rate hardening:** `analyzePCM`, `estimateFundamentalPitch` and `sonifySeismicTrace` now reject sample rates above 384 kHz instead of trapping on a Double-to-Int overflow (finite rates such as `1e22` used to crash the process) or allocating an unbounded buffer.
- **WAV correctness:** full-scale negative PCM16 (`-32768`) decodes to `-1.0` instead of `-1.00003`, and multichannel encoding rejects a sample count that is not a whole number of frames (`WAVCodecError.partialFrame`) rather than writing a malformed file.
- **CI:** the pipeline now builds the package and runs the Swift test suite on macOS.

## What's New in v0.2.0

### 1. DSP Motion Kinematics & Shake Pattern Recognition (`MotionKinematicsEngine`)
- **Dual-Stage Gravity Isolation:** Separates static 3-axis orientation/tilt gravity (`isolatedGravityMg`) from linear dynamic acceleration (`linearAccelerationMg`) using a first-order RC low-pass filter paired with a DC-blocking high-pass filter.
- **Kinematic Derivatives & Geophysical Integrals:** Computes 3-axis jerk ($\text{mg/s}$), leaky-integrated velocity ($\text{mm/s}$), crest factor, zero-crossing rate (Hz), autocorrelation dominant oscillation frequency (Hz), and cumulative Arias Intensity ($I_A = \frac{\pi}{2 g_0} \int a(t)^2 dt$).
- **Gesture & Shake Pattern Classification (`ShakePatternKind`):** Classifies sliding kinematic windows into `idle`, `micro_tremor`, `single_tap_impact`, `double_tap_impulse`, `rhythmic_lateral_shake`, and `seismic_shear_wave`.
- **Hostile-Input Hardening:** Guards against `NaN`, `+/-Infinity`, extreme outliers ($\pm 50,000\text{ mg}$), and invalid time steps.

### 2. Procedural Polyphonic Audio Synthesis & RIFF/WAVE Codec (`ProceduralAudioSynthesizer`, `WAVCodec`)
- **Polyphonic Waveform Synthesis:** Generates phase-continuous multi-voice audio across `sine`, `triangle`, `sawtooth`, `square`, `white_noise`, and `seismic_fm` oscillators with linear chirp sweeps, ADSR envelopes, and a `tanh` limiter above 0.9.
- **Seismic Sonification:** Converts seismic acceleration and STA/LTA traces directly into frequency-modulated audio buffers (`sonifySeismicTrace` and `SeismographService.exportRecentSeismicSonificationWAV`).
- **Parabolic Autocorrelation Pitch Detection:** Estimates the fundamental frequency between 65 Hz and 1 kHz by normalized autocorrelation with parabolic interpolation. Tones outside this range are reported as "no pitch".
- **RIFF/WAVE Codec:** Encodes 16-bit PCM and decodes 16-bit PCM and 32-bit float. Other formats, such as 24-bit or `WAVE_FORMAT_EXTENSIBLE`, are rejected with an error.

### 3. Beat/Tempo Synchronization & Adaptive Haptic/Audio Curves (`TempoHapticCurveEngine`)
- **Onset Flux & BPM Estimator:** Extracts half-wave rectified energy flux, picks peaks via adaptive local thresholds with refractory debouncing, and clusters octave-folded inter-onset intervals to estimate tempo (`40..220 BPM`) and beat phase.
- **Transfer Curves & Dynamic Compression:** Evaluates strictly bounded `[0.0, 1.0]` response curves (`linear`, `exponential`, `logarithmic`, `sCurveSigmoid`, and `equalLoudnessContour`, whose exponent follows the IEC 61672 A-weighting formula) alongside an attack/release dB-domain dynamic compressor to produce beat-accented `HapticTransientFrame` sequences.

### 4. Headless CLI & JSON Benchmark Harness (`shakeandsound-cli`)
Run deterministic kinematics simulations, procedural audio synthesis, WAV file generation, tempo/haptic curve evaluation, and subsystem throughput benchmarks from the terminal:

```bash
# Check CLI version
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run shakeandsound-cli --version

# Run 3-axis gravity isolation and shake pattern recognition (JSON output)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run shakeandsound-cli analyze-motion --pattern double-tap --json

# Synthesize a 330 Hz tone, measure its pitch and write a 16-bit WAV (an existing file needs --force)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run shakeandsound-cli synth --waveform sine --freq 330 --duration 0.15 --output /tmp/tone330.wav --json

# Estimate tempo and evaluate adaptive sigmoid haptic response curves at 128 BPM
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run shakeandsound-cli tempo-curve --bpm 128 --curve sigmoid --json

# Execute the full DSP verification and throughput benchmark suite
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run shakeandsound-cli benchmark --iterations 25 --json
```

---

## Core Subsystems

- **`SpeechTranscriptionService`:** live transcription with `SFSpeechRecognizer` in Korean, English, Japanese, Chinese, Spanish, French or German. Each recording uses one language. A turn is committed after a pause of 1.2 s; recognition is restarted when a task ends, so a long recording keeps being transcribed.
- **`AudioWaveformEngine`:** takes the microphone buffers and analyzes them on a queue of its own: RMS level, 16-band spectrum, centroid in Hz and pitch.
- **`SpectrumAnalyzer`:** Hann-windowed 2048-point FFT, averaged over the signal, in 16 logarithmic bands from 50 Hz to 16 kHz. The band levels are calibrated in dBFS.
- **`AudioClassifierService`:** Apple's built-in sound classifier, which looks at windows of three seconds.
- **`LocalSummarizer`:** picks up to three existing sentences, lists excerpts per speaker and frequent words. It writes no new text. Mood is only given for languages with a macOS sentiment model, which excludes Korean.
- **`GeminiRequest`:** request and answer handling for `gemini-flash-lite-latest` and `gemini-flash-latest`.
- **`SeismographService`:** the input activity trace described above.
- **Visualizers:** "Cyber Spectrum" shows the measured bands. "Jarvis Wave" and "Siri Hologram" are animations that follow the level.

---

## Directory Structure

```
ShakeAndSound/
├── Package.swift                  # ShakeAndSoundCore, CLI and tests
├── ShakeAndSound.xcodeproj        # macOS app
├── ShakeAndSound/
│   ├── MotionKinematicsEngine.swift, ProceduralAudioSynthesizer.swift, SpectrumAnalyzer.swift,
│   │   TempoHapticCurveEngine.swift, TranscriptModel.swift, LocalSummarizer.swift,
│   │   GeminiRequest.swift, ShakeAndSoundTelemetry.swift       # library, also used by the app
│   └── the remaining files                                    # app only
├── Sources/ShakeAndSoundCLI/      # shakeandsound-cli
└── Tests/ShakeAndSoundTests/
```

---

## Building and Testing

### Running Automated Unit & Property Tests (SwiftPM)
```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

### Command Line macOS Application Build (Xcode)
```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -project ShakeAndSound.xcodeproj \
  -scheme ShakeAndSound \
  -configuration Release \
  -derivedDataPath /tmp/ShakeAndSoundDerivedData \
  build
```

---

The app target requires macOS 26.7.1 or later, the package macOS 14 or later. For Gemini summaries, enter a key in Settings or set `GEMINI_API_KEY` in the environment; do not put a key into the app bundle.

---

## System Permissions

- **Microphone:** level, spectrum and pitch, sound classification, transcription and telling speakers apart, from the moment you start a recording until you stop it.
- **Speech Recognition:** transcription, on this Mac unless you allow Apple's servers in Settings.

---

## Author & License

Copyright (c) 2026 Jeong Hoon Kim. All rights reserved.

Licensed under the MIT License.
