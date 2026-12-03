import AVFoundation

@MainActor
final class PetVoice {
    enum Cue: Hashable {
        case murmur, purr, trill, meow
    }

    private struct CacheKey: Hashable {
        let cue: Cue
        let pitchStep: Int
    }

    static let shared = PetVoice()
    private var sounds: [CacheKey: Data] = [:]
    private var player: AVAudioPlayer?

    func play(_ cue: Cue, volume: Float = 0.75, pitchFactor: Double = 1.0) {
        guard volume > 0.01, player?.isPlaying != true else { return }
        let clampedPitch = min(max(pitchFactor, 0.88), 1.14)
        let step = Int((clampedPitch * 20).rounded())
        let key = CacheKey(cue: cue, pitchStep: step)
        let sound = sounds[key] ?? Self.waveform(cue, pitchFactor: Double(step) / 20.0)
        sounds[key] = sound
        guard let next = try? AVAudioPlayer(data: sound, fileTypeHint: AVFileType.wav.rawValue) else { return }
        next.volume = min(max(volume, 0), 1)
        guard next.play() else { return }
        player = next
    }

    func stop() {
        player?.stop()
        player = nil
    }

    static func waveform(_ cue: Cue, pitchFactor: Double = 1.0) -> Data {
        let rate = 22_050
        let duration: Double
        switch cue {
        case .purr: duration = 2.65
        case .murmur: duration = 0.46
        case .trill: duration = 0.42
        case .meow: duration = 0.56
        }
        let frames = Int(Double(rate) * duration)
        let tau = 2 * Double.pi
        var samples = [Int16]()
        samples.reserveCapacity(frames)
        var phase = 0.0, air = 0.0
        var seed: UInt32 = 0x43b1
        for frame in 0..<frames {
            let t = Double(frame) / Double(rate)
            let u = t / duration
            let remaining = Double(frames - 1 - frame) / Double(rate)
            seed = seed &* 1_664_525 &+ 1_013_904_223
            air += 0.15 * (Double(seed) / Double(UInt32.max) * 2 - 1 - air)
            let voice: Double, attack: Double, release: Double
            switch cue {
            case .murmur:
                let pitch = (187 + 66 * sin(.pi * min(1, t / 0.36)) - 43 * u) * pitchFactor
                phase += tau * pitch / Double(rate)
                let hum = 0.50 * sin(phase) + 0.25 * sin(2 * phase) + 0.12 * sin(3 * phase)
                voice = 0.22 * (hum + 0.06 * air) * exp(-2.6 * t)
                attack = 0.055; release = 0.13
            case .purr:
                // A purr keeps pulsing through both halves of the breath, with a soft dip at the turn.
                let breath = sin(tau * t / 2.1 + 0.25)
                let pitch = (25.8 + 1.6 * breath + 0.35 * sin(tau * 3.2 * t)) * (0.94 + 0.06 * pitchFactor)
                phase += tau * pitch / Double(rate)
                let low = 0.19 * sin(phase) + 0.27 * sin(2 * phase) + 0.24 * sin(3 * phase)
                let rasp = 0.15 * sin(4 * phase) + 0.10 * sin(5 * phase) + 0.05 * sin(7 * phase)
                let flow = 0.31 + 0.69 * abs(breath)
                voice = 0.21 * flow * (low + rasp + 0.15 * air * (0.5 + 0.5 * cos(phase)))
                attack = 0.23; release = 0.34
            case .trill:
                // Warm rising "brrrp?" greeting trill with gentle 26 Hz vocal flutter.
                let rise = u * u * (3 - 2 * u)
                let pitch = (260 + 190 * rise + 18 * sin(tau * 27 * t)) * pitchFactor
                phase += tau * pitch / Double(rate)
                let flutter = 0.72 + 0.28 * sin(tau * 26 * t)
                let body = 0.56 * sin(phase) + 0.26 * sin(2 * phase) + 0.11 * sin(3 * phase)
                voice = 0.19 * flutter * (body + 0.05 * air) * (1 - 0.35 * u)
                attack = 0.04; release = 0.11
            case .meow:
                // Soft, short domestic meow: rises gently then settles.
                let contour = sin(.pi * pow(u, 0.78))
                let pitch = (390 + 175 * contour - 65 * u) * pitchFactor
                phase += tau * pitch / Double(rate)
                let formant = 0.52 * sin(phase) + 0.29 * sin(2 * phase) + 0.13 * sin(3 * phase) + 0.05 * sin(4 * phase)
                voice = 0.17 * (formant + 0.04 * air) * (0.35 + 0.65 * contour)
                attack = 0.06; release = 0.16
            }
            let edge = min(1, t / attack, remaining / release)
            let gain = edge * edge * (3 - 2 * edge)
            samples.append(Int16((voice * gain * Double(Int16.max)).rounded()).littleEndian)
        }

        var wave = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wave.append(contentsOf: $0) }
        }
        let bytes = UInt32(frames * MemoryLayout<Int16>.size)
        wave.append(contentsOf: "RIFF".utf8); append(UInt32(36) + bytes)
        wave.append(contentsOf: "WAVEfmt ".utf8); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1)); append(UInt32(rate))
        append(UInt32(2 * rate)); append(UInt16(2)); append(UInt16(16))
        wave.append(contentsOf: "data".utf8); append(bytes)
        samples.withUnsafeBytes { wave.append(contentsOf: $0) }
        return wave
    }
}
