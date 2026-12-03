import CoreGraphics
import DesktopCatsCore
import Foundation
import ImageIO
import SwiftUI

/// Holds all transparent pose cutouts for a single cat, loaded once and cached in memory.
struct PhotoPosePack: Sendable {
    let url: URL
    let idle: CGImage
    let walk1: CGImage?
    let walk2: CGImage?
    let walk3: CGImage?
    let loaf: CGImage?
    let loafPurr: CGImage?
    let sleep: CGImage?
    let stretch: CGImage?
    let belly: CGImage?
    let bellyPurr: CGImage?
    let rub: CGImage?

    static func load(from photoURL: URL) -> PhotoPosePack? {
        func loadImage(_ url: URL, maxPixels: Int = 640) -> CGImage? {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels
            ] as CFDictionary)
        }

        guard let primary = loadImage(photoURL) else { return nil }
        let dir = photoURL.deletingLastPathComponent()
        let base = photoURL.deletingPathExtension().lastPathComponent
        func variant(_ suffix: String) -> CGImage? {
            loadImage(dir.appendingPathComponent("\(base)-\(suffix).png"))
        }

        return PhotoPosePack(
            url: photoURL,
            idle: primary,
            walk1: variant("walk1"),
            walk2: variant("walk2"),
            walk3: variant("walk3"),
            loaf: variant("loaf"),
            loafPurr: variant("loaf_purr"),
            sleep: variant("sleep"),
            stretch: variant("stretch"),
            belly: variant("belly"),
            bellyPurr: variant("belly_purr"),
            rub: variant("rub")
        )
    }

    func primaryImage(for motion: CatMotion) -> CGImage {
        switch motion {
        case .idle: idle
        case .walk, .run, .startle, .greetSniff: walk1 ?? idle
        case .pounce: walk2 ?? walk1 ?? idle
        case .stalk: stretch ?? walk2 ?? idle
        case .loaf: loaf ?? idle
        case .loafNuzzle: loafPurr ?? loaf ?? idle
        case .curlSleep, .sleepMurmur: sleep ?? loaf ?? idle
        case .wakeStretch: stretch ?? loaf ?? idle
        case .bellyUp: belly ?? loaf ?? idle
        case .bellyNuzzle: bellyPurr ?? belly ?? loaf ?? idle
        case .petRub, .greetRub: rub ?? walk1 ?? idle
        }
    }
}

/// Single-layer 60 FPS GPU `Canvas` compositor.
/// Draws shadow, outgoing transition pose, and active pose inside ONE persistent backing layer
/// so SwiftUI never tears down/recreates `CALayer`s — completely eliminating white flashes and stutter.
struct PhotoPoseStageView: View {
    let pack: PhotoPosePack
    let motion: CatMotion
    let elapsed: TimeInterval
    let outgoingMotion: CatMotion?
    let outgoingElapsed: TimeInterval
    let transitionProgress: Double // 0 = outgoing, 1 = current

    private struct PoseLayer {
        let image: CGImage
        var alpha: Double = 1
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var scaleX: CGFloat = 1
        var scaleY: CGFloat = 1
        var rotation: Double = 0
        var maxWidthRatio: CGFloat = 0.82
        var maxHeightRatio: CGFloat = 0.77
        var groundRatio: CGFloat = 0.905
    }

    private struct PoseSnapshot {
        var layers: [PoseLayer]
        var shadowWidthRatio: CGFloat = 0.50
        var shadowAlpha: Double = 0.20
    }

    var body: some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
            let side = min(size.width, size.height)
            let currentSnap = evaluate(motion: motion, elapsed: elapsed)
            let fade = min(max(transitionProgress, 0), 1)
            let smoothFade = fade * fade * (3 - 2 * fade)
            let hasOutgoing = outgoingMotion != nil && outgoingMotion != motion && smoothFade < 0.995

            let shadowW: CGFloat
            let shadowA: Double
            if hasOutgoing, let prev = outgoingMotion {
                let prevSnap = evaluate(motion: prev, elapsed: outgoingElapsed)
                shadowW = prevSnap.shadowWidthRatio + (currentSnap.shadowWidthRatio - prevSnap.shadowWidthRatio) * CGFloat(smoothFade)
                shadowA = prevSnap.shadowAlpha + (currentSnap.shadowAlpha - prevSnap.shadowAlpha) * smoothFade
                drawShadow(in: &context, size: size, side: side, widthRatio: shadowW, alpha: shadowA)

                let outMul = min(1.0, (1.0 - smoothFade) * 1.9)
                for layer in prevSnap.layers {
                    drawLayer(layer, opacityMultiplier: outMul, in: &context, size: size, side: side)
                }
                for layer in currentSnap.layers {
                    drawLayer(layer, opacityMultiplier: smoothFade, in: &context, size: size, side: side)
                }
            } else {
                drawShadow(in: &context, size: size, side: side, widthRatio: currentSnap.shadowWidthRatio, alpha: currentSnap.shadowAlpha)
                for layer in currentSnap.layers {
                    drawLayer(layer, opacityMultiplier: 1.0, in: &context, size: size, side: side)
                }
            }
        }
    }

    private func drawShadow(in context: inout GraphicsContext, size: CGSize, side: CGFloat, widthRatio: CGFloat, alpha: Double) {
        let w = side * widthRatio
        let h = side * 0.095
        let rect = CGRect(x: (size.width - w) * 0.5, y: size.height * 0.895 - h * 0.5, width: w, height: h)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let grad = Gradient(colors: [
            Color(red: 0.12, green: 0.09, blue: 0.07).opacity(alpha),
            Color(red: 0.12, green: 0.09, blue: 0.07).opacity(alpha * 0.35),
            .clear
        ])
        context.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(grad, center: center, startRadius: 2, endRadius: w * 0.52)
        )
    }

    private func drawLayer(_ layer: PoseLayer, opacityMultiplier: Double, in context: inout GraphicsContext, size: CGSize, side: CGFloat) {
        let finalAlpha = min(1.0, max(0.0, layer.alpha * opacityMultiplier))
        guard finalAlpha > 0.004 else { return }

        let iw = CGFloat(layer.image.width)
        let ih = CGFloat(layer.image.height)
        guard iw > 0, ih > 0 else { return }

        let fit = min((side * layer.maxWidthRatio) / iw, (side * layer.maxHeightRatio) / ih)
        let w = iw * fit
        let h = ih * fit
        let scale = side / 384.0
        let pivotX = size.width * 0.5 + layer.dx * scale
        let pivotY = size.height * layer.groundRatio + layer.dy * scale

        var drawCtx = context
        drawCtx.opacity = finalAlpha
        drawCtx.translateBy(x: pivotX, y: pivotY)
        drawCtx.rotate(by: .radians(layer.rotation))
        drawCtx.scaleBy(x: layer.scaleX, y: layer.scaleY)
        let resolved = drawCtx.resolve(Image(decorative: layer.image, scale: 1))
        drawCtx.draw(resolved, in: CGRect(x: -w * 0.5, y: -h, width: w, height: h))
    }

    private func evaluate(motion: CatMotion, elapsed: TimeInterval) -> PoseSnapshot {
        let dur = max(0.1, motion.seconds)
        let raw = max(0, elapsed) / dur
        let p = motion.isOneShot ? min(raw, 1.0) : raw - floor(raw)
        let tau = Double.pi * 2

        var layers: [PoseLayer] = []
        var shadowW: CGFloat = 0.50
        var shadowA: Double = 0.20

        func addWalk(running: Bool) {
            let cycle = [pack.walk1, pack.walk3, pack.walk2].compactMap { $0 }
            let frames = cycle.isEmpty ? [pack.idle] : cycle
            let n = frames.count
            let pos = p * Double(n)
            let idxA = Int(floor(pos)) % n
            let idxB = (idxA + 1) % n
            let frac = pos - floor(pos)
            // Tight, crisp transition window at the end of each stride beat so legs stay sharp
            // (no muddy 50/50 double-exposure) while continuous body wave keeps motion fluid.
            let blend = smoothstep(0.62, 1.0, frac)
            let wave = 0.5 - 0.5 * cos(p * tau * Double(n))
            let bob = -CGFloat(wave) * (running ? 13.0 : 5.5)
            let sway = sin(p * tau) * (running ? 0.038 : 0.015)
            let sx: CGFloat = running ? 1.025 : 1.0
            let sy: CGFloat = running ? 0.985 : 1.0
            let wr: CGFloat = running ? 0.84 : 0.82
            let hr: CGFloat = 0.76
            if n == 1 || blend <= 0.01 {
                layers.append(PoseLayer(image: frames[idxA], alpha: 1.0, dy: bob, scaleX: sx, scaleY: sy, rotation: sway, maxWidthRatio: wr, maxHeightRatio: hr))
            } else {
                let baseAlpha = min(1.0, (1.0 - blend) * 2.2)
                layers.append(PoseLayer(image: frames[idxA], alpha: baseAlpha, dy: bob, scaleX: sx, scaleY: sy, rotation: sway, maxWidthRatio: wr, maxHeightRatio: hr))
                layers.append(PoseLayer(image: frames[idxB], alpha: blend, dy: bob, scaleX: sx, scaleY: sy, rotation: sway, maxWidthRatio: wr, maxHeightRatio: hr))
            }
            shadowW = 0.54 - abs(bob) * 0.0025
            shadowA = running ? 0.16 : 0.20
        }

        switch motion {
        case .idle:
            let breath = sin(p * tau)
            let tilt = sin(p * tau * 0.5) * 0.018
            layers.append(PoseLayer(
                image: pack.idle,
                scaleX: 1 - CGFloat(breath) * 0.008,
                scaleY: 1 + CGFloat(breath) * 0.015,
                rotation: tilt,
                maxWidthRatio: 0.74,
                maxHeightRatio: 0.76
            ))
            shadowW = 0.44

        case .walk:
            addWalk(running: false)

        case .run:
            addWalk(running: true)

        case .stalk:
            let pose = pack.stretch ?? pack.walk2 ?? pack.idle
            let wiggle = sin(p * tau * 3)
            layers.append(PoseLayer(
                image: pose,
                dx: CGFloat(wiggle) * 4.5,
                dy: 5,
                scaleX: 1.03,
                scaleY: 0.93,
                rotation: wiggle * 0.024,
                maxWidthRatio: 0.84,
                maxHeightRatio: 0.74
            ))
            shadowW = 0.56

        case .pounce:
            let pose = pack.walk2 ?? pack.walk1 ?? pack.idle
            let arc = sin(p * .pi)
            layers.append(PoseLayer(
                image: pose,
                dx: CGFloat(p - 0.5) * 14,
                dy: -CGFloat(arc) * 32,
                scaleX: 1.04,
                scaleY: 0.97,
                rotation: (0.5 - p) * 0.18,
                maxWidthRatio: 0.84,
                maxHeightRatio: 0.76
            ))
            shadowW = 0.52 - CGFloat(arc) * 0.10
            shadowA = 0.18 - arc * 0.06

        case .startle:
            let pose = pack.walk1 ?? pack.idle
            let s = sin(min(1, p * 1.35) * .pi)
            layers.append(PoseLayer(
                image: pose,
                dy: -CGFloat(s) * 28,
                scaleX: 1 + CGFloat(s) * 0.055,
                scaleY: 1 + CGFloat(s) * 0.055,
                rotation: -s * 0.05,
                maxWidthRatio: 0.80,
                maxHeightRatio: 0.76
            ))
            shadowW = 0.48 - CGFloat(s) * 0.06

        case .loaf:
            let pose = pack.loaf ?? pack.idle
            let breath = sin(p * tau)
            layers.append(PoseLayer(
                image: pose,
                scaleX: 1 + CGFloat(breath) * 0.007,
                scaleY: 1 + CGFloat(breath) * 0.018,
                maxWidthRatio: 0.81,
                maxHeightRatio: 0.65,
                groundRatio: 0.91
            ))
            shadowW = 0.58

        case .loafNuzzle:
            let base = pack.loaf ?? pack.idle
            let purr = pack.loafPurr ?? base
            let bliss = min(smoothstep(0.0, 0.22, p), 1 - smoothstep(0.78, 1.0, p))
            let arc = sin(p * .pi)
            let rubWave = sin(p * tau * 1.5) * bliss
            if bliss < 0.995 {
                layers.append(PoseLayer(
                    image: base, alpha: min(1.0, (1.0 - bliss) * 2.1),
                    dx: CGFloat(arc) * 8, dy: -CGFloat(arc) * 2.5,
                    scaleY: 1 + CGFloat(arc) * 0.02,
                    rotation: arc * 0.03,
                    maxWidthRatio: 0.81, maxHeightRatio: 0.65, groundRatio: 0.91
                ))
            }
            if bliss > 0.005 && purr !== base {
                layers.append(PoseLayer(
                    image: purr, alpha: bliss,
                    dx: CGFloat(arc) * 11 + CGFloat(rubWave) * 4.5,
                    dy: -CGFloat(arc) * 4.5,
                    scaleX: 1 + CGFloat(arc) * 0.015,
                    scaleY: 1 + CGFloat(arc) * 0.03,
                    rotation: arc * 0.032 + rubWave * 0.022,
                    maxWidthRatio: 0.82, maxHeightRatio: 0.66, groundRatio: 0.91
                ))
            }
            shadowW = 0.58

        case .curlSleep:
            let pose = pack.sleep ?? pack.loaf ?? pack.idle
            let breath = sin(p * tau)
            layers.append(PoseLayer(
                image: pose,
                scaleX: 1 + CGFloat(breath) * 0.011,
                scaleY: 1 + CGFloat(breath) * 0.025,
                maxWidthRatio: 0.82,
                maxHeightRatio: 0.62,
                groundRatio: 0.91
            ))
            shadowW = 0.60

        case .sleepMurmur:
            let pose = pack.sleep ?? pack.loaf ?? pack.idle
            let snuggle = sin(p * .pi)
            let wiggle = sin(p * tau * 2) * 0.02 * snuggle
            layers.append(PoseLayer(
                image: pose,
                dx: CGFloat(snuggle) * 3.5,
                dy: -CGFloat(snuggle) * 3.5,
                scaleX: 1 + CGFloat(snuggle) * 0.016,
                scaleY: 1 + CGFloat(snuggle) * 0.028,
                rotation: wiggle,
                maxWidthRatio: 0.82,
                maxHeightRatio: 0.62,
                groundRatio: 0.91
            ))
            shadowW = 0.60

        case .wakeStretch:
            let sleepImg = pack.sleep ?? pack.loaf ?? pack.idle
            let stretchImg = pack.stretch ?? pack.walk2 ?? pack.idle
            let loafImg = pack.loaf ?? pack.idle
            if p < 0.24 {
                let t = smoothstep(0, 0.24, p)
                layers.append(PoseLayer(image: sleepImg, alpha: min(1.0, (1.0 - t) * 2.1), maxWidthRatio: 0.82, maxHeightRatio: 0.62, groundRatio: 0.91))
                layers.append(PoseLayer(image: stretchImg, alpha: t, scaleX: 0.96 + 0.04 * CGFloat(t), maxWidthRatio: 0.85, maxHeightRatio: 0.78, groundRatio: 0.91))
            } else if p < 0.76 {
                let mid = (p - 0.24) / 0.52
                let pull = sin(mid * .pi)
                layers.append(PoseLayer(
                    image: stretchImg,
                    dx: CGFloat(pull) * 7,
                    scaleX: 1 + CGFloat(pull) * 0.048,
                    scaleY: 1 - CGFloat(pull) * 0.018,
                    maxWidthRatio: 0.85, maxHeightRatio: 0.78, groundRatio: 0.91
                ))
            } else {
                let t = smoothstep(0.76, 1.0, p)
                layers.append(PoseLayer(image: stretchImg, alpha: min(1.0, (1.0 - t) * 2.1), maxWidthRatio: 0.85, maxHeightRatio: 0.78, groundRatio: 0.91))
                layers.append(PoseLayer(image: loafImg, alpha: t, maxWidthRatio: 0.81, maxHeightRatio: 0.65, groundRatio: 0.91))
            }
            shadowW = 0.62

        case .bellyUp:
            let pose = pack.belly ?? pack.loaf ?? pack.idle
            let sway = sin(p * tau)
            layers.append(PoseLayer(
                image: pose,
                dy: -CGFloat(abs(sway)) * 2.5,
                scaleX: 1 + CGFloat(sway) * 0.010,
                scaleY: 1 + CGFloat(abs(sway)) * 0.016,
                rotation: sway * 0.038,
                maxWidthRatio: 0.86,
                maxHeightRatio: 0.56,
                groundRatio: 0.905
            ))
            shadowW = 0.64

        case .bellyNuzzle:
            let base = pack.belly ?? pack.loaf ?? pack.idle
            let purr = pack.bellyPurr ?? base
            let bliss = min(smoothstep(0.0, 0.22, p), 1 - smoothstep(0.78, 1.0, p))
            let knead = sin(p * tau * 2) * bliss
            let lift = sin(p * .pi)
            if bliss < 0.995 {
                layers.append(PoseLayer(
                    image: base, alpha: min(1.0, (1.0 - bliss) * 2.1),
                    dy: -CGFloat(lift) * 3,
                    scaleX: 1 + CGFloat(lift) * 0.015, scaleY: 1 + CGFloat(lift) * 0.018,
                    rotation: knead * 0.03,
                    maxWidthRatio: 0.86, maxHeightRatio: 0.56, groundRatio: 0.905
                ))
            }
            if bliss > 0.005 && purr !== base {
                layers.append(PoseLayer(
                    image: purr, alpha: bliss,
                    dx: CGFloat(knead) * 3.5, dy: -CGFloat(lift) * 4,
                    scaleX: 1 + CGFloat(lift) * 0.018, scaleY: 1 + CGFloat(lift) * 0.024,
                    rotation: knead * 0.045,
                    maxWidthRatio: 0.86, maxHeightRatio: 0.56, groundRatio: 0.905
                ))
            }
            shadowW = 0.64

        case .petRub:
            let base = pack.walk1 ?? pack.idle
            let purr = pack.rub ?? base
            let bliss = min(smoothstep(0.0, 0.20, p), 1 - smoothstep(0.80, 1.0, p))
            let rubStroke = sin(p * tau * 1.5) * bliss
            let arch = sin(p * .pi)
            if bliss < 0.995 {
                layers.append(PoseLayer(
                    image: base, alpha: min(1.0, (1.0 - bliss) * 2.1),
                    dx: CGFloat(arch) * 9, dy: -CGFloat(arch) * 2.5,
                    scaleY: 1 + CGFloat(arch) * 0.022,
                    rotation: arch * 0.028,
                    maxWidthRatio: 0.80, maxHeightRatio: 0.76
                ))
            }
            if bliss > 0.005 && purr !== base {
                layers.append(PoseLayer(
                    image: purr, alpha: bliss,
                    dx: CGFloat(arch) * 13 + CGFloat(rubStroke) * 6,
                    dy: -CGFloat(arch) * 5.5,
                    scaleX: 1 + CGFloat(arch) * 0.016,
                    scaleY: 1 + CGFloat(arch) * 0.034,
                    rotation: rubStroke * 0.032 + arch * 0.022,
                    maxWidthRatio: 0.82, maxHeightRatio: 0.78
                ))
            }
            shadowW = 0.52

        case .greetSniff:
            let pose = pack.walk1 ?? pack.idle
            let reach = sin(p * .pi)
            layers.append(PoseLayer(
                image: pose,
                dx: CGFloat(reach) * 12,
                rotation: reach * 0.025,
                maxWidthRatio: 0.80, maxHeightRatio: 0.76
            ))
            shadowW = 0.52

        case .greetRub:
            let base = pack.walk1 ?? pack.idle
            let purr = pack.rub ?? base
            let bliss = min(smoothstep(0.0, 0.24, p), 1 - smoothstep(0.78, 1.0, p))
            let reach = sin(p * .pi)
            if bliss < 0.995 {
                layers.append(PoseLayer(
                    image: base, alpha: min(1.0, (1.0 - bliss) * 2.1),
                    dx: CGFloat(reach) * 12,
                    rotation: reach * 0.03,
                    maxWidthRatio: 0.80, maxHeightRatio: 0.76
                ))
            }
            if bliss > 0.005 && purr !== base {
                layers.append(PoseLayer(
                    image: purr, alpha: bliss,
                    dx: CGFloat(reach) * 14, dy: -CGFloat(reach) * 3.5,
                    scaleY: 1 + CGFloat(reach) * 0.025,
                    rotation: reach * 0.042,
                    maxWidthRatio: 0.82, maxHeightRatio: 0.78
                ))
            }
            shadowW = 0.52
        }

        return PoseSnapshot(layers: layers, shadowWidthRatio: shadowW, shadowAlpha: shadowA)
    }

    private func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / max(0.0001, b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

private extension CatMotion {
    var isOneShot: Bool {
        [.startle, .pounce, .stalk, .sleepMurmur, .wakeStretch, .loafNuzzle, .bellyNuzzle, .greetSniff, .greetRub].contains(self)
    }
}
