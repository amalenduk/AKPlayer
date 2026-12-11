//
//   AKAudioTapProcessor.swift
//   AKPlayer
//
//   Copyright (c) 2020 Amalendu Kar. All rights reserved.
//   Licensed under the MIT license. See LICENSE file in the project root.
//

import Accelerate
import AVFoundation
import Foundation
import MediaToolbox
import os

// MARK: - AKEqualizerSettings

/// Real-time graphic equalizer configuration applied by `AKAudioTapProcessor`.
public struct AKEqualizerSettings: Sendable, Equatable, Hashable {
    /// Gain definition for an individual equalizer frequency band.
    public struct Band: Sendable, Equatable, Hashable {
        /// Center frequency in Hz (e.g. `32`, `64`, ..., `16000`).
        public let frequency: Double
        /// Gain in decibels (`-12.0 ... +12.0`).
        public let gain: Float

        public init(frequency: Double, gain: Float) {
            self.frequency = frequency
            self.gain = gain
        }
    }

    /// Whether graphic equalization and preamp scaling are active.
    public var isEnabled: Bool
    /// Master preamp gain in decibels (`-12.0 ... +12.0`) applied before band filters.
    public var preampGain: Float
    /// Ordered graphic equalizer band definitions.
    public var bands: [Band]

    public init(
        isEnabled: Bool = false,
        preampGain: Float = 0.0,
        bands: [Band] = []
    ) {
        self.isEnabled = isEnabled
        self.preampGain = preampGain
        self.bands = bands
    }
}

// MARK: - AKAudioTapEvent

/// Events emitted by `AKAudioTapProcessor` during real-time digital signal processing.
public enum AKAudioTapEvent: Sendable, Equatable {
    /// Emitted when real-time frequency spectrum magnitudes are updated.
    /// Values are normalized between `0.0` and `1.0` across 32 logarithmic frequency bands.
    case spectrumDidUpdate([Float])

    /// Emitted when a silence state transition occurs.
    /// - Parameters:
    ///   - isSilent: `true` if sustained silence is detected, `false` when active sound resumes.
    ///   - rms: The current root-mean-square audio energy level.
    case silenceDidDetect(isSilent: Bool, rms: Float)
}

// MARK: - Biquad DSP Primitives (Real-Time Safe)

private let kMaxEqualizerBands = 16
private let kDefaultChannelCapacity = 8

private struct BiquadCoefficients: Sendable {
    var b0: Float = 1.0
    var b1: Float = 0.0
    var b2: Float = 0.0
    var a1: Float = 0.0
    var a2: Float = 0.0

    var isBypass: Bool {
        b0 == 1.0 && b1 == 0.0 && b2 == 0.0 && a1 == 0.0 && a2 == 0.0
    }

    static let identity = BiquadCoefficients()

    /// Audio EQ Cookbook peaking EQ biquad filter at `frequency` Hz with `gainDB` dB boost/cut.
    static func peaking(
        frequency: Double,
        gainDB: Float,
        q: Float,
        sampleRate: Double
    ) -> BiquadCoefficients {
        guard abs(gainDB) >= 0.01 else { return .identity }
        let sr = sampleRate > 0 ? sampleRate : 44100.0
        let f0 = max(20.0, min(sr * 0.45, frequency))
        let a = powf(10.0, gainDB / 40.0)
        let w0 = 2.0 * Float.pi * Float(f0 / sr)
        let alpha = sinf(w0) / (2.0 * max(0.25, q))
        let cosw0 = cosf(w0)

        let b0 = 1.0 + alpha * a
        let b1 = -2.0 * cosw0
        let b2 = 1.0 - alpha * a
        let a0 = 1.0 + alpha / a
        let a1 = -2.0 * cosw0
        let a2 = 1.0 - alpha / a

        return BiquadCoefficients(
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0
        )
    }
}

private struct BiquadState {
    var z1: Float = 0.0
    var z2: Float = 0.0
}

/// Fixed-capacity inline table of active EQ biquads so real-time audio callbacks perform zero
/// allocations.
private struct EqualizerCoefficientsTable {
    private var slots: (
        BiquadCoefficients, BiquadCoefficients, BiquadCoefficients, BiquadCoefficients,
        BiquadCoefficients, BiquadCoefficients, BiquadCoefficients, BiquadCoefficients,
        BiquadCoefficients, BiquadCoefficients, BiquadCoefficients, BiquadCoefficients,
        BiquadCoefficients, BiquadCoefficients, BiquadCoefficients, BiquadCoefficients
    ) = (
        .identity, .identity, .identity, .identity,
        .identity, .identity, .identity, .identity,
        .identity, .identity, .identity, .identity,
        .identity, .identity, .identity, .identity
    )
    private(set) var count = 0

    mutating func rebuild(bands: [AKEqualizerSettings.Band], sampleRate: Double) {
        count = 0
        for band in bands.prefix(kMaxEqualizerBands) {
            let coeffs = BiquadCoefficients.peaking(
                frequency: band.frequency,
                gainDB: band.gain,
                q: 1.41,
                sampleRate: sampleRate
            )
            guard !coeffs.isBypass else { continue }
            setSlot(coeffs, at: count)
            count += 1
        }
    }

    func coefficient(at index: Int) -> BiquadCoefficients {
        withUnsafeBytes(of: slots) { raw in
            raw.bindMemory(to: BiquadCoefficients.self)[index]
        }
    }

    private mutating func setSlot(_ value: BiquadCoefficients, at index: Int) {
        withUnsafeMutableBytes(of: &slots) { raw in
            raw.bindMemory(to: BiquadCoefficients.self)[index] = value
        }
    }
}

private struct AudioDSPParameters {
    var boostFactor: Float = 1.0
    var isSmartSpeedEnabled = false
    var isDialogueClarityEnabled = false
    var isEqualizerEnabled = false
    var preampLinear: Float = 1.0
    var silenceThresholdRMS: Float = 0.01
    var silenceDurationThreshold: TimeInterval = 0.15
    var dialogueCoeffs: BiquadCoefficients = .identity
    var eqTable = EqualizerCoefficientsTable()
}

// MARK: - AKAudioTapContext (Shared Thread-Safe Parameter & FFT State)

private final class AKAudioTapContext: @unchecked Sendable {
    private let parameterLock = OSAllocatedUnfairLock()
    private var params = AudioDSPParameters()
    private var equalizerConfig = AKEqualizerSettings()
    private var sampleRate = 44100.0

    // FFT & Spectrum Analysis (only used inside audio process callbacks or under fftLock)
    private let fftLock = OSAllocatedUnfairLock()
    let fftSize = 1024
    let bandCount = 32
    var fftSetup: vDSP_DFT_Setup?
    var window: [Float]
    var inputReal: [Float]
    var inputImag: [Float]
    var outputReal: [Float]
    var outputImag: [Float]
    var magnitudes: [Float]
    var smoothedBands: [Float]
    var lastDispatchTimestamp: TimeInterval = 0

    let eventBroadcaster: AKEventBroadcaster<AKAudioTapEvent>

    init(eventBroadcaster: AKEventBroadcaster<AKAudioTapEvent>) {
        self.eventBroadcaster = eventBroadcaster
        let size = 1024
        let bands = 32
        self.fftSetup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD)

        var win = [Float](repeating: 0, count: size)
        vDSP_hann_window(&win, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        self.window = win

        self.inputReal = [Float](repeating: 0, count: size)
        self.inputImag = [Float](repeating: 0, count: size)
        self.outputReal = [Float](repeating: 0, count: size)
        self.outputImag = [Float](repeating: 0, count: size)
        self.magnitudes = [Float](repeating: 0, count: size / 2)
        self.smoothedBands = [Float](repeating: 0, count: bands)

        rebuildCoefficientsLocked(sampleRate: 44100.0)
    }

    deinit {
        if let setup = fftSetup {
            vDSP_DFT_DestroySetup(setup)
        }
    }

    func snapshotParameters() -> AudioDSPParameters {
        parameterLock.withLock { params }
    }

    func updateSampleRate(_ newSampleRate: Double) {
        let sr = newSampleRate > 0 ? newSampleRate : 44100.0
        parameterLock.withLock {
            guard abs(sampleRate - sr) > 1.0 else { return }
            sampleRate = sr
            rebuildCoefficientsLocked(sampleRate: sr)
        }
    }

    var audioBoost: Float {
        get { parameterLock.withLock { params.boostFactor } }
        set {
            let clamped = max(1.0, min(2.0, newValue))
            parameterLock.withLock { params.boostFactor = clamped }
        }
    }

    var isSmartSpeedEnabled: Bool {
        get { parameterLock.withLock { params.isSmartSpeedEnabled } }
        set { parameterLock.withLock { params.isSmartSpeedEnabled = newValue } }
    }

    var isDialogueClarityEnabled: Bool {
        get { parameterLock.withLock { params.isDialogueClarityEnabled } }
        set { parameterLock.withLock { params.isDialogueClarityEnabled = newValue } }
    }

    var equalizerSettings: AKEqualizerSettings {
        get { parameterLock.withLock { equalizerConfig } }
        set {
            let sanitized = AKEqualizerSettings(
                isEnabled: newValue.isEnabled,
                preampGain: max(-12.0, min(12.0, newValue.preampGain)),
                bands: newValue.bands.prefix(kMaxEqualizerBands).map {
                    AKEqualizerSettings.Band(
                        frequency: $0.frequency,
                        gain: max(-12.0, min(12.0, $0.gain))
                    )
                }
            )
            parameterLock.withLock {
                equalizerConfig = sanitized
                params.isEqualizerEnabled = sanitized.isEnabled
                params.preampLinear = sanitized.isEnabled
                    ? powf(10.0, sanitized.preampGain / 20.0)
                    : 1.0
                params.eqTable.rebuild(bands: sanitized.bands, sampleRate: sampleRate)
            }
        }
    }

    var silenceThresholdRMS: Float {
        get { parameterLock.withLock { params.silenceThresholdRMS } }
        set { parameterLock.withLock { params.silenceThresholdRMS = max(0.0001, newValue) } }
    }

    var silenceDurationThreshold: TimeInterval {
        get { parameterLock.withLock { params.silenceDurationThreshold } }
        set { parameterLock.withLock { params.silenceDurationThreshold = max(0.05, newValue) } }
    }

    var currentSpectrum: [Float] {
        fftLock.withLock { smoothedBands }
    }

    private func rebuildCoefficientsLocked(sampleRate sr: Double) {
        params.dialogueCoeffs = BiquadCoefficients.peaking(
            frequency: 2000.0,
            gainDB: 5.0,
            q: 1.2,
            sampleRate: sr
        )
        params.eqTable.rebuild(bands: equalizerConfig.bands, sampleRate: sr)
    }

    func analyzeSpectrum(samples: UnsafePointer<Float>, stride: Int, frameCount: Int) {
        guard frameCount > 0 else { return }
        let processLength = min(frameCount, fftSize)
        guard processLength >= 64 else { return }

        fftLock.lock()
        defer { fftLock.unlock() }
        guard let fftSetup else { return }

        for i in 0 ..< processLength {
            inputReal[i] = samples[i * stride] * window[i]
        }
        if processLength < fftSize {
            for i in processLength ..< fftSize {
                inputReal[i] = 0
            }
        }
        vDSP_vclr(&inputImag, 1, vDSP_Length(fftSize))

        vDSP_DFT_Execute(fftSetup, &inputReal, &inputImag, &outputReal, &outputImag)

        let halfSize = fftSize / 2
        for i in 0 ..< halfSize {
            let r = outputReal[i]
            let im = outputImag[i]
            magnitudes[i] = sqrtf(r * r + im * im) / Float(halfSize)
        }

        for b in 0 ..< bandCount {
            let startBin = Int(pow(Double(halfSize), Double(b) / Double(bandCount)))
            let endBin = max(
                startBin + 1,
                Int(pow(Double(halfSize), Double(b + 1) / Double(bandCount)))
            )
            let actualEnd = min(endBin, halfSize)
            let binSpan = max(1, actualEnd - startBin)

            var sum: Float = 0
            for k in startBin ..< actualEnd {
                sum += magnitudes[k]
            }
            let rawBand = min(1.0, (sum / Float(binSpan)) * 3.5)
            smoothedBands[b] = max(rawBand, smoothedBands[b] * 0.80)
        }

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastDispatchTimestamp >= 0.025 {
            lastDispatchTimestamp = now
            eventBroadcaster.send(.spectrumDidUpdate(smoothedBands))
        }
    }
}

// MARK: - Per-Tap Instance Storage (No Cross-Item Shared Delay Lines)

private final class AKTapInstanceStorage: @unchecked Sendable {
    let context: AKAudioTapContext
    var sampleRate = 44100.0
    var isSupportedFloat32 = false
    var isInterleaved = false
    var channelsPerFrame = 2

    var dialogueStates: [BiquadState]
    var eqStates: [BiquadState]

    var silenceFramesAccumulated = 0
    var isCurrentlySilent = false

    init(context: AKAudioTapContext) {
        self.context = context
        self.dialogueStates = [BiquadState](
            repeating: BiquadState(),
            count: kDefaultChannelCapacity
        )
        self.eqStates = [BiquadState](
            repeating: BiquadState(),
            count: kDefaultChannelCapacity * kMaxEqualizerBands
        )
    }

    func prepare(channelCount: Int, sampleRate: Double, isFloat32: Bool, isInterleaved: Bool) {
        self.sampleRate = sampleRate > 0 ? sampleRate : 44100.0
        self.isSupportedFloat32 = isFloat32
        self.isInterleaved = isInterleaved
        self.channelsPerFrame = max(1, channelCount)
        ensureChannelCapacity(channelsPerFrame)
        resetFilterStates()
    }

    func resetFilterStates() {
        for i in dialogueStates.indices {
            dialogueStates[i] = BiquadState()
        }
        for i in eqStates.indices {
            eqStates[i] = BiquadState()
        }
        silenceFramesAccumulated = 0
        isCurrentlySilent = false
    }

    private func ensureChannelCapacity(_ channels: Int) {
        if dialogueStates.count < channels {
            dialogueStates = [BiquadState](repeating: BiquadState(), count: channels)
        }
        let neededEQSlots = channels * kMaxEqualizerBands
        if eqStates.count < neededEQSlots {
            eqStates = [BiquadState](repeating: BiquadState(), count: neededEQSlots)
        }
    }
}

// MARK: - Real-Time DSP Kernel

private func akProcessAudioBuffers(
    buffers: UnsafeMutableAudioBufferListPointer,
    frameCount: Int,
    isInterleaved: Bool,
    channelsPerFrame: Int,
    params: AudioDSPParameters,
    storage: AKTapInstanceStorage
) {
    let shouldLimit = params.isEqualizerEnabled
        || params.isDialogueClarityEnabled
        || params.boostFactor > 1.001

    if isInterleaved, let firstBuffer = buffers.first, let mData = firstBuffer.mData {
        let channels = max(1, channelsPerFrame)
        let requiredBytes = frameCount * channels * MemoryLayout<Float>.size
        guard Int(firstBuffer.mDataByteSize) >= requiredBytes else { return }
        let base = mData.assumingMemoryBound(to: Float.self)

        var maxChannelRMS: Float = 0.0
        var sumRMS: Float = 0.0
        for ch in 0 ..< channels {
            let channelPtr = base.advanced(by: ch)
            processChannelBuffer(
                samples: channelPtr,
                stride: channels,
                frameCount: frameCount,
                channelIndex: ch,
                params: params,
                storage: storage
            )
            var chRMS: Float = 0.0
            vDSP_rmsqv(channelPtr, vDSP_Stride(channels), &chRMS, vDSP_Length(frameCount))
            maxChannelRMS = max(maxChannelRMS, chRMS)
            sumRMS += chRMS
        }

        if params.isDialogueClarityEnabled, maxChannelRMS > 0.35 {
            var comp = max(0.4, 0.35 / maxChannelRMS)
            vDSP_vsmul(base, 1, &comp, base, 1, vDSP_Length(frameCount * channels))
        }

        if params.boostFactor > 1.001 {
            var factor = params.boostFactor
            vDSP_vsmul(base, 1, &factor, base, 1, vDSP_Length(frameCount * channels))
        }

        if shouldLimit {
            applySoftClipLimiter(samples: base, stride: 1, frameCount: frameCount * channels)
        }

        let avgRMS = sumRMS / Float(channels)
        akUpdateSilenceDetection(
            avgRMS: avgRMS,
            frameCount: frameCount,
            params: params,
            storage: storage
        )
        storage.context.analyzeSpectrum(samples: base, stride: channels, frameCount: frameCount)
        return
    }

    // Non-interleaved float32 buffers (one buffer per channel)
    let requiredBytes = frameCount * MemoryLayout<Float>.size
    var maxChannelRMS: Float = 0.0
    for (channelIndex, buffer) in buffers.enumerated() {
        guard let mData = buffer.mData, Int(buffer.mDataByteSize) >= requiredBytes else { continue }
        let samples = mData.assumingMemoryBound(to: Float.self)
        processChannelBuffer(
            samples: samples,
            stride: 1,
            frameCount: frameCount,
            channelIndex: channelIndex,
            params: params,
            storage: storage
        )
        if params.isDialogueClarityEnabled {
            var chRMS: Float = 0.0
            vDSP_rmsqv(samples, 1, &chRMS, vDSP_Length(frameCount))
            maxChannelRMS = max(maxChannelRMS, chRMS)
        }
    }

    let compressionFactor: Float = (params.isDialogueClarityEnabled && maxChannelRMS > 0.35)
        ? max(0.4, 0.35 / maxChannelRMS)
        : 1.0

    var totalRMS: Float = 0.0
    var activeChannels = 0
    for buffer in buffers {
        guard let mData = buffer.mData, Int(buffer.mDataByteSize) >= requiredBytes else { continue }
        let samples = mData.assumingMemoryBound(to: Float.self)

        if compressionFactor < 0.999 {
            var comp = compressionFactor
            vDSP_vsmul(samples, 1, &comp, samples, 1, vDSP_Length(frameCount))
        }

        if params.boostFactor > 1.001 {
            var factor = params.boostFactor
            vDSP_vsmul(samples, 1, &factor, samples, 1, vDSP_Length(frameCount))
        }

        if shouldLimit {
            applySoftClipLimiter(samples: samples, stride: 1, frameCount: frameCount)
        }

        var rms: Float = 0.0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(frameCount))
        totalRMS += rms
        activeChannels += 1
    }

    let avgRMS = activeChannels > 0 ? (totalRMS / Float(activeChannels)) : 0.0
    akUpdateSilenceDetection(
        avgRMS: avgRMS,
        frameCount: frameCount,
        params: params,
        storage: storage
    )

    if let firstBuffer = buffers.first,
       let mData = firstBuffer.mData,
       Int(firstBuffer.mDataByteSize) >= requiredBytes
    {
        let samples = mData.assumingMemoryBound(to: Float.self)
        storage.context.analyzeSpectrum(samples: samples, stride: 1, frameCount: frameCount)
    }
}

private func akUpdateSilenceDetection(
    avgRMS: Float,
    frameCount: Int,
    params: AudioDSPParameters,
    storage: AKTapInstanceStorage
) {
    guard params.isSmartSpeedEnabled else {
        if storage.isCurrentlySilent {
            storage.isCurrentlySilent = false
            storage.silenceFramesAccumulated = 0
            storage.context.eventBroadcaster.send(.silenceDidDetect(isSilent: false, rms: avgRMS))
        }
        return
    }

    if avgRMS < params.silenceThresholdRMS {
        storage.silenceFramesAccumulated += frameCount
        let durationInSilence = Double(storage.silenceFramesAccumulated) / storage.sampleRate
        if durationInSilence >= params.silenceDurationThreshold, !storage.isCurrentlySilent {
            storage.isCurrentlySilent = true
            storage.context.eventBroadcaster.send(.silenceDidDetect(isSilent: true, rms: avgRMS))
        }
    } else {
        storage.silenceFramesAccumulated = 0
        if storage.isCurrentlySilent {
            storage.isCurrentlySilent = false
            storage.context.eventBroadcaster.send(.silenceDidDetect(isSilent: false, rms: avgRMS))
        }
    }
}

private func applyBiquad(
    samples: UnsafeMutablePointer<Float>,
    stride: Int,
    frameCount: Int,
    coeffs: BiquadCoefficients,
    state: inout BiquadState
) {
    let b0 = coeffs.b0
    let b1 = coeffs.b1
    let b2 = coeffs.b2
    let a1 = coeffs.a1
    let a2 = coeffs.a2
    var z1 = state.z1
    var z2 = state.z2

    if stride == 1 {
        for i in 0 ..< frameCount {
            let x = samples[i]
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            samples[i] = y
        }
    } else {
        for i in 0 ..< frameCount {
            let idx = i * stride
            let x = samples[idx]
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            samples[idx] = y
        }
    }

    state.z1 = z1
    state.z2 = z2
}

private func applySoftClipLimiter(
    samples: UnsafeMutablePointer<Float>,
    stride: Int,
    frameCount: Int
) {
    if stride == 1 {
        for i in 0 ..< frameCount {
            let s = samples[i]
            if s > 0.95 {
                samples[i] = 0.95 + 0.05 * tanhf((s - 0.95) / 0.05)
            } else if s < -0.95 {
                samples[i] = -0.95 + 0.05 * tanhf((s + 0.95) / 0.05)
            }
        }
    } else {
        for i in 0 ..< frameCount {
            let idx = i * stride
            let s = samples[idx]
            if s > 0.95 {
                samples[idx] = 0.95 + 0.05 * tanhf((s - 0.95) / 0.05)
            } else if s < -0.95 {
                samples[idx] = -0.95 + 0.05 * tanhf((s + 0.95) / 0.05)
            }
        }
    }
}

private func processChannelBuffer(
    samples: UnsafeMutablePointer<Float>,
    stride: Int,
    frameCount: Int,
    channelIndex: Int,
    params: AudioDSPParameters,
    storage: AKTapInstanceStorage
) {
    // 1. 10-Band Graphic Equalizer + Preamp Gain
    if params.isEqualizerEnabled {
        if abs(params.preampLinear - 1.0) > 0.001 {
            var preamp = params.preampLinear
            vDSP_vsmul(
                samples,
                vDSP_Stride(stride),
                &preamp,
                samples,
                vDSP_Stride(stride),
                vDSP_Length(frameCount)
            )
        }

        let eqCount = params.eqTable.count
        if eqCount > 0, channelIndex < storage.dialogueStates.count {
            let baseSlot = channelIndex * kMaxEqualizerBands
            for bandIdx in 0 ..< eqCount {
                let coeffs = params.eqTable.coefficient(at: bandIdx)
                applyBiquad(
                    samples: samples,
                    stride: stride,
                    frameCount: frameCount,
                    coeffs: coeffs,
                    state: &storage.eqStates[baseSlot + bandIdx]
                )
            }
        }
    }

    // 2. Dialogue Clarity (Voice Boost ~2 kHz peaking filter)
    if params.isDialogueClarityEnabled, channelIndex < storage.dialogueStates.count {
        applyBiquad(
            samples: samples,
            stride: stride,
            frameCount: frameCount,
            coeffs: params.dialogueCoeffs,
            state: &storage.dialogueStates[channelIndex]
        )
    }
}

// MARK: - AKAudioTapProcessor

/// Real-time audio digital signal processing engine attached to `AVPlayerItem` via
/// `MTAudioProcessingTap`.
///
/// Powers four core media enhancements:
/// 1. **10-Band Graphic Equalizer + Preamp**: Cascaded RBJ peaking biquad filters.
/// 2. **Audio Boost (Up to 200%)**: Software volume gain scaling float PCM samples with smooth
///    soft-clipping limiter.
/// 3. **Dialogue Clarity (Voice Boost)**: Vocal formant peaking (~2 kHz) and dynamic compression.
/// 4. **Smart Speed & Real-Time Spectrum**: Sub-millisecond RMS silence detection and vDSP DFT.
public final class AKAudioTapProcessor: @unchecked Sendable {
    // MARK: - Events

    /// Asynchronous stream of real-time audio tap processing events.
    public var events: AsyncStream<AKAudioTapEvent> {
        eventBroadcaster.makeStream(bufferingPolicy: .bufferingNewest(20))
    }

    // MARK: - Public Properties

    /// Software volume boost factor (`1.0` ... `2.0`).
    public var audioBoost: Float {
        get { context.audioBoost }
        set { context.audioBoost = newValue }
    }

    /// Flag enabling or disabling Smart Speed silence detection.
    public var isSmartSpeedEnabled: Bool {
        get { context.isSmartSpeedEnabled }
        set { context.isSmartSpeedEnabled = newValue }
    }

    /// Indicates whether Dialogue Clarity (voice boost & background suppression) is enabled.
    public var isDialogueClarityEnabled: Bool {
        get { context.isDialogueClarityEnabled }
        set { context.isDialogueClarityEnabled = newValue }
    }

    /// Current graphic equalizer & preamp settings applied during real-time processing.
    public var equalizerSettings: AKEqualizerSettings {
        get { context.equalizerSettings }
        set { context.equalizerSettings = newValue }
    }

    /// Whether any DSP feature requires attaching `AVMutableAudioMix` to the active `AVPlayerItem`.
    /// When `false`, leaving `audioMix == nil` preserves native Spatial Audio / Dolby Atmos and
    /// multichannel wired output.
    public var requiresProcessing: Bool {
        let params = context.snapshotParameters()
        return params.boostFactor > 1.001
            || params.isSmartSpeedEnabled
            || params.isDialogueClarityEnabled
            || params.isEqualizerEnabled
    }

    /// The root-mean-square (RMS) amplitude threshold below which audio is classified as silent.
    public var silenceThresholdRMS: Float {
        get { context.silenceThresholdRMS }
        set { context.silenceThresholdRMS = newValue }
    }

    /// Minimum continuous duration of silence (in seconds) required before triggering transition.
    public var silenceDurationThreshold: TimeInterval {
        get { context.silenceDurationThreshold }
        set { context.silenceDurationThreshold = newValue }
    }

    /// Current frequency spectrum band magnitudes (`0.0 ... 1.0`).
    public var currentSpectrum: [Float] {
        context.currentSpectrum
    }

    /// Indicates whether audio is currently detected as silent.
    public var isSilence: Bool {
        lastStorage?.isCurrentlySilent ?? false
    }

    // MARK: - Internal Storage

    private let eventBroadcaster: AKEventBroadcaster<AKAudioTapEvent>
    private let context: AKAudioTapContext
    private weak var activeItem: AVPlayerItem?
    private weak var lastStorage: AKTapInstanceStorage?

    // MARK: - Initialization

    /// Initializes a new audio tap processor.
    public init() {
        let broadcaster = AKEventBroadcaster<AKAudioTapEvent>()
        self.eventBroadcaster = broadcaster
        self.context = AKAudioTapContext(eventBroadcaster: broadcaster)
    }

    deinit {
        activeItem = nil
        eventBroadcaster.finish()
    }

    // MARK: - Per-Item Tap Factory

    private func makeTap() -> (tap: MTAudioProcessingTap, storage: AKTapInstanceStorage)? {
        let storage = AKTapInstanceStorage(context: context)
        let unmanagedStorage = Unmanaged.passRetained(storage)

        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: unmanagedStorage.toOpaque(),
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let clientInfo = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<AKTapInstanceStorage>.fromOpaque(clientInfo).release()
            },
            prepare: { tap, _, processingFormat in
                let clientInfo = MTAudioProcessingTapGetStorage(tap)
                let storage = Unmanaged<AKTapInstanceStorage>.fromOpaque(clientInfo)
                    .takeUnretainedValue()
                let fmt = processingFormat.pointee
                let isFloat32 = fmt.mFormatID == kAudioFormatLinearPCM
                    && (fmt.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                    && fmt.mBitsPerChannel == 32
                let isInterleaved = (fmt.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
                let sr = fmt.mSampleRate > 0 ? fmt.mSampleRate : 44100.0
                storage.prepare(
                    channelCount: Int(fmt.mChannelsPerFrame),
                    sampleRate: sr,
                    isFloat32: isFloat32,
                    isInterleaved: isInterleaved
                )
                storage.context.updateSampleRate(sr)
            },
            unprepare: { tap in
                let clientInfo = MTAudioProcessingTapGetStorage(tap)
                let storage = Unmanaged<AKTapInstanceStorage>.fromOpaque(clientInfo)
                    .takeUnretainedValue()
                storage.resetFilterStates()
            },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let clientInfo = MTAudioProcessingTapGetStorage(tap)
                let storage = Unmanaged<AKTapInstanceStorage>.fromOpaque(clientInfo)
                    .takeUnretainedValue()

                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    numberFrames,
                    bufferListInOut,
                    flagsOut,
                    nil,
                    numberFramesOut
                )
                guard status == noErr else { return }

                let frameCount = min(Int(numberFrames), Int(numberFramesOut.pointee))
                guard frameCount > 0, storage.isSupportedFloat32 else { return }

                let buffers = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                guard !buffers.isEmpty else { return }

                let params = storage.context.snapshotParameters()
                akProcessAudioBuffers(
                    buffers: buffers,
                    frameCount: frameCount,
                    isInterleaved: storage.isInterleaved,
                    channelsPerFrame: storage.channelsPerFrame,
                    params: params,
                    storage: storage
                )
            }
        )

        var newTap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PreEffects,
            &newTap
        )
        guard status == noErr, let newTap else {
            unmanagedStorage.release()
            return nil
        }
        return (newTap, storage)
    }

    // MARK: - Testable DSP Entry Point

    /// Processes a single mono buffer directly using the current DSP configuration.
    /// Used by unit tests to verify EQ, preamp, Dialogue Clarity, and Boost behavior
    /// deterministically.
    func processPCMBufferForTesting(_ samples: inout [Float], sampleRate: Double = 44100.0) {
        guard !samples.isEmpty else { return }
        context.updateSampleRate(sampleRate)
        let storage = AKTapInstanceStorage(context: context)
        storage.prepare(
            channelCount: 1,
            sampleRate: sampleRate,
            isFloat32: true,
            isInterleaved: false
        )
        let params = context.snapshotParameters()
        let count = samples.count
        samples.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            processChannelBuffer(
                samples: base,
                stride: 1,
                frameCount: count,
                channelIndex: 0,
                params: params,
                storage: storage
            )
            if params.boostFactor > 1.001 {
                var factor = params.boostFactor
                vDSP_vsmul(base, 1, &factor, base, 1, vDSP_Length(count))
            }
            if params.isEqualizerEnabled || params.isDialogueClarityEnabled || params
                .boostFactor > 1.001
            {
                applySoftClipLimiter(samples: base, stride: 1, frameCount: count)
            }
        }
    }

    // MARK: - PlayerItem Attachment

    /// Attaches a fresh audio tap processor instance to `playerItem` across all available audio
    /// tracks.
    @MainActor
    public func attach(to playerItem: AVPlayerItem, for asset: AVAsset) {
        if activeItem === playerItem, playerItem.audioMix != nil {
            return
        }
        guard let created = makeTap() else { return }
        self.activeItem = playerItem
        self.lastStorage = created.storage

        Task { [weak self, weak playerItem] in
            guard let self, let playerItem else { return }
            do {
                let loadedTracks = try await asset.loadTracks(withMediaType: .audio)
                await MainActor.run {
                    guard self.activeItem === playerItem else { return }
                    self.applyMix(to: playerItem, tracks: loadedTracks, tap: created.tap)
                }
            } catch {
                await MainActor.run {
                    guard self.activeItem === playerItem else { return }
                    self.applyMix(to: playerItem, tracks: [], tap: created.tap)
                }
            }
        }
    }

    @MainActor
    private func applyMix(
        to playerItem: AVPlayerItem,
        tracks: [AVAssetTrack],
        tap: MTAudioProcessingTap
    ) {
        let inputParameters: [AVMutableAudioMixInputParameters]
        if !tracks.isEmpty {
            inputParameters = tracks.map { track in
                let params = AVMutableAudioMixInputParameters(track: track)
                params.audioTapProcessor = tap
                return params
            }
        } else {
            let params = AVMutableAudioMixInputParameters()
            params.audioTapProcessor = tap
            inputParameters = [params]
        }

        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = inputParameters
        playerItem.audioMix = audioMix
    }

    /// Detaches any active audio mix / processing tap from `playerItem`.
    @MainActor
    public func detach(from playerItem: AVPlayerItem) {
        if playerItem.audioMix != nil {
            playerItem.audioMix = nil
        }
        if activeItem === playerItem {
            activeItem = nil
            lastStorage = nil
        }
    }
}
