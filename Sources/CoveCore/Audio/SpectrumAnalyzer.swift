import Foundation

#if canImport(Accelerate)
    import Accelerate
#endif
// The FFT analyzer: audio samples in, smoothed log-spaced spectrum bands out.
public enum SpectrumAnalyzerError: Error, Equatable, Sendable {
    case invalidConfiguration
    case fftSetupFailed
}

/// 512-point FFT analyzer: RMS, Hann window, FFT, log-spaced bands
/// (60 Hz - 16 kHz) with a +3 dB/octave tilt, dB normalisation and
/// attack/decay smoothing.
///
/// Uses vDSP on Apple platforms. Elsewhere (Linux, for the tests) a small
/// radix-2 FFT with the same scaling stands in, so `mapBands` and everything
/// after it runs the same code on both.
///
/// Buffers are allocated in `init`; the per-frame calls don't allocate.
/// Single-threaded - the main-thread render loop owns it.
public final class SpectrumAnalyzer {
    public let configuration: SpectrumConfiguration
    public let mapping: BandMapping

    /// Smoothed, normalized band levels in `[0, 1]` (low -> high frequency).
    public private(set) var bands: [Float]
    /// Instantaneous linear amplitude per band (pre-tilt, pre-normalization).
    public private(set) var bandAmplitudes: [Float]
    /// RMS of the current analysis window (0 ... 1).
    public private(set) var rms: Float = 0
    /// Level window adjustment (only with `configuration.autoGain`).
    public private(set) var gain = AutoGain()
    /// Per-band level in dB for the current frame (scratch, reused).
    private var bandLevels: [Float]

    private let n: Int
    private let halfN: Int

    private let window: UnsafeMutablePointer<Float>
    private let history: UnsafeMutablePointer<Float>
    private let incoming: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let realPart: UnsafeMutablePointer<Float>
    private let imagPart: UnsafeMutablePointer<Float>
    private let magnitudes: UnsafeMutablePointer<Float>
    private let amplitudes: UnsafeMutablePointer<Float>

    #if canImport(Accelerate)
        private let log2n: vDSP_Length
        private let fftSetup: FFTSetup
    #else
        private let fft: PortableRealFFT
    #endif

    public init(configuration: SpectrumConfiguration = SpectrumConfiguration()) throws {
        guard configuration.isValid else { throw SpectrumAnalyzerError.invalidConfiguration }
        let size = configuration.fftSize

        #if canImport(Accelerate)
            let log2Size = vDSP_Length(size.trailingZeroBitCount)
            guard let setup = vDSP_create_fftsetup(log2Size, FFTRadix(kFFTRadix2)) else {
                throw SpectrumAnalyzerError.fftSetupFailed
            }
            self.log2n = log2Size
            self.fftSetup = setup
        #else
            guard let portable = PortableRealFFT(size: size) else {
                throw SpectrumAnalyzerError.fftSetupFailed
            }
            self.fft = portable
        #endif

        self.configuration = configuration
        self.mapping = BandMapping(configuration: configuration)
        self.n = size
        self.halfN = size / 2

        window = .allocate(capacity: size)
        history = .allocate(capacity: size)
        incoming = .allocate(capacity: size)
        windowed = .allocate(capacity: size)
        realPart = .allocate(capacity: size / 2)
        imagPart = .allocate(capacity: size / 2)
        magnitudes = .allocate(capacity: size / 2)
        amplitudes = .allocate(capacity: size / 2)

        window.initialize(repeating: 0, count: size)
        history.initialize(repeating: 0, count: size)
        incoming.initialize(repeating: 0, count: size)
        windowed.initialize(repeating: 0, count: size)
        realPart.initialize(repeating: 0, count: size / 2)
        imagPart.initialize(repeating: 0, count: size / 2)
        magnitudes.initialize(repeating: 0, count: size / 2)
        amplitudes.initialize(repeating: 0, count: size / 2)

        bands = [Float](repeating: 0, count: configuration.bandCount)
        bandAmplitudes = [Float](repeating: 0, count: configuration.bandCount)
        bandLevels = [Float](repeating: 0, count: configuration.bandCount)

        #if canImport(Accelerate)
            vDSP_hann_window(window, vDSP_Length(size), Int32(vDSP_HANN_DENORM))
        #else
            // Periodic (denormalized) Hann, identical to vDSP_HANN_DENORM.
            for i in 0..<size {
                window[i] = Float(0.5 * (1 - cos(2 * Double.pi * Double(i) / Double(size))))
            }
        #endif
    }

    deinit {
        #if canImport(Accelerate)
            vDSP_destroy_fftsetup(fftSetup)
        #endif
        for buffer in [window, history, incoming, windowed] {
            buffer.deinitialize(count: n)
            buffer.deallocate()
        }
        for buffer in [realPart, imagPart, magnitudes, amplitudes] {
            buffer.deinitialize(count: halfN)
            buffer.deallocate()
        }
    }

    // MARK: - Input

    /// Appends samples to the sliding analysis window (keeps the newest N).
    /// Input is sanitized: NaN/Inf -> 0, clipped to [-1, 1].
    public func push(_ samples: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        if count >= n {
            let src = samples + (count - n)
            for i in 0..<n { history[i] = SpectrumMath.sanitize(src[i]) }
            return
        }
        let keep = n - count
        UnsafeMutableRawPointer(history).copyMemory(
            from: UnsafeRawPointer(history + count),
            byteCount: keep * MemoryLayout<Float>.stride
        )
        let dst = history + keep
        for i in 0..<count { dst[i] = SpectrumMath.sanitize(samples[i]) }
    }

    /// Convenience overload.
    public func push(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress else { return }
        push(base, count: samples.count)
    }

    /// Shifts `count` zero samples into the window (used when the source
    /// stops delivering buffers so the bars decay instead of freezing).
    public func pushSilence(count: Int) {
        guard count > 0 else { return }
        if count >= n {
            history.update(repeating: 0, count: n)
            return
        }
        let keep = n - count
        UnsafeMutableRawPointer(history).copyMemory(
            from: UnsafeRawPointer(history + count),
            byteCount: keep * MemoryLayout<Float>.stride
        )
        (history + keep).update(repeating: 0, count: count)
    }

    /// Pulls the newest <= N samples from a lock-free ring buffer (consumer
    /// side) into the sliding window. Returns the number of samples consumed.
    @discardableResult
    public func pull(from ring: SPSCRingBuffer) -> Int {
        let received = ring.readLatest(into: incoming, maxCount: n)
        if received > 0 { push(incoming, count: received) }
        return received
    }

    // MARK: - Analysis

    /// Cheap level probe (RMS only, no FFT) used while the UI is dormant.
    @discardableResult
    public func measureLevel() -> Float {
        var value: Float = 0
        #if canImport(Accelerate)
            vDSP_rmsqv(history, 1, &value, vDSP_Length(n))
        #else
            var sum: Float = 0
            for i in 0..<n { sum += history[i] * history[i] }
            value = (sum / Float(n)).squareRoot()
        #endif
        rms = value.isFinite ? min(max(value, 0), 1) : 0
        return rms
    }

    /// Full spectral analysis of the current window; updates `bands`,
    /// `bandAmplitudes` and `rms`.
    /// `deltaTime`: seconds since the previous call (paces `AutoGain`).
    public func analyze(deltaTime: Float = 1.0 / 60) {
        measureLevel()
        computeAmplitudes()
        mapBands(deltaTime: deltaTime)
    }

    /// Test/utility helper: push `samples` then `analyze()`.
    public func process(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { push($0) }
        analyze()
    }

    /// Clears the window and all band state.
    public func reset() {
        history.update(repeating: 0, count: n)
        rms = 0
        gain.reset()
        for i in bands.indices {
            bands[i] = 0
            bandAmplitudes[i] = 0
        }
    }

    // MARK: - Private

    /// Window -> FFT -> per-bin linear amplitude in `amplitudes[0 ..< N/2]`
    /// (bin 0 / DC forced to 0).
    private func computeAmplitudes() {
        #if canImport(Accelerate)
            vDSP_vmul(history, 1, window, 1, windowed, 1, vDSP_Length(n))

            var split = DSPSplitComplex(realp: realPart, imagp: imagPart)
            windowed.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { complex in
                vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(halfN))
            }
            vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))

            // zrip packs DC in realp[0] and Nyquist in imagp[0]; neither is shown.
            realPart[0] = 0
            imagPart[0] = 0

            vDSP_zvmags(&split, 1, magnitudes, 1, vDSP_Length(halfN))

            let scale = 2 / Float(n)
            for k in 0..<halfN {
                let m = magnitudes[k]
                amplitudes[k] = (m.isFinite && m > 0) ? m.squareRoot() * scale : 0
            }
        #else
            for i in 0..<n { windowed[i] = history[i] * window[i] }
            fft.forward(windowed, magnitudesOut: magnitudes)
            // `magnitudes` holds |X[k]|^2 of the plain DFT. vDSP's zrip output is
            // 2,X, so 2,sqrt(|2X|^2)/N == 4,|X|/N keeps both paths bit-for-bit
            // equivalent in scale.
            let scale = 4 / Float(n)
            amplitudes[0] = 0
            for k in 1..<halfN {
                let m = magnitudes[k]
                amplitudes[k] = (m.isFinite && m > 0) ? m.squareRoot() * scale : 0
            }
        #endif
    }

    /// Logarithmic band mapping, tilt, normalization and smoothing (shared by
    /// every platform).
    private func mapBands(deltaTime: Float) {
        let config = configuration
        let lastBin = halfN - 1
        let amps = amplitudes
        var peak = -Float.infinity
        bandAmplitudes.withUnsafeMutableBufferPointer { rawOut in
            bandLevels.withUnsafeMutableBufferPointer { levels in
                for (index, band) in mapping.bands.enumerated() where index < rawOut.count && index < levels.count {
                    var amplitude: Float = 0
                    if band.containsWholeBin {
                        var bin = band.firstBin
                        while bin <= band.lastBin {
                            let a = amps[bin]
                            if a > amplitude { amplitude = a }
                            bin += 1
                        }
                    } else {
                        let position = min(max(band.interpolationPosition, 0), Double(lastBin))
                        let k = Int(position.rounded(.down))
                        let fraction = Float(position - Double(k))
                        let a0 = amps[k]
                        let a1 = amps[min(k + 1, lastBin)]
                        amplitude = a0 * (1 - fraction) + a1 * fraction
                    }
                    if !amplitude.isFinite || amplitude < 0 { amplitude = 0 }
                    rawOut[index] = amplitude
                    let level = SpectrumMath.decibels(amplitude: amplitude) + band.tiltDecibels
                    levels[index] = level
                    if level > peak { peak = level }
                }
            }
        }
        if config.autoGain {
            gain.update(peakDecibels: peak, ceiling: config.ceilingDecibels, deltaTime: deltaTime)
        }
        let boost = config.autoGain ? gain.boost : 0
        let floor = config.floorDecibels - boost
        let ceiling = config.ceilingDecibels - boost
        bandLevels.withUnsafeBufferPointer { levels in
            bands.withUnsafeMutableBufferPointer { smoothOut in
                for index in 0..<min(levels.count, smoothOut.count) {
                    let target = SpectrumMath.normalize(decibels: levels[index], floor: floor, ceiling: ceiling)
                    smoothOut[index] = SpectrumMath.smooth(
                        previous: smoothOut[index],
                        target: target,
                        attack: config.attack,
                        decay: config.decay
                    )
                }
            }
        }
    }
}

#if !canImport(Accelerate)
    /// Minimal iterative radix-2 FFT for real input (portable fallback used only
    /// where Accelerate is unavailable, i.e. the Linux test runner). Twiddles and
    /// the bit-reversal permutation are precomputed; `forward` allocates nothing.
    final class PortableRealFFT {
        let size: Int
        private let re: UnsafeMutablePointer<Double>
        private let im: UnsafeMutablePointer<Double>
        private let cosTable: UnsafeMutablePointer<Double>
        private let sinTable: UnsafeMutablePointer<Double>
        private let bitReversed: UnsafeMutablePointer<Int>

        init?(size: Int) {
            guard size >= 2, size & (size - 1) == 0 else { return nil }
            self.size = size
            re = .allocate(capacity: size)
            im = .allocate(capacity: size)
            re.initialize(repeating: 0, count: size)
            im.initialize(repeating: 0, count: size)
            cosTable = .allocate(capacity: size / 2)
            sinTable = .allocate(capacity: size / 2)
            for k in 0..<(size / 2) {
                let angle = -2 * Double.pi * Double(k) / Double(size)
                (cosTable + k).initialize(to: cos(angle))
                (sinTable + k).initialize(to: sin(angle))
            }
            bitReversed = .allocate(capacity: size)
            let bits = size.trailingZeroBitCount
            for i in 0..<size {
                var x = i
                var r = 0
                for _ in 0..<bits {
                    r = (r << 1) | (x & 1)
                    x >>= 1
                }
                (bitReversed + i).initialize(to: r)
            }
        }

        deinit {
            re.deinitialize(count: size)
            re.deallocate()
            im.deinitialize(count: size)
            im.deallocate()
            cosTable.deinitialize(count: size / 2)
            cosTable.deallocate()
            sinTable.deinitialize(count: size / 2)
            sinTable.deallocate()
            bitReversed.deinitialize(count: size)
            bitReversed.deallocate()
        }

        /// Writes |X[k]|^2 for k in 0 ..< size/2 into `magnitudesOut`.
        func forward(_ input: UnsafePointer<Float>, magnitudesOut: UnsafeMutablePointer<Float>) {
            for i in 0..<size {
                re[bitReversed[i]] = Double(input[i])
                im[i] = 0
            }
            var length = 2
            while length <= size {
                let half = length / 2
                let step = size / length
                var start = 0
                while start < size {
                    for j in 0..<half {
                        let wr = cosTable[j * step]
                        let wi = sinTable[j * step]
                        let a = start + j
                        let b = a + half
                        let tr = re[b] * wr - im[b] * wi
                        let ti = re[b] * wi + im[b] * wr
                        re[b] = re[a] - tr
                        im[b] = im[a] - ti
                        re[a] += tr
                        im[a] += ti
                    }
                    start += length
                }
                length <<= 1
            }
            for k in 0..<(size / 2) {
                let value = re[k] * re[k] + im[k] * im[k]
                magnitudesOut[k] = value.isFinite ? Float(value) : 0
            }
        }
    }
#endif
