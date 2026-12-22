import Foundation
import AVFoundation

final class PttAudioEngine {
    var muted: Bool = false
    private let recEngine = AVAudioEngine()
    private let playEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var isRecording = false
    private var recordedSamples: [Int16] = []
    private let recLock = NSLock()
    private var recStartTime: Date?
    private var playAttached = false

    func startRecording() -> Bool {
        if isRecording { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
        } catch {
            AppLogBuffer.shared.log("[PTT-ERR] Không bật được Micro: \(error.localizedDescription)", level: .err)
            return false
        }

        let input = recEngine.inputNode
        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0 else { return false }

        recLock.lock()
        recordedSamples.removeAll(keepingCapacity: true)
        recLock.unlock()
        recStartTime = Date()

        let ratio = hwFormat.sampleRate / Double(ImaAdpcmCodec.sampleRate)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            guard let self = self, let ch = buffer.floatChannelData?[0] else { return }
            let frames = Int(buffer.frameLength)
            if frames <= 0 { return }
            var chunk: [Int16] = []
            var pos = 0.0
            while Int(pos) < frames {
                let sample = max(-1.0, min(1.0, ch[Int(pos)]))
                chunk.append(Int16(sample * 32767.0))
                pos += ratio
            }
            self.recLock.lock()
            if self.recordedSamples.count < ImaAdpcmCodec.sampleRate * 12 {
                self.recordedSamples.append(contentsOf: chunk)
            }
            self.recLock.unlock()
        }

        do {
            try recEngine.start()
            isRecording = true
            return true
        } catch {
            input.removeTap(onBus: 0)
            return false
        }
    }

    func stopRecordingAndEncode() -> (Data, Int) {
        if !isRecording { return (Data(), 0) }
        recEngine.inputNode.removeTap(onBus: 0)
        recEngine.stop()
        isRecording = false

        recLock.lock()
        let pcm = recordedSamples
        recordedSamples.removeAll()
        recLock.unlock()

        let durMs = max(0, Int((Date().timeIntervalSince(recStartTime ?? Date())) * 1000))
        if pcm.count < 800 { return (Data(), 0) }
        return (ImaAdpcmCodec.encode(pcm), min(12_000, durMs))
    }

    func playAdpcm(_ data: Data) {
        if muted || data.count < 5 { return }
        let pcm = ImaAdpcmCodec.decode(data)
        playPcm(pcm)
    }

    func playChirp(freqHz: Double, durationMs: Int, gain: Double = 0.18) {
        if muted { return }
        playPcm(ImaAdpcmCodec.generateChirp(freqHz: freqHz, durationMs: durationMs, gain: gain))
    }

    private func playPcm(_ pcm: [Int16]) {
        guard !pcm.isEmpty else { return }
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard let self = self else { return }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
                try session.setActive(true)
            } catch {
            }
            guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(ImaAdpcmCodec.sampleRate), channels: 1),
                  let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count)),
                  let outCh = buf.floatChannelData?[0] else { return }
            buf.frameLength = AVAudioFrameCount(pcm.count)
            for i in 0..<pcm.count {
                outCh[i] = Float(pcm[i]) / 32767.0
            }

            if !self.playAttached {
                self.playEngine.attach(self.playerNode)
                self.playEngine.connect(self.playerNode, to: self.playEngine.mainMixerNode, format: format)
                self.playAttached = true
            }
            if !self.playEngine.isRunning {
                try? self.playEngine.start()
            }
            self.playerNode.scheduleBuffer(buf, completionHandler: nil)
            if !self.playerNode.isPlaying {
                self.playerNode.play()
            }
        }
    }
}
