import Foundation
import Accelerate

/// FFT-based spectrum: 16 logarithmically spaced bands and the spectral centroid in Hz.
///
/// The signal is cut into Hann-windowed segments of up to 2048 samples with 50 % overlap and the
/// power spectra are averaged (Welch's method). The last segment ends with the signal. Signals
/// shorter than one segment are zero-padded.
nonisolated public enum SpectrumAnalyzer {
    public static let bandCount = 16
    public static let lowestBandEdgeHz = 50.0
    public static let highestBandEdgeHz = 16_000.0
    /// Value of a band with no measurable energy, so that a bar stays visible in the visualizer.
    public static let bandFloor: Float = 0.02

    public struct Spectrum: Equatable, Sendable {
        /// 0.02 ... 1.0 per band: the band's level in dBFS, mapped from -55 ... 0 dB.
        public let bands: [Float]
        /// Power-weighted mean frequency. 0 for silence.
        public let centroidHz: Float

        static let silent = Spectrum(
            bands: Array(repeating: SpectrumAnalyzer.bandFloor, count: SpectrumAnalyzer.bandCount),
            centroidHz: 0.0
        )
    }

    private static let log2SegmentLength: vDSP_Length = 11
    private static let segmentLength = 1 << 11
    // Read-only after creation; vDSP allows one setup to be used from several threads.
    nonisolated(unsafe) private static let setup = vDSP_create_fftsetup(log2SegmentLength, FFTRadix(kFFTRadix2))
    private static let window: [Float] = {
        var w = [Float](repeating: 0.0, count: segmentLength)
        vDSP_hann_window(&w, vDSP_Length(segmentLength), Int32(vDSP_HANN_DENORM))
        return w
    }()

    /// The `bandCount + 1` band edges in Hz for a sample rate.
    public static func bandEdgesHz(sampleRate: Double) -> [Double] {
        let top = min(highestBandEdgeHz, sampleRate / 2.0)
        let bottom = min(lowestBandEdgeHz, top / 2.0)
        return (0...bandCount).map { bottom * pow(top / bottom, Double($0) / Double(bandCount)) }
    }

    public static func analyze(samples: [Float], sampleRate: Double) -> Spectrum {
        guard !samples.isEmpty, sampleRate.isFinite, sampleRate > 0.0, let setup else { return .silent }

        let n = segmentLength
        let half = n / 2
        let hop = half
        var power = [Double](repeating: 0.0, count: half)
        var segment = [Float](repeating: 0.0, count: n)
        var real = [Float](repeating: 0.0, count: half)
        var imaginary = [Float](repeating: 0.0, count: half)
        var windowEnergy = 0.0
        var starts = Array(stride(from: 0, through: max(0, samples.count - n), by: hop))
        if let last = starts.last, last + n < samples.count { starts.append(samples.count - n) }

        for start in starts {
            let available = min(n, samples.count - start)
            // A short signal gets a window of its own length, so that its middle has full weight.
            for i in 0..<n {
                guard i < available else { segment[i] = 0.0; continue }
                let sample = samples[start + i]
                let clean = sample.isFinite ? min(10.0, max(-10.0, sample)) : 0.0
                let weight = available == n ? window[i] : shortWindow(i, length: available)
                segment[i] = clean * weight
                windowEnergy += Double(weight) * Double(weight)
            }

            real.withUnsafeMutableBufferPointer { re in
                imaginary.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    segment.withUnsafeBytes { raw in
                        vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2SegmentLength, FFTDirection(FFT_FORWARD))
                    // Bin 0 packs DC and Nyquist together; neither belongs to an audible band.
                    for k in 1..<half {
                        let r = Double(re[k]), i = Double(im[k])
                        power[k] += r * r + i * i
                    }
                }
            }
        }

        guard windowEnergy > 0.0 else { return .silent }
        // vDSP scales the forward transform by 2; the one-sided spectrum counts every bin twice.
        // With this factor the bins sum up to the mean square of the signal.
        let scale = 2.0 / (4.0 * Double(n) * windowEnergy)
        let binHz = sampleRate / Double(n)

        var total = 0.0
        var weighted = 0.0
        for k in 1..<half {
            power[k] *= scale
            total += power[k]
            weighted += power[k] * Double(k) * binHz
        }
        guard total > 1e-12 else { return .silent }

        let edges = bandEdgesHz(sampleRate: sampleRate)
        var bands = [Float](repeating: bandFloor, count: bandCount)
        for b in 0..<bandCount {
            let energy = energy(in: power, from: edges[b] / binHz, to: edges[b + 1] / binHz)
            let db = 10.0 * log10(max(energy, 1e-12))
            bands[b] = Float(min(1.0, max(Double(bandFloor), (db + 55.0) / 55.0)))
        }
        return Spectrum(bands: bands, centroidHz: Float(weighted / total))
    }

    /// Sums the bins between two fractional bin positions. Bin `k` covers `k - 0.5 ..< k + 0.5`,
    /// so bands narrower than one bin get their share instead of nothing.
    private static func energy(in power: [Double], from low: Double, to high: Double) -> Double {
        let first = max(1, Int((low + 0.5).rounded(.down)))
        let last = min(power.count - 1, Int((high + 0.5).rounded(.down)))
        guard first <= last else { return 0.0 }
        var sum = 0.0
        for k in first...last {
            let overlap = min(high, Double(k) + 0.5) - max(low, Double(k) - 0.5)
            if overlap > 0.0 { sum += power[k] * min(1.0, overlap) }
        }
        return sum
    }

    private static func shortWindow(_ index: Int, length: Int) -> Float {
        guard length > 2 else { return 1.0 }
        return Float(0.5 - 0.5 * cos(2.0 * Double.pi * (Double(index) + 0.5) / Double(length)))
    }
}
