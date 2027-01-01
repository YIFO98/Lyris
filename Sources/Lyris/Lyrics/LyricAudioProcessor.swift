import Accelerate
import AVFoundation
import Darwin
import Foundation
import os

/// Reference-counted, non-copy-on-write heap buffer for short-lived mono Float
/// PCM samples. Calling `erase()` zeroes the exact underlying allocation in
/// place with C11 `memset_s` (immune to dead-store elimination and Swift Array
/// copy-on-write aliasing), and `deinit` always erases before deallocating.
final class ErasablePCMBuffer: @unchecked Sendable {
    private struct State {
        var pointer: UnsafeMutablePointer<Float>?
        var capacity: Int
        var count: Int
    }

    private let state: OSAllocatedUnfairLock<State>

    init(capacity: Int) {
        let cap = max(0, capacity)
        let ptr: UnsafeMutablePointer<Float>?
        if cap > 0 {
            let allocated = UnsafeMutablePointer<Float>.allocate(capacity: cap)
            allocated.initialize(repeating: 0, count: cap)
            ptr = allocated
        } else {
            ptr = nil
        }
        state = OSAllocatedUnfairLock(uncheckedState: State(pointer: ptr, capacity: cap, count: 0))
    }

    var count: Int {
        state.withLock { $0.count }
    }

    var isEmpty: Bool {
        count == 0
    }

    func append(from source: UnsafePointer<Float>, count incoming: Int) {
        guard incoming > 0 else { return }
        state.withLockUnchecked { s in
            guard let dst = s.pointer else { return }
            let room = s.capacity - s.count
            let toCopy = min(incoming, max(0, room))
            guard toCopy > 0 else { return }
            dst.advanced(by: s.count).update(from: source, count: toCopy)
            s.count += toCopy
        }
    }

    func appendSample(_ sample: Float) {
        state.withLock { s in
            guard let dst = s.pointer, s.count < s.capacity else { return }
            dst[s.count] = sample
            s.count += 1
        }
    }

    func setCount(_ newCount: Int) {
        state.withLock { s in
            guard s.pointer != nil else { s.count = 0; return }
            s.count = max(0, min(newCount, s.capacity))
        }
    }

    func withReadAccess<R>(_ body: (UnsafeBufferPointer<Float>) throws -> R) rethrows -> R {
        try state.withLockUnchecked { s in
            guard let ptr = s.pointer, s.count > 0 else {
                return try body(UnsafeBufferPointer(start: nil, count: 0))
            }
            return try body(UnsafeBufferPointer(start: ptr, count: s.count))
        }
    }

    func withMutableAccess<R>(_ body: (UnsafeMutableBufferPointer<Float>) throws -> R) rethrows -> R {
        try state.withLockUnchecked { s in
            guard let ptr = s.pointer, s.capacity > 0 else {
                return try body(UnsafeMutableBufferPointer(start: nil, count: 0))
            }
            return try body(UnsafeMutableBufferPointer(start: ptr, count: s.capacity))
        }
    }

    /// Zeroes the exact underlying allocation in place using `memset_s`.
    func erase() {
        state.withLockUnchecked { s in
            if let ptr = s.pointer, s.capacity > 0 {
                let bytes = s.capacity * MemoryLayout<Float>.stride
                _ = memset_s(ptr, bytes, 0, bytes)
            }
            s.count = 0
        }
    }

    deinit {
        state.withLockUnchecked { s in
            if let ptr = s.pointer {
                if s.capacity > 0 {
                    let bytes = s.capacity * MemoryLayout<Float>.stride
                    _ = memset_s(ptr, bytes, 0, bytes)
                }
                ptr.deallocate()
                s.pointer = nil
            }
            s.capacity = 0
            s.count = 0
        }
    }
}

/// Bounded in-memory mono 16 kHz PCM buffer for one user-initiated alignment
/// capture (≤20 s ≈ 1.28 MB max). Applies a stateful 4th-order Butterworth
/// anti-aliasing low-pass filter (6 kHz) before downsampling from higher sample
/// rates, never writes audio to disk, transfers single ownership via
/// `takeCapture()`, and wipes all buffers/filter state in place on `clear()`.
final class LyricAudioCaptureBuffer: @unchecked Sendable {
    struct Sample: Sendable {
        var start: TimeInterval?
        var seconds: TimeInterval = 0
        var receivedFrames: Int = 0
        var audible = false
        var interrupted = false
        var peakAmplitude: Float = 0
    }

    static let limit: TimeInterval = 20
    static let targetSampleRate: Double = 16_000
    static let maxSamples = Int(limit * targetSampleRate)

    private struct Storage {
        var sample = Sample()
        var buffer: ErasablePCMBuffer?
        /// Fractional position in source frames carried across buffers so
        /// downsampling keeps phase-accurate timing across buffer boundaries.
        var resampleCursor: Double = 0
        var lastSourceRate: Double = 0
        /// Stateful 3-section (6th-order) anti-aliasing low-pass filter before decimation.
        var aaSetup: vDSP_biquad_Setup?
        var aaDelay = [Float](repeating: 0, count: 2 * 3 + 2)
        var aaScratch: ErasablePCMBuffer?
        var closed = false
    }

    private let storage = OSAllocatedUnfairLock(uncheckedState: Storage())

    var sample: Sample {
        storage.withLock { $0.sample }
    }

    deinit {
        clear()
    }

    func receive(_ buffer: AVAudioPCMBuffer, at uptime: TimeInterval) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let frameCount = Int(buffer.frameLength)
        let sourceRate = buffer.format.sampleRate
        guard sourceRate.isFinite, sourceRate > 0 else { return }
        let length = TimeInterval(frameCount) / sourceRate

        // Measure audibility strictly on raw, unmodified samples so silence,
        // zero-volume output, and DRM-protected silence are never masked by DSP.
        var measuredPeak: Float = 0
        vDSP_maxmgv(channel, 1, &measuredPeak, vDSP_Length(frameCount))
        let blockPeak = measuredPeak
        let blockAudible = blockPeak > 0.0001

        storage.withLockUnchecked { state in
            guard !state.closed, !state.sample.interrupted,
                  state.sample.seconds + length <= Self.limit else { return }
            if state.sample.start == nil {
                state.sample.start = uptime
                state.buffer = ErasablePCMBuffer(capacity: Self.maxSamples)
            }
            guard let start = state.sample.start, uptime.isFinite,
                  abs(uptime - start - state.sample.seconds) <= 0.12 else {
                // A dropped section or an output-device change invalidates the timeline.
                state.sample.interrupted = true
                return
            }
            guard let dst = state.buffer else { return }
            state.sample.receivedFrames += frameCount
            state.sample.audible = state.sample.audible || blockAudible
            if blockPeak > state.sample.peakAmplitude {
                state.sample.peakAmplitude = blockPeak
            }
            state.sample.seconds += length

            if abs(sourceRate - Self.targetSampleRate) < 1 {
                dst.append(from: channel, count: frameCount)
                return
            }

            if abs(state.lastSourceRate - sourceRate) > 1 {
                state.resampleCursor = 0
                state.lastSourceRate = sourceRate
                if let old = state.aaSetup {
                    vDSP_biquad_DestroySetup(old)
                    state.aaSetup = nil
                }
                state.aaDelay.withUnsafeMutableBytes { raw in
                    if let base = raw.baseAddress { _ = memset_s(base, raw.count, 0, raw.count) }
                }
                if sourceRate > Self.targetSampleRate + 1 {
                    // 6th-order (three cascaded 2nd-order) Butterworth low-pass at 4.8 kHz
                    // (above the 4.2 kHz vocal passband and well below 8 kHz Nyquist)
                    // attenuates 15 kHz -> 1 kHz aliasing by >60 dB.
                    let cutoff = min(4_800.0, Self.targetSampleRate * 0.30)
                    let sec1 = LyricAudioProcessor.butterworthLowPassCoefficients(
                        cutoff: cutoff, sampleRate: sourceRate, q: 0.51763809
                    )
                    let sec2 = LyricAudioProcessor.butterworthLowPassCoefficients(
                        cutoff: cutoff, sampleRate: sourceRate, q: 0.70710678
                    )
                    let sec3 = LyricAudioProcessor.butterworthLowPassCoefficients(
                        cutoff: cutoff, sampleRate: sourceRate, q: 1.93185165
                    )
                    state.aaSetup = vDSP_biquad_CreateSetup(sec1 + sec2 + sec3, 3)
                }
            }

            let step = sourceRate / Self.targetSampleRate
            var cursor = state.resampleCursor
            if let aaSetup = state.aaSetup {
                if state.aaScratch == nil || (state.aaScratch?.withMutableAccess { $0.count } ?? 0) < frameCount {
                    state.aaScratch?.erase()
                    state.aaScratch = ErasablePCMBuffer(capacity: max(frameCount, 8192))
                }
                if let scratch = state.aaScratch {
                    scratch.withMutableAccess { outBuf in
                        guard let outPtr = outBuf.baseAddress else { return }
                        vDSP_biquad(aaSetup, &state.aaDelay, channel, 1, outPtr, 1, vDSP_Length(frameCount))
                        while cursor < Double(frameCount), dst.count < Self.maxSamples {
                            let i0 = Int(cursor)
                            let i1 = min(i0 + 1, frameCount - 1)
                            let frac = Float(cursor - Double(i0))
                            dst.appendSample(outPtr[i0] + (outPtr[i1] - outPtr[i0]) * frac)
                            cursor += step
                        }
                    }
                    scratch.erase()
                }
            } else {
                while cursor < Double(frameCount), dst.count < Self.maxSamples {
                    let i0 = Int(cursor)
                    let i1 = min(i0 + 1, frameCount - 1)
                    let frac = Float(cursor - Double(i0))
                    dst.appendSample(channel[i0] + (channel[i1] - channel[i0]) * frac)
                    cursor += step
                }
            }
            state.resampleCursor = cursor - Double(frameCount)
        }
    }

    /// Closes capture, wipes internal filter state, and transfers sole ownership
    /// of the captured `ErasablePCMBuffer` to the caller (zero copies / zero CoW).
    func takeCapture() -> (sample: Sample, buffer: ErasablePCMBuffer?) {
        storage.withLockUnchecked { state in
            state.closed = true
            let captured = state.buffer
            state.buffer = nil
            Self.wipeFilterState(&state)
            return (state.sample, captured)
        }
    }

    /// Closes capture and zeroes all remaining audio samples and filter state in place.
    func clear() {
        storage.withLockUnchecked { state in
            state.closed = true
            state.buffer?.erase()
            state.buffer = nil
            Self.wipeFilterState(&state)
        }
    }

    private static func wipeFilterState(_ state: inout Storage) {
        if let setup = state.aaSetup {
            vDSP_biquad_DestroySetup(setup)
            state.aaSetup = nil
        }
        state.aaDelay.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress { _ = memset_s(base, raw.count, 0, raw.count) }
        }
        state.aaScratch?.erase()
        state.aaScratch = nil
    }
}

/// Pure in-memory vocal conditioning (0 external dependencies, built-in
/// Accelerate/vDSP) operating strictly on `ErasablePCMBuffer` so intermediate
/// and source allocations are explicitly zeroed in place with `memset_s`.
enum LyricAudioProcessor {
    /// Applies DC removal, 2nd-order Butterworth vocal bandpass (180 Hz – 4.2 kHz),
    /// active-frame automatic gain normalization (target -16 dBFS, max +27.6 dB),
    /// and soft peak limiting into a newly owned `ErasablePCMBuffer`.
    /// All temporary DSP buffers are erased in place before returning.
    static func enhanceForVocals(
        _ source: ErasablePCMBuffer,
        sampleRate: Double = LyricAudioCaptureBuffer.targetSampleRate
    ) -> ErasablePCMBuffer {
        let count = source.count
        let output = ErasablePCMBuffer(capacity: count)
        guard count > 0 else { return output }
        guard count >= 64, sampleRate >= 8_000 else {
            source.withReadAccess { src in
                if let base = src.baseAddress {
                    output.append(from: base, count: src.count)
                }
            }
            return output
        }

        let work = ErasablePCMBuffer(capacity: count)
        defer { work.erase() }

        // 1. Copy input & remove DC bias.
        source.withReadAccess { src in
            guard let srcBase = src.baseAddress else { return }
            work.withMutableAccess { dst in
                guard let dstBase = dst.baseAddress else { return }
                dstBase.update(from: srcBase, count: count)
                var mean: Float = 0
                vDSP_meanv(dstBase, 1, &mean, vDSP_Length(count))
                var negMean = -mean
                vDSP_vsadd(dstBase, 1, &negMean, dstBase, 1, vDSP_Length(count))
            }
        }
        work.setCount(count)

        // 2. Two-section cascaded Butterworth bandpass (HP 180 Hz + LP 4200 Hz).
        let hp = butterworthHighPassCoefficients(cutoff: 180, sampleRate: sampleRate)
        let lp = butterworthLowPassCoefficients(cutoff: min(4_200, sampleRate * 0.45), sampleRate: sampleRate)
        let coefficients = hp + lp
        if let setup = vDSP_biquad_CreateSetup(coefficients, 2) {
            defer { vDSP_biquad_DestroySetup(setup) }
            var delay = [Float](repeating: 0, count: 2 * 2 + 2)
            defer {
                delay.withUnsafeMutableBytes { raw in
                    if let base = raw.baseAddress { _ = memset_s(base, raw.count, 0, raw.count) }
                }
            }
            work.withReadAccess { src in
                guard let srcBase = src.baseAddress else { return }
                output.withMutableAccess { dst in
                    guard let dstBase = dst.baseAddress else { return }
                    vDSP_biquad(setup, &delay, srcBase, 1, dstBase, 1, vDSP_Length(count))
                }
            }
        } else {
            work.withReadAccess { src in
                if let srcBase = src.baseAddress {
                    output.withMutableAccess { dst in
                        dst.baseAddress?.update(from: srcBase, count: count)
                    }
                }
            }
        }
        output.setCount(count)

        // 3. Active-frame RMS estimation (50 ms blocks above -60 dBFS) + AGC + soft limiter.
        let blockSize = max(1, Int(sampleRate * 0.05))
        output.withMutableAccess { buf in
            guard let base = buf.baseAddress else { return }
            var activeEnergy: Double = 0
            var activeBlocks = 0
            var offset = 0
            while offset < count {
                let len = min(blockSize, count - offset)
                var rms: Float = 0
                vDSP_rmsqv(base.advanced(by: offset), 1, &rms, vDSP_Length(len))
                if rms > 0.001 {
                    activeEnergy += Double(rms * rms)
                    activeBlocks += 1
                }
                offset += len
            }
            let activeRMS: Float
            if activeBlocks > 0 {
                activeRMS = Float(sqrt(activeEnergy / Double(activeBlocks)))
            } else {
                var wholeRMS: Float = 0
                vDSP_rmsqv(base, 1, &wholeRMS, vDSP_Length(count))
                activeRMS = wholeRMS
            }

            if activeRMS > 0.0001 {
                var gain = min(Float(24.0), max(Float(0.5), Float(0.16) / activeRMS))
                vDSP_vsmul(base, 1, &gain, base, 1, vDSP_Length(count))
            }

            for i in 0..<count {
                let x = base[i]
                if !x.isFinite {
                    base[i] = 0
                } else if abs(x) > 0.85 {
                    let sign: Float = x >= 0 ? 1 : -1
                    let excess = (abs(x) - 0.85) / 0.13
                    base[i] = sign * (0.85 + 0.13 * tanhf(excess))
                }
            }
        }
        return output
    }

    /// Convenience `[Float]` wrapper (for pure unit tests); wipes internal buffers in place.
    static func enhanceForVocals(_ input: [Float], sampleRate: Double = LyricAudioCaptureBuffer.targetSampleRate) -> [Float] {
        guard !input.isEmpty else { return [] }
        let src = ErasablePCMBuffer(capacity: input.count)
        defer { src.erase() }
        input.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress { src.append(from: base, count: ptr.count) }
        }
        let enhanced = enhanceForVocals(src, sampleRate: sampleRate)
        defer { enhanced.erase() }
        return enhanced.withReadAccess { Array($0) }
    }

    /// Wraps `ErasablePCMBuffer` into an `AVAudioPCMBuffer`, converting to
    /// `targetFormat` when provided and erasing the intermediate source buffer.
    static func makePCMBuffer(
        from source: ErasablePCMBuffer,
        sampleRate: Double = LyricAudioCaptureBuffer.targetSampleRate,
        targetFormat: AVAudioFormat? = nil
    ) -> AVAudioPCMBuffer? {
        let count = source.count
        guard count > 0,
              let srcFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: AVAudioFrameCount(count)),
              let dstChannel = srcBuffer.floatChannelData?[0] else { return nil }
        var copied = 0
        source.withReadAccess { ptr in
            if let base = ptr.baseAddress, ptr.count > 0 {
                copied = min(count, ptr.count)
                dstChannel.update(from: base, count: copied)
            }
        }
        guard copied > 0 else {
            erasePCMBuffer(srcBuffer)
            return nil
        }
        srcBuffer.frameLength = AVAudioFrameCount(copied)
        guard let targetFormat, targetFormat != srcFormat else { return srcBuffer }
        defer { erasePCMBuffer(srcBuffer) }
        guard let converter = AVAudioConverter(from: srcFormat, to: targetFormat) else { return nil }
        let ratio = targetFormat.sampleRate / srcFormat.sampleRate
        let outCapacity = max(1, AVAudioFrameCount(ceil(Double(count) * ratio)) + 1024)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else { return nil }
        var consumed = false
        var convError: NSError?
        converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return srcBuffer
        }
        guard convError == nil, outBuffer.frameLength > 0 else {
            erasePCMBuffer(outBuffer)
            return nil
        }
        return outBuffer
    }

    /// Explicitly zeroes every channel sample buffer inside an `AVAudioPCMBuffer` in place.
    static func erasePCMBuffer(_ buffer: AVAudioPCMBuffer) {
        let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        for idx in 0..<list.count {
            let byteCount = Int(list[idx].mDataByteSize)
            if let ptr = list[idx].mData, byteCount > 0 {
                _ = memset_s(ptr, byteCount, 0, byteCount)
            }
        }
        buffer.frameLength = 0
    }

    // RBJ Audio EQ Cookbook 2nd-order Butterworth coefficients [b0, b1, b2, a1, a2]
    // in the exact order expected by `vDSP_biquad_CreateSetup`.
    static func butterworthHighPassCoefficients(cutoff: Double, sampleRate: Double, q: Double = 1.0 / sqrt(2.0)) -> [Double] {
        let w0 = 2.0 * Double.pi * cutoff / sampleRate
        let cosW0 = cos(w0)
        let alpha = sin(w0) / (2.0 * q)
        let a0 = 1.0 + alpha
        let b0 = ((1.0 + cosW0) / 2.0) / a0
        let b1 = (-(1.0 + cosW0)) / a0
        let b2 = ((1.0 + cosW0) / 2.0) / a0
        let a1 = (-2.0 * cosW0) / a0
        let a2 = (1.0 - alpha) / a0
        return [b0, b1, b2, a1, a2]
    }

    static func butterworthLowPassCoefficients(cutoff: Double, sampleRate: Double, q: Double = 1.0 / sqrt(2.0)) -> [Double] {
        let w0 = 2.0 * Double.pi * cutoff / sampleRate
        let cosW0 = cos(w0)
        let alpha = sin(w0) / (2.0 * q)
        let a0 = 1.0 + alpha
        let b0 = ((1.0 - cosW0) / 2.0) / a0
        let b1 = (1.0 - cosW0) / a0
        let b2 = ((1.0 - cosW0) / 2.0) / a0
        let a1 = (-2.0 * cosW0) / a0
        let a2 = (1.0 - alpha) / a0
        return [b0, b1, b2, a1, a2]
    }
}
