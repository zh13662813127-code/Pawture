import CoreGraphics
import DesktopCatsCore
import Foundation
import ImageIO
import SwiftUI

/// A single cutout pose paired with its measured opaque visual-mass factor (`sqrt(opaqueArea) / max(w, h)`),
/// so every pose renders at the exact same physical cat size regardless of tail or paw bounding-box shape.
struct NormalizedPoseImage: Sendable {
    let image: CGImage
    let width: CGFloat
    let height: CGFloat
    /// Effective diameter of the cat's actual fur mass in source-image pixels (`sqrt(opaquePixelCount)`).
    let massDiameter: CGFloat

    init(_ image: CGImage) {
        self.image = image
        self.width = CGFloat(max(1, image.width))
        self.height = CGFloat(max(1, image.height))
        self.massDiameter = Self.measureMassDiameter(image)
    }

    private static func measureMassDiameter(_ image: CGImage) -> CGFloat {
        let sample = 64
        var buf = [UInt8](repeating: 0, count: sample * sample * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).union(.byteOrder32Big)
        let ok = buf.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: sample, height: sample,
                bitsPerComponent: 8, bytesPerRow: sample * 4, space: cs, bitmapInfo: info.rawValue
            ) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: sample, height: sample))
            return true
        }
        guard ok else { return sqrt(CGFloat(image.width * image.height)) * 0.6 }
        var opaque = 0
        for i in stride(from: 3, to: buf.count, by: 4) where buf[i] > 40 {
            opaque += 1
        }
        let fillRatio = max(0.12, Double(opaque) / Double(sample * sample))
        let totalArea = Double(image.width) * Double(image.height) * fillRatio
        return CGFloat(sqrt(totalArea))
    }
}

/// Holds all transparent pose cutouts for a single cat, loaded once and cached in memory.
struct PhotoPosePack: Sendable {
    let url: URL
    let idle: NormalizedPoseImage
    let walk1: NormalizedPoseImage?
    let walk2: NormalizedPoseImage?
    let walk3: NormalizedPoseImage?
    let loaf: NormalizedPoseImage?
    let loafPurr: NormalizedPoseImage?
    let sleep: NormalizedPoseImage?
    let stretch: NormalizedPoseImage?
    let belly: NormalizedPoseImage?
    let bellyPurr: NormalizedPoseImage?
    let rub: NormalizedPoseImage?
    let puff: NormalizedPoseImage?

    static func load(from photoURL: URL) -> PhotoPosePack? {
        func loadImage(_ url: URL, maxPixels: Int = 640) -> NormalizedPoseImage? {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxPixels
                  ] as CFDictionary) else { return nil }
            return NormalizedPoseImage(cg)
        }

        guard let primary = loadImage(photoURL) else { return nil }
        let dir = photoURL.deletingLastPathComponent()
        let base = photoURL.deletingPathExtension().lastPathComponent
        func variant(_ suffix: String) -> NormalizedPoseImage? {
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
            rub: variant("rub"),
            puff: variant("puff")
        )
    }

    func primaryImage(for motion: CatMotion) -> CGImage {
        switch motion {
        case .idle, .callOut: idle.image
        case .walk, .run, .greetSniff: (walk1 ?? idle).image
        case .startle, .puffYowl: (puff ?? walk1 ?? idle).image
        case .pounce: (walk2 ?? walk1 ?? idle).image
        case .stalk: (stretch ?? walk2 ?? idle).image
        case .loaf: (loaf ?? idle).image
        case .loafNuzzle: (loafPurr ?? loaf ?? idle).image
        case .curlSleep, .sleepMurmur: (sleep ?? loaf ?? idle).image
        case .wakeStretch: (stretch ?? loaf ?? idle).image
        case .bellyUp: (belly ?? loaf ?? idle).image
        case .bellyNuzzle: (bellyPurr ?? belly ?? loaf ?? idle).image
        case .petRub, .greetRub: (rub ?? walk1 ?? idle).image
        }
    }
}

/// Single-layer 60 FPS GPU `Canvas` compositor.
/// Every pose is normalized by visual fur mass (`massDiameter`) so the cat NEVER randomly shrinks
/// or grows between walking, loafing, sleeping, stretching, puffing up, or rolling belly-up.
struct PhotoPoseStageView: View {
    let pack: PhotoPosePack
    let motion: CatMotion
    let elapsed: TimeInterval
    let outgoingMotion: CatMotion?
    let outgoingElapsed: TimeInterval
    let transitionProgress: Double // 0 = outgoing, 1 = current

    private struct PoseLayer {
        let pose: NormalizedPoseImage
        var alpha: Double = 1
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var scaleX: CGFloat = 1
        var scaleY: CGFloat = 1
        var rotation: Double = 0
        /// Multiplier on the canonical visual body mass (`1.0` = exact same physical cat size).
        var massBias: CGFloat = 1.0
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

            if hasOutgoing, let prev = outgoingMotion {
                let prevSnap = evaluate(motion: prev, elapsed: outgoingElapsed)
                let shadowW = prevSnap.shadowWidthRatio + (currentSnap.shadowWidthRatio - prevSnap.shadowWidthRatio) * CGFloat(smoothFade)
                let shadowA = prevSnap.shadowAlpha + (currentSnap.shadowAlpha - prevSnap.shadowAlpha) * smoothFade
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

        // Mass-normalized sizing: every pose renders with the exact same visual fur mass,
        // only gently clamped to stay inside the 0.90*side canvas bounds.
        let targetMass = side * 0.52 * layer.massBias
        let massFit = targetMass / max(1, layer.pose.massDiameter)
        let boundsCap = min((side * 0.90) / layer.pose.width, (side * 0.86) / layer.pose.height)
        let fit = min(massFit, boundsCap)

        let w = layer.pose.width * fit
        let h = layer.pose.height * fit
        let scale = side / 384.0
        let pivotX = size.width * 0.5 + layer.dx * scale
        let pivotY = size.height * layer.groundRatio + layer.dy * scale

        var drawCtx = context
        drawCtx.opacity = finalAlpha
        drawCtx.translateBy(x: pivotX, y: pivotY)
        drawCtx.rotate(by: .radians(layer.rotation))
        drawCtx.scaleBy(x: layer.scaleX, y: layer.scaleY)
        let resolved = drawCtx.resolve(Image(decorative: layer.pose.image, scale: 1))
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
            let blend = smoothstep(0.62, 1.0, frac)
            let wave = 0.5 - 0.5 * cos(p * tau * Double(n))
            let bob = -CGFloat(wave) * (running ? 12.0 : 5.0)
            let sway = sin(p * tau) * (running ? 0.036 : 0.014)
            let sx: CGFloat = running ? 1.02 : 1.0
            let sy: CGFloat = running ? 0.985 : 1.0
            if n == 1 || blend <= 0.01 {
                layers.append(PoseLayer(pose: frames[idxA], alpha: 1.0, dy: bob, scaleX: sx, scaleY: sy, rotation: sway))
            } else {
                let baseAlpha = min(1.0, (1.0 - blend) * 2.2)
                layers.append(PoseLayer(pose: frames[idxA], alpha: baseAlpha, dy: bob, scaleX: sx, scaleY: sy, rotation: sway))
                layers.append(PoseLayer(pose: frames[idxB], alpha: blend, dy: bob, scaleX: sx, scaleY: sy, rotation: sway))
            }
            shadowW = 0.54 - abs(bob) * 0.0025
            shadowA = running ? 0.16 : 0.20
        }

        switch motion {
        case .idle:
            let breath = sin(p * tau)
            let tilt = sin(p * tau * 0.5) * 0.016
            layers.append(PoseLayer(
                pose: pack.idle,
                scaleX: 1 - CGFloat(breath) * 0.007,
                scaleY: 1 + CGFloat(breath) * 0.014,
                rotation: tilt,
                massBias: 0.98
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
                pose: pose,
                dx: CGFloat(wiggle) * 4.5,
                dy: 5,
                scaleX: 1.03,
                scaleY: 0.94,
                rotation: wiggle * 0.022
            ))
            shadowW = 0.56

        case .pounce:
            let pose = pack.walk2 ?? pack.walk1 ?? pack.idle
            let arc = sin(p * .pi)
            layers.append(PoseLayer(
                pose: pose,
                dx: CGFloat(p - 0.5) * 14,
                dy: -CGFloat(arc) * 28,
                scaleX: 1.03,
                scaleY: 0.97,
                rotation: (0.5 - p) * 0.16
            ))
            shadowW = 0.52 - CGFloat(arc) * 0.10
            shadowA = 0.18 - arc * 0.06

        case .startle:
            let pose = pack.puff ?? pack.walk1 ?? pack.idle
            let s = sin(min(1, p * 1.35) * .pi)
            layers.append(PoseLayer(
                pose: pose,
                dy: -CGFloat(s) * 26,
                scaleX: 1 + CGFloat(s) * 0.05,
                scaleY: 1 + CGFloat(s) * 0.05,
                rotation: -s * 0.05,
                massBias: 1.05
            ))
            shadowW = 0.50 - CGFloat(s) * 0.06

        case .puffYowl:
            let pose = pack.puff ?? pack.walk1 ?? pack.idle
            let lunge = sin(p * .pi)
            let tremble = sin(p * tau * 5.0) * (0.4 + 0.6 * lunge)
            layers.append(PoseLayer(
                pose: pose,
                dx: CGFloat(lunge) * 10 + CGFloat(tremble) * 2.2,
                dy: -CGFloat(lunge) * 4,
                scaleX: 1 + CGFloat(lunge) * 0.03,
                scaleY: 1 + CGFloat(lunge) * 0.04,
                rotation: tremble * 0.018 + lunge * 0.022,
                massBias: 1.05
            ))
            shadowW = 0.54

        case .callOut:
            let pose = pack.puff ?? pack.walk1 ?? pack.idle
            let base = pack.walk1 ?? pack.idle
            let peak = sin(p * .pi)
            let openMouth = min(smoothstep(0.08, 0.30, p), 1 - smoothstep(0.70, 0.94, p))
            if openMouth < 0.995 {
                layers.append(PoseLayer(
                    pose: base, alpha: min(1.0, (1.0 - openMouth) * 2.1),
                    dx: CGFloat(peak) * 6, dy: -CGFloat(peak) * 3,
                    scaleY: 1 + CGFloat(peak) * 0.02,
                    rotation: -peak * 0.024
                ))
            }
            if openMouth > 0.005 && pose.image !== base.image {
                layers.append(PoseLayer(
                    pose: pose, alpha: openMouth,
                    dx: CGFloat(peak) * 8, dy: -CGFloat(peak) * 4,
                    scaleY: 1 + CGFloat(peak) * 0.026,
                    rotation: -peak * 0.028,
                    massBias: 1.02
                ))
            }
            shadowW = 0.50

        case .loaf:
            let pose = pack.loaf ?? pack.idle
            let breath = sin(p * tau)
            layers.append(PoseLayer(
                pose: pose,
                scaleX: 1 + CGFloat(breath) * 0.007,
                scaleY: 1 + CGFloat(breath) * 0.018,
                massBias: 0.96,
                groundRatio: 0.91
            ))
            shadowW = 0.56

        case .loafNuzzle:
            let base = pack.loaf ?? pack.idle
            let purr = pack.loafPurr ?? base
            let bliss = min(smoothstep(0.0, 0.22, p), 1 - smoothstep(0.78, 1.0, p))
            let arc = sin(p * .pi)
            let rubWave = sin(p * tau * 1.5) * bliss
            if bliss < 0.995 {
                layers.append(PoseLayer(
                    pose: base, alpha: min(1.0, (1.0 - bliss) * 2.1),
                    dx: CGFloat(arc) * 8, dy: -CGFloat(arc) * 2.5,
                    scaleY: 1 + CGFloat(arc) * 0.02,
                    rotation: arc * 0.03,
                    massBias: 0.96, groundRatio: 0.91
                ))
            }
            if bliss > 0.005 && purr.image !== base.image {
                layers.append(PoseLayer(
                    pose: purr, alpha: bliss,
                    dx: CGFloat(arc) * 11 + CGFloat(rubWave) * 4.5,
                    dy: -CGFloat(arc) * 4.5,
                    scaleX: 1 + CGFloat(arc) * 0.015,
                    scaleY: 1 + CGFloat(arc) * 0.03,
                    rotation: arc * 0.032 + rubWave * 0.022,
                    massBias: 0.96, groundRatio: 0.91
                ))
            }
            shadowW = 0.56

        case .curlSleep:
            let pose = pack.sleep ?? pack.loaf ?? pack.idle
            let breath = sin(p * tau)
            layers.append(PoseLayer(
                pose: pose,
                scaleX: 1 + CGFloat(breath) * 0.010,
                scaleY: 1 + CGFloat(breath) * 0.024,
                massBias: 0.94,
                groundRatio: 0.91
            ))
            shadowW = 0.58

        case .sleepMurmur:
            let pose = pack.sleep ?? pack.loaf ?? pack.idle
            let snuggle = sin(p * .pi)
            let wiggle = sin(p * tau * 2) * 0.02 * snuggle
            layers.append(PoseLayer(
                pose: pose,
                dx: CGFloat(snuggle) * 3.5,
                dy: -CGFloat(snuggle) * 3.5,
                scaleX: 1 + CGFloat(snuggle) * 0.015,
                scaleY: 1 + CGFloat(snuggle) * 0.026,
                rotation: wiggle,
                massBias: 0.94,
                groundRatio: 0.91
            ))
            shadowW = 0.58

        case .wakeStretch:
            let sleepImg = pack.sleep ?? pack.loaf ?? pack.idle
            let stretchImg = pack.stretch ?? pack.walk2 ?? pack.idle
            let loafImg = pack.loaf ?? pack.idle
            if p < 0.24 {
                let t = smoothstep(0, 0.24, p)
                layers.append(PoseLayer(pose: sleepImg, alpha: min(1.0, (1.0 - t) * 2.1), massBias: 0.94, groundRatio: 0.91))
                layers.append(PoseLayer(pose: stretchImg, alpha: t, scaleX: 0.96 + 0.04 * CGFloat(t), massBias: 1.0, groundRatio: 0.91))
            } else if p < 0.76 {
                let mid = (p - 0.24) / 0.52
                let pull = sin(mid * .pi)
                layers.append(PoseLayer(
                    pose: stretchImg,
                    dx: CGFloat(pull) * 7,
                    scaleX: 1 + CGFloat(pull) * 0.045,
                    scaleY: 1 - CGFloat(pull) * 0.018,
                    massBias: 1.0,
                    groundRatio: 0.91
                ))
            } else {
                let t = smoothstep(0.76, 1.0, p)
                layers.append(PoseLayer(pose: stretchImg, alpha: min(1.0, (1.0 - t) * 2.1), massBias: 1.0, groundRatio: 0.91))
                layers.append(PoseLayer(pose: loafImg, alpha: t, massBias: 0.96, groundRatio: 0.91))
            }
            shadowW = 0.60

        case .bellyUp:
            let pose = pack.belly ?? pack.loaf ?? pack.idle
            let sway = sin(p * tau)
            layers.append(PoseLayer(
                pose: pose,
                dy: -CGFloat(abs(sway)) * 2.5,
                scaleX: 1 + CGFloat(sway) * 0.010,
                scaleY: 1 + CGFloat(abs(sway)) * 0.015,
                rotation: sway * 0.036,
                massBias: 0.98,
                groundRatio: 0.905
            ))
            shadowW = 0.62

        case .bellyNuzzle:
            let base = pack.belly ?? pack.loaf ?? pack.idle
            let purr = pack.bellyPurr ?? base
            let bliss = min(smoothstep(0.0, 0.22, p), 1 - smoothstep(0.78, 1.0, p))
            let knead = sin(p * tau * 2) * bliss
            let lift = sin(p * .pi)
            if bliss < 0.995 {
                layers.append(PoseLayer(
                    pose: base, alpha: min(1.0, (1.0 - bliss) * 2.1),
                    dy: -CGFloat(lift) * 3,
                    scaleX: 1 + CGFloat(lift) * 0.014, scaleY: 1 + CGFloat(lift) * 0.018,
                    rotation: knead * 0.028,
                    massBias: 0.98, groundRatio: 0.905
                ))
            }
            if bliss > 0.005 && purr.image !== base.image {
                layers.append(PoseLayer(
                    pose: purr, alpha: bliss,
                    dx: CGFloat(knead) * 3.5, dy: -CGFloat(lift) * 4,
                    scaleX: 1 + CGFloat(lift) * 0.018, scaleY: 1 + CGFloat(lift) * 0.024,
                    rotation: knead * 0.042,
                    massBias: 0.98, groundRatio: 0.905
                ))
            }
            shadowW = 0.62

        case .petRub:
            let base = pack.walk1 ?? pack.idle
            let purr = pack.rub ?? base
            let bliss = min(smoothstep(0.0, 0.20, p), 1 - smoothstep(0.80, 1.0, p))
            let rubStroke = sin(p * tau * 1.5) * bliss
            let arch = sin(p * .pi)
            if bliss < 0.995 {
                layers.append(PoseLayer(
                    pose: base, alpha: min(1.0, (1.0 - bliss) * 2.1),
                    dx: CGFloat(arch) * 9, dy: -CGFloat(arch) * 2.5,
                    scaleY: 1 + CGFloat(arch) * 0.02,
                    rotation: arch * 0.026
                ))
            }
            if bliss > 0.005 && purr.image !== base.image {
                layers.append(PoseLayer(
                    pose: purr, alpha: bliss,
                    dx: CGFloat(arch) * 13 + CGFloat(rubStroke) * 6,
                    dy: -CGFloat(arch) * 5.5,
                    scaleX: 1 + CGFloat(arch) * 0.015,
                    scaleY: 1 + CGFloat(arch) * 0.032,
                    rotation: rubStroke * 0.03 + arch * 0.02
                ))
            }
            shadowW = 0.52

        case .greetSniff:
            let pose = pack.walk1 ?? pack.idle
            let reach = sin(p * .pi)
            layers.append(PoseLayer(
                pose: pose,
                dx: CGFloat(reach) * 12,
                rotation: reach * 0.025
            ))
            shadowW = 0.52

        case .greetRub:
            let base = pack.walk1 ?? pack.idle
            let purr = pack.rub ?? base
            let bliss = min(smoothstep(0.0, 0.24, p), 1 - smoothstep(0.78, 1.0, p))
            let reach = sin(p * .pi)
            if bliss < 0.995 {
                layers.append(PoseLayer(
                    pose: base, alpha: min(1.0, (1.0 - bliss) * 2.1),
                    dx: CGFloat(reach) * 12,
                    rotation: reach * 0.028
                ))
            }
            if bliss > 0.005 && purr.image !== base.image {
                layers.append(PoseLayer(
                    pose: purr, alpha: bliss,
                    dx: CGFloat(reach) * 14, dy: -CGFloat(reach) * 3.5,
                    scaleY: 1 + CGFloat(reach) * 0.024,
                    rotation: reach * 0.04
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
        [.startle, .pounce, .stalk, .sleepMurmur, .wakeStretch, .loafNuzzle, .bellyNuzzle, .greetSniff, .greetRub, .puffYowl, .callOut].contains(self)
    }
}
