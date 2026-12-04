import AVFoundation

@MainActor
final class PetVoice {
    enum Cue: Hashable {
        case murmur, purr, trill, meow, yowl, hiss
    }

    private struct CacheKey: Hashable {
        let cue: Cue
        let pitchStep: Int
    }

    static let shared = PetVoice()
    private var sounds: [CacheKey: Data] = [:]
    private var lastPicked: [Cue: String] = [:]
    private var player: AVAudioPlayer?
    private var secondaryPlayer: AVAudioPlayer?

    private static let resourcePools: [Cue: [String]] = [
        .meow: ["sound-meow-1", "sound-meow-2", "sound-meow-3"],
        .trill: ["sound-meow-1", "sound-meow-2"],
        .murmur: ["sound-purr-1", "sound-meow-2"],
        .purr: ["sound-purr-1", "sound-purr-2"],
        .yowl: ["sound-yowl-1", "sound-yowl-2", "sound-meow-3"],
        .hiss: ["sound-hiss-1"]
    ]

    func play(_ cue: Cue, volume: Float = 0.75, pitchFactor: Double = 1.0, allowOverlap: Bool = false) {
        guard volume > 0.01 else { return }
        if !allowOverlap && player?.isPlaying == true { return }
        let clampedPitch = min(max(pitchFactor, 0.85), 1.18)

        // Prefer real bundled cat recordings with non-repeating random selection + per-cat pitch rate.
        let next: AVAudioPlayer
        if let url = pickBundledClip(for: cue), let audio = try? AVAudioPlayer(contentsOf: url) {
            audio.enableRate = true
            let jitter = Double.random(in: 0.96...1.04)
            let baseRate: Double = cue == .trill ? 1.14 : (cue == .murmur ? 0.92 : 1.0)
            audio.rate = Float(min(max(clampedPitch * baseRate * jitter, 0.78), 1.32))
            next = audio
        } else {
            let step = Int((clampedPitch * 20).rounded())
            let key = CacheKey(cue: cue, pitchStep: step)
            let sound = sounds[key] ?? Self.waveform(cue, pitchFactor: Double(step) / 20.0)
            sounds[key] = sound
            guard let fallback = try? AVAudioPlayer(data: sound, fileTypeHint: AVFileType.wav.rawValue) else { return }
            next = fallback
        }

        next.volume = min(max(volume, 0), 1)
        guard next.play() else { return }
        if player?.isPlaying == true && allowOverlap {
            secondaryPlayer = next
        } else {
            player = next
        }
    }

    private func pickBundledClip(for cue: Cue) -> URL? {
        guard let names = Self.resourcePools[cue], !names.isEmpty else { return nil }
        let available = names.compactMap { name -> (String, URL)? in
            Bundle.catPhotos.url(forResource: name, withExtension: "m4a").map { (name, $0) }
        }
        guard !available.isEmpty else { return nil }
        let last = lastPicked[cue]
        let filtered = available.count > 1 ? available.filter { $0.0 != last } : available
        guard let chosen = filtered.randomElement() ?? available.first else { return nil }
        lastPicked[cue] = chosen.0
        return chosen.1
    }

    func stop() {
        player?.stop()
        secondaryPlayer?.stop()
        player = nil
        secondaryPlayer = nil
    }

    static func waveform(_ cue: Cue, pitchFactor: Double = 1.0) -> Data {
        let rate = 22_050
        let duration: Double
        switch cue {
        case .purr: duration = 2.65
        case .murmur: duration = 0.46
        case .trill: duration = 0.42
        case .meow: duration = 0.56
        case .yowl: duration = 1.15
        case .hiss: duration = 0.34
        }
        let frames = Int(Double(rate) * duration)
        let tau = 2 * Double.pi
        var samples = [Int16]()
        samples.reserveCapacity(frames)
        var phase = 0.0, air = 0.0, highAir = 0.0
        var seed: UInt32 = 0x43b1
        for frame in 0..<frames {
            let t = Double(frame) / Double(rate)
            let u = t / duration
            let remaining = Double(frames - 1 - frame) / Double(rate)
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let white = Double(seed) / Double(UInt32.max) * 2 - 1
            air += 0.15 * (white - air)
            highAir = white - air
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
            case .yowl:
                // Classic dramatic "laowu~ / aowu~" cat squabble yowl!
                // Rises from low chesty growl -> open nasal peak -> rolling descending "wuuu~".
                let peak = sin(.pi * pow(u, 0.68))
                let wobble = 14.0 * sin(tau * 6.5 * t) * (0.4 + 0.6 * u)
                let pitch = (235 + 315 * peak - 55 * u + wobble) * pitchFactor
                phase += tau * pitch / Double(rate)
                // Vowel transition: "ao" (richer upper harmonics) -> "wu" (warmer fundamental).
                let openness = max(0, sin(.pi * min(1, u * 1.15)))
                let h1 = 0.44 * sin(phase)
                let h2 = (0.28 + 0.12 * openness) * sin(2 * phase)
                let h3 = (0.12 + 0.14 * openness) * sin(3 * phase)
                let h4 = 0.08 * openness * sin(4 * phase)
                let growl = 0.84 + 0.16 * sin(tau * 34 * t)
                voice = 0.22 * growl * (h1 + h2 + h3 + h4 + 0.05 * air) * (0.45 + 0.55 * peak)
                attack = 0.09; release = 0.22
            case .hiss:
                // Short, crisp breathy cat hiss ("哈!").
                let burst = exp(-4.8 * u)
                voice = 0.19 * burst * (0.72 * highAir + 0.28 * air)
                attack = 0.018; release = 0.11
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
