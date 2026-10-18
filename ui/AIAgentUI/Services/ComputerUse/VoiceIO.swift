#if os(macOS)
@preconcurrency import AVFoundation
import Foundation

/// One-shot "already fed the source buffer" flag for the converter input block.
/// A reference type so the `@Sendable` input closure captures a `let`.
private final class ConvertState: @unchecked Sendable {
    var fed = false
}

/// Voice I/O for computer-use sessions (§9 of docs/computer-use-updated.md).
///
/// Backend-centric by design: this only moves audio. The mic tap converts input
/// to 16 kHz mono PCM16 and streams ~100 ms frames to the backend (which runs
/// VAD/STT); TTS audio synthesized in the backend comes back as PCM and is
/// played here. No recognition or synthesis happens in Swift.
@MainActor
final class VoiceIO {
    private let ipc: IPCClient
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var capturing = false
    private var continuousMode = false

    /// Accumulates converted PCM16 bytes and flushes ~100 ms at a time to avoid
    /// an RPC per input buffer.
    private var frameAccumulator = Data()
    private let flushThresholdBytes = 16000 * 2 / 10  // 100 ms @ 16 kHz mono int16

    /// Playback of backend TTS audio.
    private var player: AVAudioPlayer?

    init(ipc: IPCClient) { self.ipc = ipc }

    var isCapturing: Bool { capturing }

    // MARK: - Capture

    /// Begins streaming the mic to the backend. `continuous` marks frames for
    /// VAD-driven barge-in; otherwise call `stopCapture(endUtterance: true)` to
    /// close a push-to-talk turn.
    func startCapture(continuous: Bool) {
        guard !capturing else { return }
        Task { await self.requestMicPermissionThenStart(continuous: continuous) }
    }

    private func requestMicPermissionThenStart(continuous: Bool) async {
        let granted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            granted = true
        case .notDetermined:
            granted = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            granted = false
        }
        guard granted else {
            NSLog("VoiceIO: microphone permission not granted; voice disabled")
            return
        }
        beginEngine(continuous: continuous)
    }

    private func beginEngine(continuous: Bool) {
        guard !capturing else { return }
        continuousMode = continuous

        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0,
              let outFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: 16000,
                channels: 1, interleaved: true),
              let conv = AVAudioConverter(from: inputFormat, to: outFormat) else {
            NSLog("VoiceIO: no usable input format")
            return
        }
        targetFormat = outFormat
        converter = conv

        // Convert to PCM16 bytes ON the audio thread, then hop to the actor with
        // only `Data` (Sendable) — an AVAudioPCMBuffer can't cross actors. The
        // tap block is built nonisolated (a block formed here would be inferred
        // @MainActor and trap on AVFoundation's realtime queue).
        do {
            try AudioTapInstaller.install(on: input, bufferSize: 1024, format: inputFormat,
                                          sink: Self.pcmSink(converter: conv, outFormat: outFormat) { [weak self] data in
                                              Task { @MainActor in self?.accumulate(data) }
                                          })
        } catch {
            NSLog("VoiceIO: installing the mic tap failed: \(error)")
            return
        }
        do {
            engine.prepare()
            try engine.start()
            capturing = true
        } catch {
            NSLog("VoiceIO: engine start failed: \(error)")
            input.removeTap(onBus: 0)
        }
    }

    /// Ends capture. `endUtterance` flushes the buffer and signals end-of-turn
    /// (push-to-talk release); continuous mode leaves utterance boundaries to
    /// backend VAD, so it passes false.
    func stopCapture(endUtterance: Bool) {
        guard capturing else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        capturing = false
        flushFrames()
        if endUtterance {
            Task { try? await self.ipc.sendComputerVoiceEnd() }
        }
    }

    /// The realtime-queue sink: converts, then hops to the main actor with Data.
    private nonisolated static func pcmSink(
        converter: AVAudioConverter, outFormat: AVAudioFormat,
        deliver: @escaping @Sendable (Data) -> Void
    ) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { @Sendable buffer in
            guard let data = VoiceIO.convertToPCM16(buffer, using: converter, to: outFormat) else { return }
            deliver(data)
        }
    }

    /// Accumulate converted PCM16 bytes (on the actor) and flush ~100 ms chunks.
    private func accumulate(_ data: Data) {
        frameAccumulator.append(data)
        if frameAccumulator.count >= flushThresholdBytes {
            flushFrames()
        }
    }

    /// Nonisolated, pure: resample/convert one input buffer to 16 kHz mono
    /// PCM16 bytes. Runs on the realtime audio thread; touches no actor state.
    private nonisolated static func convertToPCM16(
        _ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter, to outFormat: AVAudioFormat
    ) -> Data? {
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return nil }
        // The input block is invoked repeatedly until it reports no more data;
        // for a single source buffer we hand it over once. A reference box holds
        // the "already fed" state so the closure captures a `let`, not a `var`.
        let state = ConvertState()
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if state.fed { status.pointee = .noDataNow; return nil }
            state.fed = true
            status.pointee = .haveData
            return buffer
        }
        if err != nil { return nil }
        guard let channel = out.int16ChannelData, out.frameLength > 0 else { return nil }
        return Data(bytes: channel[0], count: Int(out.frameLength) * MemoryLayout<Int16>.size)
    }

    private func flushFrames() {
        guard !frameAccumulator.isEmpty else { return }
        let b64 = frameAccumulator.base64EncodedString()
        frameAccumulator.removeAll(keepingCapacity: true)
        let continuous = continuousMode
        Task { try? await self.ipc.sendComputerVoiceFrame(pcmBase64: b64, continuous: continuous) }
    }

    // MARK: - Playback

    /// Plays backend-synthesized speech (raw PCM16). Wrapped in a WAV container
    /// so AVAudioPlayer can decode it without a temp file.
    func playPCM(_ pcm: Data, sampleRate: Int) {
        guard !pcm.isEmpty else { return }
        let wav = VoiceIO.wavContainer(pcm: pcm, sampleRate: sampleRate, channels: 1)
        do {
            let p = try AVAudioPlayer(data: wav)
            p.prepareToPlay()
            p.play()
            player = p
        } catch {
            NSLog("VoiceIO: playback failed: \(error)")
        }
    }

    /// Minimal 16-bit PCM WAV wrapper.
    private static func wavContainer(pcm: Data, sampleRate: Int, channels: Int) -> Data {
        let byteRate = sampleRate * channels * 2
        let blockAlign = channels * 2
        var d = Data()
        func u32(_ v: Int) -> Data { var x = UInt32(v).littleEndian; return Data(bytes: &x, count: 4) }
        func u16(_ v: Int) -> Data { var x = UInt16(v).littleEndian; return Data(bytes: &x, count: 2) }
        d.append("RIFF".data(using: .ascii)!)
        d.append(u32(36 + pcm.count))
        d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!)
        d.append(u32(16))                 // PCM fmt chunk size
        d.append(u16(1))                  // PCM
        d.append(u16(channels))
        d.append(u32(sampleRate))
        d.append(u32(byteRate))
        d.append(u16(blockAlign))
        d.append(u16(16))                 // bits per sample
        d.append("data".data(using: .ascii)!)
        d.append(u32(pcm.count))
        d.append(pcm)
        return d
    }
}
#endif
